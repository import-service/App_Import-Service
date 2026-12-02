const admin = require('firebase-admin');
const {
  statusSubTypeLabel,
  docTypeLabel,
  docTypeCategory,
  normalizeDocType,
} = require('../constants/customsCatalog');

const MAX_BODY_LEN = 200;
const MAX_TITLE_LEN = 64;

const REQUEST_STATUS_LABELS = {
  new: 'Новая',
  on_review: 'На рассмотрении',
  in_progress: 'В работе',
  in_transit: 'В пути',
  delivered: 'Доставлено',
  closed: 'Закрыта',
  cancelled: 'Отменена',
};

/** Короткие формулировки для пуша (остальное — из справочника подстатусов). */
const SUBTYPE_USER_HINTS = {
  manager_execution: 'Назначен менеджер',
  primary_documents_sent: 'Отправлены документы на подпись',
  signature_revision_required: 'Нужно переподписать документы',
  ptd_submitted: 'Подана ПТД (таможенная декларация)',
  ptd_submitted_paid: 'Подана ПТД, оплата подтверждена',
  ptd_release: 'Выпуск ПТД таможней',
  issued_to_client: 'Автомобиль выдан',
  request_closed: 'Заявка закрыта',
};

function clipText(text, maxLen = MAX_BODY_LEN) {
  const s = String(text || '').trim();
  if (!s) return '';
  if (s.length <= maxLen) return s;
  return `${s.slice(0, maxLen - 1)}…`;
}

function statusLabel(code) {
  const c = String(code ?? '').trim();
  return REQUEST_STATUS_LABELS[c] || '';
}

function requestRef(requestId) {
  const id = String(requestId ?? '').trim();
  return id ? `Заявка №${id}` : 'Заявка';
}

/** «Иванов Иван Иванович» → «Иванов И.И.»; иначе fallback на № заявки. */
function formatSurnameInitials(fullName) {
  const parts = String(fullName || '')
    .trim()
    .split(/\s+/)
    .filter(Boolean);
  if (!parts.length) return '';
  if (parts.length === 1) return parts[0];
  const surname = parts[0];
  const initials = parts
    .slice(1)
    .map((p) => {
      const ch = Array.from(p)[0];
      return ch ? `${ch.toUpperCase()}.` : '';
    })
    .join('');
  return `${surname} ${initials}`.trim();
}

function personOrRequestRef({ individualFullName, ownerFullName, requestId }) {
  const person = formatSurnameInitials(individualFullName || ownerFullName);
  return person || requestRef(requestId);
}

function subtypeUserHint(code) {
  const c = String(code ?? '').trim();
  if (!c) return '';
  return SUBTYPE_USER_HINTS[c] || statusSubTypeLabel(c) || '';
}

function formatStatusPhrase(status) {
  const label = statusLabel(status);
  return label ? `«${label}»` : '';
}

/**
 * Текст пуша при смене state от 1С.
 */
function buildStateChangeSummary({
  requestId,
  previousStatus,
  status,
  previousStatusSubType,
  statusSubType,
  individualFullName,
  ownerFullName,
  carMake,
  carModel,
}) {
  const req = personCarOrRequestRef({
    individualFullName,
    ownerFullName,
    carMake,
    carModel,
    requestId,
  });
  const prev = String(previousStatus ?? '').trim();
  const next = String(status ?? '').trim();
  const prevSub = String(previousStatusSubType ?? '').trim();
  const nextSub = String(statusSubType ?? '').trim();
  const parts = [];

  if (prev && next && prev !== next) {
    parts.push(`статус изменён на ${formatStatusPhrase(next)}`);
  } else if (next && !prev) {
    parts.push(`статус ${formatStatusPhrase(next)}`);
  }

  if (nextSub && nextSub !== prevSub) {
    const hint = subtypeUserHint(nextSub);
    if (hint) parts.push(hint);
  }

  if (!parts.length) {
    if (next) {
      return clipText(`${req}: обновление — ${formatStatusPhrase(next)}`);
    }
    return clipText(`${req}: обновление по заявке`);
  }

  return clipText(`${req}: ${parts.join('. ')}`);
}

