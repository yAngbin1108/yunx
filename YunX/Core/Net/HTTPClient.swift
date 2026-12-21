// YunX iOS
import Foundation

/// 一次请求的原始响应（需要读 Location / Set-Cookie / Content-Range 时用）。
struct RawResponse {
    let status: Int
    let data: Data
    /// 响应头，键统一小写
    let headers: [String: String]
    let finalURL: URL?
    /// 拆分后的 Set-Cookie（name=value）
    let cookies: [String: String]
    /// 原始 Cookie 对象（115 要按 path 挑 CDN Cookie）
    var rawCookies: [HTTPCookie] = []

    var text: String { String(decoding: data, as: UTF8.self) }
    var isSuccess: Bool { (200..<300).contains(status) }
    func header(_ name: String) -> String? { headers[name.lowercased()] }
}

enum HTTPError: LocalizedError {
    case invalidURL(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let url): return "无效的地址：\(url)"
        case .network(let message): return "网络请求失败：\(message)"
        }
    }
}

/// 全局 HTTP 客户端。
///
/// ★ 不使用系统 Cookie 存储：各平台的 Cookie 由调用方显式拼进请求头（与安卓版 OkHttp 一致），
///   否则 A 平台下发的 Cookie 会悄悄带到 B 平台请求里，排查起来非常痛苦。
final class HTTPClient {
    static let shared = HTTPClient()

    private let follow: URLSession
    private let noFollow: URLSession
    /// TLS 1.2 兜底会话：个别网络/中间设备会重置 TLS 1.3 握手，重试时降级到 TLS 1.2 往往能通
    private let followTLS12: URLSession
    private let noFollowTLS12: URLSession

    private static func makeConfig(tls12: Bool) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 90
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        if tls12 { config.tlsMaximumSupportedProtocolVersion = .TLSv12 }
        return config
    }

    private init() {
        let config = Self.makeConfig(tls12: false)
        let config12 = Self.makeConfig(tls12: true)
        follow = URLSession(configuration: config)
        noFollow = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        followTLS12 = URLSession(configuration: config12)
        noFollowTLS12 = URLSession(configuration: config12, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }

    /// 可以重试的瞬时网络错误（连接被重置 / 握手失败 / 超时 / 丢连接）
    private static func isTransientNetworkError(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        switch code {
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateNotYetValid,
             .networkConnectionLost, .timedOut, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    private func isTLSFailure(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return code == .secureConnectionFailed || code == .serverCertificateUntrusted
    }

    func send(
        _ urlString: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        followRedirects: Bool = true,
        timeout: TimeInterval = 20,
        skipHostOverride: Bool = false
    ) async throws -> RawResponse {
        guard let raw = URL(string: urlString) else { throw HTTPError.invalidURL(urlString) }
        // 云下发：把已知域名改写到下发指定的出口（只换 scheme/host/port，路径不变）
        let url = skipHostOverride ? raw : HostOverrides.rewrite(raw)
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let host = url.host ?? url.absoluteString
        var response: URLResponse?
        var data = Data()
        var lastError: Error?
        // 最多 3 次：前两次原样重试（瞬时握手重置），第三次遇到 SSL 失败时降级 TLS 1.2 再试
        for attempt in 0..<3 {
            let session: URLSession
            if attempt == 2 && lastError.map({ isTLSFailure($0) }) == true {
                session = followRedirects ? followTLS12 : noFollowTLS12
            } else {
                session = followRedirects ? follow : noFollow
            }
            do {
                let result = try await session.data(for: request)
                data = result.0
                response = result.1
                lastError = nil
                break
            } catch {
                if (error as? URLError)?.code == .cancelled { throw CancellationError() }
                lastError = error
                if !Self.isTransientNetworkError(error) || attempt == 2 { break }
                // 关闭连接后重试（避免复用被中间设备掐断的旧连接）
                try? await Task.sleep(nanoseconds: UInt64(450_000_000 * (attempt + 1)))
            }
        }
        guard let response else {
            let err = lastError ?? URLError(.unknown)
            // 云下发改写的出口握手失败时，退回直连原始域名再试一次
            if isTLSFailure(err), !skipHostOverride, url != raw {
                return try await send(urlString, method: method, headers: headers, body: body,
                                      followRedirects: followRedirects, timeout: timeout, skipHostOverride: true)
            }
            let ssl = isTLSFailure(err)
            let hint = ssl ? "（SSL 握手失败：请检查网络/代理，切换 Wi-Fi 或流量后重试）" : ""
            throw HTTPError.network("\(host)：\(err.localizedDescription)\(hint)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw HTTPError.network("非 HTTP 响应")
        }
        var lowered: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            lowered["\(key)".lowercased()] = "\(value)"
        }
        var cookies: [String: String] = [:]
        let fields = http.allHeaderFields.reduce(into: [String: String]()) { $0["\($1.key)"] = "\($1.value)" }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        for cookie in parsed {
            cookies[cookie.name] = cookie.value
        }
        return RawResponse(status: http.statusCode, data: data, headers: lowered, finalURL: http.url, cookies: cookies, rawCookies: parsed)
    }

    /// POST application/x-www-form-urlencoded
    func postForm(
        _ url: String,
        fields: [(String, String)],
        headers: [String: String] = [:],
        followRedirects: Bool = true
    ) async throws -> RawResponse {
        var merged = headers
        merged["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
        return try await send(url, method: "POST", headers: merged, body: Self.formEncode(fields), followRedirects: followRedirects)
    }

    /// POST application/json
    func postJSON(
        _ url: String,
        object: Any,
        headers: [String: String] = [:]
    ) async throws -> RawResponse {
        var merged = headers
        merged["Content-Type"] = "application/json"
        let body = try JSONSerialization.data(withJSONObject: object)
        return try await send(url, method: "POST", headers: merged, body: body)
    }

    static func formEncode(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        let text = fields.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(text.utf8)
    }

    static func queryEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// 常用 UA
enum UserAgent {
    /// 桌面 Chrome：多数站点的分享页用桌面 UA 返回完整 SSR
    static let chrome =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    /// iPhone Safari：抖音分享页走 iOS UA 返回的 SSR 结构最稳
    static let iPhone =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
}
