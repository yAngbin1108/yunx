// ===== 卡密验证 Worker（单文件版，直接粘贴到 Cloudflare 控制台）=====
// 自动生成：来自 server-python/templates/admin.html，勿手改
const VAULT_HTML = `<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>隐私空间恢复包</title>
<style>
body{margin:0;font:14px/1.5 -apple-system,"PingFang SC",sans-serif;background:#0f1115;color:#e6e8ee}
input,button{font:inherit}
input{width:100%;padding:10px 12px;background:#0f1115;border:1px solid #2a2f3d;border-radius:8px;color:#e6e8ee;margin-bottom:12px}
button{padding:9px 16px;border:0;border-radius:8px;background:#3b82f6;color:#fff;cursor:pointer}
.ghost{background:#232733}.danger{background:#dc2626}
#login{max-width:360px;margin:12vh auto;padding:28px;background:#171a21;border-radius:14px;border:1px solid #232733}
main{max-width:1000px;margin:0 auto;padding:20px}
table{width:100%;border-collapse:collapse;font-size:13px}
th,td{padding:8px 6px;text-align:left;border-bottom:1px solid #232733}
th{color:#8b93a7;font-weight:500}
.mono{font-family:ui-monospace,Menlo,monospace;font-size:12px;color:#9aa4b8}
</style></head><body>
<div id="login"><h2>隐私空间恢复包</h2>
<input id="p" type="password" placeholder="管理员密码">
<button style="width:100%" onclick="login()">登录</button></div>
<main id="app" style="display:none">
  <h2>隐私空间恢复包</h2>
  <p class="mono">服务器只存包裹后的密钥与校验值；没有密码或恢复码，谁都无法解密。</p>
  <p><button class="ghost" onclick="load()">刷新</button></p>
  <table><thead><tr><th>设备码</th><th>校验值</th><th>迭代</th><th>体积</th><th>创建</th><th>更新</th><th></th></tr></thead>
  <tbody id="rows"></tbody></table>
</main>
<script>
var $=function(id){return document.getElementById(id)};
function fmt(t){return t?new Date(t*1000).toLocaleString('zh-CN',{hour12:false}):'-'}
function login(){
  fetch('/admin/api/login',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({username:'admin',password:$('p').value})})
   .then(function(r){return r.json()}).then(function(d){
     if(!d.ok) return alert(d.msg||'登录失败');
     $('login').style.display='none'; $('app').style.display='block'; load();
   });
}
function load(){
  fetch('/admin/api/vault').then(function(r){return r.json()}).then(function(d){
    if(!d.ok) return;
    $('rows').innerHTML=d.items.map(function(r){
      return '<tr><td class="mono">'+r.device.slice(0,16)+'…</td>'
        +'<td class="mono">'+(r.verifier||'').slice(0,12)+'…</td>'
        +'<td>'+r.iterations+'</td><td>'+r.wlen+' B</td>'
        +'<td class="mono">'+fmt(r.created_at)+'</td>'
        +'<td class="mono">'+fmt(r.updated_at)+'</td>'
        +'<td><button class="danger" data-d="'+r.device+'">删除</button></td></tr>';
    }).join('');
    Array.prototype.forEach.call(document.querySelectorAll('button[data-d]'), function(b){
      b.onclick=function(){ del(b.getAttribute('data-d')); };
    });
  });
}
function del(device){
  if(!confirm('删除后该设备将无法从服务器拉回恢复包，确定？')) return;
  fetch('/admin/api/vault/delete',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({device:device})})
   .then(function(){load()});
}
</script></body></html>`;