function buildStatePushTitle({
  requestId,
  status,
  statusSubType,
  individualFullName,
  ownerFullName,
}) {
  const req = personOrRequestRef({
    individualFullName,
    ownerFullName,
    requestId,
  });
  const sub = String(statusSubType ?? '').trim();
  if (sub === 'primary_documents_sent' || sub === 'signature_revision_required') {
    return clipText('Документы на подпись', MAX_TITLE_LEN);
  }
  if (sub === 'request_closed') {
    return clipText('Заявка закрыта', MAX_TITLE_LEN);
  }
  if (sub === 'issued_to_client') {
    return clipText('Автомобиль выдан', MAX_TITLE_LEN);
  }
  const st = statusLabel(status);
  if (st) {
    return clipText(`${req}: ${st}`, MAX_TITLE_LEN);
  }
  return clipText('Обновление заявки', MAX_TITLE_LEN);
}

function classifyChangedFiles(changedDocTypes) {
  const types = (changedDocTypes || []).map((d) => normalizeDocType(d)).filter(Boolean);
  const categories = new Set(types.map((t) => docTypeCategory(t)));
  return { types, categories };
}

/**
 * Текст пуша при upload файлов от 1С.
 */
function buildFilesChangeSummary({
  requestId,
  status,
  changedDocTypes,
  individualFullName,
  ownerFullName,
  carMake,
  carModel,
}) {
  const req = personCarOrRequestRef({
    individualFullName,
    ownerFullName,
    carMake,
    carModel,
    requestId,
  });
  const statusPhrase = formatStatusPhrase(status);
  const { types, categories } = classifyChangedFiles(changedDocTypes);

  if (!types.length) {
    return clipText(`${req}: появились новые файлы`);
  }

  const signingTypes = types.filter(
    (t) => !t.endsWith('_sign') && (docTypeCategory(t) === 'signing' || t === 'contract'),
  );
  const paymentTypes = types.filter(
    (t) => t === 'payment_recycling_fee' || t === 'payment_customs_duty',
  );
  const finalTypes = types.filter((t) => t === 'epts' || t === 'sbkts');
  const transitTypes = types.filter((t) => docTypeCategory(t) === 'transit_archive');

  if (signingTypes.length) {
    const names = signingTypes.map(docTypeLabel).filter(Boolean).slice(0, 3).join(', ');
    const suffix = signingTypes.length > 3 ? '…' : '';
    const statusPart = statusPhrase ? `, ${statusPhrase}` : '';
    return clipText(
      `${req}${statusPart}: документы на подпись${names ? ` — ${names}${suffix}` : ''}`,
    );
  }

  if (paymentTypes.length) {
    const kind = paymentTypes.some((t) => t === 'payment_recycling_fee')
      ? 'утилизационного сбора'
      : 'госпошлины';
    return clipText(`${req}: квитанция ${kind} — оплатите и загрузите чек`);
  }

  if (finalTypes.length) {
    const names = finalTypes.map(docTypeLabel).join(', ');
    return clipText(`${req}: итоговые документы — ${names}`);
  }

  if (transitTypes.length || categories.has('transit_archive')) {
    return clipText(`${req}: архив перед транзитом — скачайте файлы`);
  }

  const names = types.map(docTypeLabel).filter(Boolean).slice(0, 3).join(', ');
  const suffix = types.length > 3 ? '…' : '';
  return clipText(`${req}: новые документы — ${names}${suffix}`);
}

