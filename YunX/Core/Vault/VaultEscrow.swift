// YunX iOS —— 隐私空间恢复包上传（防忘记密码）
//
// 上传的是什么：盐、两次包裹后的 masterKey（密码包 / 恢复码包）、校验值、设备码。
// 不含密码、不含 masterKey 明文、不含任何文件内容。
// 服务端能做的：确认「这台设备 + 这个校验值」对得上（身份核对），以及给用户找回恢复码包；
// 服务端不能做的：解开隐私空间（AAD 绑设备码，且没有密码/恢复码）。
import Foundation
import CryptoKit

enum VaultEscrowError: LocalizedError {
    case notConfigured
    case rejected(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "没有配置卡密服务器"
        case .rejected(let message): return message
        case .network(let message): return "网络异常：\(message)"
        }
    }
}

enum VaultEscrow {
    private static var endpoint: String? {
        let base = LicenseConfig.apiBase
        guard !base.isEmpty else { return nil }
        return (base.hasSuffix("/") ? base : base + "/") + "vault/escrow"
    }

    struct Payload: Codable {
        let device: String
        let verifier: String
        let salt: String
        let iterations: Int
        let wrapped: String
        let recoverySalt: String
        let recoveryWrapped: String
        let createdAt: Double
    }

    /// 上传/覆盖本机的恢复包
    static func upload(meta: VaultMeta) async throws {
        guard let endpoint, let url = URL(string: endpoint) else { throw VaultEscrowError.notConfigured }
        let payload = Payload(
            device: meta.deviceId,
            verifier: meta.verifier,
            salt: meta.salt.base64EncodedString(),
            iterations: meta.iterations,
            wrapped: meta.wrappedMaster.base64EncodedString(),
            recoverySalt: meta.recoverySalt.base64EncodedString(),
            recoveryWrapped: meta.recoveryWrapped.base64EncodedString(),
            createdAt: meta.createdAt
        )
        let body = try JSONEncoder().encode(payload)
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in try signedHeaders(method: "POST", device: meta.deviceId, body: body) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw VaultEscrowError.network("非 HTTP 响应") }
        guard (200..<300).contains(http.statusCode) else {
            let text = String(decoding: data.prefix(200), as: UTF8.self)
            throw VaultEscrowError.rejected("上传被拒绝（\(http.statusCode)）\(text)")
        }
    }

    /// 重装/换机后把恢复包拉回来（设备码一致才有效）
    static func fetch(deviceId: String) async throws -> VaultMeta? {
        guard let endpoint, var comps = URLComponents(string: endpoint) else { throw VaultEscrowError.notConfigured }
        comps.queryItems = [URLQueryItem(name: "device", value: deviceId)]
        guard let url = comps.url else { throw VaultEscrowError.notConfigured }
        var request = URLRequest(url: url, timeoutInterval: 20)
        for (key, value) in try signedHeaders(method: "GET", device: deviceId, body: Data()) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw VaultEscrowError.network("非 HTTP 响应") }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else {
            throw VaultEscrowError.rejected("读取失败（\(http.statusCode)）")
        }
        struct Response: Codable {
            let device: String
            let verifier: String
            let salt: String
            let iterations: Int
            let wrapped: String
            let recoverySalt: String
            let recoveryWrapped: String
            let createdAt: Double
        }
        let row = try JSONDecoder().decode(Response.self, from: data)
        guard let salt = Data(base64Encoded: row.salt),
              let wrapped = Data(base64Encoded: row.wrapped),
              let recoverySalt = Data(base64Encoded: row.recoverySalt),
              let recoveryWrapped = Data(base64Encoded: row.recoveryWrapped) else {
            throw VaultEscrowError.rejected("恢复包格式不对")
        }
        return VaultMeta(salt: salt, iterations: row.iterations, wrappedMaster: wrapped,
                         recoverySalt: recoverySalt, recoveryWrapped: recoveryWrapped,
                         verifier: row.verifier, deviceId: row.device,
                         createdAt: row.createdAt, escrowed: true)
    }

    // MARK: 鉴权
    // X-Sig = hex(HMAC-SHA256(appSecret, "vault|device|ts|nonce|sha256hex(body)"))

    private static func signedHeaders(method: String, device: String, body: Data) throws -> [String: String] {
        let secret = LicenseConfig.appSecret
        guard !secret.isEmpty else { throw VaultEscrowError.notConfigured }
        let ts = String(Int(Date().timeIntervalSince1970))
        let nonce = UUID().uuidString.lowercased()
        let bodyHash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let message = "vault|\(device)|\(ts)|\(nonce)|\(bodyHash)"
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
        let signature = mac.map { String(format: "%02x", $0) }.joined()
        return [
            "X-Device": device,
            "X-Ts": ts,
            "X-Nonce": nonce,
            "X-Sig": signature,
        ]
    }
}
