// YunX iOS —— 多连接 Range 分片下载器（移植自安卓 YunX 的 ChunkDownloader 思路）
//
// 网盘 CDN 是按连接限速的：单连接通常只有 40~80KB/s，个别连接落在慢节点只有 3~7KB/s。
// 所以单流 URLSessionDownloadTask 永远卡在几百 KB/s。必须多开连接、按 Range 分段并行才能跑满带宽。
//
// 设计：
//  - Range:0-0 探测总长与是否支持分片；不支持则抛 rangeNotSupported 由上层回退单流；
//  - 按文件大小切分片（单片≥256KB，数量随大小/连接数自适应，封顶 512）；
//  - 每个分片单独一个 URLSessionDownloadTask 下到 part_i，最后顺序拼接；
//  - 天然断点续传：已完整的分片（part_i 大小==预期）直接跳过；
//  - 单分片失败指数退避重试；403/412 等状态透传给上层触发重新取链。
import Foundation

final class ChunkedDownloader: NSObject, URLSessionDownloadDelegate {
    static let shared = ChunkedDownloader()

    enum ChunkedError: LocalizedError {
        case rangeNotSupported
        case http(Int)
        case incomplete
        var errorDescription: String? {
            switch self {
            case .rangeNotSupported: return "服务器不支持分片下载"
            case .http(let s): return "服务器返回 HTTP \(s)，直链可能已过期，请重新解析"
            case .incomplete: return "分片数据不完整"
            }
        }
        /// 不可重试的错误（换链接才行 / 回退单流），分片层不再重试直接上抛
        var isFatal: Bool {
            switch self { case .http, .rangeNotSupported: return true; case .incomplete: return false }
        }
    }

    /// 一次下载任务的共享状态
    final class Ctx {
        let id: UUID
        let total: Int64
        let chunkCount: Int
        let workDir: URL
        let progress: (Int64, Int64) -> Void
        let lock = NSLock()
        var completedBytes: Int64 = 0
        var active: [Int: Int64] = [:]
        var nextIndex = 0
        var cancelled = false
        init(id: UUID, total: Int64, chunkCount: Int, workDir: URL, progress: @escaping (Int64, Int64) -> Void) {
            self.id = id; self.total = total; self.chunkCount = chunkCount; self.workDir = workDir; self.progress = progress
        }
        func claim() -> Int {
            lock.lock(); defer { lock.unlock() }
            if cancelled || nextIndex >= chunkCount { return -1 }
            let i = nextIndex; nextIndex += 1; return i
        }
        private func report() -> Int64 { completedBytes + active.values.reduce(0, +) }
        func setActive(_ taskId: Int, _ bytes: Int64) {
            lock.lock(); active[taskId] = bytes; let t = report(); lock.unlock(); progress(t, total)
        }
        func dropActive(_ taskId: Int) {
            lock.lock(); active[taskId] = nil; let t = report(); lock.unlock(); progress(t, total)
        }
        func finish(_ expected: Int64) {
            lock.lock(); completedBytes += expected; let t = report(); lock.unlock(); progress(t, total)
        }
        /// 分片索引 → 结束状态（nil = 成功）
        var results: [Int: Error] = [:]
        func setResult(_ i: Int, _ e: Error?) { lock.lock(); results[i] = e ?? NopError(); lock.unlock() }
        func result(_ i: Int) -> Error? {
            lock.lock(); defer { lock.unlock() }
            guard let r = results[i] else { return nil }
            return r is NopError ? nil : r
        }
    }
    private struct NopError: Error {}

    final class Handler {
        let ctx: Ctx
        let index: Int
        let partURL: URL
        let expected: Int64
        var task: URLSessionDownloadTask?
        var responseError: Error?
        init(ctx: Ctx, index: Int, partURL: URL, expected: Int64) {
            self.ctx = ctx; self.index = index; self.partURL = partURL; self.expected = expected
        }
    }

    private var session: URLSession!
    private let lock = NSLock()
    private var handlers: [Int: Handler] = [:]
    private var contexts: [UUID: Ctx] = [:]

