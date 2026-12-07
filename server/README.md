# 云析 · 卡密后台（含隐私空间恢复包 + 云下发）

单文件 Worker：**卡密验证 + 管理后台 + 隐私空间恢复包 + 云下发配置**，粘进 Cloudflare 就能跑。

```
worker.js           48 KB，一个文件，无 npm 依赖
schema-extra.sql    新增两张表（不动原有 keys / devices / logs）
test-local.mjs      本地冒烟测试（内存 D1 模拟），node test-local.mjs
```

## 一、部署

1. 已有旧版的话，直接**把 worker.js 全选粘进 Cloudflare 控制台 → Save and Deploy**，覆盖旧代码。
   路由没变，旧客户端不受影响。
2. 建表（只做一次）：
   ```bash
   wrangler d1 execute <你的DB名> --remote --file=schema-extra.sql
   ```
   或控制台 D1 → Console 粘贴执行。
3. 环境变量沿用原来的：`KAMI_APP_SECRET` / `KAMI_CORE_KEY` / `ADMIN_USER` / `ADMIN_PASS`。
   云下发可选：`REMOTE_CONFIG_ENVELOPE`（不设也行，改用后台写入，见第四节）。

## 二、新增的接口

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/config` | 返回云下发签名信封 `{"p","s"}`，公开可读（内容自带签名，被改也验不过） |
| POST | `/vault/escrow` | 上传/覆盖本机恢复包 |
| GET | `/vault/escrow?device=…` | 重装/换机后拉回恢复包 |
| GET/POST | `/admin/api/config` | 管理后台读写信封（需要管理员 cookie） |
| GET | `/admin/api/vault` | 恢复包列表 |
| POST | `/admin/api/vault/delete` | 删除某设备的恢复包 |
| GET | `/admin/vault` | **独立后台页**：登录后看/删恢复包 |

`/vault/escrow` 的鉴权与卡密接口同一套密钥：

```
X-Device: 设备码
X-Ts:     unix 秒（±300s）
X-Nonce:  随机串
X-Sig:    hex(HMAC-SHA256(KAMI_APP_SECRET, "vault|device|ts|nonce|sha256hex(body)"))
```

设备码必须和 `X-Device` 一致，防止拿 A 的签名覆盖 B 的恢复包。

## 三、验证

```bash
node test-local.mjs
# ok  错误签名被拒 (401)
# ok  正确签名上传成功
# ok  设备码不匹配被拒 (403)
# ok  拉回恢复包字段完整
# ok  未配置 config 返回 404
# ok  config 原样返回信封
```

线上验证：

```bash
curl -s https://<你的域名>/config | head -c 200
curl -s https://<你的域名>/api/v1/ping
```

## 四、云下发怎么用

1. 本地生成密钥（只做一次，私钥**不要**进 Worker）：
   ```bash
   python3 Tools/remote_keys.py keygen     # → remote_keys.json + 公钥
   python3 Tools/remote_keys.py sign config.json   # → envelope.json
   ```
2. 公钥填进 App：`project.yml` → `RemoteConfigPubKey`（或 Info.plist 同名键）。
3. 信封上线，两种方式：
   - 控制台环境变量 `REMOTE_CONFIG_ENVELOPE`（适合不常改）；
   - 后台 POST `/admin/api/config`（`{"envelope":"…"}`，存 D1，随时改）。
4. App 侧：卡密通过后自动拉 `/config` → Ed25519 验签 → 应用 `hosts` / `flags` / `notice` / `minVersion`。

`config.json` 示例：

```json
{
  "schema": 1,
  "issuedAt": 1765000000,
  "ttl": 604800,
  "notice": "今晚 23:00 维护 10 分钟",
  "minVersion": "1.0.2",
  "updateURL": "https://example.com/yunx",
  "flags": {"vault": true},
  "hosts": [{"host": "drive-pc.quark.cn", "base": "https://edge.example.com/quark"}]
}
```

## 五、App 端要改的一处

`LicenseConfig.apiBase` 是 `SecureString` 加密串，换域名要重新生成：

```bash
python3 Tools/secure_strings.py "https://新域名"
# 把输出替换 YunX/Core/License/LicenseSDK.swift 里的 apiBase 字符串
```

注意 `apiBase` 同时被云下发和恢复包使用，所以它指向的是**这个 Worker 的域名**，不是网盘 CDN。

## 六、安全边界（别对外说错）

- 服务器存的是：盐、两段**包裹后的** masterKey、校验值、设备码。**没有密码、没有明文密钥、没有文件内容。**
- 包裹的 AAD 是设备码，所以**同一份恢复包换到别的设备也解不开**。
- 用户丢了密码又没有恢复码 → 谁也救不了，包括你自己。客服只能核对身份，不能还原数据。
- `/config` 公开可读没问题：篡改后签名对不上，客户端直接丢弃。
