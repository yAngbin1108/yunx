// YunX iOS —— 隐私空间密钥层（密码版，不依赖面容 ID / 钥匙串）
//
// 之前用 Keychain + userPresence 的方案在部分设备上 SecItemAdd 直接失败，
// 改成「纯密码」：
//
//   密码 ──PBKDF2-SHA256(210k, salt)──▶ KEK ──AES-GCM 解封──▶ masterKey(32B)
//   恢复码 ─PBKDF2-SHA256(210k, rsalt)─▶ KEK2 ──AES-GCM 解封──▶ masterKey
//
//   * masterKey 随机生成后永不改变，改密码只重新包一层，不用重加密所有文件
//   * 两层封印的 AAD 都是「设备码」→ 密码包和设备绑定，拷到别的设备解不开
//   * meta.json 只放盐、包裹后的密文、校验值 —— 没有密码谁也算不出来
//   * 校验值 verifier = SHA256(masterKey ‖ 常量)，随 meta 上传服务器，
//     用于「忘记密码」时确认身份；它不是密码，也不能反推密码
//
// 忘记密码的唯一出路是恢复码（20 位，设置时生成，请让用户保存好）。
import Foundation
import CryptoKit
import CommonCrypto

// MARK: - 错误

enum VaultAuthError: LocalizedError {
    case wrongPassword
    case wrongRecoveryCode
    case notInitialized
    case alreadyInitialized
    case weakPassword
    case io(String)

    var errorDescription: String? {
        switch self {
        case .wrongPassword: return "密码不对"
        case .wrongRecoveryCode: return "恢复码不对"
        case .notInitialized: return "隐私空间还没设置密码"
        case .alreadyInitialized: return "隐私空间已经设置过密码"
        case .weakPassword: return "密码至少 6 位"
        case .io(let detail): return detail
        }
    }
}

// MARK: - 元数据（明文，但只有盐和密文）

struct VaultMeta: Codable, Equatable {
    var version: Int = 1
    var salt: Data
    var iterations: Int
    var wrappedMaster: Data
    var recoverySalt: Data
    var recoveryWrapped: Data
    var verifier: String
    var deviceId: String
    var createdAt: Double
    var escrowed: Bool = false
}

// MARK: - 实现

enum VaultSecrets {
    static let iterations = 210_000
    private static let verifyTag = Data("yunx-vault-verify-v1".utf8)

    private static var root: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vault", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var metaURL: URL { root.appendingPathComponent("meta.json") }

    static var deviceId: String { Device.fingerprint }

    // MARK: 读取 / 写入

    static func loadMeta() -> VaultMeta? {
        guard let data = try? Data(contentsOf: metaURL) else { return nil }
        return try? JSONDecoder().decode(VaultMeta.self, from: data)
    }

    static var isInitialized: Bool { loadMeta() != nil }

    private static func save(_ meta: VaultMeta) throws {
        let data = try JSONEncoder().encode(meta)
        do {
            try data.write(to: metaURL, options: .atomic)
        } catch {
            throw VaultAuthError.io("写入 meta 失败：\(error.localizedDescription)")
        }
    }

    // MARK: 首次设置

    /// 返回恢复码（请立刻展示给用户抄走）
    static func setup(password: String) throws -> String {
        guard password.count >= 6 else { throw VaultAuthError.weakPassword }
        guard !isInitialized else { throw VaultAuthError.alreadyInitialized }

        let master = SymmetricKey(size: .bits256)
        let masterData = master.withUnsafeBytes { Data($0) }

        var salt = randomBytes(16)
        let kek = try deriveKey(password: password, salt: salt)
        let wrapped = try wrap(masterData, using: kek)

        var recoverySalt = randomBytes(16)
        let code = makeRecoveryCode()
        let kek2 = try deriveKey(password: normalize(code), salt: recoverySalt)
        let wrapped2 = try wrap(masterData, using: kek2)

        var meta = VaultMeta(
            salt: salt,
            iterations: iterations,
            wrappedMaster: wrapped,
            recoverySalt: recoverySalt,
            recoveryWrapped: wrapped2,
            verifier: verifier(for: masterData),
            deviceId: deviceId,
            createdAt: Date().timeIntervalSince1970
        )
        try save(meta)

        // 顺手上传一份到服务器（失败不影响本地使用）
        Task.detached { try? await VaultEscrow.upload(meta: meta) }
        meta.escrowed = false
        salt.resetBytes(in: 0..<salt.count)
        recoverySalt.resetBytes(in: 0..<recoverySalt.count)
        return code
    }

    // MARK: 解锁

    static func unlock(password: String) throws -> SymmetricKey {
        guard let meta = loadMeta() else { throw VaultAuthError.notInitialized }
        let kek = try deriveKey(password: password, salt: meta.salt, iterations: meta.iterations)
        guard let masterData = try? unwrap(meta.wrappedMaster, using: kek) else {
            throw VaultAuthError.wrongPassword
        }
        return SymmetricKey(data: masterData)
    }

