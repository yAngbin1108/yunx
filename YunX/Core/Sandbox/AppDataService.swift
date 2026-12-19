// YunX iOS —— 应用数据读取（只读）
//
// 走 worse_query 通道（iOS 26+）；iOS 17/18 需要内核解锁，本模块不集成。
// 所有操作都是只读：列目录、预览、导出。不提供写入/删除。
import Foundation
import Combine
import Observation

struct InstalledApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    let dataPath: String
    var id: String { bundleID }
}

struct ContainerEntry: Identifiable, Hashable {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date?

    var id: String { path }
}

@MainActor
final class AppDataService: ObservableObject {
    static let shared = AppDataService()

    @Published private(set) var apps: [InstalledApp] = []
    @Published private(set) var loading = false
    @Published private(set) var errorText: String?
    @Published private(set) var grantedPaths: Set<String> = []

    /// 本机是否具备免内核通道
    var supported: Bool { wq_supported() }

    var groupID: String {
        Bundle.main.object(forInfoDictionaryKey: "FairPlayAppGroup") as? String ?? ""
    }

    /// 版本能力说明（UI 直接显示）
    var capabilityText: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let version = "\(v.majorVersion).\(v.minorVersion)"
        if v.majorVersion >= 26 {
            return "iOS \(version)：可用（worse_query 通道）。27.3 beta2 起被 Apple 修补。"
        }
        if v.majorVersion >= 17 {
            return "iOS \(version)：需要内核解锁才能读取，当前版本未集成。"
        }
        return "iOS \(version)：不支持。"
    }

    func reload() {
        guard !loading else { return }
        loading = true
        defer { loading = false }

        guard supported else {
            apps = []
            errorText = nil
            return
        }
        let raw = wq_installed_apps()
        apps = raw.compactMap { dict in
            guard let bundleID = dict["bundleID"], let name = dict["name"], let path = dict["dataPath"] else { return nil }
            return InstalledApp(bundleID: bundleID, name: name, dataPath: path)
        }
    }

    /// 申请某个目录的读权限（已申请过直接返回 true）
    @discardableResult
    func grant(path: String) -> Bool {
        if grantedPaths.contains(path) { return true }
        let handle = path.withCString { p in
            groupID.withCString { g in wq_grant(p, g) }
        }
        if handle > 0 {
            grantedPaths.insert(path)
            return true
        }
        errorText = "\(wq_last_error())（\(handle)）"
        return false
    }

    func entries(in path: String) -> [ContainerEntry] {
        guard grant(path: path) else { return [] }
        let url = URL(fileURLWithPath: path)
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let items = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys, options: [])) ?? []

        return items.compactMap { item -> ContainerEntry? in
            let values = try? item.resourceValues(forKeys: Set(keys))
            return ContainerEntry(
                name: item.lastPathComponent,
                path: item.path,
                isDirectory: values?.isDirectory ?? false,
                size: Int64(values?.fileSize ?? 0),
                modified: values?.contentModificationDate
            )
        }
        .sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// 把一个文件或整个目录导出到「文件 › 我的 iPhone › 云析 › 应用数据」
    func export(_ entry: ContainerEntry, progress: ((Double) -> Void)? = nil) throws -> URL {
        guard grant(path: entry.isDirectory ? entry.path : (entry.path as NSString).deletingLastPathComponent) else {
            throw NSError(domain: "AppData", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: errorText ?? "没有读取权限"])
        }
        let outDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("应用数据", isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let source = URL(fileURLWithPath: entry.path)
        let safeName = entry.name.replacingOccurrences(of: "/", with: "_")

        if entry.isDirectory {
            let target = outDir.appendingPathComponent("\(safeName).zip")
            try? FileManager.default.removeItem(at: target)
            try createZipArchive(fromDirectory: source, to: target, progress: progress)
            return target
        }

        let target = outDir.appendingPathComponent(safeName)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    func clearError() { errorText = nil }
}