    private override init() {
        super.init()
        let cfg = URLSessionConfiguration.background(withIdentifier: "com.yunx.ios.download")
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 7 * 24 * 3600
        cfg.httpMaximumConnectionsPerHost = 256   // 关键：默认同域只有 6 条并发连接，必须放开
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        // App 被挂起 / 进入后台后，系统仍会用这个 session 继续下载，完成后唤醒 App 收尾
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    /// 系统在后台把任务全部跑完后交给 App 的收尾时长（必须配对调用完成回调）
    func handleEventsForBackground(_ completion: @escaping () -> Void) {
        lock.lock(); backgroundCompletion = completion; lock.unlock()
    }
    private var backgroundCompletion: (() -> Void)?

    // MARK: 探测 / 下载入口

    private func probe(url: String, headers: [String: String]) async throws -> (total: Int64, rangeable: Bool) {
        guard let u = URL(string: url) else { throw ChunkedError.incomplete }
        var req = URLRequest(url: u, timeoutInterval: 30)
        headers.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { return (0, false) }
        if http.statusCode >= 400 { throw ChunkedError.http(http.statusCode) }
        if http.statusCode == 206, let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let total = Self.parseTotal(cr), total > 0 {
            return (total, true)
        }
        let len = Int64(http.value(forHTTPHeaderField: "Content-Length") ?? "") ?? 0
        return (len, false)
    }

    /// Content-Range 形如 "bytes 0-0/12345" → 12345
    static func parseTotal(_ contentRange: String) -> Int64? {
        guard let slash = contentRange.lastIndex(of: "/") else { return nil }
        return Int64(contentRange[contentRange.index(after: slash)...].trimmingCharacters(in: .whitespaces))
    }

    func download(itemID: UUID, url: String, headers: [String: String], destination: URL, connections: Int,
                  progress: @escaping (Int64, Int64) -> Void) async throws {
        try await withTaskCancellationHandler {
            try await performDownload(itemID: itemID, url: url, headers: headers, destination: destination,
                                      connections: connections, progress: progress)
        } onCancel: { [weak self] in
            self?.cancel(itemID: itemID)
        }
    }

    private func performDownload(itemID: UUID, url: String, headers: [String: String], destination: URL,
                                 connections: Int, progress: @escaping (Int64, Int64) -> Void) async throws {
        let (total, rangeable) = try await probe(url: url, headers: headers)
        guard rangeable, total > 0 else { throw ChunkedError.rangeNotSupported }
        let workers = max(1, min(connections, 32))
        let chunkCount = Self.chunkCount(total: total, connections: workers)
        let chunkSize = (total + Int64(chunkCount) - 1) / Int64(chunkCount)
        let workDir = destination.deletingLastPathComponent()
            .appendingPathComponent("parts-\(itemID.uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let ctx = Ctx(id: itemID, total: total, chunkCount: chunkCount, workDir: workDir, progress: progress)
        lock.lock(); contexts[itemID] = ctx; lock.unlock()

        var ranges: [(start: Int64, end: Int64)] = []
        var done: Int64 = 0
        for i in 0..<chunkCount {
            let start = Int64(i) * chunkSize
            let end = min(start + chunkSize - 1, total - 1)
            ranges.append((start, end))
            let expected = end - start + 1
            let part = workDir.appendingPathComponent("part_\(i).bin")
            if let sz = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size]) as? Int64, sz == expected {
                done += expected
            }
        }
        ctx.completedBytes = done
        ctx.progress(done, total)

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                let pool = min(workers, chunkCount)
                for _ in 0..<pool {
                    group.addTask { [weak self] in
                        guard let self else { return }
                        while true {
                            let idx = ctx.claim()
                            if idx < 0 { break }
                            if Task.isCancelled { throw CancellationError() }
                            let r = ranges[idx]
                            try await self.fetchChunk(index: idx, url: url, headers: headers,
                                                      start: r.start, end: r.end, workDir: workDir, ctx: ctx)
                        }
                    }
                }
                try await group.waitForAll()
            }
            try Self.concat(chunkCount: chunkCount, workDir: workDir, destination: destination)
        } catch {
            lock.lock(); contexts[itemID] = nil; lock.unlock()
            throw error
        }
        try? FileManager.default.removeItem(at: workDir)
        lock.lock(); contexts[itemID] = nil; lock.unlock()
    }

    private func fetchChunk(index: Int, url: String, headers: [String: String], start: Int64, end: Int64,
                            workDir: URL, ctx: Ctx) async throws {
        let partURL = workDir.appendingPathComponent("part_\(index).bin")
        let expected = end - start + 1
        if let sz = (try? FileManager.default.attributesOfItem(atPath: partURL.path)[.size]) as? Int64, sz == expected {
            ctx.finish(expected)
            return
        }
        var attempt = 0
        while true {
            if Task.isCancelled { throw CancellationError() }
            try? FileManager.default.removeItem(at: partURL)
            do {
                try await runChunk(index: index, url: url, headers: headers, start: start, end: end, partURL: partURL, ctx: ctx)
                if let e = ctx.result(index) { throw e }
                let sz = (try? FileManager.default.attributesOfItem(atPath: partURL.path)[.size]) as? Int64 ?? 0
                guard sz == expected else { throw ChunkedError.incomplete }
                ctx.finish(expected)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if (error as? ChunkedError)?.isFatal == true { throw error }
                attempt += 1
                if attempt >= 3 { throw error }
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 500_000_000)
            }
        }
    }

    private func runChunk(index: Int, url: String, headers: [String: String], start: Int64, end: Int64,
                          partURL: URL, ctx: Ctx) async throws {
        guard let u = URL(string: url) else { throw ChunkedError.incomplete }
        var req = URLRequest(url: u, timeoutInterval: 60)
        headers.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        let handler = Handler(ctx: ctx, index: index, partURL: partURL, expected: end - start + 1)
        let task = session.downloadTask(with: req)
        handler.task = task
        lock.lock(); handlers[task.taskIdentifier] = handler; lock.unlock()
        task.resume()
        // 不 await 任务本身：后台 session 在 App 挂起后仍继续，结束后由 delegate 落盘。
        // 这里依赖 ctx 的「不再有在飞分片」来判断该分片最终状态。
        try await waitUntilSettled(ctx)
    }

    /// 等到该文件所有在飞分片都结束（后台 session 下不阻塞在单个任务的 async 上）
    private func waitUntilSettled(_ ctx: Ctx) async throws {
        while true {
            if Task.isCancelled { throw CancellationError() }
            lock.lock()
            let inFlight = handlers.values.contains { $0.ctx === ctx }
            let cancelled = ctx.cancelled
            lock.unlock()
            if cancelled { throw CancellationError() }
            if !inFlight { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    /// 取消某任务的所有在飞分片（暂停 / 删除时调用）
    func cancel(itemID: UUID) {
        lock.lock()
        contexts[itemID]?.cancelled = true
        let ctx = contexts[itemID]
        let tasks = handlers.values.filter { $0.ctx === ctx }.compactMap { $0.task }
        lock.unlock()
        tasks.forEach { $0.cancel() }
    }

    // MARK: 分片规划 / 拼接

    static func chunkCount(total: Int64, connections: Int) -> Int {
        let minChunk: Int64 = 256 * 1024
        let bySize: Int
        if total < 5 * 1024 * 1024 { bySize = 1 }
        else if total < 50 * 1024 * 1024 { bySize = 8 }
        else if total < 500 * 1024 * 1024 { bySize = 32 }
        else { bySize = 64 }
        let want = max(bySize, connections * 8)
        let cap = max(1, Int(total / minChunk))
        return min(min(want, cap), 512)
    }

    static func concat(chunkCount: Int, workDir: URL, destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        guard fm.createFile(atPath: destination.path, contents: nil) else { throw ChunkedError.incomplete }
        let out = try FileHandle(forWritingTo: destination)
        defer { try? out.close() }
        for i in 0..<chunkCount {
            let part = workDir.appendingPathComponent("part_\(i).bin")
            let inp = try FileHandle(forReadingFrom: part)
            defer { try? inp.close() }
            var data = try inp.read(upToCount: 1 << 20)
            while let d = data, !d.isEmpty {
                try out.write(contentsOf: d)
                data = try inp.read(upToCount: 1 << 20)
            }
        }
    }
}

// MARK: - URLSessionDownloadDelegate

extension ChunkedDownloader {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        lock.lock(); let h = handlers[downloadTask.taskIdentifier]; lock.unlock()
        h?.ctx.setActive(downloadTask.taskIdentifier, totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        lock.lock(); let h = handlers[downloadTask.taskIdentifier]; lock.unlock()
        guard let h else { return }
        if let http = downloadTask.response as? HTTPURLResponse {
            if http.statusCode == 200 {
                // 服务器忽略了 Range（返回整文件），交由上层回退单流
                h.responseError = ChunkedError.rangeNotSupported
                return
            }
            if !(200..<300).contains(http.statusCode) {
                h.responseError = ChunkedError.http(http.statusCode)
                return
            }
        }
        do {
            let fm = FileManager.default
            try? fm.removeItem(at: h.partURL)
            try fm.moveItem(at: location, to: h.partURL)
        } catch {
            h.responseError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let h = handlers.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let h else { return }
        h.ctx.dropActive(task.taskIdentifier)
        // 该分片结束：把最终状态记到 ctx（runChunk 侧按体积校验）
        var err = error
        if let e = error as? URLError, e.code == .cancelled { err = CancellationError() }
        if err == nil, let re = h.responseError { err = re }
        h.ctx.setResult(h.index, err)
    }

    /// 后台事件收尾：系统把后台任务全跑完后回调（必须在限时内调用 completion）
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.lock(); let done = backgroundCompletion; backgroundCompletion = nil; lock.unlock()
        DispatchQueue.main.async { done?() }
    }
}
