const fs = require('fs/promises');
const path = require('path');
const { randomUUID } = require('crypto');
const { verifyIntegrationBearer, isIntegrationBearerRequest, authenticateUserOrIntegrationBearer } = require('../util/integrationAuth');
const {
  CUSTOMS_REQUEST_SELECT,
  toCustomsRequestDto,
  moneyAmountToJsonPayload,
  MONEY_AMOUNT_SCHEMA,
  resolveLegalInnFromBody,
  resolveIndividualInnFromBody,
} = require('../util/customsRequestDto');
const {
  questionnaireFromBody,
  questionnaireToDbValues,
} = require('../util/customsRequestQuestionnaire');
const { isDemoApplicantName } = require('../services/demoFlow');
const {
  DEAL_TYPES,
  normalizeDocType,
  normalizeStatusSubType,
  suggestedStatusForSubType,
  isKnownStatusSubType,
  isSvhManagerAllowedDocType,
  isSvhCarMediaDocType,
} = require('../constants/customsCatalog');
const { notifyStateChangedFrom1C } = require('../services/pushNotifications');
const {
  storageKeyForRequest,
  upsertRequestFile,
  CUSTOMS_REQUEST_FILE_SELECT,
} = require('../util/requestFileStorage');
const { assertFileSizeAllowed, isVideoDocType } = require('../constants/uploadLimits');
const { recordUploadAndMaybeSync } = require('../services/uploadBatchSync');
const { parseOneCUploadJsonBody } = require('../util/uploadBase64');
const { integrationFileUploadPayload } = require('../util/integrationFileUrl');
const { unlinkIfExists } = require('../util/imagePreview');
const { normalizeVideoBuffer } = require('../services/videoNormalize');
const {
  notifyNewCustomsRequest,
  notifyClientCustomsRequestAccepted,
  notifyClientRequestRating,
} = require('../services/emailNotification');
const {
  mpOrganizationId,
  isMpJwtRequest,
  isSvhManagerRequest,
  isDeclarantManagerRequest,
  isCatalogStaffRequest,
  denyUnlessOwnsRequest,
} = require('../util/requestOrganizationAccess');
const { serveRequestOrChatFile } = require('../services/requestFileDownload');
const { listChatsForOrganization, createSystemStatusChangedMessage } = require('../services/chatMessageOps');
const { getOrgChatListPreview } = require('../services/orgChatOps');

const RATING_ALLOWED_STATUSES = new Set(['delivered', 'closed']);
const RATING_COMMENT_MAX = 500;

const REQUEST_STATUSES = [
  'new',
  'on_review',
  'in_progress',
  'in_transit',
  'delivered',
  'closed',
  'cancelled',
];
const UPLOAD_ROOT = path.join(process.cwd(), 'uploads', 'customs-requests');

const STATE_FORBIDDEN_KEYS = [
  'files',
  'unsigned',
  'signingFiles',
  'financeItems',
  'vehiclePhotoUrls',
  'deliveredDocuments',
  'statusSinceDateLabel',
];

const STATE_BODY_SCHEMA = {
  type: 'object',
  required: ['external1cId'],
  properties: {
    external1cId: { type: 'string', minLength: 1, maxLength: 255 },
    status: { type: 'string', enum: REQUEST_STATUSES },
    statusSubType: { type: 'string', maxLength: 128 },
    statusSubTypeDateTime: { type: 'string', maxLength: 64 },
    dealType: { type: 'string', enum: DEAL_TYPES, maxLength: 32 },
    ownerFullName: { type: 'string', maxLength: 255 },
    carMake: { type: 'string', maxLength: 255 },
    carModel: { type: 'string', maxLength: 255 },
    vin: { type: 'string', maxLength: 32 },
    engineSpec: { type: 'string', maxLength: 255 },
    engineVolume: { type: 'string', maxLength: 128 },
    advancePayment: MONEY_AMOUNT_SCHEMA,
    actualPayment: MONEY_AMOUNT_SCHEMA,
    managerExternal1cId: { type: 'string', maxLength: 255 },
    managerFullName: { type: 'string', maxLength: 255 },
    originalsSendDate: { type: ['string', 'null'], maxLength: 32 },
  },
};

function multipartFieldValue(fields, name) {
  const f = fields?.[name];
  if (!f) return '';
  return String(f.value ?? '').trim();
}

function normalize(v) {
  return String(v ?? '').trim();
}

function toFlag(v) {
  return v ? 1 : 0;
}

function sanitizeFileName(fileName) {
  return normalize(fileName).replace(/[^a-zA-Z0-9._-]/g, '_') || 'file.bin';
}

function deriveStoredNameFromFileUrl(fileUrl) {
  const raw = normalize(fileUrl);
  if (!raw) {
    return `${randomUUID()}.bin`;
  }
  try {
    if (/^https?:\/\//i.test(raw)) {
      const u = new URL(raw);
      const base = path.basename(u.pathname || '');
      const safe = sanitizeFileName(base);
      if (safe && safe !== 'file.bin') {
        return safe;
      }
      return `${randomUUID()}.bin`;
    }
  } catch {
    // ignore URL parse failures, fallback below
  }
  const base = path.basename(raw);
  const safe = sanitizeFileName(base);
  if (safe && safe !== 'file.bin') {
    return safe;
  }
  return `${randomUUID()}.bin`;
}

function validateCreateBody(body) {
  const requiredFields = [
    'legalEntityName',
    'legalEmail',
    'legalPhone',
    'individualFullName',
    'individualPhone',
    'individualSnils',
    'individualInn',
    'carMake',
    'carModel',
    'vin',
  ];

  for (const field of requiredFields) {
    if (!normalize(body[field])) {
      throw new Error(`VALIDATION_ERROR: обязательное поле ${field} не заполнено`);
    }
  }

  // legalInn с формы МП не обязателен — подставим из профиля организации.
  resolveLegalInnFromBody(body, { required: false });
  resolveIndividualInnFromBody(body, { required: true });
}

