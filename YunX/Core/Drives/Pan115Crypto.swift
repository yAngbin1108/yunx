// YunX iOS —— 115「电脑端」下载接口加解密（proapi.115.com/app/chrome/downurl）
import Foundation

/// 115 电脑端下载协议的请求/响应加解密。
///
/// 为什么需要它：网页端接口 `webapi.115.com/share/downurl` 对大文件直接拒发直链（errno=50029），
/// 电脑端走的是 proapi + RSA/XOR 包装的私有协议，官方电脑端自己用的就是这套。
/// - 请求：`data = base64( RSA( 16字节key || 密文 ) )`，RSA 为 1024 位、指数 65537、128 字节分块；
/// - 响应：`base64( RSA密文 )` → 去掉前 16 字节 salt 后按 12/4 两段 XOR 解出明文 JSON。
enum Pan115Crypto {
    static let keyTable: [Int] = [
        0xf0, 0xe5, 0x69, 0xae, 0xbf, 0xdc, 0xbf, 0x8a,
        0x1a, 0x45, 0xe8, 0xbe, 0x7d, 0xa6, 0x73, 0xb8,
        0xde, 0x8f, 0xe7, 0xc4, 0x45, 0xda, 0x86, 0xc4,
        0x9b, 0x64, 0x8b, 0x14, 0x6a, 0xb4, 0xf1, 0xaa,
        0x38, 0x01, 0x35, 0x9e, 0x26, 0x69, 0x2c, 0x86,
        0x00, 0x6b, 0x4f, 0xa5, 0x36, 0x34, 0x62, 0xa6,
        0x2a, 0x96, 0x68, 0x18, 0xf2, 0x4a, 0xfd, 0xbd,
        0x6b, 0x97, 0x8f, 0x4d, 0x8f, 0x89, 0x13, 0xb7,
        0x6c, 0x8e, 0x93, 0xed, 0x0e, 0x0d, 0x48, 0x3e,
        0xd7, 0x2f, 0x88, 0xd8, 0xfe, 0xfe, 0x7e, 0x86,
        0x50, 0x95, 0x4f, 0xd1, 0xeb, 0x83, 0x26, 0x34,
        0xdb, 0x66, 0x7b, 0x9c, 0x7e, 0x9d, 0x7a, 0x81,
        0x32, 0xea, 0xb6, 0x33, 0xde, 0x3a, 0xa9, 0x59,
        0x34, 0x66, 0x3b, 0xaa, 0xba, 0x81, 0x60, 0x48,
        0xb9, 0xd5, 0x81, 0x9c, 0xf8, 0x6c, 0x84, 0x77,
        0xff, 0x54, 0x78, 0x26, 0x5f, 0xbe, 0xe8, 0x1e,
        0x36, 0x9f, 0x34, 0x80, 0x5c, 0x45, 0x2c, 0x9b,
        0x76, 0xd5, 0x1b, 0x8f, 0xcc, 0xc3, 0xb8, 0xf5,
    ]
    private static let longKey: [Int] = [0x78, 0x06, 0xad, 0x4c, 0x33, 0x86, 0x5d, 0x18, 0x4c, 0x01, 0x3f, 0x46]
    private static let modulusHex =
        "8686980c0f5a24c4b9d43020cd2c22703ff3f450756529058b1cf88f09b86021" +
        "36477198a6e2683149659bd122c33592fdb5ad47944ad1ea4d36c6b172aad633" +
        "8c3bb6ac6227502d010993ac967d1aef00f0c8e038de2e4d3bc2ec368af2e9f1" +
        "0a6f1eda4f7262f136420c07c331b871bf139f74f3010e3c4fe57df3afb71683"
    private static let exponent: UInt32 = 65537
    private static let rsaBlock = 128
    private static let rsaEncodeBlock = 117

    private static var modulus: [UInt32] { BigUInt(hex: modulusHex).limbs }

    // MARK: 对外接口

    static func newKey() -> [UInt8] {
        var key = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { key[i] = UInt8.random(in: 0...255) }
        return key
    }

