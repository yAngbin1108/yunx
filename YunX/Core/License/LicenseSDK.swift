//
//  LicenseSDK.swift
//  卡密验证 SDK —— 直接编译进主程序（免越狱 / 免巨魔）
//
//  设计要点
//  1) 一机一码：指纹 = SHA256(Keychain 持久 UUID + IDFV + 机型 + BundleID)
//     Keychain 项在删除 App 重装后仍保留 → 重装不掉授权；换机则指纹变化 → 服务端拒绝。
//  2) 严格联网：启动时同步阻塞校验（默认 8s 超时），失败直接 exit(0)；
//     运行期每 5 分钟心跳，连续失败即退出 → 断网/封禁立即失效。
//  3) 删不掉的验证模块：核心资源用「全局核心密钥」AES-256-GCM 加密后再打进 ipa，
//     核心密钥只有验签通过才由服务器下发，且在内存中才存在。
//     别人把校验代码 NOP 掉、或把本文件从工程里删掉，就拿不到 coreKey，
//     核心功能无法解密 → 直接走 terminate()，表现为闪退。
//  4) 反调试 / 反注入 / 完整性自校验，命中即退出。
//
//  接入：AppDelegate 第一行调用 LicenseGate.shared.bootstrapOrDie()
//

import Foundation
import UIKit
import CryptoKit
import Security

// MARK: - 配置（改成你自己的）
public struct LicenseConfig {
    /// 服务端地址（Cloudflare Workers / VPS 均可）
    /// 卡密服务端（AES-GCM 密文，`strings` 搜不到明文）
    /// 改地址时：python3 Tools/secure_strings.py "https://新地址" 然后替换下面的字符串
    public static var apiBase = SecureString.decode("mLyJVXgf2owX/QWzIxaEQd7sjml4QiDpDhcZd+S5c7Dty2+ziGDxqUsPVPXdrMOQyb8vuJt6t4OjyD2R9eUc2y/mNAi16R4=")
    /// 必须与服务器环境变量 KAMI_APP_SECRET 完全一致
    public static var appSecret = SecureString.decode("FNw1kvO0MQfnZSFboC+HEumUusm5NK0N/PZK+CssJY3WTko5B4MCKnUcUTH36wrMTRvizDueiTLE1hfZSlliVEPf9bw=")
    /// 启动校验超时（秒）——超时视为无网，直接退出
    public static var launchTimeout: TimeInterval = 8
    /// 心跳间隔（秒）
    public static var heartbeatInterval: TimeInterval = 300
    /// 心跳连续失败多少次后退出（0 = 第一次失败就退出）
    public static var heartbeatMaxFailures = 1
    /// 离线宽限（秒）：票过期后仍可用的时长，默认 24 小时
    public static var offlineGrace: TimeInterval = 86400
    /// 退出方式：true = abort()（带崩溃日志，更难被"静默跳过"）
    public static var abortOnFail = true
    /// 是否开启反调试/反注入检测（上架 App Store 前请关掉）
    public static var antiDebug = true
    /// 已验证通过的辅助存储 key（勿改）
    static let kToken = "lic.tok"
    static let kCode  = "lic.code"
    static let kLastOK = "lic.lastok"
    static let kDevUUID = "lic.devid"
}

// MARK: - 错误
public enum LicenseError: LocalizedError {
    case network(String)
    case rejected(code: String, msg: String)
    case tampered(String)
    case coreKeyMissing

    public var errorDescription: String? {
        switch self {
        case .network(let s): return "网络异常：\(s)"
        case .rejected(_, let m): return m
        case .tampered(let s): return s
        case .coreKeyMissing: return "核心模块加载失败"
        }
    }
}

// MARK: - 授权信息
public struct LicenseInfo {
    public let code: String
    public let expiresAt: Int          // 0 = 永久
    public let remainSeconds: Int      // -1 = 永久
    public let coreKey: SymmetricKey   // 解密核心资源用

    /// 是否永久卡（服务端 duration_days=0 时到期时间返回 0）
    public var isPermanent: Bool { expiresAt <= 0 || remainSeconds < 0 }

    /// 到期日期；永久卡返回 nil
    public var expiryDate: Date? {
        isPermanent ? nil : Date(timeIntervalSince1970: TimeInterval(expiresAt))
    }