export const ADMIN_HTML = "<!DOCTYPE html>\n<html lang=\"zh-CN\">\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n<title>卡密后台</title>\n<style>\n*{box-sizing:border-box}\nbody{margin:0;font:14px/1.5 -apple-system,\"PingFang SC\",sans-serif;background:#0f1115;color:#e6e8ee}\na{color:#6ea8ff}\n.hidden{display:none!important}\n#login{max-width:360px;margin:12vh auto;padding:28px;background:#171a21;border-radius:14px;border:1px solid #232733}\nh1{font-size:20px;margin:0 0 18px}\ninput,select,button,textarea{font:inherit}\ninput,select,textarea{width:100%;padding:10px 12px;background:#0f1115;border:1px solid #2a2f3d;border-radius:8px;color:#e6e8ee;margin-bottom:12px}\nbutton{padding:9px 16px;border:0;border-radius:8px;background:#3b82f6;color:#fff;cursor:pointer}\nbutton.ghost{background:#232733}\nbutton.danger{background:#dc2626}\nbutton.sm{padding:4px 9px;font-size:12px;border-radius:6px}\nheader{display:flex;align-items:center;gap:16px;padding:12px 20px;background:#171a21;border-bottom:1px solid #232733;position:sticky;top:0;z-index:5}\nheader b{font-size:16px}\nmain{max-width:1280px;margin:0 auto;padding:20px}\n.cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:12px;margin-bottom:20px}\n.card{background:#171a21;border:1px solid #232733;border-radius:12px;padding:14px}\n.card small{color:#8b93a7;display:block;margin-bottom:4px}\n.card b{font-size:22px}\n.panel{background:#171a21;border:1px solid #232733;border-radius:12px;padding:16px;margin-bottom:18px}\n.row{display:flex;gap:10px;flex-wrap:wrap;align-items:flex-end}\n.row>div{flex:1;min-width:110px}\n.row input,.row select{margin-bottom:0}\ntable{width:100%;border-collapse:collapse;font-size:13px}\nth,td{padding:8px 6px;text-align:left;border-bottom:1px solid #232733;white-space:nowrap}\nth{color:#8b93a7;font-weight:500}\ntd.code{font-family:ui-monospace,Menlo,monospace;color:#7dd3fc}\n.tag{padding:2px 8px;border-radius:99px;font-size:11px}\n.t-unused{background:#374151;color:#cbd5e1}\n.t-active{background:#14532d;color:#86efac}\n.t-expired{background:#78350f;color:#fcd34d}\n.t-banned{background:#7f1d1d;color:#fca5a5}\n.tbl-wrap{overflow:auto}\n.mono{font-family:ui-monospace,Menlo,monospace;font-size:12px;color:#9aa4b8}\n\n@media (max-width:720px){\n  #keys th:nth-child(2),#keys td:nth-child(2),\n  #keys th:nth-child(6),#keys td:nth-child(6),\n  #keys th:nth-child(7),#keys td:nth-child(7),\n  #logs th:nth-child(5),#logs td:nth-child(5){display:none}\n  th,td{padding:8px 4px}\n  main{padding:12px}\n}\n#toast{position:fixed;bottom:24px;left:50%;transform:translateX(-50%);background:#1f2937;padding:10px 18px;border-radius:10px;opacity:0;transition:.25s;pointer-events:none;z-index:99}\n#toast.show{opacity:1}\n.modal{position:fixed;inset:0;background:#000a;display:flex;align-items:center;justify-content:center;z-index:50}\n.modal>div{background:#171a21;padding:20px;border-radius:12px;width:min(520px,92vw);max-height:80vh;overflow:auto}\npre{background:#0f1115;padding:12px;border-radius:8px;overflow:auto;font-size:12px;max-height:320px}\n</style>\n</head>\n<body>\n\n<div id=\"login\">\n  <h1>🔐 卡密后台</h1>\n  <input id=\"u\" placeholder=\"管理员账号\" value=\"admin\" autocomplete=\"username\">\n  <input id=\"p\" type=\"password\" placeholder=\"密码\" autocomplete=\"current-password\">\n  <button style=\"width:100%\" onclick=\"login()\">登录</button>\n</div>\n\n<div id=\"app\" class=\"hidden\">\n<header>\n  <b>卡密管理后台</b>\n  <span style=\"flex:1\"></span>\n  <span class=\"mono\" id=\"who\"></span>\n  <button class=\"ghost sm\" onclick=\"loadAll()\">刷新</button>\n  <button class=\"ghost sm\" onclick=\"logout()\">退出</button>\n</header>\n<main>\n  <div class=\"cards\" id=\"cards\"></div>\n\n  <div class=\"panel\">\n    <h3 style=\"margin:0 0 12px;font-size:15px\">生成卡密</h3>\n    <div class=\"row\">\n      <div><label class=\"mono\">数量</label><input id=\"g-count\" type=\"number\" value=\"10\" min=\"1\" max=\"1000\"></div>\n      <div><label class=\"mono\">时长(天, 0=永久)</label><input id=\"g-days\" type=\"number\" value=\"30\" min=\"0\"></div>\n      <div><label class=\"mono\">套餐名(可空)</label><input id=\"g-plan\" placeholder=\"月卡\"></div>\n      <div><label class=\"mono\">前缀(可空)</label><input id=\"g-prefix\" placeholder=\"VIP\"></div>\n      <div><label class=\"mono\">绑定设备数</label><input id=\"g-dev\" type=\"number\" value=\"1\" min=\"1\" max=\"5\"></div>\n      <div><label class=\"mono\">备注</label><input id=\"g-note\" placeholder=\"渠道/客户\"></div>\n      <div style=\"flex:0\"><button onclick=\"gen()\">生成</button></div>\n    </div>\n    <div id=\"gen-out\" style=\"margin-top:12px\"></div>\n  </div>\n\n  <div class=\"panel\">\n    <div class=\"row\" style=\"margin-bottom:12px\">\n      <div style=\"flex:2\"><input id=\"q\" placeholder=\"搜索卡密 / 备注\" onkeydown=\"if(event.key==='Enter')loadKeys(1)\"></div>\n      <div><select id=\"st\" onchange=\"loadKeys(1)\">\n        <option value=\"\">全部状态</option><option value=\"unused\">未激活</option>\n        <option value=\"active\">已激活</option><option value=\"expired\">已过期</option>\n        <option value=\"banned\">已封禁</option></select></div>\n      <div style=\"flex:0\"><button class=\"ghost\" onclick=\"loadKeys(1)\">查询</button></div>\n      <div style=\"flex:0\"><button class=\"ghost\" onclick=\"exportCsv()\">导出 CSV</button></div>\n    </div>\n    <div class=\"tbl-wrap\"><table>\n      <thead><tr><th>卡密</th><th>套餐</th><th>状态</th><th>剩余</th><th>到期</th><th>设备</th><th>备注</th><th>操作</th></tr></thead>\n      <tbody id=\"keys\"></tbody>\n    </table></div>\n    <div class=\"row\" style=\"margin-top:12px;justify-content:center\">\n      <div style=\"flex:0\"><button class=\"ghost sm\" onclick=\"loadKeys(page-1)\">上一页</button></div>\n      <div style=\"flex:0\" class=\"mono\" id=\"pager\"></div>\n      <div style=\"flex:0\"><button class=\"ghost sm\" onclick=\"loadKeys(page+1)\">下一页</button></div>\n    </div>\n  </div>\n\n  <div class=\"panel\">\n    <h3 style=\"margin:0 0 12px;font-size:15px\">验证日志（最近 100 条）</h3>\n    <div class=\"tbl-wrap\"><table>\n      <thead><tr><th>时间</th><th>卡密</th><th>动作</th><th>结果</th><th>IP</th><th>说明</th></tr></thead>\n      <tbody id=\"logs\"></tbody>\n    </table></div>\n  </div>\n\n  <div class=\"panel\">\n    <h3 style=\"margin:0 0 12px;font-size:15px\">管理员密码</h3>\n    <div class=\"row\">\n      <div><input id=\"np\" type=\"password\" placeholder=\"新密码（≥8位）\"></div>\n      <div style=\"flex:0\"><button class=\"ghost\" onclick=\"resetPw()\">修改</button></div>\n    </div>\n  </div>\n</main>\n</div>\n\n<div id=\"toast\"></div>\n<div id=\"modal\" class=\"modal hidden\"><div>\n  <h3 id=\"mtitle\" style=\"margin-top:0\"></h3>\n  <div id=\"mbody\"></div>\n  <div style=\"text-align:right;margin-top:14px\"><button class=\"ghost\" onclick=\"closeModal()\">关闭</button></div>\n</div></div>\n\n<script>\nlet page = 1, total = 0, size = 50;\nconst $ = id => document.getElementById(id);\nconst fmt = t => t ? new Date(t*1000).toLocaleString('zh-CN',{hour12:false}) : '-';\nconst tag = s => `<span class=\"tag t-${s}\">${({unused:'未激活',active:'已激活',expired:'已过期',banned:'已封禁'})[s]||s}</span>`;\nfunction toast(m){const t=$('toast');t.textContent=m;t.classList.add('show');clearTimeout(t._t);t._t=setTimeout(()=>t.classList.remove('show'),2200);}\nasync function api(url, opt={}){\n  const r = await fetch(url, {credentials:'same-origin', headers:{'Content-Type':'application/json'}, ...opt});\n  if (r.status === 401 && !url.includes('login')) { showLogin(); throw new Error('未登录'); }\n  return r.json();\n}\nfunction showLogin(){ $('app').classList.add('hidden'); $('login').classList.remove('hidden'); }\nfunction showApp(){ $('app').classList.remove('hidden'); $('login').classList.add('hidden'); }\n\nasync function login(){\n  const d = await api('/admin/api/login',{method:'POST',body:JSON.stringify({username:$('u').value,password:$('p').value})});\n  if(d.ok){ showApp(); loadAll(); } else toast(d.msg||'登录失败');\n}\nasync function logout(){ await api('/admin/api/logout',{method:'POST'}); showLogin(); }\n\nasync function loadAll(){ await Promise.all([loadStats(), loadKeys(1), loadLogs()]); }\n\nasync function loadStats(){\n  const d = await api('/admin/api/stats'); if(!d.ok) return;\n  const items = [['卡密总数',d.total],['未激活',d.unused],['已激活',d.active],['已过期',d.expired],\n                 ['已封禁',d.banned],['绑定设备',d.devices],['24h在线设备',d.online24h],['24h验证次数',d.verify24h]];\n  $('cards').innerHTML = items.map(([k,v])=>`<div class=\"card\"><small>${k}</small><b>${v}</b></div>`).join('');\n}\n\nfunction remainText(it){\n  if (it.duration_days <= 0) return '永久';\n  if (!it.activated_at && it.status==='unused') return '待激活';\n  const s = it.remain; if (s <= 0) return '已到期';\n  const d = Math.floor(s/86400), h = Math.floor(s%86400/3600);\n  return d>0 ? d+'天'+h+'小时' : h+'小时'+Math.floor(s%3600/60)+'分';\n}\n\nasync function loadKeys(p){\n  if (p < 1) return;\n  const q = encodeURIComponent($('q').value), st = $('st').value;\n  const d = await api(`/admin/api/keys?q=${q}&status=${st}&page=${p}&size=${size}`);\n  if(!d.ok) return;\n  page = d.page; total = d.total;\n  $('pager').textContent = `${page} / ${Math.max(1,Math.ceil(total/size))} （共 ${total} 条）`;\n  $('keys').innerHTML = d.items.map(it=>{\n    const devs = it.devs ? it.devs.split(';').map(x=>{const [id,model,ts]=x.split('@');return `${model||'未知'} <span class=\"mono\">${id.slice(0,10)}…</span>`;}).join('<br>') : '-';\n    return `<tr>\n      <td class=\"code\">${it.code}</td>\n      <td>${it.plan||'-'}</td>\n      <td>${tag(it.status)}</td>\n      <td>${remainText(it)}</td>\n      <td class=\"mono\">${it.expires_at?fmt(it.expires_at):'-'}</td>\n      <td>${devs}</td>\n      <td>${it.note||''}</td>\n      <td>\n        ${it.status==='banned'?`<button class=\"sm ghost\" onclick=\"act(${it.id},'unban')\">解封</button>`\n                               :`<button class=\"sm ghost\" onclick=\"act(${it.id},'ban')\">封禁</button>`}\n        <button class=\"sm ghost\" onclick=\"act(${it.id},'unbind')\">解绑</button>\n        <button class=\"sm ghost\" onclick=\"renew(${it.id})\">续期</button>\n        <button class=\"sm ghost\" onclick=\"viewDev(${it.id},'${it.code}','${(it.devs||'').replace(/'/g,'')}')\">设备</button>\n        <button class=\"sm danger\" onclick=\"del(${it.id},'${it.code}')\">删除</button>\n      </td></tr>`;\n  }).join('') || '<tr><td colspan=\"8\" style=\"text-align:center;color:#8b93a7;padding:24px\">暂无数据</td></tr>';\n}\n\nasync function loadLogs(){\n  const d = await api('/admin/api/logs?limit=100'); if(!d.ok) return;\n  $('logs').innerHTML = d.items.map(l=>`<tr><td class=\"mono\">${fmt(l.created_at)}</td>\n    <td class=\"code\">${l.code||'-'}</td><td>${l.action}</td>\n    <td>${l.result==='ok'?'✅':'❌'}</td><td class=\"mono\">${l.ip||'-'}</td><td>${l.msg||''}</td></tr>`).join('')\n    || '<tr><td colspan=\"6\" style=\"text-align:center;color:#8b93a7;padding:20px\">暂无日志</td></tr>';\n}\n\nasync function gen(){\n  const body = {count:+$('g-count').value, days:+$('g-days').value, plan:$('g-plan').value.trim(),\n                prefix:$('g-prefix').value.trim(), note:$('g-note').value.trim(), max_devices:+$('g-dev').value};\n  const d = await api('/admin/api/keys/generate',{method:'POST',body:JSON.stringify(body)});\n  if(!d.ok){ toast(d.msg||'生成失败'); return; }\n  $('gen-out').innerHTML = `<div class=\"mono\" style=\"margin-bottom:6px\">已生成 ${d.count} 张，点击复制：</div>\n    <pre>${d.codes.join('\\n')}</pre>\n    <button class=\"ghost sm\" onclick=\"copyText(\\`${d.codes.join('\\n')}\\`)\">复制全部</button>`;\n  toast('生成成功');\n  loadStats(); loadKeys(1);\n}\nfunction copyText(t){ navigator.clipboard?.writeText(t).then(()=>toast('已复制')).catch(()=>toast('复制失败')); }\n\nasync function act(id, action, extra={}){\n  const d = await api('/admin/api/keys/action',{method:'POST',body:JSON.stringify({ids:[id],action,...extra})});\n  if(d.ok){ toast('操作成功'); loadStats(); loadKeys(page); }\n}\nfunction renew(id){\n  const v = prompt('续期天数（可负数扣减）', '30'); if(v===null) return;\n  act(id,'renew',{days:+v});\n}\nfunction del(id, code){ if(confirm('确定删除卡密 '+code+' ？同时解绑设备，不可恢复')) act(id,'delete'); }\nfunction viewDev(id, code, devs){\n  $('mtitle').textContent = '设备 - ' + code;\n  $('mbody').innerHTML = devs ? devs.split(';').filter(Boolean).map(x=>{\n    const [did,model,ts] = x.split('@');\n    return `<div style=\"padding:8px 0;border-bottom:1px solid #232733\">\n      <div class=\"mono\">${did}</div><div style=\"color:#8b93a7;font-size:12px\">${model||''} · ${fmt(+ts)}</div>\n      <button class=\"sm danger\" style=\"margin-top:6px\" onclick=\"banDev(${id},'${did}')\">封禁此设备</button></div>`;\n  }).join('') : '未绑定设备';\n  $('modal').classList.remove('hidden');\n}\nfunction banDev(id, did){ act(id,'ban_device',{device_id:did}); closeModal(); }\nfunction closeModal(){ $('modal').classList.add('hidden'); }\nfunction exportCsv(){ location.href = '/admin/api/export.csv'; }\nasync function resetPw(){\n  const d = await api('/admin/api/keys/reset',{method:'POST',body:JSON.stringify({password:$('np').value})});\n  toast(d.ok ? '密码已修改' : (d.msg||'失败')); if(d.ok) $('np').value='';\n}\n\n(async ()=>{\n  const me = await api('/admin/api/me').catch(()=>({}));\n  if (me.ok) { showApp(); $('who').textContent = me.user; loadAll(); }\n  $('p').addEventListener('keydown', e=>{ if(e.key==='Enter') login(); });\n})();\n</script>\n</body>\n</html>\n";