function buildFilesPushTitle({
  requestId,
  changedDocTypes,
  individualFullName,
  ownerFullName,
}) {
  const { types } = classifyChangedFiles(changedDocTypes);
  const signingTypes = types.filter(
    (t) => !t.endsWith('_sign') && (docTypeCategory(t) === 'signing' || t === 'contract'),
  );
  if (signingTypes.length) {
    return clipText('Документы на подпись', MAX_TITLE_LEN);
  }
  if (types.some((t) => t === 'payment_recycling_fee' || t === 'payment_customs_duty')) {
    return clipText('Квитанция к оплате', MAX_TITLE_LEN);
  }
  return clipText(
    personOrRequestRef({ individualFullName, ownerFullName, requestId }),
    MAX_TITLE_LEN,
  );
}

let app = null;

function ensureFirebaseApp(config) {
  if (app) return app;
  const fcm = config?.push?.fcm || {};
  if (!fcm.projectId || !fcm.clientEmail || !fcm.privateKey) {
    return null;
  }
  app = admin.initializeApp({
    credential: admin.credential.cert({
      projectId: fcm.projectId,
      clientEmail: fcm.clientEmail,
      privateKey: fcm.privateKey,
    }),
  });
  return app;
}

async function fetchOrgPushTokens(pool, orgId) {
  try {
    const [rows] = await pool.query(
      `SELECT token
       FROM user_push_tokens
       WHERE org_id = ? AND deleted_at IS NULL`,
      [orgId],
    );
    return rows.map((r) => String(r.token || '').trim()).filter(Boolean);
  } catch (e) {
    if (e && e.code === 'ER_NO_SUCH_TABLE') {
      return [];
    }
    throw e;
  }
}

async function resolveOrgIdByRequestId(pool, requestId) {
  const ctx = await resolveRequestPushContext(pool, requestId);
  return ctx?.orgId ?? null;
}

/** orgId + ФИО + авто для текста пуша (вместо «Заявка №N»). */
async function resolveRequestPushContext(pool, requestId) {
  const [rows] = await pool.query(
    `SELECT o.id AS org_id,
            r.individual_full_name,
            r.owner_full_name,
            r.car_make,
            r.car_model
     FROM customs_requests r
     JOIN organizations o ON o.login = r.legal_email AND o.deleted_at IS NULL
     WHERE r.id = ? AND r.deleted_at IS NULL
     LIMIT 1`,
    [requestId],
  );
  if (!rows.length) return null;
  const row = rows[0];
  return {
    orgId: Number(row.org_id),
    individualFullName: String(row.individual_full_name || '').trim(),
    ownerFullName: String(row.owner_full_name || '').trim(),
    carMake: String(row.car_make || '').trim(),
    carModel: String(row.car_model || '').trim(),
  };
}

/** «Фамилия И.И. · Tank 300» — максимум конкретики в пуше; fallback «Заявка №N». */
function personCarOrRequestRef({ individualFullName, ownerFullName, carMake, carModel, requestId }) {
  const person = formatSurnameInitials(individualFullName || ownerFullName);
  const car = [carMake, carModel]
    .map((x) => String(x || '').trim())
    .filter(Boolean)
    .join(' ');
  const parts = [person, car].filter(Boolean);
  if (!parts.length) return requestRef(requestId);
  return parts.join(' · ');
}

async function markTokensDeleted(pool, tokens) {
  if (!Array.isArray(tokens) || !tokens.length) return;
  await pool.query(
    `UPDATE user_push_tokens
     SET deleted_at = CURRENT_TIMESTAMP(3), updated_at = CURRENT_TIMESTAMP(3)
     WHERE token IN (?) AND deleted_at IS NULL`,
    [tokens],
  );
}