    /// 明文 payload → 请求体 `data` 参数值（base64）
    static func encode(payload: String, key: [UInt8]) -> String {
        var body = Array(payload.utf8)
        symmetricEncode(&body, key: key)
        var plain = key
        plain.append(contentsOf: body)
        return Data(rsaEncrypt(plain)).base64EncodedString()
    }

    /// 响应 `data` 字段（base64）→ 明文 JSON
    static func decode(data: String, key: [UInt8]) throws -> String {
        guard let raw = Data(base64Encoded: data, options: [.ignoreUnknownCharacters]) else {
            throw ResolveError("115 电脑端响应解码失败")
        }
        var decrypted = rsaDecrypt([UInt8](raw))
        guard decrypted.count > 16 else { throw ResolveError("115 电脑端响应长度异常") }
        let salt = Array(decrypted[0..<16])
        decrypted.removeFirst(16)
        symmetricDecode(&decrypted, key: key, salt: salt)
        guard let text = String(bytes: decrypted, encoding: .utf8) else {
            throw ResolveError("115 电脑端响应解析失败")
        }
        return text
    }

    // MARK: 对称变换

    private static func deriveKey(_ seed: [UInt8], _ size: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: size)
        for i in 0..<size {
            let left = keyTable[size * i]
            let right = keyTable[size * (size - 1 - i)]
            let s = Int(seed[i % seed.count])
            out[i] = UInt8((((s & 0xff) + left) & 0xff) ^ right)
        }
        return out
    }

    private static func xorTransform(_ data: inout [UInt8], _ key: [UInt8]) {
        let offset = data.count % 4
        if offset > 0 {
            for i in 0..<offset { data[i] ^= key[i % key.count] }
        }
        if data.count > offset {
            for i in offset..<data.count { data[i] ^= key[(i - offset) % key.count] }
        }
    }

    private static func symmetricEncode(_ data: inout [UInt8], key: [UInt8]) {
        xorTransform(&data, deriveKey(key, 4))
        data.reverse()
        xorTransform(&data, longKey.map { UInt8($0) })
    }

    private static func symmetricDecode(_ data: inout [UInt8], key: [UInt8], salt: [UInt8]) {
        xorTransform(&data, deriveKey(salt, 12))
        data.reverse()
        xorTransform(&data, deriveKey(key, 4))
    }

    // MARK: RSA（modPow，PKCS#1 v1.5 填充）

    private static func rsaEncrypt(_ input: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var offset = 0
        while offset < input.count {
            let size = min(rsaEncodeBlock, input.count - offset)
            var block = [UInt8](repeating: 0xff, count: rsaBlock)
            block[0] = 0
            block[1] = 2
            let separator = rsaBlock - size - 1
            block[separator] = 0
            for i in 0..<size { block[separator + 1 + i] = input[offset + i] }
            let value = BigUInt(bytes: block)
            let enc = BigUInt.modPow(value.limbs, exponent, modulus)
            out.append(contentsOf: BigUInt(bytesToFixed: enc, count: rsaBlock))
            offset += size
        }
        return out
    }

    private static func rsaDecrypt(_ input: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var offset = 0
        while offset < input.count {
            let size = min(rsaBlock, input.count - offset)
            let block = Array(input[offset..<(offset + size)])
            let plain = BigUInt(bytesToFixed: BigUInt.modPow(BigUInt(bytes: block).limbs, exponent, modulus), count: rsaBlock)
            var start = -1
            if plain.count > 2 {
                for i in 2..<plain.count where plain[i] == 0 {
                    start = i + 1
                    break
                }
            }
            guard start >= 1 && start < plain.count else {
                return []
            }
            out.append(contentsOf: plain[start...])
            offset += size
        }
        return out
    }
}

/// 极简大整数（仅凑够 1024 位 RSA modPow：加/减/乘/移位取模/快速幂）
struct BigUInt {
    var limbs: [UInt32]   // 小端 32 位

    init() { limbs = [] }

    init(_ value: UInt32) { limbs = value == 0 ? [] : [value] }