/**
 * 卡密验证系统 · Cloudflare Workers + D1 版（免费、永远在线、自带 HTTPS）
 * ---------------------------------------------------------------------
 * 绑定变量（wrangler.toml 或 Dashboard → Settings → Variables）：
 *   KAMI_APP_SECRET  与 iOS 端 LicenseConfig.appSecret 一致
 *   KAMI_CORE_KEY    核心资源密钥（Base64，32 字节），与 encrypt_tool.py key 输出一致
 *   ADMIN_USER       管理员账号
 *   ADMIN_PASS       管理员密码（用 wrangler secret put 更安全）
 *   KAMI_GRACE_MINUTES 断网宽限分钟，默认 0（严格）
 *   KAMI_TOKEN_TTL      token 有效期秒，默认 86400
 * D1 绑定名：DB
 */


const json = (o, status = 200, extra = {}) =>
  new Response(JSON.stringify(o), { status, headers: { 'content-type': 'application/json; charset=utf-8', ...extra } });

const ERR = {
  BAD_REQUEST: '参数不完整', BAD_SIGNATURE: '请求签名无效或已过期',
  KEY_NOT_FOUND: '卡密不存在', KEY_BANNED: '卡密已被封禁',
  DEVICE_LIMIT: '该卡密已绑定其他设备（一机一码）', DEVICE_BANNED: '此设备已被封禁',
  EXPIRED: '卡密已到期', TOKEN_EXPIRED: '登录状态过期，请重新验证',
  TOKEN_BAD_SIGN: '令牌签名无效', TOKEN_DEVICE_MISMATCH: '令牌与设备不匹配',
  TOKEN_MALFORMED: '令牌格式错误', NOT_LOGIN: '未登录',
};
const ok = (kw = {}) => json({ ok: true, code: 'OK', msg: '验证成功', ...kw });
const fail = (code, status = 200) => json({ ok: false, code, msg: ERR[code] || code }, status);

