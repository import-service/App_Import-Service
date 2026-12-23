const { v4: uuidv4 } = require('uuid');
const { notifyMessageFrom1C } = require('./pushNotifications');
const { sendUserMessageTo1C } = require('./oneCChatOut');
const { handleDemoUserChatMessage, isDemoExternal1cId } = require('./demoFlow');
const { mapAttachmentsIntegrationFileUrls } = require('../util/integrationFileUrl');
const { docTypeLabel, signingOriginalDocTypes, STATUS_SUB_TYPE_BY_CODE } = require('../constants/customsCatalog');

const MAX_TEXT = 2000;

function normalize(v) {
  return String(v ?? '').trim();
}

function clipText(text) {
  const s = String(text ?? '');
  if (s.length <= MAX_TEXT) return s;
  return s.slice(0, MAX_TEXT);
}

/** Relative fileUrl для 1С и МП (единый path /api/customs-requests/files/…). */
function normalizeMessageAttachments(attachments) {
  return mapAttachmentsIntegrationFileUrls(attachments);
}

function jsonAttachmentsOrNull(attachments) {
  if (!attachments) return null;
  return JSON.stringify(attachments);
}

function parseRowAttachments(value) {
  if (value == null) return null;
  if (typeof value === 'string') {
    try {
      return JSON.parse(value);
    } catch {
      return { raw: value };
    }
  }
  return value;
}

/** Разбор attachments_json → массив файлов + meta (sender/recipient). */
function splitAttachmentsPayload(parsed) {
  if (!parsed) {
    return { attachments: [], meta: {} };
  }
  if (Array.isArray(parsed)) {
    return { attachments: parsed, meta: {} };
  }
  if (typeof parsed === 'object') {
    const attachments = Array.isArray(parsed.attachments) ? parsed.attachments : [];
    const meta = parsed.meta && typeof parsed.meta === 'object' ? { ...parsed.meta } : {};
    // Старый формат: sender* могли лежать на корне рядом с attachments.
    if (meta.senderName == null && parsed.senderName != null) meta.senderName = parsed.senderName;
    if (meta.sender1cId == null && parsed.sender1cId != null) meta.sender1cId = parsed.sender1cId;
    if (meta.recipientName == null && parsed.recipientName != null) {
      meta.recipientName = parsed.recipientName;
    }
    return { attachments, meta };
  }
  return { attachments: [], meta: {} };
}

/**
 * Имена сторон заявки для чата (снимок / fallback для старых сообщений).
 * @returns {{ clientName: string, managerName: string }}
 */
async function resolveChatPartyNames(pool, requestId) {
  const id = Number(requestId);
  if (!Number.isFinite(id) || id <= 0) {
    return { clientName: 'Клиент', managerName: 'Менеджер' };
  }
  const [rows] = await pool.query(
    `SELECT r.individual_full_name, r.manager_full_name, r.organization_id,
            o.company_name, o.login
     FROM customs_requests r
     LEFT JOIN organizations o ON o.id = r.organization_id
     WHERE r.id = ?
     LIMIT 1`,
    [id],
  );
  if (!rows.length) {
    return { clientName: 'Клиент', managerName: 'Менеджер' };
  }
  const r = rows[0];
  const clientName = normalize(r.individual_full_name)
    || normalize(r.company_name)
    || normalize(r.login)
    || 'Клиент';
  const managerName = normalize(r.manager_full_name) || 'Менеджер';
  return { clientName, managerName };
}

const MESSAGE_SELECT = `id, request_id, author_type, user_id, direction, client_message_id, message_1c_id,
                text_content, attachments_json, delivery_status, delivered_to_1c_at, last_1c_error,
                read_by_user_at, read_by_1c_at, created_at, updated_at`;

/**
 * @param {object} row
 * @param {string|null} external1cId
 * @param {{ clientName?: string, managerName?: string }|null} parties
 */
