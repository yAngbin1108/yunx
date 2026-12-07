// YunX iOS —— 隐私空间的磁盘加密格式
//
// 设计取舍：
//   * 不引第三方库，纯 CryptoKit（AES-256-GCM）
//   * 分块流式加解密，单块 1 MB，几百 MB 的视频也不会把内存吃满
//   * 每块独立随机 nonce + 块序号做 AAD —— 掉块、换序、截断都能被发现
//   * 文件头带明文长度，解密完做总长校验
//
// 格式：
//   "YXV1" | version(UInt16 LE = 1) | headerLen(UInt32 LE) | header JSON
//   反复：| plainLen(UInt32 LE) | nonce(12) | cipher(plainLen) | tag(16)
import Foundation
import CryptoKit

enum VaultCryptoError: LocalizedError {
    case notVaultFile
    case corrupt(String)
    case io(String)

    var errorDescription: String? {
        switch self {
        case .notVaultFile: return "不是隐私空间文件"
        case .corrupt(let detail): return "文件已损坏：\(detail)"
        case .io(let detail): return "读写失败：\(detail)"
        }
    }
}

struct VaultFileHeader: Codable {
    var name: String
    var ext: String
    var kind: String       // photo / video / file / other
    var plainBytes: Int64
    var createdAt: Double
}

enum VaultCrypto {
    static let magic = Data([0x59, 0x58, 0x56, 0x31])   // "YXV1"
    static let version: UInt16 = 1
    static let chunkSize = 1 << 20                        // 1 MB

    // MARK: 加密

    static func encrypt(source: URL, destination: URL, key: SymmetricKey,
                        header: VaultFileHeader,
                        progress: ((Double) -> Void)? = nil) throws {
        guard let input = try? FileHandle(forReadingFrom: source) else {
            throw VaultCryptoError.io(source.lastPathComponent)
        }
        defer { try? input.close() }

        var head = header
        if let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            head.plainBytes = Int64(size)
        }
        let headerData = try JSONEncoder().encode(head)

        FileManager.default.createFile(atPath: destination.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: destination) else {
            throw VaultCryptoError.io(destination.lastPathComponent)
        }
        defer { try? out.close() }

        var preamble = Data()
        preamble.append(magic)
        preamble.append(le16(version))
        preamble.append(le32(UInt32(headerData.count)))
        preamble.append(headerData)
        try out.write(contentsOf: preamble)

        let total = max(head.plainBytes, 1)
        var written: Int64 = 0
        var index: UInt32 = 0

        while true {
            let chunk = try input.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            let sealed = try AES.GCM.seal(chunk, using: key, authenticating: le32(index))
            guard let combined = sealed.combined else {
                throw VaultCryptoError.corrupt("GCM 组装失败")
            }
            // combined = nonce(12) | cipher | tag(16)
            var record = Data()
            record.append(le32(UInt32(chunk.count)))
            record.append(combined)
            try out.write(contentsOf: record)
            written += Int64(chunk.count)
            index &+= 1
            progress?(Double(written) / Double(total))
        }
    }

    // MARK: 解密

    @discardableResult
    static func decrypt(source: URL, destination: URL, key: SymmetricKey,
                        progress: ((Double) -> Void)? = nil) throws -> VaultFileHeader {
        guard let input = try? FileHandle(forReadingFrom: source) else {
            throw VaultCryptoError.io(source.lastPathComponent)
        }
        defer { try? input.close() }

        guard let magicData = try input.read(upToCount: 4), magicData == magic,
              let versionData = try input.read(upToCount: 2), versionData.count == 2 else {
            throw VaultCryptoError.notVaultFile
        }
        guard le16(versionData) == version else {
            throw VaultCryptoError.corrupt("版本 \(le16(versionData)) 不受支持")
        }
        guard let lenData = try input.read(upToCount: 4), lenData.count == 4 else {
            throw VaultCryptoError.corrupt("文件头缺失")
        }
        let headerLen = Int(le32(lenData))
        guard headerLen > 0, headerLen < 1 << 20,
              let headerData = try input.read(upToCount: headerLen), headerData.count == headerLen else {
            throw VaultCryptoError.corrupt("文件头长度异常")
        }
        guard let header = try? JSONDecoder().decode(VaultFileHeader.self, from: headerData) else {
            throw VaultCryptoError.corrupt("文件头无法解析")
        }

        FileManager.default.createFile(atPath: destination.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: destination) else {
            throw VaultCryptoError.io(destination.lastPathComponent)
        }
        defer { try? out.close() }

        let total = max(header.plainBytes, 1)
        var produced: Int64 = 0
        var index: UInt32 = 0

        while true {
            guard let lenBytes = try input.read(upToCount: 4) else { break }
            if lenBytes.isEmpty { break }
            guard lenBytes.count == 4 else { throw VaultCryptoError.corrupt("块头不完整") }
            let plainLen = Int(le32(lenBytes))
            guard plainLen > 0, plainLen <= chunkSize else {
                throw VaultCryptoError.corrupt("块长度异常（\(plainLen)）")
            }
            let recordLen = 12 + plainLen + 16
            guard let record = try input.read(upToCount: recordLen), record.count == recordLen else {
                throw VaultCryptoError.corrupt("块数据不完整")
            }
            let box = try AES.GCM.SealedBox(combined: record)
            let plain: Data
            do {
                plain = try AES.GCM.open(box, using: key, authenticating: le32(index))
            } catch {
                throw VaultCryptoError.corrupt("第 \(index + 1) 块校验失败（密钥不对或文件被改）")
            }
            try out.write(contentsOf: plain)
            produced += Int64(plain.count)
            index &+= 1
            progress?(Double(min(produced, total)) / Double(total))
        }

        guard produced == header.plainBytes else {
            throw VaultCryptoError.corrupt("长度不符（\(produced) ≠ \(header.plainBytes)）")
        }
        return header
    }

    /// 只读文件头（不解密内容），用于列表展示
    static func peekHeader(source: URL) -> VaultFileHeader? {
        guard let input = try? FileHandle(forReadingFrom: source) else { return nil }
        defer { try? input.close() }
        guard let magicData = try? input.read(upToCount: 4), magicData == magic else { return nil }
        guard (try? input.read(upToCount: 2)) != nil else { return nil }
        guard let lenData = try? input.read(upToCount: 4), lenData.count == 4 else { return nil }
        let headerLen = Int(le32(lenData))
        guard headerLen > 0, headerLen < 1 << 20 else { return nil }
        guard let headerData = try? input.read(upToCount: headerLen), headerData.count == headerLen else { return nil }
        return try? JSONDecoder().decode(VaultFileHeader.self, from: headerData)
    }

    // MARK: 小工具

    static func le16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)])
    }

    static func le32(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF),
              UInt8((value >> 8) & 0xFF),
              UInt8((value >> 16) & 0xFF),
              UInt8((value >> 24) & 0xFF)])
    }

    static func le16(_ data: Data) -> UInt16 {
        guard data.count >= 2 else { return 0 }
        return UInt16(data[data.startIndex]) | (UInt16(data[data.startIndex + 1]) << 8)
    }

    static func le32(_ data: Data) -> UInt32 {
        guard data.count >= 4 else { return 0 }
        let b = [UInt8](data.prefix(4))
        return UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
    }
}
