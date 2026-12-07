// YunX iOS —— FairPlay 解密实验室（自签版专用，不依赖越狱/漏洞）
import SwiftUI

/// 本机 FairPlay 解密：只处理「本机账号已购买并下载」的加密 IPA。
/// 机制：PROT_READ 映射 → mremap_encrypted(cryptid 2) → fairplayd 就地解密。
struct DecryptLabView: View {
    @Environment(SettingsStore.self) private var settings

    @State private var env: [String] = []
    @State private var ipas: [URL] = []
    @State private var running = false
    @State private var cancelled = false
    @State private var step = ""
    @State private var fraction = 0.0
    @State private var detail = ""
    @State private var log: [String] = []
    @State private var output: URL?
    @State private var errorText: String?
    @State private var allowBundle = false
    @State private var showLog = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                envCard
                optionsCard
                ipaCard
                if running || output != nil || errorText != nil { progressCard }
                if !log.isEmpty { logCard }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("解密实验室")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if env.isEmpty { env = FPStage.describe() }
            reload()
        }
        .task(id: running) {
            // 运行期间每 60 秒清理一次崩溃残留（不影响正在跑的任务）
            guard running else { return }
            FPStage.cleanupStaleWork()
        }
    }

    // MARK: 环境

    private var envCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("环境自检", systemImage: "checkmark.shield")
                        .font(.headline)
                    Spacer()
                    Button {
                        env = FPStage.describe()
                        reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                ForEach(env, id: \.self) { line in
                    Text(line)
                        .font(.caption.monospaced())
                        .foregroundStyle(line.contains("未授权") ? .orange : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("只解密本机账号已购买的安装包；别人的 IPA 缺少对应 SINF，fairplayd 会拒绝。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: 选项

    private var optionsCard: some View {
        GlassCard {
            Toggle(isOn: $allowBundle) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("允许写入 App 包内暂存")
                    Text("证书没有 App Group 时唯一可行的兜底；会临时破坏签名封条，本次运行结束后建议重装。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(running)
        }
    }

    // MARK: IPA 列表

    private var ipaCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("安装包", systemImage: "shippingbox")
                        .font(.headline)
                    Spacer()
                    Tag(text: "\(ipas.count)", color: settings.accent.color)
                }
                if ipas.isEmpty {
                    Text("把加密 IPA 放到「文件 › 我的 iPhone › 云析」，这里会自动列出。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(ipas, id: \.self) { url in
                        Button {
                            start(url)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "doc.zipper")
                                    .foregroundStyle(settings.accent.color)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(url.deletingPathExtension().lastPathComponent)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Text(sizeText(url))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "play.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(settings.accent.color)
                            }
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(running)
                    }
                }
            }
        }
    }

    // MARK: 进度

    private var progressCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(step.isEmpty ? "空闲" : step).font(.subheadline.weight(.medium))
                    Spacer()
                    if running {
                        Button("取消", role: .destructive) { cancelled = true }
                            .font(.caption)
                    }
                }
                ProgressCapsule(value: fraction)
                if !detail.isEmpty {
                    Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
                if let errorText {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                if let output {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        Text(output.lastPathComponent).font(.caption).lineLimit(1)
                        Spacer()
                        ShareLink(item: output) { Text("分享").font(.caption) }
                    }
                }
            }
        }
    }

    private var logCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.snappy) { showLog.toggle() }
                } label: {
                    HStack {
                        Label("日志", systemImage: "text.alignleft").font(.headline)
                        Spacer()
                        Image(systemName: showLog ? "chevron.up" : "chevron.down")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                if showLog {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(log.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                }
            }
        }
    }

    // MARK: 动作

    private func reload() {
        let dir = FPStage.documents
        ipas = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "ipa" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func sizeText(_ url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    private func start(_ url: URL) {
        running = true
        cancelled = false
        errorText = nil
        output = nil
        log = []
        fraction = 0
        step = "准备"
        let allow = allowBundle

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let outcome = try FPDecryptor.decrypt(
                    ipa: url,
                    allowBundleStaging: allow,
                    dropFailedExtensions: false,
                    isCancelled: { cancelled },
                    progress: { s, f, d in
                        DispatchQueue.main.async {
                            step = s
                            fraction = f
                            detail = d
                        }
                    },
                    log: { line in
                        DispatchQueue.main.async { log.append(line) }
                    }
                )
                DispatchQueue.main.async {
                    output = outcome.output
                    step = "完成"
                    fraction = 1
                    detail = "\(Int(outcome.elapsed))s · 解密 \(outcome.decrypted)/\(outcome.machO)"
                    running = false
                }
            } catch {
                DispatchQueue.main.async {
                    step = "失败"
                    errorText = (error as? LocalizedError)?.errorDescription ?? "\(error)"
                    running = false
                }
            }
        }
    }
}