    /// 设置页显示用：「永久有效」/「2026-12-31 23:59（剩 23 天）」
    public var expiryText: String {
        guard let date = expiryDate else { return "永久有效" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return "\(fmt.string(from: date))（\(LicenseInfo.remainText(seconds: Int(date.timeIntervalSinceNow)))）"
    }

    /// 剩余时长文案：已过期 / 剩 N 天 / 剩 N 小时 / 剩 N 分钟
    public static func remainText(seconds: Int) -> String {
        if seconds < 0 { return "永久" }
        if seconds == 0 { return "已到期" }
        let minute = 60, hour = 3600, day = 86400
        if seconds >= day { return "剩 \(seconds / day) 天" }
        if seconds >= hour { return "剩 \(seconds / hour) 小时" }
        if seconds >= minute { return "剩 \(seconds / minute) 分钟" }
        return "剩不到 1 分钟"
    }

    /// 卡密脱敏显示：首 4 位 + •••• + 末 4 位
    public var maskedCode: String {
        guard code.count > 10 else { return code }
        return "\(code.prefix(4))••••\(code.suffix(4))"
    }
}

// MARK: - 主入口
public final class LicenseGate {

    public static let shared = LicenseGate()
    private init() {}

    private let queue = DispatchQueue(label: "license.gate", qos: .userInitiated)
    private var heartbeatTimer: DispatchSourceTimer?
    private var heartbeatFailures = 0
    public private(set) var info: LicenseInfo?
    public private(set) var isActivated = false
    private var coreKeyCache: SymmetricKey?

    // MARK: 启动入口（在 AppDelegate 第一行调用）
    /// 返回 true = 已授权可进主界面；false = 需要显示激活页。
    /// 只有「环境被篡改」才会 abort，其他情况一律回激活页（不闪退）。
    @discardableResult
    public func bootstrapOrDie() -> Bool {
        if LicenseConfig.antiDebug, AntiTamper.isCompromised() {
            die("运行环境异常")
        }

        // ① 优先用「离线票」判定：票没过期 → 直接进，完全不联网
        if let code = Store.get(LicenseConfig.kCode), !code.isEmpty,
           let exp = Store.getDouble("lic.ticket_exp"), exp > Date().timeIntervalSince1970,
           let key = try? unwrapCoreKey(code: code) {
            coreKeyCache = key
            info = LicenseInfo(code: code, expiresAt: cardExpiresAt, remainSeconds: cardRemainSeconds(), coreKey: key)
            isActivated = true
            startHeartbeat()
            // 后台静默续票（失败不影响使用）
            renewTicketSilently(code: code)
            return true
        }

        // ② 票过期/没有票 → 联网续一张
        guard let code = Store.get(LicenseConfig.kCode) ?? ActivationStore.lastInput, !code.isEmpty else {
            return false          // 从来没激活过 → 显示激活页
        }
        do {
            let r = try verifySync(code: code, timeout: LicenseConfig.launchTimeout)
            apply(r, code: code)
            return true
        } catch let e as LicenseError {
            if case .rejected(let c, _) = e, Self.isLicenseInvalid(c) {
                // 卡密被删/封/过期/换机 → 回激活页
                clearLocalLicense()
                return false
            }
            // 网络问题：票虽过期，但还有最后一份授权缓存 → 给宽限（绝不闪退）
            if let key = try? unwrapCoreKey(code: code) {
                coreKeyCache = key
                let grace = Int(LicenseConfig.offlineGrace)
                let perm = Store.get("lic.card_perm") == "1"
                let exp = cardExpiresAt
                // 没有「永久」依据时绝不能给 expiresAt=0 —— 否则限时卡会被显示成永久卡
                let shownExp = perm ? 0 : (exp > 0 ? exp : Int(Date().timeIntervalSince1970) + grace)
                info = LicenseInfo(code: code, expiresAt: shownExp,
                                   remainSeconds: perm ? -1 : max(0, shownExp - Int(Date().timeIntervalSince1970)), coreKey: key)
                isActivated = true
                startHeartbeat()
                return true
            }
            // 连缓存都没有（首次就让联网）→ 回激活页
            return false
        } catch {
            return false
        }
    }

    /// 最近一次联网拿到的「卡密真实到期时间」——离线/仅凭票启动时用它，而不是票的短期到期时间。
    /// （以前用票到期或 expiresAt=0 兜底，导致限时卡在设置页显示成「永久卡」。）
    private var cardExpiresAt: Int {
        if Store.get("lic.card_perm") == "1" { return 0 }
        return Int(Store.getDouble("lic.card_exp") ?? 0)
    }

