const fs = require('fs/promises');
const { statfs } = require('fs/promises');
const path = require('path');
const { getAppSettings } = require('./appSettings');
const { pushCustomsRequestCreateTo1C } = require('./oneCCreateSync');
const { pushCustomsRequestUpdateTo1C } = require('./oneCUpdateSync');
const { purgeExpiredClosedRequests, DEFAULT_UPLOAD_ROOT } = require('./requestDeletion');
const { deleteExpiredArchiveZips } = require('./requestArchive');
const { CHAT_UPLOAD_ROOT } = require('./chatAttachmentStorage');
const { runStoreVersionScan } = require('./storeVersionScanner');
const { sendPlainEmail, escapeHtml } = require('./emailNotification');

const HOUR_MS = 60 * 60 * 1000;
const DAY_MS = 24 * HOUR_MS;
const { hoursSince } = require('../util/time');

async function fetchRetryableCreateRows(pool) {
  const [rows] = await pool.query(
    `SELECT id, one_c_create_last_attempt_at
     FROM customs_requests
     WHERE deleted_at IS NULL
       AND one_c_create_pending = 1
       AND status = 'new'
       AND (external_1c_id IS NULL OR external_1c_id = '')
       AND (
         one_c_create_last_attempt_at IS NULL
         OR one_c_create_last_attempt_at < DATE_SUB(NOW(3), INTERVAL 1 HOUR)
       )
     ORDER BY one_c_create_first_failed_at ASC
     LIMIT 20`,
  );
  return rows;
}

async function fetchRetryableUpdateRows(pool) {
  const [rows] = await pool.query(
    `SELECT id, one_c_update_last_attempt_at
     FROM customs_requests
     WHERE deleted_at IS NULL
       AND one_c_update_pending = 1
       AND external_1c_id IS NOT NULL
       AND external_1c_id != ''
       AND (
         one_c_update_last_attempt_at IS NULL
         OR one_c_update_last_attempt_at < DATE_SUB(NOW(3), INTERVAL 1 HOUR)
       )
     ORDER BY COALESCE(one_c_update_first_failed_at, one_c_update_last_attempt_at) ASC
     LIMIT 20`,
  );
  return rows;
}

async function runHourlyOneCRetry(fastify) {
  const createRows = await fetchRetryableCreateRows(fastify.pool);
  for (const row of createRows) {
    try {
      await pushCustomsRequestCreateTo1C(fastify, row.id);
    } catch (e) {
      fastify.log.error({ requestId: row.id, err: e.message }, 'hourly create retry failed');
    }
  }

  const updateRows = await fetchRetryableUpdateRows(fastify.pool);
  for (const row of updateRows) {
    try {
      await pushCustomsRequestUpdateTo1C(fastify, row.id, { resendAllClientFiles: true });
    } catch (e) {
      fastify.log.error({ requestId: row.id, err: e.message }, 'hourly update retry failed');
    }
  }

  let chatRetries = 0;
  try {
    const { retryFailedUserMessagesTo1C } = require('./oneCChatOut');
    const chatRes = await retryFailedUserMessagesTo1C(fastify);
    chatRetries = chatRes.retried;
    if (chatRes.delivered) {
      fastify.log.info(chatRes, 'hourly chat retry delivered');
    }
  } catch (e) {
    fastify.log.error({ err: e.message }, 'hourly chat retry failed');
  }

  return { createRetries: createRows.length, updateRetries: updateRows.length, chatRetries };
}

async function fetchStaleOutbound(pool) {
  const [rows] = await pool.query(
    `SELECT id, status, external_1c_id,
            one_c_create_pending, one_c_create_first_failed_at,
            one_c_update_pending, one_c_update_first_failed_at, one_c_update_last_attempt_at
     FROM customs_requests
     WHERE deleted_at IS NULL
       AND (
         (one_c_create_pending = 1 AND one_c_create_first_failed_at < DATE_SUB(NOW(3), INTERVAL 24 HOUR))
         OR (one_c_update_pending = 1 AND COALESCE(one_c_update_first_failed_at, one_c_update_last_attempt_at)
             < DATE_SUB(NOW(3), INTERVAL 24 HOUR))
       )
     ORDER BY id ASC
     LIMIT 100`,
  );
  return rows.map((r) => ({
    requestId: r.id,
    status: r.status,
    external1cId: r.external_1c_id,
    createPending: Number(r.one_c_create_pending) === 1,
    updatePending: Number(r.one_c_update_pending) === 1,
    createHours: hoursSince(r.one_c_create_first_failed_at),
    updateHours: hoursSince(r.one_c_update_first_failed_at || r.one_c_update_last_attempt_at),
  }));
}

