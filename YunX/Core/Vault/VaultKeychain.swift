// YunX iOS —— 隐私空间主密钥
//
// 密钥只存在于 Keychain，32 字节随机，Attribute = WhenUnlockedThisDeviceOnly：
//   * 不进 iCloud 备份、不跟设备迁移
//   * 设备锁定时读不到（后台被杀也不怕）
//   * 访问控制优先用「用户在场」（Face ID / 指纹 / 设备密码），失败才降级为
//     「解锁即可读」，绝不把密钥落盘到文件里
import Foundation
import CryptoKit
import Security
import LocalAuthentication

enum VaultKeychainError: LocalizedError {
    case cancelled
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: return "已取消"
        case .unavailable(let detail): return detail
        }
    }
}

enum VaultKeychain {
    private static let service = "com.yunx.vault"
    private static let account = "master-key"
    private static let legacyAccount = "master-key-legacy"
    private static let prompt = "解锁隐私空间"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static var exists: Bool {
        var query = baseQuery
        query[kSecReturnData as String] = false
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIAllow
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    /// 取（必要时创建）主密钥。会触发 Face ID / 设备密码。
    static func loadOrCreate() throws -> SymmetricKey {
        if let key = try load(prompt: prompt) { return key }

        // 新建：先用带访问控制的条目，失败（模拟器/无生物识别）退到纯 Keychain
        var keyData = Data(count: 32)
        let filled = keyData.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, 32, base)
        }
        guard filled == errSecSuccess else {
            throw VaultKeychainError.unavailable("无法生成随机密钥")
        }

        var accessError: Unmanaged<CFError>?
        let access = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            .userPresence,
            &accessError
        )

        var query = baseQuery
        query[kSecValueData as String] = keyData
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        if let access {
            query[kSecAttrAccessControl as String] = access
        }
        var status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try? delete()
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw VaultKeychainError.unavailable("写入钥匙串失败（\(status)）")
        }
        defer { keyData.resetBytes(in: 0..<keyData.count) }
        return SymmetricKey(data: keyData)
    }

    /// 仅解锁（不创建）
    static func unlock() throws -> SymmetricKey {
        guard let key = try load(prompt: prompt) else {
            throw VaultKeychainError.unavailable("没有隐私空间密钥，请先在设置里启用")
        }
        return key
    }

    private static func load(prompt: String) throws -> SymmetricKey? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseOperationPrompt as String] = prompt

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, data.count == 32 else {
                throw VaultKeychainError.unavailable("钥匙串里的密钥长度异常")
            }
            return SymmetricKey(data: data)
        case errSecItemNotFound:
            return nil
        case errSecUserCanceled, errSecAuthFailed:
            throw VaultKeychainError.cancelled
        default:
            throw VaultKeychainError.unavailable("读取钥匙串失败（\(status)）")
        }
    }

    static func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VaultKeychainError.unavailable("删除密钥失败（\(status)）")
        }
    }

    /// 设备是否具备生物识别/密码（决定 UI 文案）
    static var biometryDescription: String {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return "设备密码"
        }
        switch context.biometryType {
        case .faceID: return "面容 ID"
        case .touchID: return "触控 ID"
        case .opticID: return "光学 ID"
        default: return "设备密码"
        }
    }
}
