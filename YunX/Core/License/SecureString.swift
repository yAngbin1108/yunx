//
//  SecureString.swift
//  云析 · 运行时字符串解密
//
//  作用：编译进二进制的敏感字符串（服务器地址、签名密钥）以密文形式存在，
//        `strings App` 搜不到明文，静态分析成本大幅提高。
//
//  配套工具：Tools/secure_strings.py
//      python3 Tools/secure_strings.py "https://xxx"     # 生成密文
//      python3 Tools/secure_strings.py --decrypt "xxx"   # 验证
//

import Foundation
import CryptoKit

enum SecureString {

    // 必须与 Tools/secure_strings.py 里的 BUNDLE_ID / SALT 一致
    private static let bundleId = "com.yunx.ios"
    private static let salt = "yunx-license-v1"

    private static let symmetricKey: SymmetricKey = {
        let raw = "\(bundleId)|\(salt)"
        return SymmetricKey(data: SHA256.hash(data: Data(raw.utf8)))
    }()

    /// 解密：输入 Base64(nonce || 密文 || tag)，输出明文
    static func decode(_ b64: String) -> String {
        guard let data = Data(base64Encoded: b64), data.count > 28 else { return "" }
        let nonce = data.prefix(12)
        let body = data.dropFirst(12)
        guard let box = try? AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce),
                                               ciphertext: body.dropLast(16),
                                               tag: body.suffix(16)),
              let plain = try? AES.GCM.open(box, using: symmetricKey),
              let text = String(data: plain, encoding: .utf8) else {
            return ""
        }
        return text
    }
}