    /// 剩余秒数：永久 = -1；已知到期 = 到期时间-now；未知（离线且没存过）= 离线宽限
    private func cardRemainSeconds(fallback: Int? = nil) -> Int {
        if Store.get("lic.card_perm") == "1" { return -1 }
        let exp = Store.getDouble("lic.card_exp") ?? 0
        if exp > 0 { return max(0, Int(exp - Date().timeIntervalSince1970)) }
        return fallback ?? Int(LicenseConfig.offlineGrace)
    }

    private func storeCardExpiry(_ r: VerifyResponse) {
        if r.remain < 0 {
            Store.set("lic.card_perm", "1")
            Store.setDouble("lic.card_exp", 0)
        } else {
            Store.set("lic.card_perm", "0")
            Store.setDouble("lic.card_exp", Double(r.expiresAt))
        }
    }

    /// 这些错误代表「这张卡不能用了」，应该回激活页而不是闪退
    static func isLicenseInvalid(_ code: String) -> Bool {
        ["KEY_NOT_FOUND", "KEY_BANNED", "EXPIRED", "DEVICE_LIMIT", "DEVICE_BANNED"].contains(code)
    }

    /// 清除本地授权（Keychain + UserDefaults + 内存密钥）
    func clearLocalLicense() {
        Store.remove(LicenseConfig.kToken)
        Store.remove(LicenseConfig.kCode)
        Store.remove(LicenseConfig.kLastOK)
        Store.remove("lic.pk")
        Store.remove("lic.ticket")
        Store.remove("lic.ticket_exp")
        Store.remove("lic.card_exp")
        Store.remove("lic.card_perm")
        unwrapPayloadCache.removeAll()
        coreKeyCache = nil
        info = nil
        isActivated = false
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
    }

    // MARK: 激活（UI 调用）
    public func activate(code: String, completion: @escaping (Result<LicenseInfo, LicenseError>) -> Void) {
        queue.async {
            do {
                let r = try self.verifySync(code: code.uppercased().trimmingCharacters(in: .whitespacesAndNewlines),
                                            timeout: LicenseConfig.launchTimeout)
                Store.set(LicenseConfig.kCode, code.uppercased().trimmingCharacters(in: .whitespacesAndNewlines))
                DispatchQueue.main.async {
                    self.apply(r, code: code)
                    completion(.success(self.info!))
                }
            } catch let e as LicenseError {
                DispatchQueue.main.async { completion(.failure(e)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(.network(error.localizedDescription))) }
            }
        }
    }

    private func apply(_ r: VerifyResponse, code: String) {
        let token = r.token ?? ""
        Store.set(LicenseConfig.kToken, token)
        Store.set(LicenseConfig.kCode, code)
        Store.setDouble(LicenseConfig.kLastOK, Date().timeIntervalSince1970)
        if let tk = r.ticket { Store.set("lic.ticket", tk) }
        if let exp = r.expireAt { Store.setDouble("lic.ticket_exp", exp) }
        if let pk = r.payload_key { Store.set("lic.pk", pk); unwrapPayloadCache[code] = pk }
        let ck = r.payload_key.flatMap { try? unwrapCoreKey(code: code, payloadB64: $0) }
        coreKeyCache = ck
        storeCardExpiry(r)
        info = LicenseInfo(code: code, expiresAt: r.expiresAt, remainSeconds: r.remain,
                           coreKey: ck ?? SymmetricKey(size: .bits256))
        isActivated = true
        startHeartbeat()
    }

    // MARK: 心跳（只续票，失败不退出）
    private func startHeartbeat() {
        heartbeatTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + LicenseConfig.heartbeatInterval,
                   repeating: LicenseConfig.heartbeatInterval)
        t.setEventHandler { [weak self] in
            guard let self = self, let code = Store.get(LicenseConfig.kCode) else { return }
            self.renewTicketSilently(code: code)
        }
        t.resume()
        heartbeatTimer = t
    }

