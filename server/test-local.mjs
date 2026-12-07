// 本地冒烟测试：不连 Cloudflare，用内存 DB 模拟 D1，验证签名与两个接口
// 用法：node test-local.mjs
import worker from './worker.js';

const SECRET = 'test-secret';

// --- 极简 D1 模拟 ---
class FakeStatement {
  constructor(db, sql, args = []) { this.db = db; this.sql = sql; this.args = args; }
  bind(...args) { return new FakeStatement(this.db, this.sql, args); }
  async first() {
    const key = this.sql;
    if (key.includes('FROM remote_config')) return this.db.remoteConfig;
    if (key.includes('FROM vault_escrow')) return this.db.vault.get(this.args[0]) || null;
    return null;
  }
  async all() {
    if (this.sql.includes('FROM vault_escrow')) {
      return { results: [...this.db.vault.values()] };
    }
    return { results: [] };
  }
  async run() {
    if (this.sql.includes('INSERT INTO vault_escrow')) {
      const [device, verifier, salt, iterations, wrapped, rsalt, rwrapped, createdAt] = this.args;
      this.db.vault.set(device, {
        device, verifier, salt, iterations, wrapped,
        recovery_salt: rsalt, recovery_wrapped: rwrapped,
        created_at: createdAt, updated_at: Math.floor(Date.now() / 1000),
      });
    }
    if (this.sql.includes('CREATE TABLE')) { /* noop */ }
    return { success: true };
  }
}
class FakeDB {
  constructor() { this.vault = new Map(); this.remoteConfig = null; }
  prepare(sql) { return new FakeStatement(this, sql); }
}

const env = { KAMI_APP_SECRET: SECRET, DB: new FakeDB() };

const enc = new TextEncoder();
const hex = (buf) => [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, '0')).join('');
async function sign(device, ts, nonce, bodyBytes) {
  const key = await crypto.subtle.importKey('raw', enc.encode(SECRET), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const bodyHash = hex(await crypto.subtle.digest('SHA-256', bodyBytes));
  const msg = `vault|${device}|${ts}|${nonce}|${bodyHash}`;
  return hex(await crypto.subtle.sign('HMAC', key, enc.encode(msg)));
}

const payload = {
  device: 'device-abc',
  verifier: 'verifier-xyz',
  salt: 'c2FsdA==',
  iterations: 210000,
  wrapped: 'd3JhcHBlZA==',
  recoverySalt: 'cnNhbHQ=',
  recoveryWrapped: 'cndyYXBwZWQ=',
  createdAt: 1765000000,
};
const bodyBytes = enc.encode(JSON.stringify(payload));

let pass = 0, fail = 0;
function check(name, cond) {
  console.log((cond ? '  ok   ' : '  FAIL ') + name);
  cond ? pass++ : fail++;
}

// 1) 错签名
{
  const ts = Math.floor(Date.now() / 1000);
  const res = await worker.fetch(new Request('https://x/vault/escrow', {
    method: 'POST',
    headers: { 'X-Device': payload.device, 'X-Ts': String(ts), 'X-Nonce': 'n1', 'X-Sig': 'deadbeef', 'content-type': 'application/json' },
    body: JSON.stringify(payload),
  }), env);
  check('错误签名被拒 (401)', res.status === 401);
}

// 2) 正确签名上传
const ts = Math.floor(Date.now() / 1000);
const nonce = 'n2';
const sig = await sign(payload.device, ts, nonce, bodyBytes);
{
  const res = await worker.fetch(new Request('https://x/vault/escrow', {
    method: 'POST',
    headers: { 'X-Device': payload.device, 'X-Ts': String(ts), 'X-Nonce': nonce, 'X-Sig': sig, 'content-type': 'application/json' },
    body: bodyBytes,
  }), env);
  const data = await res.json();
  check('正确签名上传成功', res.status === 200 && data.ok === true);
}

// 3) 设备码与签名不一致
{
  const other = 'device-other';
  const s2 = await sign(other, ts, 'n3', bodyBytes);
  const res = await worker.fetch(new Request('https://x/vault/escrow', {
    method: 'POST',
    headers: { 'X-Device': other, 'X-Ts': String(ts), 'X-Nonce': 'n3', 'X-Sig': s2, 'content-type': 'application/json' },
    body: bodyBytes,
  }), env);
  check('设备码不匹配被拒 (403)', res.status === 403);
}

// 4) 拉回
{
  const s3 = await sign(payload.device, ts, 'n4', new Uint8Array(0));
  const res = await worker.fetch(new Request(`https://x/vault/escrow?device=${payload.device}`, {
    headers: { 'X-Device': payload.device, 'X-Ts': String(ts), 'X-Nonce': 'n4', 'X-Sig': s3 },
  }), env);
  const data = await res.json();
  check('拉回恢复包字段完整', res.status === 200 && data.recoveryWrapped === payload.recoveryWrapped && data.iterations === 210000);
}

// 5) /config 未配置
{
  const res = await worker.fetch(new Request('https://x/config'), { ...env, REMOTE_CONFIG_ENVELOPE: '' });
  check('未配置 config 返回 404', res.status === 404);
}

// 6) /config 有信封
{
  const envelope = JSON.stringify({ p: 'e30=', s: 'AAAA' });
  const res = await worker.fetch(new Request('https://x/config'), { ...env, REMOTE_CONFIG_ENVELOPE: envelope });
  const text = await res.text();
  check('config 原样返回信封', res.status === 200 && text === envelope);
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
