const crypto = require('crypto');
const fs = require('fs');
const fsp = require('fs/promises');
const path = require('path');
const ApkReader = require('@devicefarmer/adbkit-apkreader');

const APK_FILE_NAME = 'import-service-latest.apk';
const MANIFEST_FILE_NAME = 'manifest.json';
const HISTORY_FILE_NAME = 'release-history.json';
const CHANNELS = {
  v1: {
    dir: path.join(process.cwd(), 'uploads', 'app-releases'),
    fileName: APK_FILE_NAME,
    downloadPath: '/api/app/android-apk/download',
  },
  v2: {
    dir: path.join(process.cwd(), 'uploads', 'app-releases-v2'),
    fileName: 'import-service-v2-latest.apk',
    downloadPath: '/api/app/android-apk/v2/download',
  },
};
const HISTORY_MAX = 40;

/** Макс. размер APK при загрузке (админ / скрипт). */
const LIMIT_APK_BYTES = 200 * 1024 * 1024;

function normalizeChannel(channel) {
  if (channel == null || channel === '' || channel === 'v1') return 'v1';
  if (channel === 'v2') return 'v2';
  throw new Error('VALIDATION_ERROR: неизвестный канал APK (ожидается v1 или v2)');
}

function apkPath(channel = 'v1') {
  const { dir, fileName } = CHANNELS[normalizeChannel(channel)];
  return path.join(dir, fileName);
}

function apkFileName(channel = 'v1') {
  return CHANNELS[normalizeChannel(channel)].fileName;
}

function manifestPath(channel = 'v1') {
  return path.join(CHANNELS[normalizeChannel(channel)].dir, MANIFEST_FILE_NAME);
}

function historyPath(channel) {
  return path.join(CHANNELS[normalizeChannel(channel)].dir, HISTORY_FILE_NAME);
}

async function ensureDir(channel = 'v1') {
  await fsp.mkdir(CHANNELS[normalizeChannel(channel)].dir, { recursive: true });
}

async function fileExists(p) {
  try {
    await fsp.access(p, fs.constants.F_OK);
    return true;
  } catch {
    return false;
  }
}

function sha256OfBuffer(buf) {
  return crypto.createHash('sha256').update(buf).digest('hex');
}

/**
 * Читает versionCode/versionName из бинарного манифеста самого APK и сверяет
 * с заявленными при публикации. Защита от рассинхрона «метаданные новые,
 * бинарник старый» — инцидент 1.0.66 поверх файла 1.0.39 (25.12.2026).
 */
async function assertApkBinaryMatches(filePath, versionCode, versionName) {
  let binary;
  try {
    const reader = await ApkReader.open(filePath);
    binary = await reader.readManifest();
  } catch (e) {
    throw new Error(
      `VALIDATION_ERROR: не удалось прочитать манифест внутри APK: ${e.message}`,
    );
  }
  const binCode = Number(binary.versionCode);
  if (binCode !== versionCode) {
    throw new Error(
      `VALIDATION_ERROR: внутри APK versionCode=${binCode} (versionName=${binary.versionName}), ` +
        `а публикуется ${versionCode} — файл не соответствует версии, публикация отменена`,
    );
  }
  const name = String(versionName || '').trim();
  if (name && binary.versionName && String(binary.versionName) !== name) {
    throw new Error(
      `VALIDATION_ERROR: внутри APK versionName=${binary.versionName}, ` +
        `а публикуется ${name} — публикация отменена`,
    );
  }
}

/**
 * Build number из versionName: «1.0.53» → 53 (последний сегмент).
 * @param {string} versionName
 * @returns {number}
 */
function versionCodeFromVersionName(versionName) {
  const name = String(versionName || '').trim();
  if (!/^\d+\.\d+\.\d+$/.test(name)) {
    throw new Error(
      'VALIDATION_ERROR: версия должна быть вида X.Y.Z (например 1.0.53)',
    );
  }
  const parts = name.split('.');
  const code = Number(parts[parts.length - 1]);
  if (!Number.isFinite(code) || code < 1) {
    throw new Error('VALIDATION_ERROR: не удалось получить build из версии');
  }
  return code;
}

function validateV2VersionCode(value) {
  const code = typeof value === 'number' || (typeof value === 'string' && /^\d+$/.test(value.trim()))
    ? Number(value)
    : NaN;
  if (!Number.isSafeInteger(code) || code < 1) {
    throw new Error('VALIDATION_ERROR: versionCode (build) обязателен для v2, например 200');
  }
  return code;
}

function validateV2VersionName(versionName) {
  if (!/^\d+\.\d+\.\d+$/.test(versionName)) {
    throw new Error('VALIDATION_ERROR: версия должна быть вида X.Y.Z (например 2.0.0)');
  }
}

async function sha256OfFile(filePath) {
  return new Promise((resolve, reject) => {
    const hash = crypto.createHash('sha256');
    const stream = fs.createReadStream(filePath);
    stream.on('data', (chunk) => hash.update(chunk));
    stream.on('error', reject);
    stream.on('end', () => resolve(hash.digest('hex')));
  });
}