// ---------- 编码 / 加密 ----------
const enc = new TextEncoder(), dec = new TextDecoder();
const b64u = (buf) => btoa(String.fromCharCode(...new Uint8Array(buf))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const b64uDec = (s) => { s = s.replace(/-/g, '+').replace(/_/g, '/'); while (s.length % 4) s += '='; const bin = atob(s); return Uint8Array.from(bin, c => c.charCodeAt(0)); };
const b64 = (buf) => btoa(String.fromCharCode(...new Uint8Array(buf)));
const b64Dec = (s) => Uint8Array.from(atob(s), c => c.charCodeAt(0));
const hex = (buf) => [...new Uint8Array(buf)].map(b => b.toString(16).padStart(2, '0')).join('');

async function hmacKey(secret) {
  return crypto.subtle.importKey('raw', enc.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
}
async function hmacHex(secret, msg) {
  return hex(await crypto.subtle.sign('HMAC', await hmacKey(secret), enc.encode(msg)));
}
async function sha256Hex(s) {
  return hex(await crypto.subtle.digest('SHA-256', enc.encode(s)));
}
async function aesGcmDecrypt(keyBytes, blob, aad) {
  const key = await crypto.subtle.importKey('raw', keyBytes, 'AES-GCM', false, ['decrypt']);
  const nonce = blob.slice(0, 12), ct = blob.slice(12);
  return new Uint8Array(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: nonce, additionalData: enc.encode(aad) }, key, ct));
}
async function aesGcmEncrypt(keyBytes, plain, aad) {
  const key = await crypto.subtle.importKey('raw', keyBytes, 'AES-GCM', false, ['encrypt']);
  const nonce = crypto.getRandomValues(new Uint8Array(12));
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce, additionalData: enc.encode(aad) }, key, plain));
  const out = new Uint8Array(12 + ct.length); out.set(nonce); out.set(ct, 12); return out;
}
async function pbkdf2(pw, saltHex, iter = 120000) {
  const salt = Uint8Array.from(saltHex.match(/../g).map(h => parseInt(h, 16)));
  const k = await crypto.subtle.importKey('raw', enc.encode(pw), 'PBKDF2', false, ['deriveBits']);
  const bits = await crypto.subtle.deriveBits({ name: 'PBKDF2', salt, iterations: iter, hash: 'SHA-256' }, k, 256);
  return hex(bits);
}
const rnd = (n) => hex(crypto.getRandomValues(new Uint8Array(n)));
const now = () => Math.floor(Date.now() / 1000);

function makeCode(prefix = '') {
  const A = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  const pick = () => Array.from(crypto.getRandomValues(new Uint8Array(4))).map(x => A[x % A.length]).join('');
  const parts = [pick(), pick(), pick(), pick()];
  return (prefix ? prefix + '-' : '') + parts.join('-');
}

// ---------- 离线票（方案 B）----------
// 票 = HMAC 签名的 { kid, dev, exp }，客户端可完全离线校验到期时间
// 与 token 的区别：token 短命（每次心跳换），票长命（grace 天，本地判定）
async function issueTicket(env, row, device, days) {
  const payload = {
    kid: row.id,
    dev: (await sha256Hex(device)).slice(0, 32),
    exp: now() + Math.max(1, days) * 86400,
    iss: now(),
  };
  const body = b64u(enc.encode(JSON.stringify(payload)));
  const sig = b64u(await crypto.subtle.sign('HMAC', await hmacKey(env.KAMI_APP_SECRET), enc.encode('tkt|' + body)));
  return body + '.' + sig;
}
async function checkTicket(env, ticket, device) {
  const parts = (ticket || '').split('.');
  if (parts.length !== 2) return [null, 'TICKET_MALFORMED'];
  const [body, sig] = parts;
  const expect = b64u(await crypto.subtle.sign('HMAC', await hmacKey(env.KAMI_APP_SECRET), enc.encode('tkt|' + body)));
  if (expect !== sig) return [null, 'TICKET_BAD_SIGN'];
  let t; try { t = JSON.parse(dec.decode(b64uDec(body))); } catch { return [null, 'TICKET_MALFORMED']; }
  if (t.dev !== (await sha256Hex(device)).slice(0, 32)) return [null, 'TICKET_DEVICE_MISMATCH'];
  return [t, null];
}

// ---------- token ----------
async function issueToken(env, row, device) {
  const payload = { kid: row.id, code: row.code, dev: (await sha256Hex(device)).slice(0, 32), iat: now(), exp: now() + Number(env.KAMI_TOKEN_TTL || 86400), jti: rnd(8) };
  const body = b64u(enc.encode(JSON.stringify(payload)));
  const sig = b64u(await crypto.subtle.sign('HMAC', await hmacKey(env.KAMI_APP_SECRET), enc.encode(body)));
  return body + '.' + sig;
}
async function checkToken(env, token, device) {
  const parts = (token || '').split('.');
  if (parts.length !== 2) return [null, 'TOKEN_MALFORMED'];
  const [body, sig] = parts;
  const expect = b64u(await crypto.subtle.sign('HMAC', await hmacKey(env.KAMI_APP_SECRET), enc.encode(body)));
  if (expect !== sig) return [null, 'TOKEN_BAD_SIGN'];
  let p; try { p = JSON.parse(dec.decode(b64uDec(body))); } catch { return [null, 'TOKEN_MALFORMED']; }
  if (p.exp < now()) return [null, 'TOKEN_EXPIRED'];
  if (p.dev !== (await sha256Hex(device)).slice(0, 32)) return [null, 'TOKEN_DEVICE_MISMATCH'];
  return [p, null];
}