/** ИНН ЮЛ/ИП: из тела заявки, иначе из organizations.inn профиля. Некорректный ИНН профиля не блокирует заявку. */
async function resolveLegalInnForCreate(pool, orgId, body, log) {
  const fromBody = resolveLegalInnFromBody(body, { required: false });
  if (fromBody) return fromBody;
  if (!orgId) return null;
  const [rows] = await pool.query(
    `SELECT inn FROM organizations WHERE id = ? AND deleted_at IS NULL LIMIT 1`,
    [orgId],
  );
  if (!rows.length) return null;
  const digits = String(rows[0].inn ?? '').replace(/\D/g, '');
  if (!digits) return null;
  if (digits.length !== 10 && digits.length !== 12) {
    if (log && typeof log.warn === 'function') {
      log.warn(
        { orgId, innDigitsLength: digits.length },
        'ИНН в профиле организации не 10/12 цифр, игнорируется при создании заявки',
      );
    }
    return null;
  }
  return digits;
}

function rejectDeprecatedStateFields(body, reply) {
  for (const key of STATE_FORBIDDEN_KEYS) {
    if (body[key] !== undefined) {
      reply.code(400).send({
        error: 'VALIDATION_ERROR',
        message: `Поле ${key} не поддерживается в state`,
      });
      return true;
    }
  }
  return false;
}

/** Ключи тела state, которые реально пришли (для диагностики 1С → сервер). */
function stateBodyKeysPresent(body) {
  if (!body || typeof body !== 'object') return [];
  return Object.keys(body).filter((k) => body[k] !== undefined);
}

function stateVinDiagnostics(body, beforeVin, afterVin, appliedColumns) {
  const vinInBody = body && Object.prototype.hasOwnProperty.call(body, 'vin');
  const vinRaw = vinInBody ? normalize(body.vin) : null;
  return {
    vinInBody,
    vinBodyEmpty: vinInBody && !vinRaw,
    vinApplied: Boolean(appliedColumns && appliedColumns.includes('vin')),
    vinBefore: beforeVin != null ? String(beforeVin) : null,
    vinAfter: afterVin != null ? String(afterVin) : null,
    vinChanged:
      beforeVin != null &&
      afterVin != null &&
      String(beforeVin) !== String(afterVin),
  };
}

async function ensureUploadDir() {
  await fs.mkdir(UPLOAD_ROOT, { recursive: true });
}

async function fetchRequestById(pool, id) {
  const [rows] = await pool.query(
    `SELECT ${CUSTOMS_REQUEST_SELECT}
     FROM customs_requests
     WHERE id = ? AND deleted_at IS NULL
     LIMIT 1`,
    [id],
  );

  if (!rows.length) {
    return null;
  }

  const row = rows[0];
  const [fileRows] = await pool.query(
    `SELECT ${CUSTOMS_REQUEST_FILE_SELECT}
     FROM customs_request_files
     WHERE request_id = ? AND deleted_at IS NULL
     ORDER BY id ASC`,
    [id],
  );

  return { row, files: fileRows };
}

async function fetchRequestByExternal1cId(pool, external1cId) {
  const [rows] = await pool.query(
    `SELECT ${CUSTOMS_REQUEST_SELECT}
     FROM customs_requests
     WHERE external_1c_id = ? AND deleted_at IS NULL
     LIMIT 1`,
    [external1cId],
  );
  if (!rows.length) return null;
  const row = rows[0];
  const [fileRows] = await pool.query(
    `SELECT ${CUSTOMS_REQUEST_FILE_SELECT}
     FROM customs_request_files
     WHERE request_id = ? AND deleted_at IS NULL
     ORDER BY id ASC`,
    [row.id],
  );
  return { row, files: fileRows };
}

async function finalizeCustomsUpload(fastify, request, reply, {
  row,
  docType,
  uploadIndex,
  uploadTotal,
  source,
  buf,
  mimeType,
  clientFileName,
  sourceMimeType,
}) {
  if (!docType) {
    return reply.code(400).send({ error: 'VALIDATION_ERROR', message: 'docType обязателен' });
  }
  if (!buf || !buf.length) {
    return reply.code(400).send({ error: 'VALIDATION_ERROR', message: 'Пустой файл' });
  }

  try {
    assertFileSizeAllowed(buf.length, docType, mimeType);
  } catch (e) {
    return reply.code(400).send({
      error: 'VALIDATION_ERROR',
      message: e.message || 'Файл слишком большой',
    });
  }

  let outBuf = buf;
  let outMime = normalize(mimeType) || 'application/octet-stream';
  let outName = clientFileName;
  const looksVideo =
    isVideoDocType(docType) ||
    outMime.startsWith('video/') ||
    /\.(mp4|mov|m4v|webm|mkv|3gp)$/i.test(String(clientFileName || ''));
  if (looksVideo) {
    try {
      const norm = await normalizeVideoBuffer(outBuf, { log: fastify.log });
      if (norm.failed) {
        return reply.code(422).send({
          error: 'VIDEO_NORMALIZE_FAILED',
          message:
            'Не удалось подготовить видео для просмотра. Запишите ролик ещё раз или выберите файл до 100 МБ.',
        });
      }
      if (norm.normalized) {
        outBuf = norm.buffer;
        outMime = norm.mimeType;
        const base = String(clientFileName || 'video').replace(/\.[^.]+$/, '');
        outName = `${base || 'video'}.mp4`;
        try {
          assertFileSizeAllowed(outBuf.length, docType, outMime);
        } catch (e) {
          return reply.code(400).send({
            error: 'VALIDATION_ERROR',
            message: e.message || 'Файл слишком большой после нормализации',
          });
        }
      } else if (norm.mimeType === 'video/mp4') {
        outMime = 'video/mp4';
      }
    } catch (e) {
      fastify.log.warn({ err: e.message }, 'video normalize unexpected error');
      return reply.code(422).send({
        error: 'VIDEO_NORMALIZE_FAILED',
        message:
          'Не удалось подготовить видео для просмотра. Запишите ролик ещё раз или выберите файл до 100 МБ.',
      });
    }
  }

  const storageKey = storageKeyForRequest(row);
  const declaredMime = normalize(sourceMimeType != null ? sourceMimeType : mimeType);
  const saved = await upsertRequestFile(
    fastify.pool,
    UPLOAD_ROOT,
    row.id,
    storageKey,
    docType,
    outBuf,
    outMime,
    outName,
    {
      sourceFileName: clientFileName,
      sourceMimeType: declaredMime || null,
      uploadSource: source === 'integration' ? 'integration' : source === 'demo' ? 'demo' : 'user',
    },
  );

  let batchInfo = { batchComplete: false };
  try {
    batchInfo = await recordUploadAndMaybeSync(fastify, {
      requestId: row.id,
      docType,
      uploadIndex,
      uploadTotal,
      source,
      requestLike: request,
    });
  } catch (e) {
    return reply.code(400).send({
      error: 'VALIDATION_ERROR',
      message: e.message || 'Ошибка батча upload',
    });
  }

  return reply.code(201).send(
    integrationFileUploadPayload(
      {
        docType: saved.docType,
        fileName: saved.fileName,
        mimeType: saved.mimeType,
        fileSizeBytes: saved.fileSizeBytes,
        fileUrl: saved.fileUrl,
        previewUrl: saved.previewUrl || null,
        replaced: saved.replaced,
      },
      { batchComplete: batchInfo.batchComplete },
    ),
  );
}