    /// 用恢复码解锁（忘记密码时）
    static func unlock(recoveryCode code: String) throws -> SymmetricKey {
        guard let meta = loadMeta() else { throw VaultAuthError.notInitialized }
        let kek = try deriveKey(password: normalize(code), salt: meta.recoverySalt, iterations: meta.iterations)
        guard let masterData = try? unwrap(meta.recoveryWrapped, using: kek) else {
            throw VaultAuthError.wrongRecoveryCode
        }
        return SymmetricKey(data: masterData)
    }

    /// 已解锁的情况下改密码：只重新包裹 masterKey，不动任何文件
    @discardableResult
    static func changePassword(new: String, masterData: Data) throws -> VaultMeta? {
        guard new.count >= 6 else { throw VaultAuthError.weakPassword }
        guard var meta = loadMeta() else { throw VaultAuthError.notInitialized }
        let salt = randomBytes(16)
        let kek = try deriveKey(password: new, salt: salt)
        meta.salt = salt
        meta.wrappedMaster = try wrap(masterData, using: kek)
        meta.verifier = verifier(for: masterData)
        meta.deviceId = deviceId
        try save(meta)
        Task.detached { try? await VaultEscrow.upload(meta: meta) }
        return meta
    }

    /// 用恢复码重置密码（忘记密码 → 拿回数据 → 重设）
    static func resetPassword(new: String, recoveryCode code: String) throws -> SymmetricKey {
        guard new.count >= 6 else { throw VaultAuthError.weakPassword }
        guard var meta = loadMeta() else { throw VaultAuthError.notInitialized }
        let kek2 = try deriveKey(password: normalize(code), salt: meta.recoverySalt, iterations: meta.iterations)
        guard let masterData = try? unwrap(meta.recoveryWrapped, using: kek2) else {
            throw VaultAuthError.wrongRecoveryCode
        }
        let salt = randomBytes(16)
        let kek = try deriveKey(password: new, salt: salt)
        meta.salt = salt
        meta.wrappedMaster = try wrap(masterData, using: kek)
        meta.verifier = verifier(for: masterData)
        try save(meta)
        Task.detached { try? await VaultEscrow.upload(meta: meta) }
        return SymmetricKey(data: masterData)
    }

    /// 清除（用于「彻底删除隐私空间」）
    static func destroy() {
        try? FileManager.default.removeItem(at: metaURL)
    }

    // MARK: 密码学原语

    static func deriveKey(password: String, salt: Data, iterations: Int = iterations) throws -> SymmetricKey {
        var derived = Data(count: 32)
        let status: Int32 = derived.withUnsafeMutableBytes { outRaw in
            salt.withUnsafeBytes { saltRaw in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    password, password.utf8.count,
                    saltRaw.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    outRaw.bindMemory(to: UInt8.self).baseAddress, 32
                )
            }
        }
        guard status == kCCSuccess else {
            throw VaultAuthError.io("密钥派生失败（\(status)）")
        }
        defer { derived.resetBytes(in: 0..<derived.count) }
        return SymmetricKey(data: derived)
    }

    private static func wrap(_ plain: Data, using key: SymmetricKey) throws -> Data {
        let sealed = try AES.GCM.seal(plain, using: key, authenticating: aad)
        guard let combined = sealed.combined else { throw VaultAuthError.io("封装失败") }
        return combined
    }

    private static func unwrap(_ data: Data, using key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: data)
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }

    /// 和设备码绑定：换机/改设备码后，旧密码包直接解不开（AAD 不匹配）
    private static var aad: Data { Data("vault|\(deviceId)".utf8) }

    private static func verifier(for masterData: Data) -> String {
        var hasher = SHA256()
        hasher.update(data: masterData)
        hasher.update(data: verifyTag)
        return Data(hasher.finalize()).base64EncodedString()
    }

    private static func randomBytes(_ count: Int) -> Data {
        var data = Data(count: count)
        _ = data.withUnsafeMutableBytes { raw in
            SecRandomCopyBytes(kSecRandomDefault, count, raw.baseAddress!)
        }
        return data
    }

    // MARK: 恢复码

    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func makeRecoveryCode() -> String {
        let chars = (0..<20).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] }
        return stride(from: 0, to: 20, by: 4)
            .map { String(chars[$0..<min($0 + 4, 20)]) }
            .joined(separator: "-")
    }

    /// 去掉分隔符并纠正常见手抄错误（O→0、I/L→1、U→V）后按大写比对
    static func normalize(_ code: String) -> String {
        var text = code.uppercased()
        for (from, to) in [("O", "0"), ("I", "1"), ("L", "1"), ("U", "V"), (" ", ""), ("-", "")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        return text
    }
}
