// YunX iOS —— 隐私空间仓库
//
// 目录（全部在 Application Support/Vault，已排除 iCloud 备份）：
//   index.enc        条目清单（AES-GCM 整体加密）
//   blobs/<uuid>.bin 每个文件一个密文块文件（分块加密）
//
// 规则：
//   * 加密在后台队列做，主线程只拿进度
//   * 每次改动都原子写回 index（先写 .tmp 再 replace）
//   * 锁屏 / 退到后台超过 60 秒自动 lock()，内存里的密钥直接丢弃
import Foundation
import Combine
import CryptoKit
import Observation

struct VaultItem: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var ext: String
    var kind: String          // photo / video / file
    var bytes: Int64
    var createdAt: Double

    var displayName: String { ext.isEmpty ? name : "\(name).\(ext)" }
    var icon: String {
        switch kind {
        case "photo": return "photo"
        case "video": return "video"
        default: return "doc"
        }
    }
}

@MainActor
final class VaultStore: ObservableObject {
    static let shared = VaultStore()

    @Published private(set) var items: [VaultItem] = []
    @Published private(set) var unlocked = false
    @Published private(set) var working = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var currentTask = ""
    @Published private(set) var errorText: String?

    private var key: SymmetricKey?
    private var autoLock: Task<Void, Never>?

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    // MARK: 路径