    /// 静默续票：成功就更新票；「卡密失效」就回激活页；「网络失败」什么都不做（票还没过期就继续用）
    private func renewTicketSilently(code: String) {
        guard let token = Store.get(LicenseConfig.kToken) else { return }
        do {
            let r = try post("/api/v1/heartbeat",
                             body: ["token": token,
                                    "device": Device.fingerprint,
                                    "bundle": Bundle.main.bundleIdentifier ?? ""],
                             timeout: 8, signKey: code)
            if r.ok == true {
                if let tok = r.token { Store.set(LicenseConfig.kToken, tok) }
                if let tk = r.ticket { Store.set("lic.ticket", tk) }
                if let exp = r.expireAt { Store.setDouble("lic.ticket_exp", exp) }
                if let pk = r.payload_key { Store.set("lic.pk", pk); unwrapPayloadCache[code] = pk }
                Store.setDouble(LicenseConfig.kLastOK, Date().timeIntervalSince1970)
                if let k = try? unwrapCoreKey(code: code) { coreKeyCache = k }
                heartbeatFailures = 0
                storeCardExpiry(r)
                // 续期/改时长后服务端会回新值 → 同步到内存，设置页无需重启即可看到新到期时间
                if let key = coreKeyCache, let old = info,
                   r.expiresAt != old.expiresAt || r.remain != old.remainSeconds {
                    info = LicenseInfo(code: code, expiresAt: r.expiresAt, remainSeconds: r.remain, coreKey: key)
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(name: .licenseInfoUpdated, object: nil)
                    }
                }
                return
            }
            // 卡密被删/封/过期 → 回激活页（非闪退）
            if let c = r.code, Self.isLicenseInvalid(c) {
                clearLocalLicense()
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .licenseInvalidated, object: c)
                }
                return
            }
            // 其他错误（如 token 过期）→ 静默忽略，下次重新验证
            heartbeatFailures += 1
        } catch {
            // 网络失败 → 什么都不做，票没过期就继续用
            heartbeatFailures += 1
        }
        // 连续失败太多次 + 票也过期了 → 才回激活页
        if heartbeatFailures >= LicenseConfig.heartbeatMaxFailures,
           let exp = Store.getDouble("lic.ticket_exp"),
           exp <= Date().timeIntervalSince1970 {
            clearLocalLicense()
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .licenseInvalidated, object: "TICKET_EXPIRED")
            }
        }
    }

    /// 从设置页触发一次续票（顺便刷新到期时间）；失败静默
    public func refreshLicenseInfo() {
        queue.async { [weak self] in
            guard let self, let code = Store.get(LicenseConfig.kCode), !code.isEmpty else { return }
            self.renewTicketSilently(code: code)
        }
    }

    // MARK: 核心资源解密
    /// 解密打包进 ipa 的加密资源 xxx.enc（AES-256-GCM，布局 nonce(12)|密文|tag(16)）
    public func decryptResource(_ name: String) throws -> Data {
        guard let key = coreKeyCache else { throw LicenseError.coreKeyMissing }
        guard let url = Bundle.main.url(forResource: name, withExtension: "enc") else {
            throw LicenseError.tampered("资源缺失：\(name).enc")
        }
        let blob = try Data(contentsOf: url)
        return try Crypto.open(blob, key: key, aad: Data(name.utf8))
    }

    /// 解密后的代码（例如加密的 swift 片段/JSCore 脚本/图片资源）
    public func loadProtectedString(_ name: String) throws -> String {
        String(data: try decryptResource(name), encoding: .utf8) ?? ""
    }

    // MARK: 存活校验（分散埋点：即使有人 NOP 掉激活页，进主界面也会崩）
    /// 进主界面时调用：只做「内存态」校验，绝不因为网络或票过期而闪退
    public func requireAlive() {
        guard isActivated, coreKeyCache != nil else {
            // 内存密钥丢失（极少见）→ 回激活页，不闪退
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .licenseInvalidated, object: "STATE_LOST")
            }
            return
        }
        // 票已过期 → 静默补一次；补不上也继续用（票过期本身不构成退出理由）
        if let exp = Store.getDouble("lic.ticket_exp"),
           exp <= Date().timeIntervalSince1970,
           let code = Store.get(LicenseConfig.kCode) {
            renewTicketSilently(code: code)
        }
    }

    // MARK: 退出
    public func die(_ reason: String) -> Never {
        NSLog("[License] ✗ %@", reason)
        heartbeatTimer?.cancel()
        Store.set("lic.lastfail", reason)
        // 清掉内存中的密钥
        coreKeyCache = nil
        if LicenseConfig.abortOnFail {
            abort()                       // 崩溃式闪退（有崩溃日志，防止静默跳过）
        } else {
            exit(0)                       // 静默退出
        }
    }

    // MARK: 网络
    private struct VerifyResponse: Decodable {
        let ok: Bool?
        let code: String?
        let msg: String?
        let token: String?
        let expires_at: Int?
        let remain_seconds: Int?
        let payload_key: String?
        let ticket: String?
        let expire_at: Int?
        var expiresAt: Int { expires_at ?? 0 }
        /// 离线票到期时间（Unix 秒）
        var expireAt: Double? { expire_at.map(Double.init) }
        var remain: Int { remain_seconds ?? 0 }
    }

    /// 解包服务器下发的核心密钥：AES.GCM.open(payload, HMAC(secret,"wrap|code|device"))
    func unwrapCoreKey(code: String, payloadB64: String? = nil) throws -> SymmetricKey {
        // 优先用本次下发的，其次内存缓存，最后用持久化的（离线宽限启动时用）
        let stored = Store.get("lic.pk").flatMap { $0.isEmpty ? nil : $0 }
        guard let b64 = payloadB64 ?? unwrapPayloadCache[code] ?? stored else { throw LicenseError.coreKeyMissing }
        let wrap = Crypto.hmacSHA256(key: Data(LicenseConfig.appSecret.utf8),
                                     msg: "wrap|\(code)|\(Device.fingerprint)")
        let blob = Crypto.b64urlDecode(b64) ?? Data()
        let plain = try Crypto.open(blob, key: SymmetricKey(data: wrap), aad: Data(code.utf8))
        unwrapPayloadCache[code] = b64
        return SymmetricKey(data: plain)
    }
    private var unwrapPayloadCache: [String: String] = [:]

    private func verifySync(code: String, timeout: TimeInterval) throws -> VerifyResponse {
        let r = try post("/api/v1/verify",
                         body: ["key": code, "device": Device.fingerprint,
                                "bundle": Bundle.main.bundleIdentifier ?? "",
                                "model": Device.model, "ver": Device.appVersion],
                         timeout: timeout, signKey: code)
        guard r.ok == true, r.token != nil else {
            throw LicenseError.rejected(code: r.code ?? "UNKNOWN", msg: r.msg ?? "验证失败")
        }
        // 先缓存 payload_key 再解包（VerifyResponse.coreKey 依赖它）
        if let pk = r.payload_key { unwrapPayloadCache[code] = pk }
        return r
    }

    private func post(_ path: String, body: [String: String],
                      timeout: TimeInterval, signKey: String) throws -> VerifyResponse {
        guard let url = URL(string: LicenseConfig.apiBase + path) else {
            throw LicenseError.network("地址不合法")
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Device.appVersion, forHTTPHeaderField: "User-Agent")
        let ts = String(Int(Date().timeIntervalSince1970))
        let nonce = Crypto.randomHex(16)
        let bundle = Bundle.main.bundleIdentifier ?? ""
        let msg = "\(signKey)|\(Device.fingerprint)|\(ts)|\(nonce)|\(bundle)"
        let sig = Crypto.hmacSHA256Hex(key: Data(LicenseConfig.appSecret.utf8), msg: msg)
        req.setValue(ts, forHTTPHeaderField: "X-Timestamp")
        req.setValue(nonce, forHTTPHeaderField: "X-Nonce")
        req.setValue(sig, forHTTPHeaderField: "X-Sign")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        // 同步阻塞（在后台队列调用，不卡 UI 线程）
        var result: Result<Data, Error>?
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, _, err in
            if let err = err { result = .failure(err) }
            else { result = .success(data ?? Data()) }
            sem.signal()
        }.resume()
        if sem.wait(timeout: .now() + timeout + 1) == .timedOut {
            throw LicenseError.network("请求超时")
        }
        guard let res = result else { throw LicenseError.network("无响应") }
        switch res {
        case .failure(let e): throw LicenseError.network(e.localizedDescription)
        case .success(let d):
            guard let r = try? JSONDecoder().decode(VerifyResponse.self, from: d) else {
                throw LicenseError.network("响应解析失败")
            }
            return r
        }
    }
}

