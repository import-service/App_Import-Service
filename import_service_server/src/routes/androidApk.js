const fs = require('fs');
const {
  LIMIT_APK_BYTES,
  apkFileName,
  apkPath,
  getStatusDto,
  verifyApkIntegrity,
  publishApkBuffer,
  fileExists,
  versionCodeFromVersionName,
  validateV2VersionCode,
} = require('../services/androidApkRelease');
const { notifyAndroidApkPublished } = require('../services/emailNotification');

function multipartFieldValue(fields, name) {
  const v = fields?.[name];
  if (v == null) return '';
  if (typeof v === 'string') return v.trim();
  if (typeof v === 'object' && v.value != null) return String(v.value).trim();
  return String(v).trim();
}

function registerChannelRoutes(fastify, { channel, publicPrefix, adminPrefix }) {
  const publicBase = () => fastify.config.publicBaseUrl || '';

  /** Публичный манифест: версия / sha256 / URL скачивания. */
  fastify.get(publicPrefix, async (_request, reply) => {
    const dto = await getStatusDto(publicBase(), channel);
    return reply.send(dto);
  });

  /** Публичное скачивание одного APK (перезаписываемого). */
  fastify.get(`${publicPrefix}/download`, async (_request, reply) => {
    const pathToApk = apkPath(channel);
    if (!(await fileExists(pathToApk))) {
      return reply.code(404).send({ error: 'APK_NOT_FOUND' });
    }
    const stat = await fs.promises.stat(pathToApk);
    reply.header('Content-Type', 'application/vnd.android.package-archive');
    reply.header(
      'Content-Disposition',
      `attachment; filename="${apkFileName(channel)}"`,
    );
    reply.header('Content-Length', String(stat.size));
    reply.header('Cache-Control', 'no-store');
    return reply.send(fs.createReadStream(pathToApk));
  });

  fastify.get(
    adminPrefix,
    { onRequest: [fastify.authenticateAdmin] },
    async (_request, reply) => {
      const dto = await getStatusDto(publicBase(), channel);
      return reply.send(dto);
    },
  );

  /** Полная проверка файла на диске (размер + sha256 + ZIP magic). */
  fastify.get(
    `${adminPrefix}/verify`,
    { onRequest: [fastify.authenticateAdmin] },
    async (_request, reply) => {
      const result = await verifyApkIntegrity(publicBase(), channel);
      return reply.send(result);
    },
  );

  /**
   * Загрузка APK (перезапись).
   * multipart: file (обязательно), versionName (обязательно, X.Y.Z).
   * versionCode обязателен для v2, для v1 по умолчанию берётся из versionName.
   */
  fastify.post(
    adminPrefix,
    { onRequest: [fastify.authenticateAdmin] },
    async (request, reply) => {
      const ct = String(request.headers['content-type'] || '');
      if (!ct.includes('multipart/form-data')) {
        return reply.code(400).send({
          error: 'VALIDATION_ERROR',
          message: 'Нужен multipart: file, versionName',
        });
      }

      let fileBuffer = null;
      let fileName = '';
      const fields = {};

      try {
        const parts = request.parts({
          limits: { fileSize: LIMIT_APK_BYTES, files: 1 },
        });
        for await (const part of parts) {
          if (part.type === 'file') {
            if (part.fieldname !== 'file') {
              await part.toBuffer();
              continue;
            }
            fileName = part.filename || apkFileName(channel);
            fileBuffer = await part.toBuffer();
          } else {
            fields[part.fieldname] = part.value;
          }
        }
      } catch (e) {
        if (e && (e.code === 'FST_REQ_FILE_TOO_LARGE' || /limit/i.test(String(e.message)))) {
          return reply.code(413).send({
            error: 'APK_TOO_LARGE',
            message: `APK больше ${Math.round(LIMIT_APK_BYTES / (1024 * 1024))} МБ`,
          });
        }
        throw e;
      }

      if (!fileBuffer || !fileBuffer.length) {
        return reply.code(400).send({
          error: 'VALIDATION_ERROR',
          message: 'Нужен multipart: file',
        });
      }

      const versionName = multipartFieldValue(fields, 'versionName');
      const versionCodeRaw = multipartFieldValue(fields, 'versionCode');
      const changelog = multipartFieldValue(fields, 'changelog');
      if (!versionName) {
        return reply.code(400).send({
          error: 'VALIDATION_ERROR',
          message: channel === 'v2'
            ? 'versionName обязателен (например 2.0.0)'
            : 'versionName обязателен (например 1.0.53)',
        });
      }

      let versionCode;
      try {
        if (channel === 'v2') {
          versionCode = validateV2VersionCode(versionCodeRaw);
        } else {
          versionCode = versionCodeRaw
            ? Number(versionCodeRaw)
            : versionCodeFromVersionName(versionName);
          if (!Number.isFinite(versionCode) || versionCode < 1) {
            versionCode = versionCodeFromVersionName(versionName);
          }
        }
      } catch (e) {
        return reply.code(400).send({
          error: 'VALIDATION_ERROR',
          message: e.message?.replace(/^VALIDATION_ERROR:\s*/, '') || e.message,
        });
      }

      try {
        const manifest = await publishApkBuffer(fileBuffer, {
          versionCode,
          versionName,
          changelog,
        }, channel);
        const dto = await getStatusDto(publicBase(), channel);
        fastify.log.info(
          {
            channel,
            versionCode: manifest.versionCode,
            versionName: manifest.versionName,
            sizeBytes: manifest.sizeBytes,
            fileName,
            hasChangelog: Boolean(manifest.changelog),
          },
          'android apk published',
        );
        try {
          const mail = await notifyAndroidApkPublished(
            fastify.config.smtp,
            {
              versionCode: dto.versionCode,
              versionName: dto.versionName,
              apkUrl: dto.apkUrl,
              sizeBytes: dto.sizeBytes ?? dto.fileSizeBytes,
              changelog: dto.changelog || changelog || '',
            },
            fastify.log,
          );
          if (!mail?.success) {
            fastify.log.warn(
              { err: mail?.error },
              'android apk published email failed',
            );
          }
        } catch (mailErr) {
          fastify.log.warn(
            { err: mailErr?.message || mailErr },
            'android apk published email failed',
          );
        }
        return reply.send({ ok: true, ...dto });
      } catch (e) {
        const msg = e && e.message ? String(e.message) : 'publish failed';
        if (msg.startsWith('VALIDATION_ERROR')) {
          return reply.code(400).send({
            error: 'VALIDATION_ERROR',
            message: msg.replace(/^VALIDATION_ERROR:\s*/, ''),
          });
        }
        throw e;
      }
    },
  );
}

module.exports = async function androidApkRoutes(fastify) {
  registerChannelRoutes(fastify, {
    channel: 'v1',
    publicPrefix: '/app/android-apk',
    adminPrefix: '/admin/android-apk',
  });
  registerChannelRoutes(fastify, {
    channel: 'v2',
    publicPrefix: '/app/android-apk/v2',
    adminPrefix: '/admin/android-apk/v2',
  });
};