/**
 * @param {{ versionCode: number, versionName?: string, publicBaseUrl?: string }} opts
 */
function buildPublicDto(manifest, publicBaseUrl, channel) {
  const base = String(publicBaseUrl || '')
    .trim()
    .replace(/\/$/, '');
  const apkUrl = `${base}${CHANNELS[channel].downloadPath}`;
  const changelog = String(manifest.changelog || '').trim();
  return {
    available: true,
    channel,
    versionCode: Number(manifest.versionCode) || 0,
    versionName: manifest.versionName ? String(manifest.versionName) : null,
    sha256: String(manifest.sha256 || ''),
    sizeBytes: Number(manifest.sizeBytes) || 0,
    updatedAt: manifest.updatedAt || null,
    changelog: changelog || null,
    apkUrl,
  };
}

function normalizeChangelog(raw) {
  const text = String(raw || '').trim();
  if (!text) return '';
  if (text.length > 4000) {
    throw new Error('VALIDATION_ERROR: changelog длиннее 4000 символов');
  }
  return text;
}

async function readHistory(channel = 'v1') {
  const historyFile = historyPath(channel);
  if (!(await fileExists(historyFile))) return [];
  try {
    const raw = await fsp.readFile(historyFile, 'utf8');
    const json = JSON.parse(raw);
    return Array.isArray(json) ? json : [];
  } catch {
    return [];
  }
}

async function appendHistory(entry, channel) {
  const prev = await readHistory(channel);
  const filtered = prev.filter(
    (e) => Number(e?.versionCode) !== Number(entry.versionCode),
  );
  const next = [entry, ...filtered].slice(0, HISTORY_MAX);
  await fsp.writeFile(historyPath(channel), `${JSON.stringify(next, null, 2)}\n`, 'utf8');
  return next;
}

async function readManifest(channel = 'v1') {
  const manifestFile = manifestPath(channel);
  if (!(await fileExists(manifestFile)) || !(await fileExists(apkPath(channel)))) {
    return null;
  }
  try {
    const raw = await fsp.readFile(manifestFile, 'utf8');
    const json = JSON.parse(raw);
    if (!json || typeof json !== 'object') return null;
    const versionCode = Number(json.versionCode);
    if (!Number.isFinite(versionCode) || versionCode < 1) return null;
    return json;
  } catch {
    return null;
  }
}

/**
 * Публичный / admin status.
 * @returns {Promise<{ available: false } | object>}
 */
async function getStatusDto(publicBaseUrl, channel = 'v1') {
  channel = normalizeChannel(channel);
  const manifest = await readManifest(channel);
  if (!manifest) {
    return { available: false, channel, history: await readHistory(channel) };
  }
  const dto = buildPublicDto(manifest, publicBaseUrl, channel);
  try {
    const st = await fsp.stat(apkPath(channel));
    dto.fileSizeBytes = st.size;
    dto.sizeMatches = st.size === Number(manifest.sizeBytes || 0);
  } catch {
    dto.fileSizeBytes = 0;
    dto.sizeMatches = false;
  }
  dto.history = await readHistory(channel);
  return dto;
}

/**
 * Полная проверка: размер на диске, ZIP magic, sha256 vs манифест.
 * @returns {Promise<object>}
 */
async function verifyApkIntegrity(publicBaseUrl, channel = 'v1') {
  channel = normalizeChannel(channel);
  const manifest = await readManifest(channel);
  const file = apkPath(channel);
  if (!manifest || !(await fileExists(file))) {
    return { ok: false, available: false, channel };
  }
  const st = await fsp.stat(file);
  const fd = await fsp.open(file, 'r');
  let zipMagicOk = false;
  try {
    const buf = Buffer.alloc(2);
    const { bytesRead } = await fd.read(buf, 0, 2, 0);
    zipMagicOk = bytesRead === 2 && buf[0] === 0x50 && buf[1] === 0x4b;
  } finally {
    await fd.close();
  }
  const fileSha = await sha256OfFile(file);
  const manifestSize = Number(manifest.sizeBytes) || 0;
  const manifestSha = String(manifest.sha256 || '').toLowerCase();
  const sizeMatches = st.size === manifestSize;
  const shaMatches = fileSha === manifestSha;
  return {
    ok: sizeMatches && shaMatches && zipMagicOk,
    available: true,
    channel,
    versionCode: Number(manifest.versionCode) || 0,
    versionName: manifest.versionName ? String(manifest.versionName) : null,
    sizeBytes: st.size,
    manifestSizeBytes: manifestSize,
    sizeMatches,
    sha256: fileSha,
    manifestSha256: manifestSha,
    shaMatches,
    zipMagicOk,
    updatedAt: manifest.updatedAt || null,
    apkUrl: buildPublicDto(manifest, publicBaseUrl, channel).apkUrl,
  };
}

/**
 * Сохранить APK (перезапись) + манифест.
 * @param {Buffer} buffer
 * @param {{ versionName: string, versionCode?: number, changelog?: string }} meta
 */