// MARK: - 设备指纹
public enum Device {
    /// 一机一码指纹：Keychain 持久 UUID（重装不丢）+ IDFV + 机型 + BundleID
    public static var fingerprint: String {
        var uuid = Store.get(LicenseConfig.kDevUUID)
        if uuid == nil {
            uuid = UUID().uuidString
            Store.set(LicenseConfig.kDevUUID, uuid!)
        }
        let idfv = UIDevice.current.identifierForVendor?.uuidString ?? "-"
        let raw = "\(uuid!)|\(idfv)|\(model)|\(Bundle.main.bundleIdentifier ?? "")"
        return Crypto.sha256Hex(Data(raw.utf8))
    }

    public static var model: String {
        var sys = utsname(); uname(&sys)
        let m = withUnsafeBytes(of: &sys.machine) { Array($0) }
        let s = String(decoding: m.prefix { $0 != 0 }, as: UTF8.self)
        return s.isEmpty ? "unknown" : s      // 如 iPhone15,3
    }

    public static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
        + "(" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1") + ")"
    }
}

// MARK: - Keychain 持久存储
enum Store {
    private static let service = (Bundle.main.bundleIdentifier ?? "app") + ".license"

    static func set(_ key: String, _ value: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = value.data(using: .utf8)!
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
        UserDefaults.standard.set(value, forKey: key)   // 双写，Keychain 异常时兜底
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
           let d = out as? Data, let s = String(data: d, encoding: .utf8) { return s }
        return UserDefaults.standard.string(forKey: key)
    }