async function wrapCoreKey(env, row, device) {
  const core = b64Dec(env.KAMI_CORE_KEY);
  const wrap = await crypto.subtle.sign('HMAC', await hmacKey(env.KAMI_APP_SECRET), enc.encode(`wrap|${row.code}|${device}`));
  return b64u(await aesGcmEncrypt(new Uint8Array(wrap), core, row.code));
}



// ---------- 管理会话 ----------
async function admCookieValue(env) {
  const body = b64u(enc.encode(`${(env.ADMIN_USER || "admin")}|${now() + 86400 * 7}`));
  const sig = b64u(await crypto.subtle.sign('HMAC', await hmacKey(env.KAMI_APP_SECRET), enc.encode('adm|' + body)));
  return body + '.' + sig;
}
async function admOK(env, req) {
  const cookie = req.headers.get('Cookie') || '';
  const m = cookie.match(/kadm=([^;]+)/);
  if (!m) return false;
  const [body, sig] = m[1].split('.');
  if (!body || !sig) return false;
  const expect = b64u(await crypto.subtle.sign('HMAC', await hmacKey(env.KAMI_APP_SECRET), enc.encode('adm|' + body)));
  if (expect !== sig) return false;
  const [user, exp] = dec.decode(b64uDec(body)).split('|');
  return user === (env.ADMIN_USER || "admin") && Number(exp) > now();
}

const logRow = (db, e) => db.prepare(
  'INSERT INTO logs(code,device_id,ip,action,result,msg,created_at) VALUES(?,?,?,?,?,?,?)'
).bind(e.code || '', e.device || '', e.ip || '', e.action, e.result, e.msg || '', now()).run();