async function sendPushToOrganization(fastify, orgId, message) {
  const pushType = String(message?.data?.type || '');
  if (!orgId) {
    fastify.log.warn({ orgId, pushType }, 'push skipped: no org');
    return { ok: false, skipped: true, reason: 'MISSING_ORG_ID' };
  }
  const firebaseApp = ensureFirebaseApp(fastify.config);
  if (!firebaseApp) {
    fastify.log.warn({ orgId, pushType }, 'push skipped: fcm not configured');
    return { ok: false, skipped: true, reason: 'FCM_NOT_CONFIGURED' };
  }

  const tokens = await fetchOrgPushTokens(fastify.pool, orgId);
  if (!tokens.length) {
    fastify.log.warn({ orgId, pushType }, 'push skipped: no tokens');
    return { ok: false, skipped: true, reason: 'NO_TOKENS' };
  }

  const multicast = {
    tokens,
    notification: {
      title: clipText(message.title || 'Импорт Сервис', MAX_TITLE_LEN),
      body: clipText(message.body || '', MAX_BODY_LEN),
    },
    data: Object.fromEntries(
      Object.entries(message.data || {}).map(([k, v]) => [k, String(v ?? '')]),
    ),
  };

  const res = await admin.messaging(firebaseApp).sendEachForMulticast(multicast);
  const invalid = [];
  res.responses.forEach((r, idx) => {
    if (!r.success) {
      const code = String(r.error?.code || '');
      if (
        code === 'messaging/registration-token-not-registered' ||
        code === 'messaging/invalid-registration-token'
      ) {
        invalid.push(tokens[idx]);
      }
    }
  });
  if (invalid.length) {
    await markTokensDeleted(fastify.pool, invalid);
  }
  const result = {
    ok: true,
    total: tokens.length,
    success: res.successCount,
    failed: res.failureCount,
    invalid: invalid.length,
  };
  const logPayload = { orgId, pushType, ...result };
  if (res.failureCount > 0) {
    const errCodes = res.responses
      .filter((r) => !r.success)
      .map((r) => String(r.error?.code || 'unknown'))
      .slice(0, 5);
    fastify.log.warn({ ...logPayload, errCodes }, 'push sent with failures');
  } else {
    fastify.log.info(logPayload, 'push sent');
  }
  return result;
}

async function notifyFilesChangedFrom1C(fastify, dto) {
  const ctx = await resolveRequestPushContext(fastify.pool, dto.requestId);
  const orgId = ctx?.orgId ?? null;
  const requestId = String(dto.requestId || '');
  const person = {
    individualFullName: ctx?.individualFullName,
    ownerFullName: ctx?.ownerFullName,
    carMake: ctx?.carMake,
    carModel: ctx?.carModel,
  };
  const changed = Array.isArray(dto.changedDocTypes) ? dto.changedDocTypes : [];
  const changeSummary =
    dto.changeSummary ||
    buildFilesChangeSummary({
      requestId,
      status: dto.status,
      changedDocTypes: changed,
      ...person,
    });

  return sendPushToOrganization(fastify, orgId, {
    title:
      dto.title ||
      buildFilesPushTitle({ requestId, changedDocTypes: changed, ...person }),
    body: changeSummary,
    data: {
      type: 'request_files_update',
      requestId,
      request_id: requestId,
      id: requestId,
      external1cId: dto.external1cId || '',
      status: dto.status || '',
      changedDocTypes: changed.join(','),
      changeSummary,
    },
  });
}

async function notifyStateChangedFrom1C(fastify, dto) {
  const ctx = await resolveRequestPushContext(fastify.pool, dto.requestId);
  const orgId = ctx?.orgId ?? null;
  const requestId = String(dto.requestId || '');
  const person = {
    individualFullName: ctx?.individualFullName,
    ownerFullName: ctx?.ownerFullName,
    carMake: ctx?.carMake,
    carModel: ctx?.carModel,
  };
  const status = String(dto.status || '').trim();
  const statusSubType = String(dto.statusSubType || '').trim();
  const previousStatusRaw = String(dto.previousStatus ?? '').trim();
  const previousStatus =
    previousStatusRaw && status && previousStatusRaw !== status ? previousStatusRaw : '';

  const changeSummary =
    dto.changeSummary ||
    buildStateChangeSummary({
      requestId,
      previousStatus: previousStatusRaw || dto.previousStatus,
      status,
      previousStatusSubType: dto.previousStatusSubType,
      statusSubType,
      ...person,
    });

  const data = {
    type: 'request_update',
    requestId,
    request_id: requestId,
    id: requestId,
    external1cId: dto.external1cId || '',
    status,
    statusSubType,
  };
  if (previousStatus) {
    data.previousStatus = previousStatus;
  }
  if (changeSummary) {
    data.changeSummary = changeSummary;
  }

  return sendPushToOrganization(fastify, orgId, {
    title:
      dto.title ||
      buildStatePushTitle({ requestId, status, statusSubType, ...person }),
    body: changeSummary,
    data,
  });
}

