const { getAppSettings } = require('./appSettings');
const { ensureDisplayFileName } = require('../util/displayFileName');
const { normalizeIntegrationFileUrl } = require('../util/integrationFileUrl');
const { questionnaireFromBody, questionnaireFromRow } = require('../util/customsRequestQuestionnaire');
const { toIso } = require('../util/customsRequestDto');

const DEFAULT_TIMEOUT_MS = 30_000;
const MAX_ONE_C_BODY_CHARS = 4000;

function normalize(v) {
  return String(v ?? '').trim();
}

/**
 * Дубль анкеты в комментарий для наглядности в 1С:
 * «Повторный ввоз» + даты; авто в собственности.
 * Структурные поля previousImportDates / ownedVehicles остаются как были.
 */
function enrichCommentTextForOneC(commentText, q) {
  const parts = [];
  const base = normalize(commentText);
  if (base) parts.push(base);

  const dates = Array.isArray(q?.previousImportDates)
    ? q.previousImportDates.map((d) => normalize(d)).filter(Boolean)
    : [];
  const note = normalize(q?.previousImportNote);
  if ((dates.length || note) && !base.includes('Повторный ввоз')) {
    const detail = [
      note ? `Ранее ввозил: ${note}` : '',
      dates.length ? `Даты предшествующего ввоза: ${dates.join(', ')}` : '',
    ]
      .filter(Boolean)
      .join('. ');
    parts.push(`Повторный ввоз. ${detail}`);
  }

  const cars = Array.isArray(q?.ownedVehicles) ? q.ownedVehicles : [];
  if (cars.length && !base.includes('Авто в собственности:')) {
    const lines = cars
      .map((c) => {
        if (c == null) return '';
        if (typeof c === 'string') return normalize(c);
        const name = normalize(c.name || c.title || '');
        const year = c.year != null && String(c.year).trim() !== '' ? String(c.year).trim() : '';
        return [name, year].filter(Boolean).join(', ');
      })
      .filter(Boolean);
    if (lines.length) {
      parts.push(`Авто в собственности: ${lines.join('; ')}`);
    }
  }

  return parts.length ? parts.join('\n') : null;
}

function buildCreatePayloadFromBody(requestId, body, orgMeta = {}) {
  const files = Array.isArray(body.files) ? body.files : [];
  const legalInn = normalize(String(body.legalInn ?? body.inn ?? '').replace(/\D/g, ''));
  const individualInn = normalize(
    String(body.individualInn ?? body.individual_inn ?? body.personInn ?? '').replace(/\D/g, ''),
  );
  const q = questionnaireFromBody(body);
  const uploadedNow = new Date().toISOString();
  return {
    requestId,
    legalEntityName: normalize(body.legalEntityName),
    legalEmail: normalize(body.legalEmail),
    legalPhone: normalize(body.legalPhone),
    legalInn: legalInn || null,
    inn: legalInn || null,
    individualFullName: normalize(body.individualFullName),
    individualPhone: normalize(body.individualPhone),
    individualSnils: normalize(body.individualSnils),
    individualInn: individualInn || null,
    organizationId: orgMeta.organizationId ?? body.organizationId ?? null,
    organizationId1c: orgMeta.organizationId1c ?? null,
    organizationLogin: orgMeta.organizationLogin ?? body.organizationLogin ?? null,
    organizationName: orgMeta.organizationName ?? body.organizationName ?? null,
    carMake: normalize(body.carMake),
    carModel: normalize(body.carModel),
    vin: normalize(body.vin),
    hasSunroof: Boolean(body.hasSunroof),
    hasAllWheelDrive: Boolean(body.hasAllWheelDrive),
    importedLast12Months: q.importedLast12Months,
    ownsOtherCars: q.ownsOtherCars,
    previousImportDates: q.previousImportDates,
    previousImportNote: q.previousImportNote || '',
    ownedVehicles: q.ownedVehicles,
    commentText: enrichCommentTextForOneC(body.commentText, q),
    isTest: Boolean(body.isTest),
    files: files.map((f) => ({
      docType: normalize(f.docType),
      fileName: normalize(f.fileName),
      mimeType: normalize(f.mimeType) || 'application/octet-stream',
      fileUrl: normalize(f.fileUrl),
      uploadedAt: uploadedNow,
      createdAt: uploadedNow,
    })),
  };
}

