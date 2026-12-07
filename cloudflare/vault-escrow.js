// 隐私空间恢复包接口（放到现有卡密 Worker 里）
//
// 接入：
//   1) 在 worker 的 fetch 里加一行：
//        if (url.pathname === '/vault/escrow') return handleVaultEscrow(request, env, url);
//   2) D1 建表：见文件末尾 SQL（wrangler d1 execute 或控制台执行一次）
//   3) 环境变量沿用现有 KAMI_APP_SECRET，不用新增
//
// 鉴权与卡密接口一致：HMAC-SHA256(KAMI_APP_SECRET, "vault|device|ts|nonce|sha256hex(body)")
//   Header: X-Device / X-Ts / X-Nonce / X-Sig
//   只接受 5 分钟内的 ts，nonce 只做防重放日志（D1 里可选存）

const MAX_SKEW = 300;

async function hmacHexVault(secret, message) {
  const key = await crypto.subtle.importKey(
    'raw', new TextEncoder().encode(secret),
    { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(message));
  return [...new Uint8Array(sig)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

async function sha256HexVault(bytes) {
  const digest = await crypto.subtle.digest('SHA-256', bytes);
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

function timingSafeEqual(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

async function verifyVaultRequest(request, env, bodyBytes) {
  const device = request.headers.get('X-Device') || '';
  const ts = request.headers.get('X-Ts') || '';
  const nonce = request.headers.get('X-Nonce') || '';
  const sig = (request.headers.get('X-Sig') || '').toLowerCase();
  if (!device || !ts || !nonce || !sig) return false;

  const now = Math.floor(Date.now() / 1000);
  if (Math.abs(now - Number(ts)) > MAX_SKEW) return false;

  const bodyHash = await sha256HexVault(bodyBytes);
  const want = await hmacHexVault(env.KAMI_APP_SECRET, `vault|${device}|${ts}|${nonce}|${bodyHash}`);
  return timingSafeEqual(want, sig);
}

export async function handleVaultEscrow(request, env, url) {
  const cors = {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'Content-Type, X-Device, X-Ts, X-Nonce, X-Sig',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  };
  if (request.method === 'OPTIONS') return new Response(null, { headers: cors });

  const bodyBytes = request.method === 'POST' ? new Uint8Array(await request.arrayBuffer()) : new Uint8Array(0);
  if (!(await verifyVaultRequest(request, env, bodyBytes))) {
    return new Response(JSON.stringify({ error: 'bad signature' }), { status: 401, headers: cors });
  }

  const db = env.DB;

  // ── 上传 / 覆盖 ────────────────────────────────────────────
  if (request.method === 'POST') {
    let payload;
    try { payload = JSON.parse(new TextDecoder().decode(bodyBytes)); }
    catch { return new Response(JSON.stringify({ error: 'bad json' }), { status: 400, headers: cors }); }

    const need = ['device', 'verifier', 'salt', 'iterations', 'wrapped', 'recoverySalt', 'recoveryWrapped', 'createdAt'];
    for (const key of need) {
      if (payload[key] === undefined || payload[key] === null) {
        return new Response(JSON.stringify({ error: `missing ${key}` }), { status: 400, headers: cors });
      }
    }
    // 设备码必须与签名头一致：防止拿 A 的签名覆盖 B 的恢复包
    if (payload.device !== request.headers.get('X-Device')) {
      return new Response(JSON.stringify({ error: 'device mismatch' }), { status: 403, headers: cors });
    }
    // 长度上限，避免被塞垃圾
    for (const key of ['wrapped', 'recoveryWrapped', 'salt', 'recoverySalt']) {
      if (String(payload[key]).length > 512) {
        return new Response(JSON.stringify({ error: 'field too large' }), { status: 413, headers: cors });
      }
    }

    await db.prepare(
      `INSERT INTO vault_escrow (device, verifier, salt, iterations, wrapped, recovery_salt, recovery_wrapped, created_at, updated_at)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
       ON CONFLICT(device) DO UPDATE SET
         verifier=excluded.verifier, salt=excluded.salt, iterations=excluded.iterations,
         wrapped=excluded.wrapped, recovery_salt=excluded.recovery_salt,
         recovery_wrapped=excluded.recovery_wrapped, created_at=excluded.created_at,
         updated_at=excluded.updated_at`
    ).bind(
      payload.device, payload.verifier, payload.salt, Number(payload.iterations) || 0,
      payload.wrapped, payload.recoverySalt, payload.recoveryWrapped,
      Number(payload.createdAt) || 0, Math.floor(Date.now() / 1000)
    ).run();

    return new Response(JSON.stringify({ ok: true }), { headers: cors });
  }

  // ── 拉回 ───────────────────────────────────────────────────
  if (request.method === 'GET') {
    const device = url.searchParams.get('device') || '';
    if (!device) return new Response(JSON.stringify({ error: 'missing device' }), { status: 400, headers: cors });
    if (device !== request.headers.get('X-Device')) {
      return new Response(JSON.stringify({ error: 'device mismatch' }), { status: 403, headers: cors });
    }
    const row = await db.prepare(
      `SELECT device, verifier, salt, iterations, wrapped, recovery_salt, recovery_wrapped, created_at
       FROM vault_escrow WHERE device = ?1`
    ).bind(device).first();
    if (!row) return new Response(JSON.stringify({ error: 'not found' }), { status: 404, headers: cors });

    return new Response(JSON.stringify({
      device: row.device,
      verifier: row.verifier,
      salt: row.salt,
      iterations: row.iterations,
      wrapped: row.wrapped,
      recoverySalt: row.recovery_salt,
      recoveryWrapped: row.recovery_wrapped,
      createdAt: row.created_at,
    }), { headers: { ...cors, 'Content-Type': 'application/json' } });
  }

  return new Response(JSON.stringify({ error: 'method not allowed' }), { status: 405, headers: cors });
}

/* D1 建表 SQL：

CREATE TABLE IF NOT EXISTS vault_escrow (
  device           TEXT PRIMARY KEY,
  verifier         TEXT NOT NULL,
  salt             TEXT NOT NULL,
  iterations       INTEGER NOT NULL,
  wrapped          TEXT NOT NULL,
  recovery_salt    TEXT NOT NULL,
  recovery_wrapped TEXT NOT NULL,
  created_at       INTEGER NOT NULL,
  updated_at       INTEGER NOT NULL
);

*/
