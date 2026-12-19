// YunX iOS —— 云下发（Remote Config）
//
// 设计目标：每次卡密验证成功后，从服务端拉一份「签名配置」，用来动态换接口地址、
// 开关功能、推公告、卡最低版本。它只能下「数据」，绝不能下「代码」（App Store 2.5.2）。
//
// 安全模型：
//   * 服务端返回 {"p": base64(JSON), "s": base64(Ed25519 签名)}
//   * 客户端用内置公钥验签，签名覆盖 p 的原始字节 —— 不做 JSON 规范化，避免序列化差异
//   * 验签失败一律丢弃（含缓存），退回上一次已验证的配置或内置默认值
//   * 只允许 https；host 改写只改 scheme+host+port，路径沿用原请求
import Foundation
import Combine
import CryptoKit

// MARK: - 配置模型

struct RemoteHostRule: Codable, Equatable {
    /// 目标 host（如 drive-pc.quark.cn）
    let host: String
    /// 替换后的基址（如 https://edge.example.com/proxy/quark）
    let base: String
}

struct RemoteConfig: Codable, Equatable {
    var schema: Int = 1
    /// 签发时间（unix 秒）
    var issuedAt: Int = 0
    /// 有效期（秒），过期后仍可用但会提示刷新失败
    var ttl: Int = 86_400
    /// 公告（纯文本，最多 200 字）
    var notice: String?
    /// 最低支持版本，低于它提示更新
    var minVersion: String?
    /// 更新地址
    var updateURL: String?
    /// 功能开关
    var flags: [String: Bool] = [:]
    /// 接口改写规则
    var hosts: [RemoteHostRule] = []
    /// 卡密服务端的备用地址（验卡失败时轮换）
    var licenseEndpoints: [String] = []

    var isExpired: Bool {
        let now = Int(Date().timeIntervalSince1970)
        return issuedAt + ttl < now
    }

    static let empty = RemoteConfig()
}

private struct RemoteEnvelope: Codable {
    let p: String
    let s: String
}

// MARK: - 验签 + 缓存

enum RemoteConfigStore {
    /// 内置公钥（Ed25519，32 字节 base64）。留空 = 只接受带合法签名的包（会全部拒绝），
    /// 所以上线前必须用 Tools/remote_keys.py 生成并替换，或写进 Info.plist 的 RemoteConfigPubKey。
    static var publicKeyBase64: String {
        if let value = Bundle.main.object(forInfoDictionaryKey: "RemoteConfigPubKey") as? String,
           !value.isEmpty { return value }
        return ""
    }

    /// 内置默认服务端（与 LicenseConfig.apiBase 的明文版本，仅用于拼 /config）
    static let defaultBase = "https://kami-license.2937190056.workers.dev"

    static var bootstrapURLs: [String] {
        var urls: [String] = []
        if let list = Bundle.main.object(forInfoDictionaryKey: "RemoteConfigURLs") as? [String] {
            urls.append(contentsOf: list.filter { !$0.isEmpty })
        }
        // 兜底：卡密服务端同域（内置默认地址）
        if !defaultBase.isEmpty { urls.append(defaultBase + "/config") }
        var seen = Set<String>()
        return urls.filter { seen.insert($0).inserted }
    }

    private static var cacheURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YunX", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("remote-config.json")
    }

    /// 校验并解码一段响应体；失败返回 nil（不抛错，调用方静默降级）
    static func decode(_ data: Data, now: Int = Int(Date().timeIntervalSince1970)) -> RemoteConfig? {
        guard let keyData = Data(base64Encoded: publicKeyBase64), keyData.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            return nil
        }
        guard let envelope = try? JSONDecoder().decode(RemoteEnvelope.self, from: data),
              let payloadData = Data(base64Encoded: envelope.p),
              let signature = Data(base64Encoded: envelope.s),
              let config = try? JSONDecoder().decode(RemoteConfig.self, from: payloadData) else {
            return nil
        }
        guard key.isValidSignature(signature, for: payloadData) else { return nil }
        // 时钟回拨保护：签发时间不能来自未来 1 天以外
        guard config.issuedAt <= now + 86_400 else { return nil }
        return config
    }

    static func loadCached() -> RemoteConfig? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        guard let config = decode(data) else {
            try? FileManager.default.removeItem(at: cacheURL)
            return nil
        }
        return config
    }

    static func save(_ data: Data) {
        try? data.write(to: cacheURL, options: .atomic)
    }

    static func clearCache() {
        try? FileManager.default.removeItem(at: cacheURL)
    }
}