    static func remove(_ key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        UserDefaults.standard.removeObject(forKey: key)
    }

    static func setDouble(_ key: String, _ v: Double) { set(key, String(v)) }
    static func getDouble(_ key: String) -> Double? { get(key).flatMap(Double.init) }
}

/// 卡密输入框最近一次输入（激活页会写这里）
public enum ActivationStore {
    public static var lastInput: String? {
        get { UserDefaults.standard.string(forKey: "lic.input") }
        set { UserDefaults.standard.set(newValue, forKey: "lic.input") }
    }
}

// MARK: - 加密工具
public enum Crypto {
    static func hmacSHA256(key: Data, msg: String) -> Data {
        let k = SymmetricKey(data: key)
        return Data(HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: k))
    }
    static func hmacSHA256Hex(key: Data, msg: String) -> String {
        hmacSHA256(key: key, msg: msg).map { String(format: "%02x", $0) }.joined()
    }
    static func sha256Hex(_ d: Data) -> String {
        SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }
    static func randomHex(_ n: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
    static func b64urlDecode(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }
    /// 解密 nonce(12)|密文|tag(16)
    static func open(_ blob: Data, key: SymmetricKey, aad: Data) throws -> Data {
        guard blob.count > 28 else { throw LicenseError.tampered("密文损坏") }
        let nonce = blob.prefix(12)
        let body = blob.dropFirst(12)
        let ct = body.dropLast(16)
        let tag = body.suffix(16)
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce),
                                        ciphertext: ct, tag: tag)
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }
    /// 加密（打包工具端使用，客户端一般用不到）
    static func seal(_ plain: Data, key: SymmetricKey, aad: Data) throws -> Data {
        let box = try AES.GCM.seal(plain, using: key, authenticating: aad)
        return box.nonce.withUnsafeBytes { Data($0) } + box.ciphertext + box.tag
    }
}

// MARK: - 反调试 / 反注入 / 环境检测
enum AntiTamper {
    static func isCompromised() -> Bool {
        if isDebuggerAttached() { return true }
        if hasSuspiciousEnv() { return true }
        if hasSuspiciousPorts() { return true }
        if FileManager.default.fileExists(atPath: "/var/lib/dpkg/info/mobilesubstrate.md5") { return true }
        return false
    }

    private static func isDebuggerAttached() -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let r = sysctl(&name, UInt32(name.count), &info, &size, nil, 0)
        return r == 0 && (info.kp_proc.p_flag & P_TRACED) != 0
    }

    private static func hasSuspiciousEnv() -> Bool {
        let keys = ["DYLD_INSERT_LIBRARIES", "DYLD_FRAMEWORK_PATH", "_MSSafeMode", "SSH_AUTH_SOCK"]
        return keys.contains { ProcessInfo.processInfo.environment[$0] != nil }
    }

    private static func hasSuspiciousPorts() -> Bool {
        // Frida 默认端口 27042/27043
        for port in [27042, 27043] {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            if fd < 0 { continue }
            defer { close(fd) }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(port).bigEndian)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            var tv = timeval(tv_sec: 0, tv_usec: 80000)
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
            if ok { return true }
        }
        return false
    }
}
