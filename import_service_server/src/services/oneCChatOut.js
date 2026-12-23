const { getAppSettings } = require('./appSettings');
const DEFAULT_TIMEOUT_MS = 15_000;
const MAX_ATTEMPTS = 2;

async function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

async function postJson({ url, body, bearerToken, timeoutMs }) {
  const controller = new AbortController();
  const t = setTimeout(() => controller.abort(), timeoutMs);
  const headers = {
    'content-type': 'application/json; charset=utf-8',
  };
  if (bearerToken) {
    headers.authorization = `Bearer ${bearerToken}`;
  }
  const res = await fetch(url, {
    method: 'POST',
    headers,
    body: JSON.stringify(body),
    signal: controller.signal,
  });
  clearTimeout(t);
  const text = await res.text();
  let json;
  try {
    json = text ? JSON.parse(text) : null;
  } catch {
    json = { raw: text };
  }
  if (!res.ok) {
    const err = new Error(`ONE_C_HTTP_${res.status}`);
    err.status = res.status;
    err.body = json;
    throw err;
  }
  return { status: res.status, json, raw: text };
}

/** Отдельный endpoint чата на стороне 1С (не files update). */
function buildOneCChatUrl(createUrl) {
  const raw = String(createUrl || '').trim();
  if (!raw) return '';
  if (/\/customs-request-chat\/?$/i.test(raw)) return raw;
  // В админке часто стоит upload/files URL — режем до базы интеграции.
  if (/\/customs-requests\/upload\/?$/i.test(raw)) {
    return raw.replace(/\/customs-requests\/upload\/?$/i, '/customs-request-chat');
  }
  if (/\/customs-requests\/?$/i.test(raw)) {
    return raw.replace(/\/customs-requests\/?$/i, '/customs-request-chat');
  }
  if (/\/customs-request-update\/?$/i.test(raw)) {
    return raw.replace(/\/customs-request-update\/?$/i, '/customs-request-chat');
  }
  if (/\/customs-request\/?$/i.test(raw)) {
    return raw.replace(/\/customs-request\/?$/i, '/customs-request-chat');
  }
  return `${raw.replace(/\/$/, '')}/customs-request-chat`;
}

function buildOneCOrgChatUrl(createUrl) {
  const raw = String(createUrl || '').trim();
  if (!raw) return '';
  if (/\/organization-chat\/?$/i.test(raw)) return raw;
  if (/\/customs-request-chat\/?$/i.test(raw)) {
    return raw.replace(/\/customs-request-chat\/?$/i, '/organization-chat');
  }
  if (/\/customs-requests\/upload\/?$/i.test(raw)) {
    return raw.replace(/\/customs-requests\/upload\/?$/i, '/organization-chat');
  }
  if (/\/customs-requests\/?$/i.test(raw)) {
    return raw.replace(/\/customs-requests\/?$/i, '/organization-chat');
  }
  if (/\/customs-request-update\/?$/i.test(raw)) {
    return raw.replace(/\/customs-request-update\/?$/i, '/organization-chat');
  }
  if (/\/customs-request\/?$/i.test(raw)) {
    return raw.replace(/\/customs-request\/?$/i, '/organization-chat');
  }
  return `${raw.replace(/\/$/, '')}/organization-chat`;
}

/**
 * @param {import('fastify').FastifyInstance} fastify
 */
async function sendUserMessageTo1C(fastify, {
  external1cId,
  clientMessageId,
  text,
  attachmentsJson,
  senderName,
  recipientName,
}) {
  const settings = await getAppSettings(fastify.pool);
  const chatUrl = buildOneCChatUrl(settings.oneCRequestCreateUrl);
  if (!chatUrl) {
    const e = new Error('ONE_C_CHAT_URL_NOT_SET');
    e.code = 'ONE_C_CHAT_URL_NOT_SET';
    throw e;
  }

  const body = {
    external1cId,
    clientMessageId,
    text,
    attachments: attachmentsJson,
    senderName: senderName || null,
    recipientName: recipientName || null,
    authorType: 'app_user',
  };

  let lastErr;
  for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt += 1) {
    try {
      return await postJson({
        url: chatUrl,
        body,
        bearerToken: settings.oneCRequestCreateBearerToken || '',
        timeoutMs: DEFAULT_TIMEOUT_MS,
      });
    } catch (e) {
      lastErr = e;
      if (attempt < MAX_ATTEMPTS) {
        await sleep(250 * attempt);
      }
    }
  }
  throw lastErr;
}