// MARK: - 全局 host 改写（HTTPClient 的唯一改动点）

/// 网络层用的进程级映射表。由 RemoteConfigService 在配置生效时写入，
/// 每个请求发出前只做一次 scheme+host 替换，不改路径和 query。
enum HostOverrides {
    private static let lock = NSLock()
    private static var table: [String: URLComponents] = [:]

    static func apply(_ rules: [RemoteHostRule]) {
        var next: [String: URLComponents] = [:]
        for rule in rules {
            guard let base = URL(string: rule.base),
                  let scheme = base.scheme?.lowercased(), scheme == "https",
                  let host = base.host else { continue }
            var comps = URLComponents()
            comps.scheme = scheme
            comps.host = host
            comps.port = base.port
            comps.path = base.path
            next[rule.host.lowercased()] = comps
        }
        lock.lock(); table = next; lock.unlock()
    }

    static func rewrite(_ url: URL) -> URL {
        guard let host = url.host?.lowercased() else { return url }
        lock.lock()
        let rule = table[host]
        lock.unlock()
        guard let rule, var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        comps.scheme = rule.scheme
        comps.host = rule.host
        comps.port = rule.port
        var prefix = rule.path
        while prefix.hasSuffix("/") { prefix.removeLast() }
        comps.path = prefix + comps.path
        return comps.url ?? url
    }
}

// MARK: - 服务

@MainActor
final class RemoteConfigService: ObservableObject {
    static let shared = RemoteConfigService()

    @Published private(set) var config: RemoteConfig = .empty
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var refreshing = false
    /// 每次成功刷新 +1，UI 可以据此重绘
    @Published private(set) var revision = 0

    var notice: String? { config.notice?.isEmpty == false ? config.notice : nil }

    var minVersionBlocked: Bool {
        guard let min = config.minVersion, !min.isEmpty else { return false }
        return Version.compare(AppInfo.version, isOlderThan: min)
    }

    var updateURL: URL? { config.updateURL.flatMap(URL.init(string:)) }

    func flag(_ key: String, default fallback: Bool = false) -> Bool {
        config.flags[key] ?? fallback
    }

    /// 启动时先上缓存，保证离线也有可用配置
    func loadCached() {
        if let cached = RemoteConfigStore.loadCached() {
            apply(cached)
        }
    }

    /// 卡密验证成功后调用；失败不抛错，只是保留旧配置
    func refresh(force: Bool = false) async {
        guard !refreshing else { return }
        if !force, let last = lastRefresh, Date().timeIntervalSince(last) < 600 { return }
        refreshing = true
        defer { refreshing = false }

        var fields: [String: Any] = [
            "app": "yunx",
            "v": AppInfo.version,
            "build": AppInfo.build,
        ]
        if let code = LicenseGate.shared.info?.code { fields["code"] = code }

        for url in RemoteConfigStore.bootstrapURLs {
            guard url.lowercased().hasPrefix("https://") else { continue }
            do {
                let response = try await HTTPClient.shared.postJSON(
                    url, object: fields, headers: ["User-Agent": UserAgent.iPhone])
                guard response.isSuccess else {
                    lastError = "HTTP \(response.status)"
                    continue
                }
                guard let parsed = RemoteConfigStore.decode(response.data) else {
                    lastError = "配置验签失败"
                    continue
                }
                RemoteConfigStore.save(response.data)
                apply(parsed)
                lastRefresh = Date()
                lastError = nil
                return
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private func apply(_ new: RemoteConfig) {
        config = new
        HostOverrides.apply(new.hosts)
        revision &+= 1
    }

    /// 调试用：清掉缓存与当前配置
    func reset() {
        RemoteConfigStore.clearCache()
        apply(.empty)
        lastRefresh = nil
    }
}

// MARK: - 版本信息

enum AppInfo {
    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }
    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }
}

enum Version {
    /// 语义化比较：1.2.10 > 1.2.9；非数字段按字符串比
    static func compare(_ lhs: String, isOlderThan rhs: String) -> Bool {
        let a = lhs.split(separator: ".").map(String.init)
        let b = rhs.split(separator: ".").map(String.init)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : "0"
            let y = i < b.count ? b[i] : "0"
            if let nx = Int(x), let ny = Int(y) {
                if nx != ny { return nx < ny }
            } else if x != y {
                return x < y
            }
        }
        return false
    }
}