// ============================ 路由 ============================
export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    const p = url.pathname;
    const db = env.DB;
    const grace = Number(env.KAMI_GRACE_MINUTES || 1440);   // 默认 24 小时离线宽限
    const ttl = Number(env.KAMI_TOKEN_TTL || 86400);
    const ip = req.headers.get('CF-Connecting-IP') || '';

    try {
      if (p === '/api/v1/ping') return ok({ server_time: now(), grace_minutes: grace, token_ttl: ttl });

      // ---------------- 验证 / 激活 ----------------
      if (p === '/api/v1/verify' && req.method === 'POST') {
        const b = await req.json().catch(() => ({}));
        const key = (b.key || '').trim().toUpperCase();
        const device = (b.device || '').trim();
        const bundle = b.bundle || '';
        const ts = req.headers.get('X-Timestamp'), nonce = req.headers.get('X-Nonce'), sig = (req.headers.get('X-Sign') || '').toLowerCase();
        if (!key || !device || !nonce) return fail('BAD_REQUEST');
        const tsNum = parseInt(ts, 10);
        if (!tsNum || Math.abs(now() - tsNum) > 300) return fail('BAD_SIGNATURE');
        const want = await hmacHex(env.KAMI_APP_SECRET, `${key}|${device}|${tsNum}|${nonce}|${bundle}`);
        if (want !== sig) { await logRow(db, { key, code: key, device, ip, action: 'verify', result: 'fail', msg: 'bad_signature' }); return fail('BAD_SIGNATURE'); }
        try { await db.prepare('INSERT INTO nonces(n,ts) VALUES(?,?)').bind(nonce, now()).run(); }
        catch { return fail('BAD_SIGNATURE'); }   // nonce 重复 = 重放

        let row = await db.prepare('SELECT * FROM keys WHERE code=?').bind(key).first();
        if (!row) { await logRow(db, { code: key, device, ip, action: 'verify', result: 'fail', msg: 'key_not_found' }); return fail('KEY_NOT_FOUND'); }
        if (row.status === 'banned') { await logRow(db, { code: key, device, ip, action: 'verify', result: 'fail', msg: 'banned' }); return fail('KEY_BANNED'); }

        let dev = await db.prepare('SELECT * FROM devices WHERE key_id=? AND device_id=?').bind(row.id, device).first();
        if (!dev) {
          const cnt = (await db.prepare('SELECT COUNT(*) c FROM devices WHERE key_id=?').bind(row.id).first()).c;
          if (cnt >= row.max_devices) { await logRow(db, { code: key, device, ip, action: 'verify', result: 'fail', msg: 'device_limit' }); return fail('DEVICE_LIMIT'); }
          await db.prepare('INSERT INTO devices(key_id,device_id,model,ip,ua,first_seen,last_seen) VALUES(?,?,?,?,?,?,?)')
            .bind(row.id, device, b.model || '', ip, (req.headers.get('User-Agent') || '').slice(0, 200), now(), now()).run();
          if (cnt === 0) {
            await db.prepare('UPDATE keys SET status=?, activated_at=?, expires_at=? WHERE id=?')
              .bind('active', now(), row.duration_days > 0 ? now() + row.duration_days * 86400 : 0, row.id).run();
            row = await db.prepare('SELECT * FROM keys WHERE id=?').bind(row.id).first();
            await logRow(db, { code: key, device, ip, action: 'activate', result: 'ok', msg: '首次绑定 ' + (b.model || '') });
          }
        } else {
          if (dev.banned) return fail('DEVICE_BANNED');
          await db.prepare('UPDATE devices SET last_seen=? WHERE id=?').bind(now(), dev.id).run();
        }

        if (row.expires_at && row.expires_at > 0 && row.expires_at <= now()) {
          await db.prepare("UPDATE keys SET status='expired' WHERE id=?").bind(row.id).run();
          await logRow(db, { code: key, device, ip, action: 'verify', result: 'fail', msg: 'expired' });
          return fail('EXPIRED');
        }

        const token = await issueToken(env, row, device);
        // 离线票：宽限期与卡密剩余时间取小（永久卡就按 grace 天）
        const remainDays = row.duration_days > 0 && row.expires_at
          ? Math.max(1, Math.ceil((row.expires_at - now()) / 86400))
          : grace / 1440;
        const ticket = await issueTicket(env, row, device, Math.max(1, Math.min(remainDays, grace / 1440 || 1)));
        await logRow(db, { code: key, device, ip, action: 'verify', result: 'ok', msg: b.ver || '' });
        return ok({
          token, ticket, code_text: row.code, expires_at: row.expires_at || 0,
          duration_days: row.duration_days,
          remain_seconds: row.duration_days > 0 ? Math.max(0, (row.expires_at || 0) - now()) : -1,
          grace_minutes: grace, token_ttl: ttl,
          payload_key: await wrapCoreKey(env, row, device),
        });
      }

      // ---------------- 心跳 ----------------
      if (p === '/api/v1/heartbeat' && req.method === 'POST') {
        const b = await req.json().catch(() => ({}));
        const device = (b.device || '').trim();
        const [tk, err] = await checkToken(env, b.token, device);
        if (err) { await logRow(db, { device, ip, action: 'heartbeat', result: 'fail', msg: err }); return fail(err); }
        const row = await db.prepare('SELECT * FROM keys WHERE id=?').bind(tk.kid).first();
        if (!row) return fail('KEY_NOT_FOUND');
        if (row.status === 'banned') return fail('KEY_BANNED');
        if (row.expires_at && row.expires_at > 0 && row.expires_at <= now()) {
          await db.prepare("UPDATE keys SET status='expired' WHERE id=?").bind(row.id).run();
          return fail('EXPIRED');
        }
        const dev = await db.prepare('SELECT * FROM devices WHERE key_id=? AND device_id=?').bind(row.id, device).first();
        if (!dev) return fail('TOKEN_DEVICE_MISMATCH');
        if (dev.banned) return fail('DEVICE_BANNED');
        await db.prepare('UPDATE devices SET last_seen=? WHERE id=?').bind(now(), dev.id).run();
        await db.prepare('DELETE FROM nonces WHERE ts<?').bind(now() - 86400).run();
        await logRow(db, { code: row.code, device, ip, action: 'heartbeat', result: 'ok' });
        const remainDays = row.duration_days > 0 && row.expires_at
          ? Math.max(1, Math.ceil((row.expires_at - now()) / 86400))
          : grace / 1440;
        return ok({
          token: await issueToken(env, row, device),
          ticket: await issueTicket(env, row, device, Math.max(1, Math.min(remainDays, grace / 1440 || 1))),
          remain_seconds: row.duration_days > 0 ? Math.max(0, (row.expires_at || 0) - now()) : -1,
          expires_at: row.expires_at || 0, grace_minutes: grace,
          payload_key: await wrapCoreKey(env, row, device),
        });
      }

      // ---------------- 离线票校验（联网时调用，确认卡没被删/封）----------------
      if (p === '/api/v1/ticket' && req.method === 'POST') {
        const b = await req.json().catch(() => ({}));
        const device = (b.device || '').trim();
        const [t, terr] = await checkTicket(env, b.ticket, device);
        if (terr) return fail(terr);
        const row = await db.prepare('SELECT * FROM keys WHERE id=?').bind(t.kid).first();
        if (!row) return fail('KEY_NOT_FOUND');
        if (row.status === 'banned') return fail('KEY_BANNED');
        if (row.expires_at && row.expires_at > 0 && row.expires_at <= now()) {
          await db.prepare("UPDATE keys SET status='expired' WHERE id=?").bind(row.id).run();
          return fail('EXPIRED');
        }
        const dev = await db.prepare('SELECT * FROM devices WHERE key_id=? AND device_id=?').bind(row.id, device).first();
        if (!dev) return fail('DEVICE_UNBOUND');
        if (dev.banned) return fail('DEVICE_BANNED');
        return ok({ expire_at: t.exp, remain_seconds: row.duration_days > 0 ? Math.max(0, (row.expires_at || 0) - now()) : -1 });
      }

      // ---------------- 自助解绑 ----------------
      if (p === '/api/v1/unbind' && req.method === 'POST') {
        const b = await req.json().catch(() => ({}));
        const key = (b.key || '').trim().toUpperCase(), device = (b.device || '').trim(), bundle = b.bundle || '';
        const ts = parseInt(req.headers.get('X-Timestamp'), 10), nonce = req.headers.get('X-Nonce');
        if (!ts || Math.abs(now() - ts) > 300 || !nonce) return fail('BAD_SIGNATURE');
        const want = await hmacHex(env.KAMI_APP_SECRET, `${key}|${device}|${ts}|${nonce}|${bundle}`);
        if (want !== (req.headers.get('X-Sign') || '').toLowerCase()) return fail('BAD_SIGNATURE');
        const row = await db.prepare('SELECT * FROM keys WHERE code=?').bind(key).first();
        if (!row) return fail('KEY_NOT_FOUND');
        await db.prepare('DELETE FROM devices WHERE key_id=?').bind(row.id).run();
        await db.prepare("UPDATE keys SET status='unused',activated_at=NULL,expires_at=NULL WHERE id=?").bind(row.id).run();
        await logRow(db, { code: key, device, ip, action: 'self_unbind', result: 'ok' });
        return ok({ msg: '已解绑，可在新设备激活' });
      }


      // ---------------- 云下发配置（公开可读，内容是签名信封） ----------------
      if (p === '/config') {
        let row = null;
        try { row = await db.prepare('SELECT envelope, updated_at FROM remote_config WHERE id=1').first(); } catch { /* 表还没建 */ }
        const envelope = (row && row.envelope) || env.REMOTE_CONFIG_ENVELOPE || '';
        if (!envelope) return json({ ok: false, msg: 'no config' }, 404);
        return new Response(envelope, {
          headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', 'access-control-allow-origin': '*' },
        });
      }

      // ---------------- 隐私空间恢复包 ----------------
      // 鉴权：X-Sig = hex(HMAC-SHA256(KAMI_APP_SECRET, "vault|device|ts|nonce|sha256hex(body)"))
      if (p === '/vault/escrow') {
        const cors = {
          'access-control-allow-origin': '*',
          'access-control-allow-headers': 'Content-Type, X-Device, X-Ts, X-Nonce, X-Sig',
          'access-control-allow-methods': 'GET, POST, OPTIONS',
        };
        if (req.method === 'OPTIONS') return new Response(null, { headers: cors });

        const bodyBytes = req.method === 'POST' ? new Uint8Array(await req.arrayBuffer()) : new Uint8Array(0);
        const vDevice = (req.headers.get('X-Device') || '').trim();
        const vTs = parseInt(req.headers.get('X-Ts') || '0', 10);
        const vNonce = req.headers.get('X-Nonce') || '';
        const vSig = (req.headers.get('X-Sig') || '').toLowerCase();
        if (!vDevice || !vNonce || !vSig || !vTs) return json({ ok: false, msg: 'bad request' }, 400, cors);
        if (Math.abs(now() - vTs) > 300) return json({ ok: false, msg: 'stale' }, 401, cors);
        const bodyHash = hex(await crypto.subtle.digest('SHA-256', bodyBytes));
        const wantSig = await hmacHex(env.KAMI_APP_SECRET, `vault|${vDevice}|${vTs}|${vNonce}|${bodyHash}`);
        if (wantSig !== vSig) return json({ ok: false, msg: 'bad signature' }, 401, cors);

        if (req.method === 'POST') {
          let b = {};
          try { b = JSON.parse(dec.decode(bodyBytes)); } catch { return json({ ok: false, msg: 'bad json' }, 400, cors); }
          for (const k of ['device', 'verifier', 'salt', 'iterations', 'wrapped', 'recoverySalt', 'recoveryWrapped', 'createdAt']) {
            if (b[k] === undefined || b[k] === null) return json({ ok: false, msg: 'missing ' + k }, 400, cors);
          }
          if (b.device !== vDevice) return json({ ok: false, msg: 'device mismatch' }, 403, cors);
          for (const k of ['wrapped', 'recoveryWrapped', 'salt', 'recoverySalt']) {
            if (String(b[k]).length > 512) return json({ ok: false, msg: 'field too large' }, 413, cors);
          }
          await db.prepare(
            `INSERT INTO vault_escrow (device, verifier, salt, iterations, wrapped, recovery_salt, recovery_wrapped, created_at, updated_at)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9)
             ON CONFLICT(device) DO UPDATE SET
               verifier=excluded.verifier, salt=excluded.salt, iterations=excluded.iterations,
               wrapped=excluded.wrapped, recovery_salt=excluded.recovery_salt,
               recovery_wrapped=excluded.recovery_wrapped, created_at=excluded.created_at, updated_at=excluded.updated_at`
          ).bind(
            b.device, b.verifier, b.salt, Number(b.iterations) || 0, b.wrapped,
            b.recoverySalt, b.recoveryWrapped, Number(b.createdAt) || 0, now()
          ).run();
          return json({ ok: true }, 200, cors);
        }

        if (req.method === 'GET') {
          const qDevice = (url.searchParams.get('device') || '').trim();
          if (!qDevice) return json({ ok: false, msg: 'missing device' }, 400, cors);
          if (qDevice !== vDevice) return json({ ok: false, msg: 'device mismatch' }, 403, cors);
          const row = await db.prepare(
            `SELECT device, verifier, salt, iterations, wrapped, recovery_salt, recovery_wrapped, created_at
             FROM vault_escrow WHERE device=?1`
          ).bind(qDevice).first();
          if (!row) return json({ ok: false, msg: 'not found' }, 404, cors);
          return json({
            device: row.device, verifier: row.verifier, salt: row.salt,
            iterations: row.iterations, wrapped: row.wrapped,
            recoverySalt: row.recovery_salt, recoveryWrapped: row.recovery_wrapped,
            createdAt: row.created_at,
          }, 200, cors);
        }

        return json({ ok: false, msg: 'method not allowed' }, 405, cors);
      }

      // ---------------- 隐私空间后台（独立页，沿用同一套管理员 cookie） ----------------
      if (p === '/admin/vault') {
        return new Response(VAULT_HTML, { headers: { 'content-type': 'text/html; charset=utf-8' } });
      }

      // ---------------- 后台页面 ----------------
      if (p === '/' || p === '/admin') {
        if (p === '/') return new Response('<meta charset="utf-8">卡密验证服务运行中 · <a href="/admin">进入后台</a>', { headers: { 'content-type': 'text/html; charset=utf-8' } });
        return new Response(ADMIN_HTML, { headers: { 'content-type': 'text/html; charset=utf-8' } });
      }

      if (p.startsWith('/admin/api/')) return await adminApi(req, env, db, p, ip);

      return json({ ok: false, msg: 'not found' }, 404);
    } catch (e) {
      return json({ ok: false, msg: 'server error: ' + e.message }, 500);
    }
  },
};

