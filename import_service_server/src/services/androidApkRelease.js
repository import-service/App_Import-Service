const crypto = require('crypto');
const fs = require('fs');
const fsp = require('fs/promises');
const path = require('path');
const ApkReader = require('@devicefarmer/adbkit-apkreader');

const APK_DIR = path.join(process.cwd(), 'uploads', 'app-releases');
const APK_FILE_NAME = 'import-service-latest.apk';
const MANIFEST_FILE_NAME = 'manifest.json';
const HISTORY_FILE_NAME = 'release-history.json';
const APK_PATH = path.join(APK_DIR, APK_FILE_NAME);
const MANIFEST_PATH = path.join(APK_DIR, MANIFEST_FILE_NAME);
const HISTORY_PATH = path.join(APK_DIR, HISTORY_FILE_NAME);
const HISTORY_MAX = 40;

/** Макс. размер APK при загрузке (админ / скрипт). */
const LIMIT_APK_BYTES = 200 * 1024 * 1024;

function apkPath() {
  return APK_PATH;
}

function manifestPath() {
  return MANIFEST_PATH;
}

async function ensureDir() {
  await fsp.mkdir(APK_DIR, { recursive: true });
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
function buildPublicDto(manifest, publicBaseUrl) {
  const base = String(publicBaseUrl || '')
    .trim()
    .replace(/\/$/, '');
  const apkUrl = base
    ? `${base}/api/app/android-apk/download`
    : '/api/app/android-apk/download';
  const changelog = String(manifest.changelog || '').trim();
  return {
    available: true,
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

async function readHistory() {
  if (!(await fileExists(HISTORY_PATH))) return [];
  try {
    const raw = await fsp.readFile(HISTORY_PATH, 'utf8');
    const json = JSON.parse(raw);
    return Array.isArray(json) ? json : [];
  } catch {
    return [];
  }
}

async function appendHistory(entry) {
  const prev = await readHistory();
  const filtered = prev.filter(
    (e) => Number(e?.versionCode) !== Number(entry.versionCode),
  );
  const next = [entry, ...filtered].slice(0, HISTORY_MAX);
  await fsp.writeFile(HISTORY_PATH, `${JSON.stringify(next, null, 2)}\n`, 'utf8');
  return next;
}

async function readManifest() {
  if (!(await fileExists(MANIFEST_PATH)) || !(await fileExists(APK_PATH))) {
    return null;
  }
  try {
    const raw = await fsp.readFile(MANIFEST_PATH, 'utf8');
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
async function getStatusDto(publicBaseUrl) {
  const manifest = await readManifest();
  if (!manifest) {
    return { available: false, history: await readHistory() };
  }
  const dto = buildPublicDto(manifest, publicBaseUrl);
  try {
    const st = await fsp.stat(APK_PATH);
    dto.fileSizeBytes = st.size;
    dto.sizeMatches = st.size === Number(manifest.sizeBytes || 0);
  } catch {
    dto.fileSizeBytes = 0;
    dto.sizeMatches = false;
  }
  dto.history = await readHistory();
  return dto;
}

/**
 * Полная проверка: размер на диске, ZIP magic, sha256 vs манифест.
 * @returns {Promise<object>}
 */
async function verifyApkIntegrity(publicBaseUrl) {
  const manifest = await readManifest();
  if (!manifest || !(await fileExists(APK_PATH))) {
    return { ok: false, available: false };
  }
  const st = await fsp.stat(APK_PATH);
  const fd = await fsp.open(APK_PATH, 'r');
  let zipMagicOk = false;
  try {
    const buf = Buffer.alloc(2);
    const { bytesRead } = await fd.read(buf, 0, 2, 0);
    zipMagicOk = bytesRead === 2 && buf[0] === 0x50 && buf[1] === 0x4b;
  } finally {
    await fd.close();
  }
  const fileSha = await sha256OfFile(APK_PATH);
  const manifestSize = Number(manifest.sizeBytes) || 0;
  const manifestSha = String(manifest.sha256 || '').toLowerCase();
  const sizeMatches = st.size === manifestSize;
  const shaMatches = fileSha === manifestSha;
  return {
    ok: sizeMatches && shaMatches && zipMagicOk,
    available: true,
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
    apkUrl: buildPublicDto(manifest, publicBaseUrl).apkUrl,
  };
}

/**
 * Сохранить APK (перезапись) + манифест.
 * @param {Buffer} buffer
 * @param {{ versionName: string, versionCode?: number, changelog?: string }} meta
 */
async function publishApkBuffer(buffer, meta) {
  const versionName = String(meta.versionName || '').trim();
  if (!versionName) {
    throw new Error('VALIDATION_ERROR: версия обязательна (например 1.0.53)');
  }
  let versionCode = Number(meta.versionCode);
  if (!Number.isFinite(versionCode) || versionCode < 1) {
    versionCode = versionCodeFromVersionName(versionName);
  } else {
    // Сверка: build должен совпадать с хвостом versionName.
    const expected = versionCodeFromVersionName(versionName);
    if (expected !== versionCode) {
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

  await ensureDir();
  const tmpPath = `${APK_PATH}.tmp`;
  await fsp.writeFile(tmpPath, buffer);
  try {
    await assertApkBinaryMatches(tmpPath, versionCode, versionName);
  } catch (e) {
    await fsp.unlink(tmpPath).catch(() => {});
    throw e;
  }
  await fsp.rename(tmpPath, APK_PATH);

  const sha256 = sha256OfBuffer(buffer);
  const manifest = {
    versionCode,
    versionName,
    sha256,
    sizeBytes: buffer.length,
    updatedAt: new Date().toISOString(),
    fileName: APK_FILE_NAME,
    changelog: changelog || undefined,
  };
  await fsp.writeFile(MANIFEST_PATH, `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
  await appendHistory({
    versionCode,
    versionName,
    changelog: changelog || null,
    sizeBytes: buffer.length,
    sha256,
    updatedAt: manifest.updatedAt,
  });
  return manifest;
}

/**
 * Опубликовать уже лежащий на диске файл (после scp).
 * @param {string} sourcePath
 * @param {{ versionCode: number, versionName?: string, changelog?: string }} meta
 */
async function publishApkFromPath(sourcePath, meta) {
  const versionCode = Number(meta.versionCode);
  if (!Number.isFinite(versionCode) || versionCode < 1) {
    throw new Error('VALIDATION_ERROR: versionCode обязателен (целое ≥ 1)');
  }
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
  const versionNameEarly = String(meta.versionName || '').trim() || null;
  await assertApkBinaryMatches(sourcePath, versionCode, versionNameEarly);

  await ensureDir();
  const absSource = path.resolve(sourcePath);
  if (absSource !== path.resolve(APK_PATH)) {
    await fsp.copyFile(absSource, APK_PATH);
  }

  const sha256 = await sha256OfFile(APK_PATH);
  const versionName = String(meta.versionName || '').trim() || null;
  const manifest = {
    versionCode,
    versionName,
    sha256,
    sizeBytes: st.size,
    updatedAt: new Date().toISOString(),
    fileName: APK_FILE_NAME,
    changelog: changelog || undefined,
  };
  await fsp.writeFile(MANIFEST_PATH, `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
  await appendHistory({
    versionCode,
    versionName,
    changelog: changelog || null,
    sizeBytes: st.size,
    sha256,
    updatedAt: manifest.updatedAt,
  });
  return manifest;
}

module.exports = {
  LIMIT_APK_BYTES,
  APK_FILE_NAME,
  apkPath,
  manifestPath,
  ensureDir,
  getStatusDto,
  verifyApkIntegrity,
  readManifest,
  publishApkBuffer,
  publishApkFromPath,
  fileExists,
  versionCodeFromVersionName,
};