async function sendOrgUserMessageTo1C(fastify, {
  id1c,
  organizationId,
  clientMessageId,
  text,
  attachmentsJson,
  senderName,
  recipientName,
}) {
  const settings = await getAppSettings(fastify.pool);
  const chatUrl = buildOneCOrgChatUrl(settings.oneCRequestCreateUrl);
  if (!chatUrl) {
    const e = new Error('ONE_C_CHAT_URL_NOT_SET');
    e.code = 'ONE_C_CHAT_URL_NOT_SET';
    throw e;
  }

  const body = {
    id_1c: id1c || null,
    organizationId,
    clientMessageId,
    text,
    attachments: attachmentsJson,
    senderName: senderName || null,
    recipientName: recipientName || null,
    authorType: 'app_user',
    chatKind: 'org',
  };

  let lastErr;
  for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt += 1) {
    try {
      return await postJson({
        url: chatUrl,
        body,
        bearerToken: settings.oneCRequestCreateBearerToken || '',
        timeoutMs: DEFAULT_TIMEOUT_MS,
      });
    } catch (e) {
      lastErr = e;
      if (attempt < MAX_ATTEMPTS) {
        await sleep(250 * attempt);
      }
    }
  }
  throw lastErr;
}

/**
 * Фоновый ретрай недоставленных сообщений клиента → 1С.
 * Инлайн-ретрай (MAX_ATTEMPTS) покрывает только момент отправки; если 1С лежала
 * дольше — сообщение навсегда висело в failed. Вызывается из hourly job.
 * Дедуп на стороне 1С — по clientMessageId (он сохраняется при ретрае тем же).
 */
async function retryFailedUserMessagesTo1C(fastify, { limit = 20 } = {}) {
  // Ленивый require: chatMessageOps сам тянет oneCChatOut — избегаем цикла на старте.
  const { splitAttachmentsPayload, resolveChatPartyNames } = require('./chatMessageOps');
  const { isDemoExternal1cId } = require('./demoFlow');

  const [rows] = await fastify.pool.query(
    `SELECT m.id, m.request_id, m.client_message_id, m.text_content, m.attachments_json,
            r.external_1c_id
     FROM customs_request_messages m
     JOIN customs_requests r ON r.id = m.request_id
     WHERE m.direction = 'to_1c'
       AND m.delivery_status IN ('failed', 'pending')
       AND m.deleted_at IS NULL
       AND r.deleted_at IS NULL
       AND r.external_1c_id IS NOT NULL
       AND r.external_1c_id != ''
       AND m.created_at < DATE_SUB(NOW(3), INTERVAL 1 HOUR)
       AND m.created_at > DATE_SUB(NOW(3), INTERVAL 14 DAY)
     ORDER BY m.id ASC
     LIMIT ?`,
    [limit],
  );

  let retried = 0;
  let delivered = 0;
  for (const row of rows) {
    if (isDemoExternal1cId(row.external_1c_id)) continue;
    retried += 1;
    try {
      let parsed = null;
      if (row.attachments_json) {
        parsed = typeof row.attachments_json === 'string'
          ? JSON.parse(row.attachments_json)
          : row.attachments_json;
      }
      const { attachments, meta } = splitAttachmentsPayload(parsed);
      const parties = await resolveChatPartyNames(fastify.pool, row.request_id);
      await sendUserMessageTo1C(fastify, {
        external1cId: row.external_1c_id,
        clientMessageId: row.client_message_id,
        text: row.text_content,
        attachmentsJson: attachments,
        senderName: meta.senderName || parties.clientName,
        recipientName: meta.recipientName || parties.managerName,
      });
      await fastify.pool.query(
        `UPDATE customs_request_messages
         SET delivery_status='delivered', delivered_to_1c_at=NOW(3), last_1c_error=NULL
         WHERE id=? AND deleted_at IS NULL`,
        [row.id],
      );
      delivered += 1;
    } catch (e) {
      await fastify.pool.query(
        `UPDATE customs_request_messages
         SET delivery_status='failed', last_1c_error=?
         WHERE id=? AND deleted_at IS NULL`,
        [String(e.message || 'ONE_C_ERROR').slice(0, 1000), row.id],
      );
    }
  }
  return { retried, delivered };
}

module.exports = { sendUserMessageTo1C, sendOrgUserMessageTo1C, buildOneCChatUrl, buildOneCOrgChatUrl, retryFailedUserMessagesTo1C };