async function runDailyOutboundAlert(fastify) {
  const stale = await fetchStaleOutbound(fastify.pool);
  if (!stale.length) {
    return { alerted: false, count: 0 };
  }

  const today = new Date().toISOString().slice(0, 10);
  const payload = { date: today, stale };

  try {
    await fastify.pool.query(
      `INSERT INTO one_c_outbound_daily_alerts (alert_date, payload_json)
       VALUES (?, ?)
       ON DUPLICATE KEY UPDATE payload_json = VALUES(payload_json)`,
      [today, JSON.stringify(payload)],
    );
  } catch (e) {
    if (e.code !== 'ER_NO_SUCH_TABLE') throw e;
  }

  await fastify.pool.query(
    `UPDATE app_settings SET one_c_outbound_alert_last_at = CURRENT_TIMESTAMP(3) WHERE id = 1`,
  );

  fastify.log.warn({ count: stale.length, stale }, 'ONE_C_OUTBOUND_STALE_24H');

  // Активный алерт письмом: пассивного блока в админке мало — туда никто не заходит.
  const alertTo = String(
    process.env.ONEC_ALERT_MAIL_TO || fastify.config?.smtp?.to || '',
  ).trim();
  if (alertTo) {
    const rowsHtml = stale
      .slice(0, 30)
      .map((s) => {
        const what = [
          s.createPending ? `create ${Math.round(s.createHours || 0)}ч` : '',
          s.updatePending ? `update ${Math.round(s.updateHours || 0)}ч` : '',
        ]
          .filter(Boolean)
          .join(', ');
        return `<tr><td>№${escapeHtml(String(s.requestId))}</td><td>${escapeHtml(what)}</td><td>${escapeHtml(s.status || '')}</td></tr>`;
      })
      .join('');
    await sendPlainEmail(
      fastify.config.smtp,
      {
        to: alertTo,
        subject: `Импорт Сервис: не уходит в 1С — ${stale.length} заявк(и) >24ч`,
        html:
          `<p>Файлы/заявки не доставляются в 1С больше суток. Сервер ретраит каждый час — скорее всего проблема на стороне 1С.</p>` +
          `<table cellpadding="6" cellspacing="0" border="1" style="border-collapse:collapse">` +
          `<tr><th>Заявка</th><th>Что висит</th><th>Статус</th></tr>${rowsHtml}</table>` +
          `<p>Логи: pm2 logs import-service, ошибка ONE_C_UPDATE/ONE_C_CREATE. Админка: раздел мониторинга исходящих.</p>`,
        text: `Не уходит в 1С больше суток: ${stale.length} заявк(и): ${stale.map((s) => '№' + s.requestId).join(', ')}`,
      },
      fastify.log,
    ).catch((e) => {
      fastify.log.warn({ err: e.message }, 'outbound alert email failed');
    });
  }
  return { alerted: true, count: stale.length, stale };
}

async function runDailyRetentionPurge(fastify) {
  const settings = await getAppSettings(fastify.pool);
  return purgeExpiredClosedRequests(
    fastify.pool,
    settings.retentionMonths,
    DEFAULT_UPLOAD_ROOT,
  );
}

async function runDailyStoreVersionScan(fastify) {
  try {
    const result = await runStoreVersionScan(fastify);
    fastify.log.info(
      { ok: result.ok, stores: (result.results || []).map((r) => r.store) },
      'daily store version scan',
    );
    return result;
  } catch (e) {
    fastify.log.error({ err: e.message }, 'daily store version scan failed');
    return { ok: false, error: e.message };
  }
}

