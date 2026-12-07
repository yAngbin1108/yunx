-- 新增两张表（在现有卡密库上执行，不动原有 keys/devices/logs）
-- wrangler d1 execute <DB名> --remote --file=schema-extra.sql
-- 或在 Cloudflare 控制台 D1 → Console 里粘贴执行

CREATE TABLE IF NOT EXISTS vault_escrow (
  device           TEXT PRIMARY KEY,   -- 设备码 = SHA256(Keychain UUID|IDFV|机型|BundleID)
  verifier         TEXT NOT NULL,      -- SHA256(masterKey‖常量)，只用于身份核对
  salt             TEXT NOT NULL,      -- 密码盐（base64）
  iterations       INTEGER NOT NULL,   -- PBKDF2 轮数
  wrapped          TEXT NOT NULL,      -- 密码包裹后的 masterKey（AES-GCM，AAD=设备码）
  recovery_salt    TEXT NOT NULL,      -- 恢复码盐
  recovery_wrapped TEXT NOT NULL,      -- 恢复码包裹后的 masterKey
  created_at       INTEGER NOT NULL,
  updated_at       INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS remote_config (
  id         INTEGER PRIMARY KEY,      -- 固定 1
  envelope   TEXT NOT NULL,            -- {"p": base64(json), "s": base64(签名)}
  updated_at INTEGER NOT NULL
);