function buildCreatePayloadFromRow(requestId, row, fileRows, orgMeta = {}) {
  const legalInn = normalize(String(row.legal_inn ?? '').replace(/\D/g, ''));
  const individualInn = normalize(String(row.individual_inn ?? '').replace(/\D/g, ''));
  const q = questionnaireFromRow(row);
  return {
    requestId,
    legalEntityName: normalize(row.legal_entity_name),
    legalEmail: normalize(row.legal_email),
    legalPhone: normalize(row.legal_phone),
    legalInn: legalInn || null,
    inn: legalInn || null,
    individualFullName: normalize(row.individual_full_name),
    individualPhone: normalize(row.individual_phone),
    individualSnils: normalize(row.individual_snils),
    individualInn: individualInn || null,
    organizationId: orgMeta.organizationId ?? row.organization_id ?? null,
    organizationId1c: orgMeta.organizationId1c ?? null,
    organizationLogin: orgMeta.organizationLogin ?? null,
    organizationName: orgMeta.organizationName ?? null,
    carMake: normalize(row.car_make),
    carModel: normalize(row.car_model),
    vin: normalize(row.vin),
    hasSunroof: Boolean(row.has_sunroof),
    hasAllWheelDrive: Boolean(row.has_all_wheel_drive),
    importedLast12Months: q.importedLast12Months,
    ownsOtherCars: q.ownsOtherCars,
    previousImportDates: q.previousImportDates,
    previousImportNote: q.previousImportNote || '',
    ownedVehicles: q.ownedVehicles,
    commentText: enrichCommentTextForOneC(row.comment_text, q),
    isTest: Boolean(row.is_test),
    files: fileRows.map((f) => ({
      docType: normalize(f.doc_type),
      fileName: ensureDisplayFileName({
        docType: f.doc_type,
        mimeType: f.mime_type,
        storedName: f.stored_name,
        clientFileName: f.original_name,
      }),
      mimeType: normalize(f.mime_type) || 'application/octet-stream',
      fileUrl: normalize(f.file_url),
      uploadedAt: toIso(f.created_at),
      createdAt: toIso(f.created_at),
    })),
  };
}

function pickMessageFromBody(body) {
  if (!body || typeof body !== 'object') return null;
  for (const key of ['message', 'error', 'errorMessage', 'description', 'detail']) {
    const v = body[key];
    if (typeof v === 'string' && v.trim()) return v.trim();
  }
  if (typeof body.raw === 'string' && body.raw.trim()) {
    return body.raw.trim().slice(0, 500);
  }
  return null;
}

function serializeOneCBody(body) {
  if (body == null) return null;
  if (typeof body === 'string') {
    return body.length <= MAX_ONE_C_BODY_CHARS
      ? body
      : { truncated: true, preview: body.slice(0, MAX_ONE_C_BODY_CHARS) };
  }
  const text = JSON.stringify(body);
  if (text.length <= MAX_ONE_C_BODY_CHARS) return body;
  return { truncated: true, preview: text.slice(0, MAX_ONE_C_BODY_CHARS) };
}

function buildOneCFailureDetail(err) {
  const httpStatus = err.status ?? null;
  const code = err.message || 'ONE_C_CREATE_FAILED';
  return {
    code,
    httpStatus,
    responseBody: serializeOneCBody(err.body),
    oneCMessage: pickMessageFromBody(err.body),
  };
}

function formatFailureForClient(err) {
  const oneC = buildOneCFailureDetail(err);
  const parts = [];
  if (oneC.httpStatus) parts.push(`1С HTTP ${oneC.httpStatus}`);
  if (oneC.oneCMessage) {
    parts.push(oneC.oneCMessage);
  } else if (oneC.code && !String(oneC.code).startsWith('ONE_C_CREATE_HTTP_')) {
    parts.push(oneC.code);
  } else if (oneC.httpStatus) {
    parts.push('ошибка ответа 1С');
  } else {
    parts.push('Ошибка при отправке в 1С');
  }
  return { message: parts.join(': '), oneC };
}

async function postJson({ url, body, bearerToken, timeoutMs }) {
  const controller = new AbortController();
  const t = setTimeout(() => controller.abort(), timeoutMs);
  const headers = { 'content-type': 'application/json; charset=utf-8' };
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
    const err = new Error(`ONE_C_CREATE_HTTP_${res.status}`);
    err.status = res.status;
    err.body = json;
    throw err;
  }
  return json;
}