module.exports = async function customsRequestsRoutes(fastify) {
  await ensureUploadDir();

  const listDtoOptions = { includeFiles: false };
  const detailDtoOptions = { includeFiles: true };

  fastify.post(
    '/customs-requests/upload',
    { onRequest: [authenticateUserOrIntegrationBearer(fastify)] },
    async (request, reply) => {
      const contentType = String(request.headers['content-type'] || '').toLowerCase();

      if (contentType.includes('application/json')) {
        if (!isIntegrationBearerRequest(request)) {
          return reply.code(403).send({
            error: 'FORBIDDEN',
            message:
              'JSON upload с base64 доступен только для 1С (Bearer INTEGRATION_BEARER_TOKEN). МП — multipart.',
          });
        }
        let parsed;
        try {
          parsed = parseOneCUploadJsonBody(request.body || {});
        } catch (e) {
          return reply.code(400).send({
            error: 'VALIDATION_ERROR',
            message: e.message || 'Некорректное тело JSON',
          });
        }
        const data = await fetchRequestByExternal1cId(fastify.pool, parsed.external1cId);
        if (!data) {
          return reply.code(404).send({ error: 'NOT_FOUND', message: 'Заявка не найдена' });
        }
        return finalizeCustomsUpload(fastify, request, reply, {
          row: data.row,
          docType: normalizeDocType(parsed.docType),
          uploadIndex: parsed.uploadIndex,
          uploadTotal: parsed.uploadTotal,
          source: 'integration',
          buf: parsed.buffer,
          mimeType: parsed.mimeType,
          clientFileName: parsed.fileName,
          sourceMimeType: parsed.sourceMimeType,
        });
      }

      const mp = await request.file();
      if (!mp) {
        return reply.code(400).send({ error: 'VALIDATION_ERROR', message: 'Нужен multipart: file' });
      }

      const fields = mp.fields || {};
      const docType = normalizeDocType(multipartFieldValue(fields, 'docType'));
      const uploadIndex = Number(multipartFieldValue(fields, 'uploadIndex'));
      const uploadTotal = Number(multipartFieldValue(fields, 'uploadTotal'));
      const external1cId = multipartFieldValue(fields, 'external1cId');
      const requestIdRaw = multipartFieldValue(fields, 'requestId');

      const chunks = [];
      for await (const chunk of mp.file) {
        chunks.push(chunk);
      }
      const buf = Buffer.concat(chunks);

      let row = null;
      let source = 'user';
      if (external1cId) {
        const data = await fetchRequestByExternal1cId(fastify.pool, external1cId);
        if (!data) {
          return reply.code(404).send({ error: 'NOT_FOUND', message: 'Заявка не найдена' });
        }
        row = data.row;
        source = 'integration';
      } else {
        const requestId = Number(requestIdRaw);
        if (!Number.isFinite(requestId) || requestId <= 0) {
          return reply.code(400).send({
            error: 'VALIDATION_ERROR',
            message: 'Нужен external1cId (1С) или requestId (МП)',
          });
        }
        const data = await fetchRequestById(fastify.pool, requestId);
        if (!data) {
          return reply.code(404).send({ error: 'NOT_FOUND' });
        }
        if (isMpJwtRequest(request) && !denyUnlessOwnsRequest(request, reply, data.row)) {
          return;
        }
        row = data.row;
      }

      if (isSvhManagerRequest(request) && !isSvhManagerAllowedDocType(docType)) {
        return reply.code(403).send({
          error: 'FORBIDDEN',
          message:
            'Менеджер СВХ может загружать только галерею авто (svh_car_photo_1…80, svh_car_video_1…3), архив (transit_archive_*) и add_doc1/2',
        });
      }

      const declaredMime = normalize(mp.mimetype) || '';
      return finalizeCustomsUpload(fastify, request, reply, {
        row,
        docType,
        uploadIndex,
        uploadTotal,
        source,
        buf,
        mimeType: declaredMime || 'application/octet-stream',
        clientFileName: sanitizeFileName(mp.filename),
        sourceMimeType: declaredMime || null,
      });
    },
  );

  fastify.post(
    '/customs-requests',
    {
      onRequest: [fastify.authenticate],
      schema: {
        body: {
          type: 'object',
          required: [
            'legalEntityName',
            'legalEmail',
            'legalPhone',
            'individualFullName',
            'individualPhone',
            'individualSnils',
            'individualInn',
            'carMake',
            'carModel',
            'vin',
          ],
          properties: {
            legalEntityName: { type: 'string', minLength: 1, maxLength: 255 },
            legalEmail: { type: 'string', format: 'email', maxLength: 255 },
            legalPhone: { type: 'string', minLength: 1, maxLength: 30 },
            legalInn: { type: 'string', minLength: 10, maxLength: 12 },
            inn: { type: 'string', minLength: 10, maxLength: 12 },
            individualFullName: { type: 'string', minLength: 1, maxLength: 255 },
            individualPhone: { type: 'string', minLength: 1, maxLength: 30 },
            individualSnils: { type: 'string', minLength: 1, maxLength: 32 },
            individualInn: { type: 'string', minLength: 12, maxLength: 12 },
            carMake: { type: 'string', minLength: 1, maxLength: 255 },
            carModel: { type: 'string', minLength: 1, maxLength: 255 },
            vin: { type: 'string', minLength: 1, maxLength: 32 },
            hasSunroof: { type: 'boolean' },
            hasAllWheelDrive: { type: 'boolean' },
            importedLast12Months: { type: 'boolean' },
            ownsOtherCars: { type: 'boolean' },
            previousImportDates: {
              type: 'array',
              items: { type: 'string' },
            },
            ownedVehicles: {
              type: 'array',
              items: {
                type: 'object',
                properties: {
                  name: { type: 'string', maxLength: 255 },
                  year: { type: ['integer', 'string', 'number'] },
                },
              },
            },
            commentText: { type: 'string', maxLength: 5000 },
          },
        },
      },
    },
    async (request, reply) => {
      try {
        validateCreateBody(request.body);
      } catch (e) {
        return reply.code(400).send({ error: 'VALIDATION_ERROR', message: e.message });
      }

      if (isCatalogStaffRequest(request)) {
        return reply.code(403).send({
          error: 'FORBIDDEN',
          message: 'Менеджер не создаёт заявки',
        });
      }

      const individualInn = resolveIndividualInnFromBody(request.body, { required: true });
      const questionnaire = questionnaireFromBody(request.body);
      const questionnaireDb = questionnaireToDbValues(questionnaire);
      const orgId = mpOrganizationId(request);
      if (!orgId) {
        return reply.code(401).send({ error: 'UNAUTHORIZED' });
      }
      let legalInn;
      try {
        legalInn = await resolveLegalInnForCreate(fastify.pool, orgId, request.body, fastify.log);
      } catch (e) {
        return reply.code(400).send({ error: 'VALIDATION_ERROR', message: e.message });
      }
      const isTestRequest =
        fastify.config.demoFlow?.enabled &&
        isDemoApplicantName(request.body.individualFullName);

      const conn = await fastify.pool.getConnection();
      try {
        await conn.beginTransaction();

        const [insertResult] = await conn.query(
          `INSERT INTO customs_requests
             (organization_id, external_1c_id, manager_external_1c_id, legal_entity_name, legal_email, legal_phone, legal_inn,
              individual_full_name, individual_phone, individual_snils, individual_inn, car_make, car_model, vin,
              has_sunroof, has_all_wheel_drive, imported_last_12_months, owns_other_cars,
              previous_import_dates, previous_import_note, owned_vehicles, comment_text, is_test, status)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          [
            orgId,
            null,
            null,
            normalize(request.body.legalEntityName),
            normalize(request.body.legalEmail),
            normalize(request.body.legalPhone),
            legalInn,
            normalize(request.body.individualFullName),
            normalize(request.body.individualPhone),
            normalize(request.body.individualSnils),
            individualInn,
            normalize(request.body.carMake),
            normalize(request.body.carModel),
            normalize(request.body.vin),
            toFlag(request.body.hasSunroof),
            toFlag(request.body.hasAllWheelDrive),
            questionnaireDb.importedLast12Months,
            questionnaireDb.ownsOtherCars,
            questionnaireDb.previousImportDatesJson,
            questionnaireDb.previousImportNote || null,
            questionnaireDb.ownedVehiclesJson,
            normalize(request.body.commentText) || null,
            isTestRequest ? 1 : 0,
            'new',
          ],
        );

        const requestId = insertResult.insertId;

        await conn.commit();

        if (!isTestRequest) {
          notifyNewCustomsRequest(
            fastify.config.smtp,
            {
              requestId,
              body: { ...request.body, ...questionnaire },
              legalInn,
            },
            fastify.log,
          ).catch((err) => {
            fastify.log.error({ err, requestId }, 'customs request notify email failed');
          });

          notifyClientCustomsRequestAccepted(
            fastify.config.smtp,
            {
              requestId,
              legalEmail: request.body.legalEmail,
              legalEntityName: request.body.legalEntityName,
            },
            fastify.log,
          ).catch((err) => {
            fastify.log.error({ err, requestId }, 'customs client confirmation email failed');
          });
        }

        const created = await fetchRequestById(fastify.pool, requestId);
        return reply
          .code(201)
          .send(
            toCustomsRequestDto(fastify, request, created.row, created.files, detailDtoOptions),
          );
      } catch (e) {
        await conn.rollback();
        fastify.log.error(e);
        return reply.code(500).send({ error: 'INTERNAL_ERROR' });
      } finally {
        conn.release();
      }
    },
  );

  fastify.get(
    '/customs-requests',
    { onRequest: [fastify.authenticate] },
    async (request, reply) => {
      const orgId = mpOrganizationId(request);
      if (!orgId) {
        return reply.code(401).send({ error: 'UNAUTHORIZED' });
      }
      const limit = Math.min(Math.max(Number(request.query.limit) || 20, 1), 100);
      const offset = Math.max(Number(request.query.offset) || 0, 0);
      const status = normalize(request.query.status);
      const vin = normalize(request.query.vin).toUpperCase();
      const q = normalize(request.query.q);

      const where = ['deleted_at IS NULL', 'COALESCE(is_test, 0) = 0'];
      const args = [];
      const staff = isCatalogStaffRequest(request);
      if (!staff) {
        where.push('organization_id = ?');
        args.push(orgId);
      }
      if (status) {
        where.push('status = ?');
        args.push(status);
      }
      const managerExtRaw = normalize(request.query.managerExternal1cId);
      if (managerExtRaw) {
        const ids = managerExtRaw
          .split(',')
          .map((s) => s.trim())
          .filter(Boolean);
        if (ids.length === 1) {
          where.push('manager_external_1c_id = ?');
          args.push(ids[0]);
        } else if (ids.length > 1) {
          where.push(
            `manager_external_1c_id IN (${ids.map(() => '?').join(', ')})`,
          );
          args.push(...ids);
        }
      }
      if (vin) {
        where.push('UPPER(vin) LIKE ?');
        args.push(`%${vin}%`);
      } else if (q) {
        const like = `%${q}%`;
        where.push(
          `(vin LIKE ? OR car_make LIKE ? OR car_model LIKE ? OR individual_full_name LIKE ? OR legal_entity_name LIKE ? OR manager_full_name LIKE ?)`,
        );
        args.push(like, like, like, like, like, like);
      }
      args.push(limit, offset);

      const [rows] = await fastify.pool.query(
        `SELECT ${CUSTOMS_REQUEST_SELECT}
         FROM customs_requests
         WHERE ${where.join(' AND ')}
         ORDER BY id DESC
         LIMIT ? OFFSET ?`,
        args,
      );

      // Файлы в списке нужны МП для красных алармов (чек оплаты, подпись)
      // без обязательного открытия деталки.
      const filesByRequestId = new Map();
      const requestIds = rows.map((r) => Number(r.id)).filter((id) => id > 0);
      if (requestIds.length) {
        const [fileRows] = await fastify.pool.query(
          `SELECT ${CUSTOMS_REQUEST_FILE_SELECT}
           FROM customs_request_files
           WHERE deleted_at IS NULL
             AND request_id IN (${requestIds.map(() => '?').join(',')})
           ORDER BY id ASC`,
          requestIds,
        );
        for (const f of fileRows) {
          const rid = Number(f.request_id);
          if (!filesByRequestId.has(rid)) filesByRequestId.set(rid, []);
          filesByRequestId.get(rid).push(f);
        }
      }

      const items = rows.map((row) =>
        toCustomsRequestDto(
          fastify,
          request,
          row,
          filesByRequestId.get(Number(row.id)) || [],
          { includeFiles: true },
        ),
      );
      return reply.send({ items, limit, offset });
    },
  );

  fastify.get(
    '/customs-requests/chats',
    { onRequest: [fastify.authenticate] },
    async (request, reply) => {
      const orgId = mpOrganizationId(request);
      if (!orgId) {
        return reply.code(401).send({ error: 'UNAUTHORIZED' });
      }
      const { listSvhChats } = require('../services/svhChatOps');
      const svh = isSvhManagerRequest(request);
      if (svh) {
        const items = await listSvhChats(fastify.pool, {
          asRole: 'svh',
          svhManagerId: orgId,
        });
        return reply.send({ items });
      }
      if (isDeclarantManagerRequest(request)) {
        const items = await listChatsForOrganization(fastify.pool, null);
        return reply.send({ items });
      }
      const items = await listChatsForOrganization(fastify.pool, orgId);
      const svhItems = await listSvhChats(fastify.pool, {
        asRole: 'client',
        clientOrgId: orgId,
      });
      const orgPreview = await getOrgChatListPreview(fastify.pool, orgId);
      const merged = [
        ...(orgPreview ? [orgPreview] : []),
        ...items,
        ...svhItems,
      ];
      return reply.send({ items: merged });
    },
  );

  fastify.get(
    '/customs-requests/:id',
    { onRequest: [fastify.authenticate] },
    async (request, reply) => {
      const id = Number(request.params.id);
      if (!Number.isFinite(id) || id <= 0) {
        return reply.code(400).send({ error: 'VALIDATION_ERROR', message: 'Некорректный id' });
      }

      const data = await fetchRequestById(fastify.pool, id);
      if (!data || Number(data.row.is_test) === 1) {
        return reply.code(404).send({ error: 'NOT_FOUND' });
      }
      if (!denyUnlessOwnsRequest(request, reply, data.row)) {
        return;
      }

      return reply.send(
        toCustomsRequestDto(fastify, request, data.row, data.files, detailDtoOptions),
      );
    },
  );

  fastify.post(
    '/customs-requests/:id/rating',
    {
      onRequest: [fastify.authenticate],
      schema: {
        body: {
          type: 'object',
          required: ['rating'],
          additionalProperties: false,
          properties: {
            rating: { type: 'integer', minimum: 1, maximum: 5 },
            comment: { type: 'string', maxLength: RATING_COMMENT_MAX },
          },
        },
      },
    },
    async (request, reply) => {
      const id = Number(request.params.id);
      if (!Number.isFinite(id) || id <= 0) {
        return reply.code(400).send({ error: 'VALIDATION_ERROR', message: 'Некорректный id' });
      }

      if (isCatalogStaffRequest(request)) {
        return reply.code(403).send({
          error: 'FORBIDDEN',
          message: 'Оценка заявки недоступна менеджеру',
        });
      }

      const orgId = mpOrganizationId(request);
      if (!orgId) {
        return reply.code(401).send({ error: 'UNAUTHORIZED' });
      }

      const rating = Number(request.body.rating);
      if (!Number.isInteger(rating) || rating < 1 || rating > 5) {
        return reply.code(400).send({
          error: 'VALIDATION_ERROR',
          message: 'Оценка должна быть целым числом от 1 до 5',
        });
      }

      let comment = normalize(request.body.comment);
      if (comment.length > RATING_COMMENT_MAX) {
        return reply.code(400).send({
          error: 'VALIDATION_ERROR',
          message: `Комментарий не длиннее ${RATING_COMMENT_MAX} символов`,
        });
      }
      if (rating > 3) {
        comment = '';
      }

      const existing = await fetchRequestById(fastify.pool, id);
      if (!existing || !denyUnlessOwnsRequest(request, reply, existing.row)) {
        if (!existing) {
          return reply.code(404).send({ error: 'NOT_FOUND' });
        }
        return;
      }

      const row = existing.row;
      const status = normalize(row.status);
      if (!RATING_ALLOWED_STATUSES.has(status)) {
        return reply.code(409).send({
          error: 'RATING_NOT_ALLOWED',
          message: 'Оценка доступна только для доставлено или закрыто',
        });
      }
      if (row.client_rating != null && Number(row.client_rating) >= 1) {
        return reply.code(409).send({
          error: 'ALREADY_RATED',
          message: 'Оценка по этой заявке уже оставлена',
        });
      }

      const [result] = await fastify.pool.query(
        `UPDATE customs_requests
         SET client_rating = ?,
             client_rating_comment = ?,
             client_rated_at = CURRENT_TIMESTAMP(3),
             updated_at = CURRENT_TIMESTAMP(3)
         WHERE id = ? AND organization_id = ? AND deleted_at IS NULL
           AND client_rating IS NULL`,
        [rating, comment || null, id, orgId],
      );

      if (!result.affectedRows) {
        return reply.code(409).send({
          error: 'ALREADY_RATED',
          message: 'Оценка по этой заявке уже оставлена',
        });
      }

      let organizationLogin = null;
      try {
        const [orgRows] = await fastify.pool.query(
          'SELECT login FROM organizations WHERE id = ? LIMIT 1',
          [orgId],
        );
        organizationLogin = orgRows[0]?.login != null ? String(orgRows[0].login) : null;
      } catch (err) {
        fastify.log.warn({ err, requestId: id }, 'rating: org login lookup failed');
      }

      if (Number(row.is_test) !== 1) {
        notifyClientRequestRating(
          fastify.config.smtp,
          {
            requestId: id,
            rating,
            comment: comment || null,
            vin: row.vin,
            carMake: row.car_make,
            carModel: row.car_model,
            legalEntityName: row.legal_entity_name,
            organizationLogin,
          },
          fastify.log,
        ).catch((err) => {
          fastify.log.error({ err, requestId: id }, 'client rating notify email failed');
        });
      }

      const data = await fetchRequestById(fastify.pool, id);
      return reply.send(
        toCustomsRequestDto(fastify, request, data.row, data.files, detailDtoOptions),
      );
    },
  );

  fastify.patch(
    '/customs-requests/:id',
    {
      onRequest: [fastify.authenticate],
      schema: {
        body: {
          type: 'object',
          properties: {
            legalEntityName: { type: 'string', minLength: 1, maxLength: 255 },
            legalEmail: { type: 'string', format: 'email', maxLength: 255 },
            legalPhone: { type: 'string', minLength: 1, maxLength: 30 },
            legalInn: { type: 'string', minLength: 10, maxLength: 12 },
            inn: { type: 'string', minLength: 10, maxLength: 12 },
            individualFullName: { type: 'string', minLength: 1, maxLength: 255 },
            individualPhone: { type: 'string', minLength: 1, maxLength: 30 },
            individualSnils: { type: 'string', minLength: 1, maxLength: 32 },
            individualInn: { type: 'string', minLength: 12, maxLength: 12 },
            carMake: { type: 'string', minLength: 1, maxLength: 255 },
            carModel: { type: 'string', minLength: 1, maxLength: 255 },
            vin: { type: 'string', minLength: 1, maxLength: 32 },
            hasSunroof: { type: 'boolean' },
            hasAllWheelDrive: { type: 'boolean' },
            importedLast12Months: { type: 'boolean' },
            ownsOtherCars: { type: 'boolean' },
            previousImportDates: {
              type: 'array',
              items: { type: 'string' },
            },
            ownedVehicles: {
              type: 'array',
              items: {
                type: 'object',
                properties: {
                  name: { type: 'string', maxLength: 255 },
                  year: { type: ['integer', 'string', 'number'] },
                },
              },
            },
            commentText: { type: 'string', maxLength: 5000 },
          },
          minProperties: 1,
        },
      },
    },
    async (request, reply) => {
      const id = Number(request.params.id);
      if (!Number.isFinite(id) || id <= 0) {
        return reply.code(400).send({ error: 'VALIDATION_ERROR', message: 'Некорректный id' });
      }

      if (isCatalogStaffRequest(request)) {
        return reply.code(403).send({
          error: 'FORBIDDEN',
          message: 'Менеджер не может изменять поля заявки',
        });
      }

      const orgId = mpOrganizationId(request);
      if (!orgId) {
        return reply.code(401).send({ error: 'UNAUTHORIZED' });
      }

      const existing = await fetchRequestById(fastify.pool, id);
      if (!existing || !denyUnlessOwnsRequest(request, reply, existing.row)) {
        if (!existing) {
          return reply.code(404).send({ error: 'NOT_FOUND' });
        }
        return;
      }

      let legalInnPatch;
      let individualInnPatch;
      try {
        legalInnPatch = resolveLegalInnFromBody(request.body, { required: false });
        individualInnPatch = resolveIndividualInnFromBody(request.body, { required: false });
      } catch (e) {
        return reply.code(400).send({ error: 'VALIDATION_ERROR', message: e.message });
      }

      const fields = [];
      const values = [];

      const map = [
        ['legalEntityName', 'legal_entity_name'],
        ['legalEmail', 'legal_email'],
        ['legalPhone', 'legal_phone'],
        ['individualFullName', 'individual_full_name'],
        ['individualPhone', 'individual_phone'],
        ['individualSnils', 'individual_snils'],
        ['carMake', 'car_make'],
        ['carModel', 'car_model'],
        ['vin', 'vin'],
        ['commentText', 'comment_text'],
      ];

      for (const [bodyKey, dbKey] of map) {
        if (request.body[bodyKey] !== undefined) {
          fields.push(`${dbKey} = ?`);
          values.push(normalize(request.body[bodyKey]) || null);
        }
      }

      if (legalInnPatch !== undefined) {
        fields.push('legal_inn = ?');
        values.push(legalInnPatch);
      }

      if (individualInnPatch !== undefined) {
        fields.push('individual_inn = ?');
        values.push(individualInnPatch);
      }

      if (request.body.hasSunroof !== undefined) {
        fields.push('has_sunroof = ?');
        values.push(toFlag(request.body.hasSunroof));
      }
      if (request.body.hasAllWheelDrive !== undefined) {
        fields.push('has_all_wheel_drive = ?');
        values.push(toFlag(request.body.hasAllWheelDrive));
      }
      if (
        request.body.previousImportDates !== undefined ||
        request.body.ownedVehicles !== undefined ||
        request.body.importedLast12Months !== undefined ||
        request.body.ownsOtherCars !== undefined ||
        request.body.previousImportNote !== undefined
      ) {
        const q = questionnaireFromBody(request.body);
        const qDb = questionnaireToDbValues(q);
        if (
          request.body.previousImportDates !== undefined ||
          request.body.importedLast12Months !== undefined ||
          request.body.previousImportNote !== undefined
        ) {
          fields.push('previous_import_dates = ?');
          values.push(qDb.previousImportDatesJson);
          fields.push('previous_import_note = ?');
          values.push(qDb.previousImportNote || null);
          fields.push('imported_last_12_months = ?');
          values.push(qDb.importedLast12Months);
        }
        if (request.body.ownedVehicles !== undefined || request.body.ownsOtherCars !== undefined) {
          fields.push('owned_vehicles = ?');
          values.push(qDb.ownedVehiclesJson);
          fields.push('owns_other_cars = ?');
          values.push(qDb.ownsOtherCars);
        }
      }

      if (!fields.length) {
        return reply.code(400).send({ error: 'VALIDATION_ERROR', message: 'Нет полей для обновления' });
      }

      values.push(id, orgId);
      const [result] = await fastify.pool.query(
        `UPDATE customs_requests
         SET ${fields.join(', ')}
         WHERE id = ? AND organization_id = ? AND deleted_at IS NULL`,
        values,
      );

      if (!result.affectedRows) {
        return reply.code(404).send({ error: 'NOT_FOUND' });
      }

      const data = await fetchRequestById(fastify.pool, id);
      return reply.send(
        toCustomsRequestDto(fastify, request, data.row, data.files, detailDtoOptions),
      );
    },
  );

  fastify.post(
    '/integration/customs-requests/state',
    {
      preHandler: verifyIntegrationBearer,
      schema: { body: STATE_BODY_SCHEMA },
    },
    async (request, reply) => {
      if (rejectDeprecatedStateFields(request.body, reply)) {
        return;
      }

      const bodyKeys = stateBodyKeysPresent(request.body);
      const ext = normalize(request.body.external1cId);
      if (!ext) {
        fastify.log.warn(
          { bodyKeys, result: 'external1cId_empty' },
          '1c state rejected',
        );
        return reply.code(400).send({ error: 'VALIDATION_ERROR', message: 'external1cId пустой' });
      }

      const data = await fetchRequestByExternal1cId(fastify.pool, ext);
      if (!data || Number(data.row.is_test) === 1) {
        fastify.log.warn(
          {
            external1cId: ext,
            bodyKeys,
            vinInBody: bodyKeys.includes('vin'),
            result: 'not_found',
          },
          '1c state: заявка не найдена',
        );
        return reply.code(404).send({ error: 'NOT_FOUND', message: 'Заявка с таким external1cId не найдена' });
      }

      const b = request.body;
      const vinBefore = data.row.vin;
      const fields = [];
      const values = [];
      const appliedColumns = [];

      if (b.status !== undefined) {
        fields.push('status = ?');
        values.push(b.status);
        appliedColumns.push('status');
      }
      if (b.ownerFullName !== undefined) {
        const v = normalize(b.ownerFullName);
        fields.push('owner_full_name = ?');
        values.push(v || null);
        appliedColumns.push('ownerFullName');
      }
      if (b.carMake !== undefined) {
        const v = normalize(b.carMake);
        if (v) {
          fields.push('car_make = ?');
          values.push(v);
          appliedColumns.push('carMake');
        }
      }
      if (b.carModel !== undefined) {
        const v = normalize(b.carModel);
        if (v) {
          fields.push('car_model = ?');
          values.push(v);
          appliedColumns.push('carModel');
        }
      }
      if (b.vin !== undefined) {
        const v = normalize(b.vin);
        if (v) {
          fields.push('vin = ?');
          values.push(v);
          appliedColumns.push('vin');
        }
      }
      if (b.engineSpec !== undefined) {
        fields.push('engine_spec = ?');
        values.push(normalize(b.engineSpec) || null);
        appliedColumns.push('engineSpec');
      }
      if (b.engineVolume !== undefined) {
        fields.push('engine_volume = ?');
        values.push(normalize(b.engineVolume) || null);
        appliedColumns.push('engineVolume');
      }
      if (b.statusSubType !== undefined) {
        const sub = normalizeStatusSubType(b.statusSubType);
        if (sub && !isKnownStatusSubType(sub)) {
          fastify.log.warn(
            {
              requestId: data.row.id,
              external1cId: ext,
              bodyKeys,
              statusSubType: sub,
              result: 'unknown_statusSubType',
            },
            '1c state rejected',
          );
          return reply.code(400).send({
            error: 'VALIDATION_ERROR',
            message: `Неизвестный statusSubType: ${sub}`,
          });
        }
        fields.push('status_sub_type = ?');
        values.push(sub || null);
        appliedColumns.push('statusSubType');
        if (b.status === undefined && sub) {
          const suggested = suggestedStatusForSubType(sub);
          if (suggested) {
            fields.push('status = ?');
            values.push(suggested);
            appliedColumns.push('status');
          }
        }
      }
      if (b.statusSubTypeDateTime !== undefined) {
        const dt = normalize(b.statusSubTypeDateTime);
        fields.push('status_sub_type_datetime = ?');
        values.push(dt || null);
        appliedColumns.push('statusSubTypeDateTime');
      }
      if (b.dealType !== undefined) {
        fields.push('deal_type = ?');
        values.push(normalize(b.dealType) || null);
        appliedColumns.push('dealType');
      }
      if (b.advancePayment !== undefined) {
        fields.push('advance_payment_json = ?');
        values.push(moneyAmountToJsonPayload(b.advancePayment));
        appliedColumns.push('advancePayment');
      }
      if (b.actualPayment !== undefined) {
        fields.push('actual_payment_json = ?');
        values.push(moneyAmountToJsonPayload(b.actualPayment));
        appliedColumns.push('actualPayment');
      }
      if (b.managerExternal1cId !== undefined) {
        const managerExternal1cId = normalize(b.managerExternal1cId);
        fields.push('manager_external_1c_id = ?');
        values.push(managerExternal1cId || null);
        appliedColumns.push('managerExternal1cId');
        if (
          b.status === undefined &&
          managerExternal1cId &&
          (data.row.status === 'new' || data.row.status === 'on_review')
        ) {
          fields.push('status = ?');
          values.push('in_progress');
          appliedColumns.push('status');
        }
      }
      if (b.managerFullName !== undefined) {
        fields.push('manager_full_name = ?');
        values.push(normalize(b.managerFullName) || null);
        appliedColumns.push('managerFullName');
      }
      if (b.originalsSendDate !== undefined) {
        const raw = normalize(b.originalsSendDate);
        const m = raw.match(/^(\d{4})-(\d{2})-(\d{2})/);
        if (raw && !m) {
          return reply.code(400).send({
            error: 'VALIDATION_ERROR',
            message: 'originalsSendDate: ожидается YYYY-MM-DD или null/пусто',
          });
        }
        fields.push('originals_send_date = ?');
        values.push(m ? m[0] : null);
        appliedColumns.push('originalsSendDate');
      }

      const id = data.row.id;

      if (!fields.length) {
        fastify.log.warn(
          {
            requestId: id,
            external1cId: ext,
            bodyKeys,
            ...stateVinDiagnostics(b, vinBefore, vinBefore, []),
            result: 'no_fields',
          },
          '1c state: нет полей для обновления',
        );
        return reply.code(400).send({ error: 'VALIDATION_ERROR', message: 'Нет полей для обновления' });
      }

      if (fields.length) {
        values.push(id);
        const [result] = await fastify.pool.query(
          `UPDATE customs_requests SET ${fields.join(', ')} WHERE id = ? AND deleted_at IS NULL`,
          values,
        );
        if (!result.affectedRows) {
          fastify.log.warn(
            {
              requestId: id,
              external1cId: ext,
              bodyKeys,
              appliedColumns,
              result: 'update_not_found',
            },
            '1c state: UPDATE не затронул строку',
          );
          return reply.code(404).send({ error: 'NOT_FOUND' });
        }
      }

      const updated = await fetchRequestById(fastify.pool, id);
      fastify.log.info(
        {
          requestId: id,
          external1cId: ext,
          bodyKeys,
          appliedColumns,
          ...stateVinDiagnostics(b, vinBefore, updated.row.vin, appliedColumns),
          statusBefore: data.row.status,
          statusAfter: updated.row.status,
          result: 'ok',
        },
        '1c state applied',
      );
      notifyStateChangedFrom1C(fastify, {
        requestId: id,
        external1cId: updated.row.external_1c_id,
        previousStatus: data.row.status,
        previousStatusSubType: data.row.status_sub_type,
        status: updated.row.status,
        statusSubType: updated.row.status_sub_type,
      }).catch((e) => {
        fastify.log.warn({ requestId: id, err: e.message }, 'push notify state failed');
      });
      createSystemStatusChangedMessage(fastify, {
        requestId: id,
        previousStatus: data.row.status,
        previousStatusSubType: data.row.status_sub_type,
        status: updated.row.status,
        statusSubType: updated.row.status_sub_type,
      }).catch((e) => {
        fastify.log.warn({ requestId: id, err: e.message }, 'system chat status_changed failed');
      });
      return reply.send({
        ok: true,
        item: toCustomsRequestDto(fastify, request, updated.row, updated.files, detailDtoOptions),
      });
    },
  );

  fastify.post(
    '/integration/customs-requests/purge-test',
    { preHandler: verifyIntegrationBearer },
    async (request, reply) => {
      const [result] = await fastify.pool.query('DELETE FROM customs_requests WHERE is_test = 1');
      const n = result.affectedRows != null ? Number(result.affectedRows) : 0;
      return reply.send({ ok: true, deletedRows: n });
    },
  );

  fastify.post(
    '/integration/customs-requests/demo-reset-latest',
    { preHandler: verifyIntegrationBearer },
    async (_request, reply) => {
      const [rows] = await fastify.pool.query(
        `SELECT id
         FROM customs_requests
         WHERE individual_full_name = 'Тестов Тест Тестович'
           AND deleted_at IS NULL
         ORDER BY id DESC
         LIMIT 1`,
      );
      if (!rows.length) {
        return reply.send({ ok: true, deleted: false, reason: 'NO_ACTIVE_DEMO_REQUEST' });
      }
      const id = Number(rows[0].id);
      await fastify.pool.query(
        `UPDATE customs_requests
         SET deleted_at = CURRENT_TIMESTAMP(3), updated_at = CURRENT_TIMESTAMP(3)
         WHERE id = ? AND deleted_at IS NULL`,
        [id],
      );
      return reply.send({ ok: true, deleted: true, requestId: id });
    },
  );

  fastify.delete(
    '/customs-requests/:id',
    { onRequest: [fastify.authenticate] },
    async (_request, reply) =>
      reply.code(403).send({
        error: 'FORBIDDEN',
        message: 'Удаление заявки доступно только в админ-панели',
      }),
  );

  fastify.post('/customs-requests/:id/files', { onRequest: [fastify.authenticate] }, async (_request, reply) =>
    reply.code(410).send({
      error: 'GONE',
      message:
        'Устарело. Используйте POST /api/customs-requests/upload с requestId, docType, file, uploadIndex, uploadTotal.',
    }),
  );

  fastify.delete(
    '/customs-requests/:id/files/:fileId',
    { onRequest: [fastify.authenticate] },
    async (request, reply) => {
      const id = Number(request.params.id);
      const fileId = Number(request.params.fileId);
      if (!Number.isFinite(id) || id <= 0 || !Number.isFinite(fileId) || fileId <= 0) {
        return reply.code(400).send({ error: 'VALIDATION_ERROR', message: 'Некорректный id' });
      }

      const parent = await fetchRequestById(fastify.pool, id);
      if (!parent || !denyUnlessOwnsRequest(request, reply, parent.row)) {
        if (!parent) {
          return reply.code(404).send({ error: 'NOT_FOUND' });
        }
        return;
      }

      const [rows] = await fastify.pool.query(
        `SELECT stored_name, preview_stored_name, doc_type
         FROM customs_request_files
         WHERE id = ? AND request_id = ? AND deleted_at IS NULL
         LIMIT 1`,
        [fileId, id],
      );
      if (!rows.length) {
        return reply.code(404).send({ error: 'NOT_FOUND' });
      }

      if (isSvhManagerRequest(request) && !isSvhCarMediaDocType(rows[0].doc_type)) {
        return reply.code(403).send({
          error: 'FORBIDDEN',
          message: 'Менеджер СВХ может удалять только фото/видео машины (svh_car_photo_*, svh_car_video_*)',
        });
      }

      const [result] = await fastify.pool.query(
        `UPDATE customs_request_files
         SET deleted_at = CURRENT_TIMESTAMP(3)
         WHERE id = ? AND request_id = ? AND deleted_at IS NULL`,
        [fileId, id],
      );
      if (!result.affectedRows) {
        return reply.code(404).send({ error: 'NOT_FOUND' });
      }

      await unlinkIfExists(UPLOAD_ROOT, rows[0].stored_name);
      await unlinkIfExists(UPLOAD_ROOT, rows[0].preview_stored_name);

      return reply.send({ ok: true });
    },
  );

  fastify.get(
    '/customs-requests/files/:storedName',
    { onRequest: [authenticateUserOrIntegrationBearer(fastify)] },
    async (request, reply) => {
      return serveRequestOrChatFile(fastify, request, reply, UPLOAD_ROOT);
    },
  );
};