function messageDto(row, external1cId, parties = null) {
  const parsed = parseRowAttachments(row.attachments_json);
  const { attachments, meta } = splitAttachmentsPayload(parsed);
  const authorType = row.author_type;
  const isSystem = authorType === 'system';
  const isFrom1c = !isSystem && (authorType === 'manager_1c' || row.direction === 'from_1c');

  let senderName = normalize(meta.senderName) || null;
  let sender1cId = normalize(meta.sender1cId) || null;
  let recipientName = normalize(meta.recipientName) || null;

  if (!senderName && !isSystem) {
    senderName = isFrom1c
      ? (normalize(parties?.managerName) || 'Менеджер')
      : (normalize(parties?.clientName) || 'Клиент');
  }
  if (!recipientName && !isSystem) {
    recipientName = isFrom1c
      ? (normalize(parties?.clientName) || 'Клиент')
      : (normalize(parties?.managerName) || 'Менеджер');
  }

  return {
    id: row.id,
    requestId: row.request_id,
    external1cId: external1cId || null,
    authorType: row.author_type,
    isSystem,
    direction: row.direction,
    clientMessageId: row.client_message_id,
    message1cId: row.message_1c_id,
    text: row.text_content,
    attachments: normalizeMessageAttachments(attachments),
    sender1cId,
    senderName,
    recipientName,
    deliveryStatus: row.delivery_status,
    deliveredTo1cAt: row.delivered_to_1c_at,
    last1cError: row.last_1c_error,
    readByUserAt: row.read_by_user_at,
    readBy1cAt: row.read_by_1c_at,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

async function listMessageDtos(pool, requestId, external1cId) {
  const parties = await resolveChatPartyNames(pool, requestId);
  const rows = await listMessagesAsc(pool, requestId);
  return rows.map((r) => messageDto(r, external1cId, parties));
}

async function findRequestByExternal1cId(pool, external1cId) {
  const id = normalize(external1cId);
  if (!id) return null;
  const [rows] = await pool.query(
    `SELECT id, external_1c_id, deleted_at, organization_id
     FROM customs_requests
     WHERE external_1c_id = ? AND deleted_at IS NULL
     LIMIT 1`,
    [id],
  );
  return rows[0] || null;
}

async function findRequestById(pool, requestId) {
  const [rows] = await pool.query(
    `SELECT id, external_1c_id, deleted_at, organization_id
     FROM customs_requests
     WHERE id = ? AND deleted_at IS NULL
     LIMIT 1`,
    [requestId],
  );
  return rows[0] || null;
}

async function listMessagesAsc(pool, requestId) {
  const [rows] = await pool.query(
    `SELECT ${MESSAGE_SELECT}
     FROM customs_request_messages
     WHERE request_id = ? AND deleted_at IS NULL
     ORDER BY id ASC`,
    [requestId],
  );
  return rows;
}

async function loadMessageRow(pool, messageId) {
  const [rowRows] = await pool.query(
    `SELECT ${MESSAGE_SELECT}
     FROM customs_request_messages
     WHERE id = ?
     LIMIT 1`,
    [messageId],
  );
  return rowRows[0] || null;
}

/**
 * Сообщение менеджера из 1С (HTTP или WSS).
 */
async function createMessageFrom1c(fastify, {
  external1cId,
  message1cId,
  text,
  attachments = [],
  sender1cId,
  senderName,
}) {
  const extId = normalize(external1cId);
  const msgId = normalize(message1cId);
  const bodyText = clipText(text || '');
  const atts = Array.isArray(attachments) ? attachments : [];
  if (!extId || !msgId) {
    const e = new Error('VALIDATION_ERROR');
    e.code = 'VALIDATION_ERROR';
    e.messageRu = 'external1cId и message1cId обязательны';
    throw e;
  }
  if (!bodyText && !atts.length) {
    const e = new Error('VALIDATION_ERROR');
    e.code = 'VALIDATION_ERROR';
    e.messageRu = 'Пустое сообщение';
    throw e;
  }

  const reqRow = await findRequestByExternal1cId(fastify.pool, extId);
  if (!reqRow) {
    const e = new Error('NOT_FOUND');
    e.code = 'NOT_FOUND';
    throw e;
  }
  const requestId = reqRow.id;
  const parties = await resolveChatPartyNames(fastify.pool, requestId);
  const attsNorm = normalizeMessageAttachments(atts);

  const [ex] = await fastify.pool.query(
    `SELECT id FROM customs_request_messages WHERE message_1c_id=? AND deleted_at IS NULL LIMIT 1`,
    [msgId],
  );
  if (ex.length) {
    const existingRow = await loadMessageRow(fastify.pool, ex[0].id);
    return {
      ok: true,
      dedup: true,
      id: ex[0].id,
      requestId,
      external1cId: extId,
      message: existingRow ? messageDto(existingRow, extId, parties) : null,
    };
  }

  const meta = {
    sender1cId: normalize(sender1cId) || null,
    senderName: normalize(senderName) || parties.managerName,
    recipientName: parties.clientName,
  };
  const [ins] = await fastify.pool.query(
    `INSERT INTO customs_request_messages
      (request_id, author_type, user_id, direction, message_1c_id, text_content, attachments_json, delivery_status)
     VALUES
      (?, 'manager_1c', NULL, 'from_1c', ?, ?, ?, NULL)`,
    [
      requestId,
      msgId,
      bodyText,
      jsonAttachmentsOrNull({ attachments: attsNorm, meta }),
    ],
  );

  const newId = ins.insertId;
  const messageRow = await loadMessageRow(fastify.pool, newId);
  const dto = messageDto(messageRow, extId, parties);

  if (fastify.chatWss) {
    try {
      await fastify.chatWss.broadcast(requestId, {
        type: 'message_created',
        requestId,
        external1cId: extId,
        message: dto,
      });
    } catch (e) {
      fastify.log.error(e, 'chat broadcast failed (incoming 1C message)');
    }
  }

  notifyMessageFrom1C(fastify, {
    requestId,
    external1cId: extId,
    messageId: newId,
    text: bodyText,
  }).catch((e) => {
    fastify.log.warn({ requestId, err: e.message }, 'push notify incoming 1c message failed');
  });

  return {
    ok: true,
    dedup: false,
    id: newId,
    requestId,
    external1cId: extId,
    message: dto,
  };
}

/**
 * Вставка system-сообщения в чат заявки + WSS broadcast.
 * Не уходит в 1С исходящим чатом; в МП — через WSS + историю GET.
 */
async function insertSystemChatMessage(fastify, { requestId, reqRow, bodyText, payloadJson, logTag }) {
  const id = Number(requestId);
  const cid = uuidv4();
  const [ins] = await fastify.pool.query(
    `INSERT INTO customs_request_messages
      (request_id, author_type, user_id, direction, client_message_id, text_content, attachments_json, delivery_status)
     VALUES
      (?, 'system', NULL, 'from_1c', ?, ?, ?, NULL)`,
    [id, cid, clipText(bodyText), jsonAttachmentsOrNull(payloadJson)],
  );

  const newId = ins.insertId;
  const parties = await resolveChatPartyNames(fastify.pool, id);
  const messageRow = await loadMessageRow(fastify.pool, newId);
  const dto = messageDto(messageRow, reqRow.external_1c_id, parties);

  if (fastify.chatWss) {
    try {
      await fastify.chatWss.broadcast(id, {
        type: 'message_created',
        requestId: id,
        external1cId: reqRow.external_1c_id || null,
        message: dto,
      });
    } catch (e) {
      fastify.log.error(e, `chat broadcast failed (system ${logTag || 'message'})`);
    }
  }

  return { ok: true, skipped: false, id: newId, message: dto };
}

/**
 * Служебное сообщение: 1С выложила/заменила оригиналы пакета на подпись.
 */
async function createSystemFilesUpdatedMessage(fastify, { requestId, changedDocTypes }) {
  const signing = signingOriginalDocTypes(changedDocTypes);
  if (!signing.length) {
    return { ok: true, skipped: true };
  }

  const id = Number(requestId);
  const reqRow = await findRequestById(fastify.pool, id);
  if (!reqRow) {
    return { ok: false, error: 'NOT_FOUND' };
  }

  const names = signing.map((code) => docTypeLabel(code)).filter(Boolean);
  const list = names.join(', ');
  const bodyText = names.length
    ? `Обновлены документы на подпись: ${list}. Откройте заявку, чтобы скачать и подписать.`
    : 'Обновлены документы на подпись. Откройте заявку, чтобы скачать и подписать.';

  return insertSystemChatMessage(fastify, {
    requestId: id,
    reqRow,
    bodyText,
    payloadJson: {
      attachments: [],
      meta: { kind: 'files_updated', changedDocTypes: signing },
    },
    logTag: 'files_updated',
  });
}

const REQUEST_STATUS_LABELS = {
  new: 'Новая',
  on_review: 'На рассмотрении',
  in_progress: 'В работе',
  in_transit: 'В пути',
  delivered: 'Доставлено',
  closed: 'Закрыта',
  cancelled: 'Отменена',
};

/**
 * Служебное сообщение при смене статуса/подстатуса из 1С (state endpoint).
 * Чат становится лентой событий заявки; в 1С обратно не уходит.
 * Дедупликация: то же (status, statusSubType) повторно не пишем.
 */
async function createSystemStatusChangedMessage(fastify, {
  requestId,
  previousStatus,
  previousStatusSubType,
  status,
  statusSubType,
}) {
  const next = normalize(status);
  const nextSub = normalize(statusSubType);
  const prev = normalize(previousStatus);
  const prevSub = normalize(previousStatusSubType);
  if (!next && !nextSub) return { ok: true, skipped: true };
  if (next === prev && nextSub === prevSub) return { ok: true, skipped: true };
  if (nextSub === 'draft') return { ok: true, skipped: true };

  const id = Number(requestId);
  const reqRow = await findRequestById(fastify.pool, id);
  if (!reqRow) return { ok: false, error: 'NOT_FOUND' };

  // Дедуп: state может приходить повторно с теми же значениями.
  // LIKE по json-колонке не годится: MySQL приводит её к строке с пробелами
  // после двоеточий — точная подстрока не матчится. Только JSON_EXTRACT.
  const [dup] = await fastify.pool.query(
    `SELECT id FROM customs_request_messages
     WHERE request_id = ? AND author_type = 'system' AND deleted_at IS NULL
       AND JSON_UNQUOTE(JSON_EXTRACT(attachments_json, '$.meta.kind')) = 'status_changed'
       AND JSON_UNQUOTE(JSON_EXTRACT(attachments_json, '$.meta.statusSubType')) = ?
     LIMIT 1`,
    [id, nextSub],
  );
  if (dup.length) return { ok: true, skipped: true, dedup: true };

  let label;
  if (next === 'in_transit' && prev !== 'in_transit') {
    label = 'Автомобиль в пути';
  } else if (nextSub) {
    label = STATUS_SUB_TYPE_BY_CODE[nextSub]?.label || '';
  }
  if (!label) {
    label = REQUEST_STATUS_LABELS[next] || '';
  }
  if (!label) return { ok: true, skipped: true };

  return insertSystemChatMessage(fastify, {
    requestId: id,
    reqRow,
    bodyText: `Статус заявки: ${label}`,
    payloadJson: {
      attachments: [],
      meta: { kind: 'status_changed', status: next, statusSubType: nextSub },
    },
    logTag: 'status_changed',
  });
}

/**
 * Сообщение менеджера/декларанта из МП клиенту (пуш + WSS, без исходящего в 1С).
 */
async function createMessageFromAppManager(fastify, {
  requestId,
  userId,
  text,
  attachments = [],
  clientMessageId,
  senderName,
}) {
  const id = Number(requestId);
  const reqRow = await findRequestById(fastify.pool, id);
  if (!reqRow) {
    const e = new Error('NOT_FOUND');
    e.code = 'NOT_FOUND';
    throw e;
  }
  if (!reqRow.external_1c_id) {
    const e = new Error('CHAT_NOT_AVAILABLE');
    e.code = 'CHAT_NOT_AVAILABLE';
    e.messageRu = 'Чат недоступен';
    throw e;
  }

  const bodyText = clipText(text || '');
  const atts = normalizeMessageAttachments(
    Array.isArray(attachments) ? attachments : [],
  );
  if (!bodyText && !atts.length) {
    const e = new Error('VALIDATION_ERROR');
    e.code = 'VALIDATION_ERROR';
    e.messageRu = 'Пустое сообщение';
    throw e;
  }
  for (const a of atts) {
    if (!normalize(a.fileUrl)) {
      const e = new Error('VALIDATION_ERROR');
      e.code = 'VALIDATION_ERROR';
      e.messageRu = 'fileUrl обязателен';
      throw e;
    }
  }

  const cid = normalize(clientMessageId) || uuidv4();
  const [existing] = await fastify.pool.query(
    `SELECT ${MESSAGE_SELECT}
     FROM customs_request_messages
     WHERE client_message_id = ? AND deleted_at IS NULL
     LIMIT 1`,
    [cid],
  );
  if (existing.length) {
    const r = existing[0];
    const parties = await resolveChatPartyNames(fastify.pool, id);
    return {
      ok: true,
      dedup: true,
      id: r.id,
      requestId: id,
      message: messageDto(r, reqRow.external_1c_id, parties),
      oneC: { status: 200, via: 'dedup' },
    };
  }

  const parties = await resolveChatPartyNames(fastify.pool, id);
  const meta = {
    sender1cId: null,
    senderName: normalize(senderName) || parties.managerName,
    recipientName: parties.clientName,
  };
  const payloadJson = { attachments: atts, meta };
  const [ins] = await fastify.pool.query(
    `INSERT INTO customs_request_messages
       (request_id, author_type, user_id, direction, client_message_id, text_content, attachments_json,
        delivery_status)
     VALUES (?, 'manager_1c', ?, 'from_1c', ?, ?, ?, NULL)`,
    [id, userId || null, cid, bodyText, jsonAttachmentsOrNull(payloadJson)],
  );

  const messageId = ins.insertId;
  const messageRow = await loadMessageRow(fastify.pool, messageId);
  const dto = messageDto(messageRow, reqRow.external_1c_id, parties);

  if (fastify.chatWss) {
    try {
      await fastify.chatWss.broadcast(id, {
        type: 'message_created',
        requestId: id,
        external1cId: reqRow.external_1c_id || null,
        message: dto,
      });
    } catch (e) {
      fastify.log.error(e, 'chat broadcast failed (app manager message)');
    }
  }

  notifyMessageFrom1C(fastify, {
    requestId: id,
    external1cId: reqRow.external_1c_id,
    messageId,
    text: bodyText,
  }).catch((e) => {
    fastify.log.warn({ requestId: id, err: e.message }, 'push notify app manager message failed');
  });

  return {
    ok: true,
    dedup: false,
    id: messageId,
    requestId: id,
    message: dto,
    oneC: { status: 200, via: 'app_manager' },
  };
}

/**
 * Сообщение клиента из МП (HTTP или WSS).
 */
async function createMessageFromUser(fastify, {
  requestId,
  userId,
  text,
  attachments = [],
  clientMessageId,
}) {
  const id = Number(requestId);
  const reqRow = await findRequestById(fastify.pool, id);
  if (!reqRow) {
    const e = new Error('NOT_FOUND');
    e.code = 'NOT_FOUND';
    throw e;
  }
  if (!reqRow.external_1c_id) {
    const e = new Error('CHAT_NOT_AVAILABLE');
    e.code = 'CHAT_NOT_AVAILABLE';
    e.messageRu = 'Чат недоступен';
    throw e;
  }

  const bodyText = clipText(text || '');
  const atts = normalizeMessageAttachments(
    Array.isArray(attachments) ? attachments : [],
  );
  if (!bodyText && !atts.length) {
    const e = new Error('VALIDATION_ERROR');
    e.code = 'VALIDATION_ERROR';
    e.messageRu = 'Пустое сообщение';
    throw e;
  }
  for (const a of atts) {
    if (!normalize(a.fileUrl)) {
      const e = new Error('VALIDATION_ERROR');
      e.code = 'VALIDATION_ERROR';
      e.messageRu = 'fileUrl обязателен';
      throw e;
    }
  }

  const cid = normalize(clientMessageId) || uuidv4();
  const [existing] = await fastify.pool.query(
    `SELECT ${MESSAGE_SELECT}
     FROM customs_request_messages
     WHERE client_message_id = ? AND deleted_at IS NULL
     LIMIT 1`,
    [cid],
  );
  if (existing.length) {
    const r = existing[0];
    const parties = await resolveChatPartyNames(fastify.pool, id);
    return {
      ok: true,
      dedup: true,
      id: r.id,
      requestId: id,
      message: messageDto(r, reqRow.external_1c_id, parties),
      oneC: { status: 200, via: 'dedup' },
    };
  }

  const parties = await resolveChatPartyNames(fastify.pool, id);
  const meta = {
    sender1cId: null,
    senderName: parties.clientName,
    recipientName: parties.managerName,
  };
  const payloadJson = { attachments: atts, meta };
  const [ins] = await fastify.pool.query(
    `INSERT INTO customs_request_messages
       (request_id, author_type, user_id, direction, client_message_id, text_content, attachments_json,
        delivery_status)
     VALUES (?, 'app_user', ?, 'to_1c', ?, ?, ?, 'pending')`,
    [id, userId, cid, bodyText, jsonAttachmentsOrNull(payloadJson)],
  );

  const messageId = ins.insertId;
  let messageRow = await loadMessageRow(fastify.pool, messageId);
  let oneC;

  if (isDemoExternal1cId(reqRow.external_1c_id)) {
    oneC = { status: 200, demo: true, via: 'demo' };
    await fastify.pool.query(
      `UPDATE customs_request_messages
       SET delivery_status='delivered',
           delivered_to_1c_at=NOW(3),
           last_1c_error=NULL
       WHERE id=? AND deleted_at IS NULL`,
      [messageId],
    );
    messageRow = await loadMessageRow(fastify.pool, messageId);
    handleDemoUserChatMessage(fastify, id, bodyText).catch((e) => {
      fastify.log.warn({ requestId: id, err: e.message }, 'demo chat reply failed');
    });
  } else {
    let deliverViaWss = false;
    if (fastify.chatWss) {
      try {
        const stats = await fastify.chatWss.roomStats(id);
        deliverViaWss = Number(stats.integrationSubscribers || 0) > 0;
      } catch (e) {
        fastify.log.warn({ err: e.message, requestId: id }, 'chat roomStats failed; fallback HTTP→1С');
      }
    }

    if (deliverViaWss) {
      oneC = { status: 200, via: 'wss' };
      await fastify.pool.query(
        `UPDATE customs_request_messages
         SET delivery_status='delivered',
             delivered_to_1c_at=NOW(3),
             last_1c_error=NULL
         WHERE id=? AND deleted_at IS NULL`,
        [messageId],
      );
      messageRow = await loadMessageRow(fastify.pool, messageId);
    } else {
      try {
        const { json } = await sendUserMessageTo1C(fastify, {
          external1cId: reqRow.external_1c_id,
          clientMessageId: cid,
          text: bodyText,
          attachmentsJson: atts,
          senderName: parties.clientName,
          recipientName: parties.managerName,
        });
        oneC = { status: 200, via: 'http', json };
        const externalMessageId = json && (json.oneCMessageId || json.message1cId || json.id_1c)
          ? String(json.oneCMessageId || json.message1cId || json.id_1c)
          : null;
        await fastify.pool.query(
          `UPDATE customs_request_messages
           SET delivery_status='delivered',
               delivered_to_1c_at=NOW(3),
               last_1c_error=NULL
           WHERE id=? AND deleted_at IS NULL`,
          [messageId],
        );
        if (externalMessageId) {
          await fastify.pool.query(
            `UPDATE customs_request_messages SET message_1c_id=COALESCE(message_1c_id, ?) WHERE id=? AND deleted_at IS NULL`,
            [externalMessageId, messageId],
          );
        }
        messageRow = await loadMessageRow(fastify.pool, messageId);
      } catch (e) {
        oneC = { error: e.message, body: e.body || null, via: 'http' };
        await fastify.pool.query(
          `UPDATE customs_request_messages
           SET delivery_status='failed', last_1c_error=?
           WHERE id=? AND deleted_at IS NULL`,
          [String(e.message || 'ONE_C_ERROR').slice(0, 1000), messageId],
        );
        messageRow = await loadMessageRow(fastify.pool, messageId);
      }
    }
  }

  const dto = messageDto(messageRow, reqRow.external_1c_id, parties);
  let wssBroadcast = null;
  if (fastify.chatWss) {
    try {
      wssBroadcast = await fastify.chatWss.broadcast(id, {
        type: 'message_created',
        requestId: id,
        external1cId: reqRow.external_1c_id || null,
        message: dto,
        oneC: oneC && oneC.status === 200
          ? { ok: true, via: oneC.via || null, response: oneC.json || null }
          : { ok: false, error: oneC?.error || oneC },
      });
    } catch (e) {
      fastify.log.error(e, 'chat broadcast failed (outgoing user message)');
    }
  }

  if (
    oneC &&
    oneC.via === 'wss' &&
    !isDemoExternal1cId(reqRow.external_1c_id) &&
    Number(wssBroadcast?.integrationDelivered || 0) === 0
  ) {
    try {
      const { json } = await sendUserMessageTo1C(fastify, {
        external1cId: reqRow.external_1c_id,
        clientMessageId: cid,
        text: bodyText,
        attachmentsJson: atts,
        senderName: parties.clientName,
        recipientName: parties.managerName,
      });
      oneC = { status: 200, via: 'http', fallbackFromWss: true, json };
      await fastify.pool.query(
        `UPDATE customs_request_messages
         SET delivery_status='delivered',
             delivered_to_1c_at=NOW(3),
             last_1c_error=NULL
         WHERE id=? AND deleted_at IS NULL`,
        [messageId],
      );
      messageRow = await loadMessageRow(fastify.pool, messageId);
    } catch (e) {
      oneC = { error: e.message, body: e.body || null, via: 'http', fallbackFromWss: true };
      await fastify.pool.query(
        `UPDATE customs_request_messages
         SET delivery_status='failed', last_1c_error=?
         WHERE id=? AND deleted_at IS NULL`,
        [String(e.message || 'ONE_C_ERROR').slice(0, 1000), messageId],
      );
      messageRow = await loadMessageRow(fastify.pool, messageId);
    }
  }

  return {
    ok: true,
    dedup: false,
    id: messageId,
    requestId: id,
    message: messageDto(messageRow, reqRow.external_1c_id, parties),
    oneC,
  };
}

const CHAT_LIST_PREVIEW_MAX = 80;

function toIsoDate(value) {
  if (!value) return null;
  try {
    return new Date(value).toISOString();
  } catch {
    return null;
  }
}

function clipPreview(text) {
  const s = String(text ?? '').replace(/\s+/g, ' ').trim();
  if (!s) return '';
  if (s.length <= CHAT_LIST_PREVIEW_MAX) return s;
  return `${s.slice(0, CHAT_LIST_PREVIEW_MAX)}…`;
}

function lastMessagePreviewText(textContent, attachmentsJson) {
  const fromText = clipPreview(textContent);
  if (fromText) return fromText;
  const parsed = parseRowAttachments(attachmentsJson);
  const { attachments } = splitAttachmentsPayload(parsed);
  if (!attachments.length) return '';
  const name = normalize(attachments[0]?.fileName);
  return name || '';
}

/**
 * Список чатов для МП.
 * @param {import('mysql2/promise').Pool} pool
 * @param {number|null} organizationId — id организации клиента; `null` = все (СВХ-менеджер)
 */
async function listChatsForOrganization(pool, organizationId) {
  const orgId =
    organizationId == null ? null : Number(organizationId);
  if (orgId != null && (!Number.isFinite(orgId) || orgId <= 0)) {
    return [];
  }
  const args = [];
  let orgFilter = '';
  if (orgId != null) {
    orgFilter = 'AND r.organization_id = ?';
    args.push(orgId);
  }
  const [rows] = await pool.query(
    `SELECT
       r.id,
       r.car_make,
       r.car_model,
       r.vin,
       r.external_1c_id,
       r.manager_full_name,
       r.individual_full_name,
       r.owner_full_name,
       lm.id AS last_message_id,
       lm.text_content AS last_text,
       lm.created_at AS last_at,
       lm.attachments_json AS last_attachments_json,
       COALESCE(u.unread_count, 0) AS unread_count
     FROM customs_requests r
     LEFT JOIN customs_request_messages lm
       ON lm.id = (
         SELECT m.id FROM customs_request_messages m
         WHERE m.request_id = r.id AND m.deleted_at IS NULL
         ORDER BY m.id DESC
         LIMIT 1
       )
     LEFT JOIN (
       SELECT request_id, COUNT(*) AS unread_count
       FROM customs_request_messages
       WHERE deleted_at IS NULL
         AND direction = 'from_1c'
         AND read_by_user_at IS NULL
       GROUP BY request_id
     ) u ON u.request_id = r.id
     WHERE r.deleted_at IS NULL
       AND COALESCE(r.is_test, 0) = 0
       AND r.external_1c_id IS NOT NULL
       AND r.external_1c_id <> ''
       ${orgFilter}
     ORDER BY COALESCE(lm.id, 0) DESC, r.id DESC`,
    args,
  );
  return rows.map((row) => {
    const unreadCount = Number(row.unread_count) || 0;
    return {
      requestId: Number(row.id),
      carMake: row.car_make != null ? String(row.car_make) : '',
      carModel: row.car_model != null ? String(row.car_model) : '',
      vin: row.vin != null ? String(row.vin) : '',
      managerFullName: normalize(row.manager_full_name) || null,
      individualFullName: normalize(row.individual_full_name) || normalize(row.owner_full_name) || null,
      external1cId: row.external_1c_id != null ? String(row.external_1c_id) : null,
      lastText: lastMessagePreviewText(row.last_text, row.last_attachments_json) || null,
      lastAt: toIsoDate(row.last_at),
      unread: unreadCount > 0,
      unreadCount,
      kind: 'request',
    };
  });
}

async function markReadByUser(fastify, { requestId, upToMessageId }) {
  const upTo = Number(upToMessageId);
  if (!Number.isFinite(upTo) || upTo <= 0) {
    const e = new Error('VALIDATION_ERROR');
    e.code = 'VALIDATION_ERROR';
    e.messageRu = 'Некорректный upToMessageId';
    throw e;
  }
  const [r] = await fastify.pool.query(
    `UPDATE customs_request_messages
     SET read_by_user_at=NOW(3)
     WHERE request_id=?
       AND id<=?
       AND direction='from_1c'
       AND read_by_user_at IS NULL
       AND deleted_at IS NULL`,
    [requestId, upTo],
  );
  const updated = r.affectedRows || 0;
  if (fastify.chatWss) {
    try {
      await fastify.chatWss.broadcast(requestId, {
        type: 'read',
        requestId,
        upToMessageId: upTo,
        by: 'user',
        updated,
      });
    } catch (e) {
      fastify.log.error(e, 'chat broadcast failed (read by user)');
    }
  }
  return { ok: true, updated, upToMessageId: upTo, by: 'user' };
}

async function markReadBy1c(fastify, { requestId, upToMessageId }) {
  const upTo = Number(upToMessageId);
  if (!Number.isFinite(upTo) || upTo <= 0) {
    const e = new Error('VALIDATION_ERROR');
    e.code = 'VALIDATION_ERROR';
    e.messageRu = 'Некорректный upToMessageId';
    throw e;
  }
  const [r] = await fastify.pool.query(
    `UPDATE customs_request_messages
     SET read_by_1c_at=NOW(3)
     WHERE request_id=?
       AND id<=?
       AND direction='to_1c'
       AND read_by_1c_at IS NULL
       AND deleted_at IS NULL`,
    [requestId, upTo],
  );
  const updated = r.affectedRows || 0;
  if (fastify.chatWss) {
    try {
      await fastify.chatWss.broadcast(requestId, {
        type: 'read',
        requestId,
        upToMessageId: upTo,
        by: '1c',
        updated,
      });
    } catch (e) {
      fastify.log.error(e, 'chat broadcast failed (read by 1c)');
    }
  }
  return { ok: true, updated, upToMessageId: upTo, by: '1c' };
}

module.exports = {
  MAX_TEXT,
  normalize,
  clipText,
  normalizeMessageAttachments,
  jsonAttachmentsOrNull,
  parseRowAttachments,
  splitAttachmentsPayload,
  resolveChatPartyNames,
  messageDto,
  listMessageDtos,
  findRequestByExternal1cId,
  findRequestById,
  listMessagesAsc,
  createMessageFrom1c,
  createMessageFromAppManager,
  createMessageFromUser,
  createSystemFilesUpdatedMessage,
  createSystemStatusChangedMessage,
  listChatsForOrganization,
  markReadByUser,
  markReadBy1c,
};