function parseCreateResponse(json, expectedRequestId) {
  if (!json || typeof json !== 'object') {
    throw new Error('ONE_C_CREATE_INVALID_RESPONSE');
  }
  const external1cId = normalize(json.external1cId ?? json.external_1c_id);
  const responseRequestId = json.requestId != null ? Number(json.requestId) : null;

  if (!external1cId) {
    throw new Error('ONE_C_CREATE_MISSING_external1cId');
  }
  if (
    responseRequestId != null &&
    Number.isFinite(responseRequestId) &&
    Number(expectedRequestId) !== responseRequestId
  ) {
    throw new Error('ONE_C_CREATE_REQUEST_ID_MISMATCH');
  }

  return { external1cId, requestId: responseRequestId };
}

async function applyCreateFrom1C(pool, requestId, link) {
  const [result] = await pool.query(
    `UPDATE customs_requests
     SET external_1c_id = ?, status = 'on_review'
     WHERE id = ? AND deleted_at IS NULL AND status = 'new'`,
    [link.external1cId, requestId],
  );
  return result.affectedRows > 0;
}

async function submitCustomsRequestTo1C(fastify, requestId, payloadBuilder) {
  const settings = await getAppSettings(fastify.pool);
  if (!settings.oneCRequestCreateUrl) {
    fastify.log.warn({ requestId }, 'ONE_C_CREATE_URL not configured, skip');
    return { ok: false, skipped: true, reason: 'URL_NOT_CONFIGURED' };
  }

  const payload = payloadBuilder();
  payload.files = payload.files.map((f) => ({
    ...f,
    fileUrl: normalizeIntegrationFileUrl(f.fileUrl),
  }));

  try {
    const json = await postJson({
      url: settings.oneCRequestCreateUrl,
      body: payload,
      bearerToken: settings.oneCRequestCreateBearerToken,
      timeoutMs: DEFAULT_TIMEOUT_MS,
    });
    const link = parseCreateResponse(json, requestId);
    const updated = await applyCreateFrom1C(fastify.pool, requestId, link);
    fastify.log.info({ requestId, external1cId: link.external1cId, updated }, 'ONE_C_CREATE ok');
    return {
      ok: true,
      updated,
      link,
      oneCResponse: serializeOneCBody(json),
    };
  } catch (e) {
    const failure = formatFailureForClient(e);
    fastify.log.error({ requestId, oneC: failure.oneC }, 'ONE_C_CREATE failed');
    return {
      ok: false,
      error: e.message,
      message: failure.message,
      oneC: failure.oneC,
    };
  }
}

async function loadOrganizationMeta(pool, organizationId) {
  if (organizationId == null) return {};
  const [orgRows] = await pool.query(
    `SELECT id, id_1c, login, company_name, inn FROM organizations WHERE id = ? LIMIT 1`,
    [organizationId],
  );
  if (!orgRows.length) return { organizationId };
  const o = orgRows[0];
  return {
    organizationId: o.id,
    organizationId1c: o.id_1c != null ? String(o.id_1c) : null,
    organizationLogin: o.login != null ? String(o.login) : null,
    organizationName: o.company_name != null ? String(o.company_name) : null,
    organizationInn: o.inn != null ? String(o.inn).replace(/\D/g, '') : null,
  };
}

async function submitCustomsRequestTo1CFromBody(fastify, requestId, body) {
  const orgId = body?.organizationId ?? null;
  const orgMeta = await loadOrganizationMeta(fastify.pool, orgId);
  return submitCustomsRequestTo1C(fastify, requestId, () =>
    buildCreatePayloadFromBody(requestId, body, orgMeta),
  );
}

async function submitCustomsRequestTo1CFromDb(fastify, requestId) {
  const [rows] = await fastify.pool.query(
    `SELECT * FROM customs_requests WHERE id = ? AND deleted_at IS NULL LIMIT 1`,
    [requestId],
  );
  if (!rows.length) {
    return { ok: false, error: 'NOT_FOUND' };
  }
  const [fileRows] = await fastify.pool.query(
    `SELECT doc_type, original_name, stored_name, mime_type, file_url, created_at
     FROM customs_request_files WHERE request_id = ? AND deleted_at IS NULL ORDER BY id ASC`,
    [requestId],
  );
  const orgMeta = await loadOrganizationMeta(fastify.pool, rows[0].organization_id);
  return submitCustomsRequestTo1C(fastify, requestId, () =>
    buildCreatePayloadFromRow(requestId, rows[0], fileRows, orgMeta),
  );
}

module.exports = {
  submitCustomsRequestTo1CFromBody,
  submitCustomsRequestTo1CFromDb,
  buildCreatePayloadFromBody,
};