async function publishApkBuffer(buffer, meta, channel = 'v1') {
  channel = normalizeChannel(channel);
  const versionName = String(meta.versionName || '').trim();
  let versionCode;
  if (channel === 'v2') {
    validateV2VersionName(versionName);
    versionCode = validateV2VersionCode(meta.versionCode);
  } else {
    if (!versionName) {
      throw new Error('VALIDATION_ERROR: версия обязательна (например 1.0.53)');
    }
    const expected = versionCodeFromVersionName(versionName);
    versionCode = Number(meta.versionCode);
    if (!Number.isFinite(versionCode) || versionCode < 1) {
      versionCode = expected;
    } else if (expected !== versionCode) {
      throw new Error(
        `VALIDATION_ERROR: build ${versionCode} не совпадает с версией ${versionName} (ожидался ${expected})`,
      );
    }
  }
  if (!Buffer.isBuffer(buffer) || buffer.length < 1) {
    throw new Error('VALIDATION_ERROR: пустой APK');
  }
  if (buffer.length > LIMIT_APK_BYTES) {
    throw new Error(
      `VALIDATION_ERROR: APK больше ${Math.round(LIMIT_APK_BYTES / (1024 * 1024))} МБ`,
    );
  }
  // ZIP/APK magic
  if (buffer[0] !== 0x50 || buffer[1] !== 0x4b) {
    throw new Error('VALIDATION_ERROR: ожидается APK (ZIP)');
  }

  const changelog = normalizeChangelog(meta.changelog);

  await ensureDir(channel);
  const destination = apkPath(channel);
  const tmpPath = `${destination}.tmp`;
  await fsp.writeFile(tmpPath, buffer);
  try {
    await assertApkBinaryMatches(tmpPath, versionCode, versionName);
  } catch (e) {
    await fsp.unlink(tmpPath).catch(() => {});
    throw e;
  }
  await fsp.rename(tmpPath, destination);

  const sha256 = sha256OfBuffer(buffer);
  const manifest = {
    versionCode,
    versionName,
    sha256,
    sizeBytes: buffer.length,
    updatedAt: new Date().toISOString(),
    fileName: apkFileName(channel),
    changelog: changelog || undefined,
  };
  await fsp.writeFile(manifestPath(channel), `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
  await appendHistory({
    versionCode,
    versionName,
    changelog: changelog || null,
    sizeBytes: buffer.length,
    sha256,
    updatedAt: manifest.updatedAt,
  }, channel);
  return manifest;
}

/**
 * Опубликовать уже лежащий на диске файл (после scp).
 * @param {string} sourcePath
 * @param {{ versionCode: number, versionName?: string, changelog?: string }} meta
 */
async function publishApkFromPath(sourcePath, meta, channel = 'v1') {
  channel = normalizeChannel(channel);
  const versionCode = channel === 'v2'
    ? validateV2VersionCode(meta.versionCode)
    : Number(meta.versionCode);
  if (!Number.isFinite(versionCode) || versionCode < 1) {
    throw new Error('VALIDATION_ERROR: versionCode обязателен (целое ≥ 1)');
  }
  const versionName = String(meta.versionName || '').trim() || null;
  if (channel === 'v2') validateV2VersionName(versionName);
  const st = await fsp.stat(sourcePath);
  if (!st.isFile() || st.size < 1) {
    throw new Error('VALIDATION_ERROR: файл APK не найден');
  }
  if (st.size > LIMIT_APK_BYTES) {
    throw new Error(
      `VALIDATION_ERROR: APK больше ${Math.round(LIMIT_APK_BYTES / (1024 * 1024))} МБ`,
    );
  }

  const changelog = normalizeChangelog(meta.changelog);
  await assertApkBinaryMatches(sourcePath, versionCode, versionName);

  await ensureDir(channel);
  const destination = apkPath(channel);
  const absSource = path.resolve(sourcePath);
  if (absSource !== path.resolve(destination)) {
    await fsp.copyFile(absSource, destination);
  }

  const sha256 = await sha256OfFile(destination);
  const manifest = {
    versionCode,
    versionName,
    sha256,
    sizeBytes: st.size,
    updatedAt: new Date().toISOString(),
    fileName: apkFileName(channel),
    changelog: changelog || undefined,
  };
  await fsp.writeFile(manifestPath(channel), `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
  await appendHistory({
    versionCode,
    versionName,
    changelog: changelog || null,
    sizeBytes: st.size,
    sha256,
    updatedAt: manifest.updatedAt,
  }, channel);
  return manifest;
}

module.exports = {
  LIMIT_APK_BYTES,
  APK_FILE_NAME,
  normalizeChannel,
  apkPath,
  apkFileName,
  manifestPath,
  ensureDir,
  getStatusDto,
  verifyApkIntegrity,
  readManifest,
  readHistory,
  publishApkBuffer,
  publishApkFromPath,
  fileExists,
  versionCodeFromVersionName,
  validateV2VersionCode,
};