    init(bytes: [UInt8]) {
        var result: [UInt32] = []
        var idx = bytes.count
        while idx > 0 {
            let start = max(0, idx - 4)
            var v: UInt32 = 0
            for j in start..<idx { v = (v << 8) | UInt32(bytes[j]) }
            result.append(v)
            idx = start
        }
        self.init(limbs: result)
    }

    init(hex: String) {
        var bytes: [UInt8] = []
        var chars = Array(hex)
        if chars.count % 2 == 1 { chars.insert("0", at: 0) }
        var i = 0
        while i + 1 < chars.count {
            let pair = String(chars[i...i + 1])
            bytes.append(UInt8(pair, radix: 16) ?? 0)
            i += 2
        }
        self.init(bytes: bytes)
    }

    init(limbs: [UInt32]) {
        self.limbs = limbs
        while let last = self.limbs.last, last == 0 { self.limbs.removeLast() }
    }

    static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
        if a.count != b.count { return a.count < b.count ? -1 : 1 }
        var i = a.count - 1
        while i >= 0 {
            if a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
            i -= 1
        }
        return 0
    }

    static func sub(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var r = a
        var borrow: Int64 = 0
        for i in 0..<r.count {
            let av = Int64(r[i])
            let bv = i < b.count ? Int64(b[i]) : 0
            var d = av - bv - borrow
            if d < 0 { d += 1 << 32; borrow = 1 } else { borrow = 0 }
            r[i] = UInt32(truncatingIfNeeded: d)
        }
        while let last = r.last, last == 0 { r.removeLast() }
        return r
    }

    static func mul(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        if a.isEmpty || b.isEmpty { return [] }
        var r = [UInt64](repeating: 0, count: a.count + b.count)
        for i in 0..<a.count {
            var carry: UInt64 = 0
            for j in 0..<b.count {
                let cur = r[i + j] + UInt64(a[i]) * UInt64(b[j]) + carry
                r[i + j] = cur & 0xffff_ffff
                carry = cur >> 32
            }
            var k = i + b.count
            while carry > 0 && k < r.count {
                let cur = r[k] + carry
                r[k] = cur & 0xffff_ffff
                carry = cur >> 32
                k += 1
            }
        }
        var out = r.map { UInt32(truncatingIfNeeded: $0) }
        while let last = out.last, last == 0 { out.removeLast() }
        return out
    }

    static func mod(_ a: [UInt32], _ m: [UInt32]) -> [UInt32] {
        if m.isEmpty { return [] }
        // 求最高有效位
        var bits = a.count * 32
        while bits > 0 {
            let limb = a[(bits - 1) / 32]
            if (limb >> UInt32((bits - 1) % 32)) & 1 == 1 { break }
            bits -= 1
        }
        if bits == 0 { return [] }
        var r: [UInt32] = []
        var i = bits - 1
        while i >= 0 {
            var carry: UInt32 = 0
            if !r.isEmpty {
                for idx in 0..<r.count {
                    let v = r[idx]
                    r[idx] = (v << 1) | carry
                    carry = v >> 31
                }
            }
            if carry != 0 { r.append(carry) }
            if (a[i / 32] >> UInt32(i % 32)) & 1 == 1 {
                if r.isEmpty { r = [1] } else { r[0] |= 1 }
            }
            if compare(r, m) >= 0 { r = sub(r, m) }
            i -= 1
        }
        while let last = r.last, last == 0 { r.removeLast() }
        return r
    }

    static func modPow(_ base: [UInt32], _ exp: UInt32, _ m: [UInt32]) -> [UInt32] {
        var result: [UInt32] = [1]
        var b = mod(base, m)
        var e = exp
        while e > 0 {
            if e & 1 == 1 { result = mod(mul(result, b), m) }
            e >>= 1
            if e > 0 { b = mod(mul(b, b), m) }
        }
        return result
    }

    /// 大端字节串 → 固定长度大端字节（左补 0；超长则截掉高位）
    static func bytesToFixed(_ value: [UInt32], count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        var pos = count - 1
        for limb in value {
            var b = UInt32(limb)
            for _ in 0..<4 {
                if pos < 0 { return out }
                out[pos] = UInt8(b & 0xff)
                b >>= 8
                pos -= 1
            }
        }
        return out
    }
}
