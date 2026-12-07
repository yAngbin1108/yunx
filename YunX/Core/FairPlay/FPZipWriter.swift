// YunX iOS —— FairPlay 解密流水线的 ZIP 打包（独立实现，仅依赖 zlib）
//
// fairplaydecrypt.swift 解包后需要把目录重新压成 IPA；上游实现挂在 AppDump 的
// zipmgr 上（依赖日志/内核模块），这里给一个零依赖的等价物：
//   - 默认 stored（method 0）：Mach-O 本身不可压，资源在原包里已经压过，
//     直接存储既快又不会二次膨胀；
//   - CRC32 / DOS 时间 / UTF-8 标志位按规范写，能通过 unzip、AltStore、Sideloadly；
//   - 超过 4 GB 直接报错（Zip64 未实现，正常 App 到不了这个量级）。

import Foundation
import zlib

enum FPZipWriteError: LocalizedError {
    case cannotEnumerate(String)
    case tooLarge(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .cannotEnumerate(let p): return "无法枚举目录：\(p)"
        case .tooLarge(let p): return "包体积超过 4 GB（未实现 Zip64）：\(p)"
        case .writeFailed(let p): return "写入失败：\(p)"
        }
    }
}

private struct FPZipCentral {
    let name: Data
    let crc: UInt32
    let size: UInt32
    let offset: UInt32
    let time: UInt16
    let date: UInt16
}

func createZipArchive(fromDirectory sourceURL: URL,
                      to destinationURL: URL,
                      compressionMethod: UInt16 = 0,
                      progress: ((Double) -> Void)? = nil) throws {
    let fm = FileManager.default
    let root = sourceURL.resolvingSymlinksInPath()

    guard let enumerator = fm.enumerator(at: root,
                                         includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                                         options: [.skipsHiddenFiles]) else {
        throw FPZipWriteError.cannotEnumerate(root.path)
    }

    // 一次收集：目录条目 + 文件条目，先算总量用于进度
    var files: [(url: URL, relative: String, isDir: Bool, size: UInt64)] = []
    var totalBytes: UInt64 = 0
    for case let url as URL in enumerator {
        let resolved = url.resolvingSymlinksInPath()
        guard let range = resolved.path.range(of: root.path + "/") else { continue }
        var relative = String(resolved.path[range.upperBound...])
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        let isDir = values?.isDirectory == true
        if isDir { relative += "/" }
        let size = UInt64(values?.fileSize ?? 0)
        if let link = try? fm.destinationOfSymbolicLink(atPath: resolved.path), !link.isEmpty {
            continue   // 上游解包时已跳过符号链接
        }
        files.append((resolved, relative, isDir, size))
        totalBytes &+= size
    }
    // 目录在前、同名排序稳定，方便排查
    files.sort { $0.relative < $1.relative }

    fm.createFile(atPath: destinationURL.path, contents: nil)
    guard let out = try? FileHandle(forWritingTo: destinationURL) else {
        throw FPZipWriteError.writeFailed(destinationURL.lastPathComponent)
    }
    defer { try? out.close() }

    var offset: UInt64 = 0
    var central: [FPZipCentral] = []
    var written: UInt64 = 0
    let method: UInt16 = compressionMethod == 8 ? 0 : 0   // 统一 stored

    for item in files {
        let name = Data(item.relative.utf8)
        guard name.count <= 0xFFFF else { throw FPZipWriteError.writeFailed("路径过长") }

        let (time, date) = fpDosTime(Date())
        var crc: UInt32 = 0
        var size: UInt32 = 0

        if item.isDir {
            // 目录：crc/size 全 0
        } else {
            guard item.size <= 0xFFFF_FFFF else { throw FPZipWriteError.tooLarge(item.relative) }
            crc = try fpCrc32(of: item.url)
            size = UInt32(item.size)
        }

        // ── local file header ──
        var local = Data(capacity: 30 + name.count)
        local.append(le32: 0x0403_4b50)
        local.append(le16: 20)            // version needed
        local.append(le16: 0x0800)        // UTF-8
        local.append(le16: method)
        local.append(le16: time)
        local.append(le16: date)
        local.append(le32: crc)
        local.append(le32: size)          // compressed
        local.append(le32: size)          // uncompressed
        local.append(le16: UInt16(name.count))
        local.append(le16: 0)             // extra len
        local.append(name)

        let headerOffset = offset
        try out.write(contentsOf: local)
        offset += UInt64(local.count)

        if !item.isDir {
            let copied = try fpCopy(file: item.url, into: out)
            if copied != UInt64(size) {
                throw FPZipWriteError.writeFailed("文件在打包过程中被改动：\(item.relative)")
            }
            offset += copied
            written &+= copied
            progress?(totalBytes > 0 ? Double(written) / Double(totalBytes) : 1)
        }

        central.append(FPZipCentral(name: name, crc: crc, size: size,
                                    offset: UInt32(headerOffset), time: time, date: date))
    }

    // ── central directory ──
    let centralStart = offset
    for entry in central {
        var rec = Data(capacity: 46 + entry.name.count)
        rec.append(le32: 0x0201_4b50)
        rec.append(le16: 20)              // version made by
        rec.append(le16: 20)              // version needed
        rec.append(le16: 0x0800)
        rec.append(le16: method)
        rec.append(le16: entry.time)
        rec.append(le16: entry.date)
        rec.append(le32: entry.crc)
        rec.append(le32: entry.size)
        rec.append(le32: entry.size)
        rec.append(le16: UInt16(entry.name.count))
        rec.append(le16: 0)               // extra
        rec.append(le16: 0)               // comment
        rec.append(le16: 0)               // disk
        rec.append(le16: 0)               // internal attrs
        rec.append(le32: entry.name.hasSuffix(Data("/".utf8)) ? 0x10 : 0) // external attrs
        rec.append(le32: entry.offset)
        rec.append(entry.name)
        try out.write(contentsOf: rec)
        offset += UInt64(rec.count)
    }

    guard offset <= 0xFFFF_FFFF else { throw FPZipWriteError.tooLarge(destinationURL.lastPathComponent) }

    // ── end of central directory ──
    var eocd = Data(capacity: 22)
    eocd.append(le32: 0x0605_4b50)
    eocd.append(le16: 0)
    eocd.append(le16: 0)
    eocd.append(le16: UInt16(min(central.count, 0xFFFF)))
    eocd.append(le16: UInt16(min(central.count, 0xFFFF)))
    eocd.append(le32: UInt32(offset - centralStart))
    eocd.append(le32: UInt32(centralStart))
    eocd.append(le16: 0)
    try out.write(contentsOf: eocd)
}