async function runDailyClientErrorsPurge(fastify) {
  try {
    const { purgeOldClientErrors } = require('./clientErrorsRetention');
    const result = await purgeOldClientErrors(fastify.pool);
    if (result.deleted) {
      fastify.log.info(result, 'client errors retention purge');
    }
    try {
      const [r] = await fastify.pool.query(
        'DELETE FROM auth_attempts WHERE created_at < (NOW(3) - INTERVAL 30 DAY)',
      );
      if (r.affectedRows) {
        fastify.log.info({ deleted: r.affectedRows }, 'auth attempts retention purge');
      }
    } catch (e) {
      if (!e || e.code !== 'ER_NO_SUCH_TABLE') throw e;
    }
    return result;
  } catch (e) {
    if (e && e.code === 'ER_NO_SUCH_TABLE') {
      return { deleted: 0, skipped: true };
    }
    fastify.log.error({ err: e.message }, 'client errors purge failed');
    return { deleted: 0, error: e.message };
  }
}

async function dirSizeBytes(dirPath) {
  let total = 0;
  let entries;
  try {
    entries = await fs.readdir(dirPath, { withFileTypes: true });
  } catch (e) {
    if (e.code === 'ENOENT') return 0;
    throw e;
  }
  for (const ent of entries) {
    const full = path.join(dirPath, ent.name);
    if (ent.isDirectory()) {
      total += await dirSizeBytes(full);
    } else if (ent.isFile()) {
      const st = await fs.stat(full);
      total += st.size;
    }
  }
  return total;
}

async function getStorageStats(uploadRoot = DEFAULT_UPLOAD_ROOT) {
  const uploadsBytes = await dirSizeBytes(uploadRoot);
  const chatAttachmentsBytes = await dirSizeBytes(CHAT_UPLOAD_ROOT);
  const dataBytes = uploadsBytes + chatAttachmentsBytes;

  let diskTotal = null;
  let diskFree = null;
  try {
    const st = await statfs(path.dirname(uploadRoot));
    diskTotal = Number(st.bsize) * Number(st.blocks);
    diskFree = Number(st.bsize) * Number(st.bavail);
  } catch {
    // statfs недоступен — только uploads
  }

  const diskLow = diskFree != null && (
    diskFree < 5 * 1024 * 1024 * 1024
    || (diskTotal != null && diskFree / diskTotal < 0.15)
  );

  return {
    uploadsBytes,
    chatAttachmentsBytes,
    dataBytes,
    uploadsPath: uploadRoot,
    chatAttachmentsPath: CHAT_UPLOAD_ROOT,
    diskTotalBytes: diskTotal,
    diskFreeBytes: diskFree,
    diskUsedBytes: diskTotal != null && diskFree != null ? diskTotal - diskFree : null,
    diskLow: Boolean(diskLow),
  };
}

function startBackgroundJobs(fastify) {
  const runHourly = async () => {
    try {
      const r = await runHourlyOneCRetry(fastify);
      if (r.createRetries || r.updateRetries) {
        fastify.log.info(r, 'hourly 1C retry tick');
      }
      const zipPurge = await deleteExpiredArchiveZips(fastify.pool);
      if (zipPurge.deleted) {
        fastify.log.info(zipPurge, 'expired archive zips removed');
      }
    } catch (e) {
      fastify.log.error({ err: e.message }, 'hourly 1C retry job failed');
    }
  };

  const runDaily = async () => {
    try {
      await runDailyOutboundAlert(fastify);
      const purge = await runDailyRetentionPurge(fastify);
      if (purge.deleted) {
        fastify.log.info(purge, 'retention purge');
      }
      await runDailyStoreVersionScan(fastify);
      await runDailyClientErrorsPurge(fastify);
    } catch (e) {
      fastify.log.error({ err: e.message }, 'daily background job failed');
    }
  };

  setTimeout(runHourly, 30_000);
  setInterval(runHourly, HOUR_MS);

  const msUntilMidnight = () => {
    const now = new Date();
    const next = new Date(now);
    next.setHours(24, 5, 0, 0);
    return next.getTime() - now.getTime();
  };
  setTimeout(() => {
    runDaily();
    setInterval(runDaily, DAY_MS);
  }, msUntilMidnight());

  fastify.log.info(
    'background jobs: hourly 1C retry, daily retention + outbound alert + store versions + client errors',
  );
}

module.exports = {
  startBackgroundJobs,
  runHourlyOneCRetry,
  runDailyOutboundAlert,
  runDailyRetentionPurge,
  runDailyStoreVersionScan,
  runDailyClientErrorsPurge,
  getStorageStats,
  fetchStaleOutbound,
};