async function notifyMessageFrom1C(fastify, dto) {
  const ctx = await resolveRequestPushContext(fastify.pool, dto.requestId);
  const orgId = ctx?.orgId ?? null;
  const requestId = String(dto.requestId || '');
  const req = personCarOrRequestRef({
    individualFullName: ctx?.individualFullName,
    ownerFullName: ctx?.ownerFullName,
    carMake: ctx?.carMake,
    carModel: ctx?.carModel,
    requestId,
  });
  const text = String(dto.text || '').trim();
  return sendPushToOrganization(fastify, orgId, {
    title: 'Сообщение от менеджера',
    body: clipText(text ? `${req}: ${text}` : `${req}: новое сообщение в чате`),
    data: {
      type: 'new_message',
      requestId,
      request_id: requestId,
      id: requestId,
      external1cId: dto.external1cId || '',
      messageId: dto.messageId,
    },
  });
}

async function notifyOrgMessageFrom1C(fastify, dto) {
  const orgId = Number(dto.organizationId);
  return sendPushToOrganization(fastify, orgId, {
    title: 'Сообщение от менеджера',
    body: clipText(dto.text || 'Новое сообщение в общем чате'),
    data: {
      type: 'new_org_message',
      chatKind: 'org',
      requestId: 'org',
      request_id: 'org',
      id: 'org',
      organizationId: String(orgId || ''),
      messageId: dto.messageId,
    },
  });
}

/**
 * Пуш по чату СВХ ↔ клиент.
 * fromSvh=true → пуш клиенту; иначе → пуш СВХ-менеджеру.
 */
async function notifySvhChatMessage(fastify, dto) {
  const requestId = String(dto.requestId || '');
  const svhManagerId = String(dto.svhManagerId || '');
  const req = requestRef(requestId);
  const car = [dto.carMake, dto.carModel].map((x) => String(x || '').trim()).filter(Boolean).join(' ');
  const bodyHint = clipText(dto.text || `${req}: новое сообщение`);
  if (dto.fromSvh) {
    const clientOrgId = Number(dto.clientOrgId);
    return sendPushToOrganization(fastify, clientOrgId, {
      title: 'Сообщение от менеджера СВХ',
      body: bodyHint,
      data: {
        type: 'new_svh_message',
        chatKind: 'svh',
        requestId,
        request_id: requestId,
        id: requestId,
        svhManagerId,
        messageId: dto.messageId,
      },
    });
  }
  return sendPushToOrganization(fastify, Number(dto.svhManagerId), {
    title: car ? `Ответ: ${car}` : 'Ответ клиента',
    body: bodyHint,
    data: {
      type: 'new_svh_message',
      chatKind: 'svh',
      requestId,
      request_id: requestId,
      id: requestId,
      svhManagerId,
      messageId: dto.messageId,
    },
  });
}

module.exports = {
  sendPushToOrganization,
  notifyStateChangedFrom1C,
  notifyFilesChangedFrom1C,
  notifyMessageFrom1C,
  notifyOrgMessageFrom1C,
  notifySvhChatMessage,
  buildStateChangeSummary,
  buildFilesChangeSummary,
  buildStatePushTitle,
  buildFilesPushTitle,
};