// ============================ 后台 API ============================
async function adminApi(req, env, db, p, ip) {
  const b = req.method === 'POST' ? await req.json().catch(() => ({})) : {};

  if (p === '/admin/api/login') {
    const u = b.username || '', pw = b.password || '';
    let pass = false;
    if (u === (env.ADMIN_USER || "admin")) {
      if (env.ADMIN_PASS_HASH) {
        const [salt, h] = env.ADMIN_PASS_HASH.split('$');
        pass = (await pbkdf2(pw, salt)) === h;
      } else {
        pass = pw === env.ADMIN_PASS;
      }
    }
    if (!pass) { await new Promise(r => setTimeout(r, 500)); return json({ ok: false, msg: '账号或密码错误' }, 401); }
    return json({ ok: true }, 200, { 'Set-Cookie': `kadm=${await admCookieValue(env)}; Path=/; HttpOnly; SameSite=Lax; Max-Age=${86400 * 7}` });
  }
  if (p === '/admin/api/logout') return json({ ok: true }, 200, { 'Set-Cookie': 'kadm=; Path=/; Max-Age=0' });
  if (p === '/admin/api/me') {
    const v = await admOK(env, req);
    return json({ ok: v, user: v ? (env.ADMIN_USER || "admin") : null });
  }

  if (!(await admOK(env, req))) return json({ ok: false, msg: '未登录' }, 401);

  const url = new URL(req.url);

  // ---- 隐私空间恢复包 ----
  if (p === '/admin/api/vault') {
    const limit = Math.min(200, parseInt(url.searchParams.get('limit') || '100'));
    let rows = [];
    try {
      rows = (await db.prepare(
        `SELECT device, verifier, iterations, created_at, updated_at, LENGTH(wrapped) AS wlen
         FROM vault_escrow ORDER BY updated_at DESC LIMIT ?`).bind(limit).all()).results || [];
    } catch { rows = []; }
    return json({ ok: true, items: rows, count: rows.length });
  }
  if (p === '/admin/api/vault/delete' && req.method === 'POST') {
    await db.prepare('DELETE FROM vault_escrow WHERE device=?').bind((b.device || '').trim()).run();
    return json({ ok: true });
  }

  // ---- 云下发：更新签名信封（服务端只存，不持有私钥） ----
  if (p === '/admin/api/config') {
    if (req.method === 'GET') {
      let row = null;
      try { row = await db.prepare('SELECT envelope, updated_at FROM remote_config WHERE id=1').first(); } catch {}
      return json({ ok: true, envelope: row ? row.envelope : '', updatedAt: row ? row.updated_at : 0 });
    }
    const envelope = String(b.envelope || '').trim();
    if (!envelope) return json({ ok: false, msg: '信封为空' });
    const parsed = JSON.parse(envelope.startsWith('{') ? envelope : '{}');
    if (!parsed.p || !parsed.s) return json({ ok: false, msg: '信封必须是 {"p":..,"s":..}' });
    await db.prepare(
      `CREATE TABLE IF NOT EXISTS remote_config (id INTEGER PRIMARY KEY, envelope TEXT NOT NULL, updated_at INTEGER NOT NULL)`
    ).run();
    await db.prepare(
      `INSERT INTO remote_config (id, envelope, updated_at) VALUES (1,?1,?2)
       ON CONFLICT(id) DO UPDATE SET envelope=excluded.envelope, updated_at=excluded.updated_at`
    ).bind(envelope, now()).run();
    return json({ ok: true, length: envelope.length });
  }

  if (p === '/admin/api/stats') {
    const one = async (sql, ...a) => (await db.prepare(sql).bind(...a).first())?.c ?? 0;
    const total = await one('SELECT COUNT(*) c FROM keys');
    const rows = (await db.prepare('SELECT status,COUNT(*) c FROM keys GROUP BY status').all()).results || [];
    const by = Object.fromEntries(rows.map(r => [r.status, r.c]));
    return json({
      ok: true, total, unused: by.unused || 0, active: by.active || 0,
      expired: by.expired || 0, banned: by.banned || 0,
      devices: await one('SELECT COUNT(*) c FROM devices'),
      online24h: await one('SELECT COUNT(DISTINCT device_id) c FROM devices WHERE last_seen>?', now() - 86400),
      verify24h: await one("SELECT COUNT(*) c FROM logs WHERE action='verify' AND created_at>?", now() - 86400),
    });
  }

  if (p === '/admin/api/keys') {
    const q = (url.searchParams.get('q') || '').trim();
    const st = (url.searchParams.get('status') || '').trim();
    const page = Math.max(1, parseInt(url.searchParams.get('page') || '1'));
    const size = Math.min(200, parseInt(url.searchParams.get('size') || '50'));
    const where = [], args = [];
    if (q) { where.push('(k.code LIKE ? OR k.note LIKE ?)'); args.push('%' + q + '%', '%' + q + '%'); }
    if (st) { where.push('k.status=?'); args.push(st); }
    const w = where.length ? 'WHERE ' + where.join(' AND ') : '';
    const total = (await db.prepare(`SELECT COUNT(*) c FROM keys k ${w}`).bind(...args).first()).c;
    const rows = (await db.prepare(`SELECT k.*,(SELECT COUNT(*) FROM devices v WHERE v.key_id=k.id) dev_count,
        (SELECT GROUP_CONCAT(v.device_id||'@'||COALESCE(v.model,'')||'@'||v.last_seen,';') FROM devices v WHERE v.key_id=k.id) devs
        FROM keys k ${w} ORDER BY k.id DESC LIMIT ? OFFSET ?`).bind(...args, size, (page - 1) * size).all()).results || [];
    return json({
      ok: true, total, page, size,
      items: rows.map(r => ({
        ...r, remain: r.duration_days > 0 ? Math.max(0, (r.expires_at || 0) - now()) : -1,
      })),
    });
  }

  if (p === '/admin/api/keys/generate' && req.method === 'POST') {
    const count = Math.max(1, Math.min(1000, parseInt(b.count || 10)));
    const days = parseInt(b.days ?? 30);
    const plan = b.plan || (days === 0 ? '永久' : days + '天');
    const note = (b.note || '').slice(0, 200);
    const prefix = (b.prefix || '').trim().toUpperCase().slice(0, 8);
    const md = Math.max(1, Math.min(5, parseInt(b.max_devices || 1)));
    const codes = [];
    const stmt = db.prepare('INSERT INTO keys(code,plan,duration_days,max_devices,status,created_at,note) VALUES(?,?,?,?,?,?,?)');
    for (let i = 0; i < count; i++) {
      const c = makeCode(prefix);
      await stmt.bind(c, plan, days, md, 'unused', now(), note).run();
      codes.push(c);
    }
    return json({ ok: true, codes, count: codes.length });
  }

  if (p === '/admin/api/keys/action' && req.method === 'POST') {
    const ids = (b.ids && b.ids.length ? b.ids : [b.id]).filter(Boolean).map(Number);
    const days = parseInt(b.days || 0);
    let n = 0;
    for (const id of ids) {
      const row = await db.prepare('SELECT * FROM keys WHERE id=?').bind(id).first();
      if (!row) continue;
      switch (b.action) {
        case 'ban': await db.prepare("UPDATE keys SET status='banned' WHERE id=?").bind(id).run(); break;
        case 'unban': {
          let s = row.activated_at ? 'active' : 'unused';
          if (row.duration_days > 0 && row.expires_at && row.expires_at <= now()) s = 'expired';
          await db.prepare('UPDATE keys SET status=? WHERE id=?').bind(s, id).run(); break;
        }
        case 'unbind':
          await db.prepare('DELETE FROM devices WHERE key_id=?').bind(id).run();
          await db.prepare("UPDATE keys SET status='unused',activated_at=NULL,expires_at=NULL WHERE id=?").bind(id).run(); break;
        case 'renew': {
          const base = (row.expires_at && row.expires_at > now()) ? row.expires_at : now();
          if (row.duration_days <= 0) {
            await db.prepare("UPDATE keys SET duration_days=?,expires_at=?,status='active' WHERE id=?").bind(days, base + days * 86400, id).run();
          } else {
            await db.prepare("UPDATE keys SET duration_days=MAX(0,duration_days+?),expires_at=?,status='active' WHERE id=?").bind(days, base + days * 86400, id).run();
          }
          break;
        }
        case 'permanent': await db.prepare("UPDATE keys SET duration_days=0,expires_at=0,status='active' WHERE id=?").bind(id).run(); break;
        case 'ban_device':
          await db.prepare('UPDATE devices SET banned=1 WHERE key_id=? AND device_id=?').bind(id, b.device_id || '').run(); break;
        case 'delete':
          await db.prepare('DELETE FROM devices WHERE key_id=?').bind(id).run();
          await db.prepare('DELETE FROM keys WHERE id=?').bind(id).run(); break;
      }
      n++;
    }
    return json({ ok: true, affected: n });
  }

  if (p === '/admin/api/logs') {
    const limit = Math.min(500, parseInt(url.searchParams.get('limit') || '100'));
    const rows = (await db.prepare('SELECT * FROM logs ORDER BY id DESC LIMIT ?').bind(limit).all()).results || [];
    return json({ ok: true, items: rows });
  }

  if (p === '/admin/api/keys/reset') {
    return json({ ok: false, msg: '请在 Cloudflare 控制台修改 ADMIN_PASS 变量' });
  }

  if (p === '/admin/api/export.csv') {
    const rows = (await db.prepare(`SELECT k.code,k.plan,k.duration_days,k.status,k.note,k.created_at,k.activated_at,k.expires_at,
      (SELECT GROUP_CONCAT(device_id,';') FROM devices v WHERE v.key_id=k.id) devs FROM keys k ORDER BY k.id`).all()).results || [];
    const f = t => t ? new Date(t * 1000).toISOString().slice(0, 16).replace('T', ' ') : '';
    const esc = v => `"${String(v ?? '').replace(/"/g, '""')}"`;
    const csv = ['卡密,套餐,天数,状态,备注,创建时间,激活时间,到期时间,绑定设备']
      .concat(rows.map(r => [r.code, r.plan, r.duration_days, r.status, r.note, f(r.created_at), f(r.activated_at), f(r.expires_at), r.devs || ''].map(esc).join(',')))
      .join('\r\n');
    return new Response('\ufeff' + csv, {
      headers: { 'content-type': 'text/csv; charset=utf-8', 'content-disposition': 'attachment; filename=kami.csv' },
    });
  }

  return json({ ok: false, msg: 'not found' }, 404);
}