// MARK: - 工具

private func fpCopy(file: URL, into out: FileHandle) throws -> UInt64 {
    guard let input = try? FileHandle(forReadingFrom: file) else {
        throw FPZipWriteError.writeFailed(file.lastPathComponent)
    }
    defer { try? input.close() }
    var copied: UInt64 = 0
    while true {
        let chunk = try input.read(upToCount: 1 << 20) ?? Data()
        if chunk.isEmpty { break }
        try out.write(contentsOf: chunk)
        copied &+= UInt64(chunk.count)
    }
    return copied
}

private func fpCrc32(of url: URL) throws -> UInt32 {
    guard let input = try? FileHandle(forReadingFrom: url) else {
        throw FPZipWriteError.writeFailed(url.lastPathComponent)
    }
    defer { try? input.close() }
    var crc = crc32(0, nil, 0)
    while true {
        let chunk = try input.read(upToCount: 1 << 20) ?? Data()
        if chunk.isEmpty { break }
        crc = chunk.withUnsafeBytes { raw -> uLong in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return crc }
            return zlib.crc32(crc, base, uInt(raw.count))
        }
    }
    return UInt32(truncatingIfNeeded: crc)
}

private func fpDosTime(_ date: Date) -> (UInt16, UInt16) {
    let cal = Calendar(identifier: .gregorian)
    let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let year = max(1980, c.year ?? 1980)
    let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
    let day = UInt16((year - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
    return (time, day)
}

private extension Data {
    mutating func append(le16 value: UInt16) {
        append(contentsOf: [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)])
    }
    mutating func append(le32 value: UInt32) {
        append(contentsOf: [UInt8(value & 0xFF),
                            UInt8((value >> 8) & 0xFF),
                            UInt8((value >> 16) & 0xFF),
                            UInt8((value >> 24) & 0xFF)])
    }
}
