// YunX iOS —— 多连接 Range 分片下载器（移植自安卓 YunX 的 ChunkDownloader 思路）
//
// 网盘 CDN 是按连接限速的：单连接通常只有 40~80KB/s，个别连接落在慢节点只有 3~7KB/s。
// 所以单流 URLSessionDownloadTask 永远卡在几百 KB/s。必须多开连接、按 Range 分段并行才能跑满带宽。
//
// 关键点：每个分片用 URLSessionDataTask **边下边写盘**（不是下完才落盘）。
//   → 暂停/断开时，已下载的字节全部保留在 part 文件里，恢复时从断点续传，绝不从头再来。
//
// 设计：
//  - Range:0-0 探测总长与是否支持分片；不支持则抛 rangeNotSupported 由上层回退单流；
//  - 按文件大小切分片（单片≥256KB，数量随大小/连接数自适应，封顶 512）；
//  - 每个分片单独一个 dataTask 流式写入 part_i，最后顺序拼接；
//  - 天然断点续传：part_i 已有若干字节就从「起点+已有字节」继续请求；
//  - 403/412 等状态透传给上层触发重新取链。
import Foundation
import UIKit

final class ChunkedDownloader: NSObject, URLSessionDataDelegate {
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
        /// 每片已被「慢连接抢占」的次数（换连接重试不计入失败次数）
        var preemptCounts: [Int: Int] = [:]
        private var lastEmit: TimeInterval = 0
        init(id: UUID, total: Int64, chunkCount: Int, workDir: URL, progress: @escaping (Int64, Int64) -> Void) {
            self.id = id; self.total = total; self.chunkCount = chunkCount; self.workDir = workDir; self.progress = progress
        }
        func claim() -> Int {
            lock.lock(); defer { lock.unlock() }
            if cancelled || nextIndex >= chunkCount { return -1 }
            let i = nextIndex; nextIndex += 1; return i
        }
        private func report() -> Int64 { completedBytes + active.values.reduce(0, +) }
        /// 进度回调节流：多连接并发时 didReceive 非常密集，逐包回调会拖慢主线程（下载页也会卡）
        private func emit(_ t: Int64, force: Bool = false) {
            let now = Date().timeIntervalSince1970
            if !force && now - lastEmit < 0.12 { return }
            lastEmit = now
            progress(t, total)
        }
        func setActive(_ taskId: Int, _ bytes: Int64) {
            lock.lock(); active[taskId] = bytes; let t = report(); lock.unlock(); emit(t)
        }
        func dropActive(_ taskId: Int) {
            lock.lock(); active[taskId] = nil; let t = report(); lock.unlock(); emit(t, force: true)
        }
        func finish(_ expected: Int64) {
            lock.lock(); completedBytes += expected; let t = report(); lock.unlock(); emit(t, force: true)
        }
        func bumpPreempt(_ index: Int) -> Int {
            lock.lock(); defer { lock.unlock() }
            let n = (preemptCounts[index] ?? 0) + 1
            preemptCounts[index] = n
            return n
        }
        func preemptCount(_ index: Int) -> Int {
            lock.lock(); defer { lock.unlock() }
            return preemptCounts[index] ?? 0
        }
        var results: [Int: Error] = [:]
        func setResult(_ i: Int, _ e: Error?) { lock.lock(); results[i] = e ?? NopError(); lock.unlock() }
        func result(_ i: Int) -> Error? {
            lock.lock(); defer { lock.unlock() }
            guard let r = results[i] else { return nil }
            return r is NopError ? nil : r
        }
    }
    private struct NopError: Error {}
    /// 慢连接抢占：断开当前这条慢连接，保留已写字节，立刻换新连接从断点续传（不算失败、不退避）
    private struct PreemptError: Error {}

    final class Handler {
        let ctx: Ctx
        let index: Int
        let partURL: URL
        let start: Int64
        let end: Int64
        let resumeOffset: Int64     // 本次请求前已写入的字节
        var fileHandle: FileHandle?
        var written: Int64 = 0      // 本次写入的增量
        var responseError: Error?
        var task: URLSessionDataTask?
        // 慢连接看门狗采样
        var createdAt = Date()
        var sampleAt = Date()
        var sampleBytes: Int64 = 0
        var preemptCount = 0
        var lastPreemptAt = Date.distantPast
        var preempted = false
        init(ctx: Ctx, index: Int, partURL: URL, start: Int64, end: Int64, resumeOffset: Int64) {
            self.ctx = ctx; self.index = index; self.partURL = partURL
            self.start = start; self.end = end; self.resumeOffset = resumeOffset
            self.preemptCount = ctx.preemptCount(index)
            self.sampleBytes = resumeOffset
        }
        var expected: Int64 { end - start + 1 }
        var totalWritten: Int64 { resumeOffset + written }
    }

    private var session: URLSession!
    private let lock = NSLock()
    private var handlers: [Int: Handler] = [:]
    private var contexts: [UUID: Ctx] = [:]

    private static func makeDelegateQueue() -> OperationQueue {
        let q = OperationQueue()
        q.name = "YunX.ChunkedDownloader"
        // 默认的串行代理队列在 32 路并发下会把 didReceive 串成单线程写盘 → 成为吞吐瓶颈
        q.maxConcurrentOperationCount = 8
        return q
    }

    private override init() {
        super.init()
        // default 会话：background 会话会无视 httpMaximumConnectionsPerHost，同域只开少数连接 → 掉速。
        // 后台继续下载用 beginBackgroundTask 申请时间（见下）。
        let cfg = URLSessionConfiguration.default
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 7 * 24 * 3600
        cfg.httpMaximumConnectionsPerHost = 256   // 默认同域仅 6 条并发，必须放开
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: Self.makeDelegateQueue())
    }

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
        beginBackgroundTaskIfNeeded()
        let (total, rangeable) = try await probe(url: url, headers: headers)
        guard rangeable, total > 0 else { throw ChunkedError.rangeNotSupported }
        let workers = max(1, min(connections, 32))
        let ranges = Self.planRanges(total: total, workers: workers)
        let chunkCount = ranges.count
        let workDir = destination.deletingLastPathComponent()
            .appendingPathComponent("parts-\(itemID.uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let ctx = Ctx(id: itemID, total: total, chunkCount: chunkCount, workDir: workDir, progress: progress)
        lock.lock(); contexts[itemID] = ctx; lock.unlock()

        var done: Int64 = 0
        for i in 0..<chunkCount {
            let r = ranges[i]
            let expected = r.end - r.start + 1
            let part = workDir.appendingPathComponent("part_\(i).bin")
            if let sz = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size]) as? Int64, sz >= expected {
                done += expected
            }
        }
        ctx.completedBytes = done
        ctx.progress(done, total)

        // 慢连接看门狗：CDN 按连接限速且个别连接落在慢节点，慢分片不换连接就会在收尾时把总速拖到 KB 级
        let watch = Task { [weak self] in await self?.watchSlowChunks(ctx) }
        defer { watch.cancel() }
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                let pool = min(workers, chunkCount)
                for lane in 0..<pool {
                    group.addTask { [weak self] in
                        guard let self else { return }
                        // 错峰建连：一次性 32 条请求同时打过去容易触发 CDN 限流（返回 200 整文件）
                        if lane > 0 { try? await Task.sleep(nanoseconds: UInt64(min(lane, 8)) * 25_000_000) }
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
            watch.cancel()
            lock.lock(); contexts[itemID] = nil; lock.unlock()
            endBackgroundTask()
            throw error
        }
        watch.cancel()
        try? FileManager.default.removeItem(at: workDir)
        lock.lock(); contexts[itemID] = nil; lock.unlock()
        endBackgroundTask()
    }

    /// 慢连接看门狗（每 5 秒采样一次）：
    /// - 分片跑了 ≥15 秒（收尾阶段 ≥3 秒）且瞬时速度 < 12KB/s（收尾 < 24KB/s）、剩余 > 128KB → 掐断这条连接换新连接续传；
    /// - 每片最多换 3 次、两次之间冷却 10 秒、每轮最多掐 2 路，避免全局限速时变成重连风暴。
    private func watchSlowChunks(_ ctx: Ctx) async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if Task.isCancelled { break }
            lock.lock()
            let alive = contexts[ctx.id] != nil && !ctx.cancelled
            let list = handlers.values.filter { $0.ctx === ctx }
            lock.unlock()
            if !alive { break }
            let now = Date()
            let inflight = list.count
            let endgame = inflight <= 3
            let minAge: TimeInterval = endgame ? 3 : 15
            let minBps: Double = endgame ? 24 * 1024 : 12 * 1024
            var preemptedThisTick = 0
            for h in list.sorted(by: { $0.index < $1.index }) {
                guard let task = h.task, !h.preempted else { continue }
                let total = h.totalWritten
                let dt = now.timeIntervalSince(h.sampleAt)
                let bps = dt > 0 ? Double(total - h.sampleBytes) / dt : 0
                h.sampleAt = now
                h.sampleBytes = total
                let age = now.timeIntervalSince(h.createdAt)
                let remaining = h.expected - total
                guard remaining > 128 * 1024,
                      age >= minAge,
                      bps < minBps,
                      h.preemptCount < 3,
                      now.timeIntervalSince(h.lastPreemptAt) >= 10,
                      preemptedThisTick < 2 else { continue }
                h.preempted = true
                h.preemptCount = ctx.bumpPreempt(h.index)
                h.lastPreemptAt = now
                preemptedThisTick += 1
                task.cancel()
            }
        }
    }

    private func fetchChunk(index: Int, url: String, headers: [String: String], start: Int64, end: Int64,
                            workDir: URL, ctx: Ctx) async throws {
        let partURL = workDir.appendingPathComponent("part_\(index).bin")
        let expected = end - start + 1
        // 已经下完的分片（在 performDownload 里已计入 done）直接跳过
        if let sz = (try? FileManager.default.attributesOfItem(atPath: partURL.path)[.size]) as? Int64, sz >= expected {
            return
        }
        var attempt = 0
        while true {
            if Task.isCancelled { throw CancellationError() }
            ctx.setResult(index, nil)   // 清掉上一轮（抢占/重试）留下的结果，避免读到过期错误
            do {
                try await runChunk(index: index, url: url, headers: headers, start: start, end: end, partURL: partURL, ctx: ctx)
                if let e = ctx.result(index) {
                    if (e as? ChunkedError)?.isFatal == true { throw e }
                    throw e
                }
                let sz = (try? FileManager.default.attributesOfItem(atPath: partURL.path)[.size]) as? Int64 ?? 0
                if sz >= expected {
                    if sz > expected {   // CDN 多给：截断
                        let fh = try FileHandle(forWritingTo: partURL)
                        try fh.truncate(atOffset: UInt64(expected)); try? fh.close()
                    }
                    ctx.finish(expected)
                    return
                }
                throw ChunkedError.incomplete   // 拿到一部分：保留，下一轮从断点续
            } catch is CancellationError {
                throw CancellationError()
            } catch is PreemptError {
                // 慢连接换连接：零退避、不计失败次数，立刻从已写字节续传
                continue
            } catch {
                if (error as? ChunkedError)?.isFatal == true { throw error }
                attempt += 1
                if attempt >= 5 { throw error }
                // 断点续传：已写入字节保留在 part 文件里，下一轮 Range 起点顺延
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 400_000_000)
            }
        }
    }

    private func runChunk(index: Int, url: String, headers: [String: String], start: Int64, end: Int64,
                          partURL: URL, ctx: Ctx) async throws {
        guard let u = URL(string: url) else { throw ChunkedError.incomplete }
        let expected = end - start + 1
        // 已有字节（断点续传）
        let have = min((try? FileManager.default.attributesOfItem(atPath: partURL.path)[.size]) as? Int64 ?? 0, expected)
        if have >= expected { return }
        let from = start + have

        if !FileManager.default.fileExists(atPath: partURL.path) {
            FileManager.default.createFile(atPath: partURL.path, contents: nil)
        }
        let fh = try FileHandle(forWritingTo: partURL)
        try fh.seekToEnd()

        var req = URLRequest(url: u, timeoutInterval: 60)
        headers.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        req.setValue("bytes=\(from)-\(end)", forHTTPHeaderField: "Range")

        let handler = Handler(ctx: ctx, index: index, partURL: partURL, start: start, end: end, resumeOffset: have)
        handler.fileHandle = fh
        let task = session.dataTask(with: req)
        handler.task = task
        lock.lock(); handlers[task.taskIdentifier] = handler; lock.unlock()
        task.resume()
        try await waitForTask(task.taskIdentifier, ctx: ctx)
        try? fh.close()
    }

    /// 只等「这一片」结束，绝不能等整个文件（否则 32 个 worker 互相等待 → 退化成串行）
    private func waitForTask(_ taskID: Int, ctx: Ctx) async throws {
        while true {
            if Task.isCancelled { throw CancellationError() }
            lock.lock()
            let alive = handlers[taskID] != nil
            let cancelled = ctx.cancelled
            lock.unlock()
            if cancelled { throw CancellationError() }
            if !alive { return }
            if UIApplication.shared.applicationState != .active { beginBackgroundTaskIfNeeded() }
            try? await Task.sleep(nanoseconds: 200_000_000)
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

    // MARK: 后台执行时间

    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    func beginBackgroundTaskIfNeeded() {
        lock.lock()
        if bgTask != .invalid { lock.unlock(); return }
        lock.unlock()
        let id = UIApplication.shared.beginBackgroundTask(withName: "YunX.Download") { [weak self] in
            self?.endBackgroundTask()
        }
        lock.lock(); bgTask = id; lock.unlock()
    }
    func endBackgroundTask() {
        lock.lock(); let id = bgTask; bgTask = .invalid; lock.unlock()
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }

    // MARK: 分片规划 / 拼接

    /// 分片规划（主池 + 尾部收缩）：
    /// - 常规块 256KB~4MB（≈ 每个 worker 8 块，快连接不会一上来被切成碎片）；
    /// - 尾巴（剩余 ≤ workers 块）按 remaining/workers 收窄，最低 64KB，让所有连接一起冲线，
    ///   消除「其他分片下完了、只剩一两个线程慢慢爬」的拖尾塌缩；
    /// - 分片总数封顶约 2048，避免超大文件产生海量小文件。
    static func planRanges(total: Int64, workers: Int) -> [(start: Int64, end: Int64)] {
        let minChunk: Int64 = 256 * 1024
        let maxChunk: Int64 = 4 * 1024 * 1024
        let minTail: Int64 = 64 * 1024
        let w = Int64(max(1, workers))
        var base: Int64
        if total <= 5 * 1024 * 1024 {
            base = total
        } else {
            base = min(max(total / (w * 8), minChunk), maxChunk)
        }
        if base < 1 { base = 1 }
        let sizeCap = max(1, (total + 2047) / 2048)   // 分片数 ≤ ~2048
        if base < sizeCap { base = sizeCap }
        var ranges: [(start: Int64, end: Int64)] = []
        var pos: Int64 = 0
        while pos < total {
            let remaining = total - pos
            let size: Int64
            if remaining <= w * base {
                size = max(minTail, min(base, remaining / w))
            } else {
                size = base
            }
            let end = min(pos + size - 1, total - 1)
            ranges.append((pos, end))
            pos = end + 1
        }
        return ranges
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

// MARK: - URLSession 数据代理（流式写盘）

private extension ChunkedDownloader {
    func handler(for taskId: Int) -> Handler? { lock.lock(); defer { lock.unlock() }; return handlers[taskId] }
}

extension ChunkedDownloader {
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let h = handler(for: dataTask.taskIdentifier) else { completionHandler(.cancel); return }
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 200 && (h.start > 0 || h.resumeOffset > 0) {
                // 让 Range，却回整文件（从 0 开始）：服务器/中间层不支持分段，回退单流
                h.responseError = ChunkedError.rangeNotSupported
                completionHandler(.cancel); return
            }
            if !(200..<300).contains(http.statusCode) {
                h.responseError = ChunkedError.http(http.statusCode)
                completionHandler(.cancel); return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let h = handler(for: dataTask.taskIdentifier), let fh = h.fileHandle else { return }
        // 不写出分片边界（CDN 偶尔多给）
        let remaining = h.expected - h.written
        guard remaining > 0 else { return }
        let payload = data.count > Int(remaining) ? data.prefix(Int(remaining)) : data
        do {
            try fh.write(contentsOf: payload)
            h.written += Int64(payload.count)
            h.ctx.setActive(dataTask.taskIdentifier, h.totalWritten)
        } catch {
            h.responseError = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let h = handlers.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let h else { return }
        try? h.fileHandle?.close()
        h.ctx.dropActive(task.taskIdentifier)
        var err = error
        if h.preempted {
            // 看门狗主动掐断的慢连接：按「换连接」处理，不是取消/失败
            err = PreemptError()
        } else if let e = error as? URLError, e.code == .cancelled { err = CancellationError() }
        if err == nil, let re = h.responseError { err = re }
        h.ctx.setResult(h.index, err)
    }
}