    private static var root: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vault", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = dir
        try? mutable.setResourceValues(values)
        return dir
    }

    private static var blobs: URL {
        let dir = root.appendingPathComponent("blobs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var indexURL: URL { root.appendingPathComponent("index.enc") }

    private static func blobURL(_ id: UUID) -> URL {
        blobs.appendingPathComponent("\(id.uuidString).bin")
    }

    // MARK: 锁定 / 解锁

    /// 是否已经设置过密码
    var isConfigured: Bool { VaultSecrets.isInitialized }

    /// 首次设置：返回恢复码（务必让用户保存）
    func setup(password: String) async throws -> String {
        let code = try VaultSecrets.setup(password: password)
        let key = try VaultSecrets.unlock(password: password)
        self.key = key
        try loadIndex(key: key)
        unlocked = true
        scheduleAutoLock()
        return code
    }

    func unlock(password: String) async throws {
        guard !unlocked else { return }
        let key = try VaultSecrets.unlock(password: password)
        self.key = key
        try loadIndex(key: key)
        unlocked = true
        scheduleAutoLock()
    }

    /// 忘记密码：用恢复码拿回数据，并顺便重设密码
    func resetPassword(newPassword: String, recoveryCode: String) async throws {
        let key = try VaultSecrets.resetPassword(new: newPassword, recoveryCode: recoveryCode)
        self.key = key
        try loadIndex(key: key)
        unlocked = true
        scheduleAutoLock()
    }

    /// 已解锁时改密码（只重新包一层 masterKey）
    func changePassword(_ newPassword: String) async throws {
        guard let key else { throw VaultAuthError.notInitialized }
        let master = key.withUnsafeBytes { Data($0) }
        try VaultSecrets.changePassword(new: newPassword, masterData: master)
    }

    /// 重装后从服务器拉回恢复包（本地没有 meta 时才有意义）
    func restoreFromEscrow() async throws {
        guard !VaultSecrets.isInitialized else { return }
        guard let meta = try await VaultEscrow.fetch(deviceId: VaultSecrets.deviceId) else {
            throw VaultEscrowError.rejected("服务器上没有这台设备的恢复包")
        }
        let data = try JSONEncoder().encode(meta)
        try data.write(to: VaultSecrets.metaURL, options: .atomic)
    }

    func lock() {
        autoLock?.cancel()
        autoLock = nil
        key = nil
        items = []
        unlocked = false
    }

    /// 后台停留超过 60 秒自动上锁
    func handleScenePhase(_ active: Bool) {
        if active {
            scheduleAutoLock()
        } else {
            autoLock?.cancel()
            autoLock = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { self?.lock() }
            }
        }
    }

    private func scheduleAutoLock() {
        autoLock?.cancel()
        autoLock = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10 * 60 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.lock() }
        }
    }

    // MARK: 清单读写

    private func loadIndex(key: SymmetricKey) throws {
        guard FileManager.default.fileExists(atPath: Self.indexURL.path) else {
            items = []
            return
        }
        let data = try Data(contentsOf: Self.indexURL)
        do {
            let box = try AES.GCM.SealedBox(combined: data)
            let plain = try AES.GCM.open(box, using: key)
            items = try JSONDecoder().decode([VaultItem].self, from: plain)
            items.sort { $0.createdAt > $1.createdAt }
        } catch {
            throw VaultCryptoError.corrupt("条目清单无法解密（密钥已更换？）")
        }
    }

    private func saveIndex() throws {
        guard let key else { return }
        let plain = try JSONEncoder().encode(items)
        let sealed = try AES.GCM.seal(plain, using: key)
        guard let combined = sealed.combined else { return }
        let tmp = Self.indexURL.appendingPathExtension("tmp")
        try combined.write(to: tmp, options: .atomic)
        _ = try? FileManager.default.replaceItemAt(Self.indexURL, withItemAt: tmp)
    }

    // MARK: 导入

    /// 从任意本地 URL 导入。
    ///
    /// 关键点：文件选择器给的是 security-scoped URL，只有在调用线程持有权限期间才能读。
    /// 之前把读取放到后台线程，权限已经隐式失效 → 一律报「无法读取」。现在先在当前
    /// 线程把内容复制到 App 自己的临时目录，再交给后台加密，彻底绕开这个坑。
    func importFile(at source: URL, displayName: String? = nil) async throws {
        guard let key else { throw VaultAuthError.notInitialized }
        let staged = try Self.stage(source)
        defer { try? FileManager.default.removeItem(at: staged) }

        let id = UUID()
        let ext = staged.pathExtension.lowercased()
        let kind = Self.kind(for: ext)
        let name = displayName ?? source.deletingPathExtension().lastPathComponent
        let header = VaultFileHeader(name: name, ext: ext, kind: kind,
                                     plainBytes: 0, createdAt: Date().timeIntervalSince1970)

        working = true
        currentTask = "加密 \(name)"
        progress = 0
        errorText = nil
        defer { working = false }

        let destination = Self.blobURL(id)
        let progressHandler: (Double) -> Void = { [weak self] value in
            Task { @MainActor in self?.progress = value }
        }

        do {
            try await Task.detached(priority: .userInitiated) {
                try VaultCrypto.encrypt(source: staged, destination: destination,
                                        key: key, header: header, progress: progressHandler)
            }.value
        } catch {
            try? FileManager.default.removeItem(at: destination)
            errorText = error.localizedDescription
            throw error
        }

        let plainSize = (try? staged.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        items.insert(VaultItem(id: id, name: name, ext: ext, kind: kind,
                               bytes: plainSize, createdAt: Date().timeIntervalSince1970), at: 0)
        try saveIndex()
        progress = 1
        currentTask = ""
    }

    // MARK: 收件箱（文件 › 我的 iPhone › 云析 › 隐私空间）

    /// 用户可以直接把文件拖进这个文件夹，不需要走系统选择器
    static var inboxURL: URL {
        let dir = documentsURL.appendingPathComponent(inboxFolderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static let inboxFolderName = "隐私空间"

    static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// 收件箱里还没导入的文件（跳过隐藏文件和 .DS_Store）
    var inboxFiles: [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        let list = (try? FileManager.default.contentsOfDirectory(
            at: Self.inboxURL, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles])) ?? []
        return list
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// 把收件箱里的文件全部导入隐私空间，成功后删除源文件
    @discardableResult
    func importInbox() async throws -> Int {
        let files = inboxFiles
        var done = 0
        for url in files {
            try await importFile(at: url)
            try? FileManager.default.removeItem(at: url)
            done += 1
        }
        return done
    }

    func importInboxFile(_ url: URL) async throws {
        try await importFile(at: url)
        try? FileManager.default.removeItem(at: url)
    }

    /// 复制到 App 临时目录（选择器给的 URL 只在当前线程有效）
    static func stage(_ source: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let ext = source.pathExtension
        var name = source.deletingPathExtension().lastPathComponent
        if name.isEmpty { name = UUID().uuidString }
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("inbox-\(UUID().uuidString)")
            .appendingPathExtension(ext)

        do {
            try FileManager.default.copyItem(at: source, to: target)
        } catch {
            // 同一卷内 copyItem 对某些 Provider 会失败，退回流式复制
            guard let input = try? FileHandle(forReadingFrom: source) else {
                throw VaultCryptoError.io("无法读取「\(name)」：\(error.localizedDescription)")
            }
            defer { try? input.close() }
            FileManager.default.createFile(atPath: target.path, contents: nil)
            guard let output = try? FileHandle(forWritingTo: target) else {
                throw VaultCryptoError.io("无法写入临时文件")
            }
            defer { try? output.close() }
            while true {
                let chunk = try input.read(upToCount: 1 << 20) ?? Data()
                if chunk.isEmpty { break }
                try output.write(contentsOf: chunk)
            }
        }
        return target
    }

    // MARK: 导出

    /// 解密到临时目录，返回可直接分享/预览的 URL
    func export(_ item: VaultItem) async throws -> URL {
        guard let key else { throw VaultAuthError.notInitialized }
        let source = Self.blobURL(item.id)
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw VaultCryptoError.corrupt("原始数据不存在")
        }
        let outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VaultExport-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let destination = outDir.appendingPathComponent(item.displayName)

        working = true
        currentTask = "解密 \(item.name)"
        progress = 0
        defer { working = false }

        let progressHandler: (Double) -> Void = { [weak self] value in
            Task { @MainActor in self?.progress = value }
        }
        do {
            try await Task.detached(priority: .userInitiated) {
                try VaultCrypto.decrypt(source: source, destination: destination,
                                        key: key, progress: progressHandler)
            }.value
        } catch {
            errorText = error.localizedDescription
            throw error
        }
        progress = 1
        currentTask = ""
        return destination
    }

    // MARK: 删除 / 改名

    func delete(_ item: VaultItem) throws {
        try? FileManager.default.removeItem(at: Self.blobURL(item.id))
        items.removeAll { $0.id == item.id }
        try saveIndex()
    }

    func rename(_ item: VaultItem, to newName: String) throws {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        items[index].name = trimmed
        try saveIndex()
    }

    // MARK: 错误提示

    func presentError(_ message: String) {
        errorText = message
    }

    // MARK: 工具

    static func kind(for ext: String) -> String {
        switch ext {
        case "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "bmp", "tiff":
            return "photo"
        case "mp4", "mov", "m4v", "avi", "mkv", "webm":
            return "video"
        default:
            return "file"
        }
    }
}
