// YunX iOS —— 移植自 CYQawa/YunX（Android），GNU AGPL-3.0-or-later
import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var settings: settings
    @EnvironmentObject private var downloads: downloads
    @EnvironmentObject private var history: history
    @EnvironmentObject private var toast: toast
    @State private var remote = RemoteConfigService.shared
    /// 卡密授权信息（到期时间）；心跳续票后由 .licenseInfoUpdated 通知刷新
    @State private var licenseInfo: LicenseInfo? = LicenseGate.shared.info
    @State private var refreshingLicense = false
    @Environment(\.openURL) private var openURL

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "1.0") (\(info?["CFBundleVersion"] as? String ?? "1"))"
    }

    var body: some View {
        @ObservedObject var settings: SettingsStore
        NavigationView {
            Form {
                Section {
                    aboutCard
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section("外观") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("主题色")
                        HStack(spacing: 0) {
                            ForEach(AccentTheme.allCases) { theme in
                                Button {
                                    withAnimation(.snappy) { settings.accent = theme }
                                } label: {
                                    VStack(spacing: 6) {
                                        Circle()
                                            .fill(theme.gradient)
                                            .frame(width: 34, height: 34)
                                            .overlay {
                                                if settings.accent == theme {
                                                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white)
                                                }
                                            }
                                            .overlay(Circle().strokeBorder(.white.opacity(settings.accent == theme ? 0.9 : 0), lineWidth: 2))
                                            .shadow(color: theme.color.opacity(settings.accent == theme ? 0.5 : 0), radius: 6, y: 3)
                                        Text(theme.name).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    HStack {
                        Text("深色模式")
                        Spacer()
                        Menu(settings.appearance.name) {
                            ForEach(AppearanceMode.allCases) { mode in
                                Button(mode.name) { settings.appearance = mode }
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Stepper(value: $settings.maxConcurrent, in: 1...6) {
                        LabeledContent("同时下载", value: "\(settings.maxConcurrent) 个")
                    }
                    Stepper(value: $settings.connections, in: 4...64, step: 4) {
                        LabeledContent("每文件连接数", value: "\(settings.connections) 路")
                    }
                    Toggle("完成后自动存入相册", isOn: $settings.autoSaveToPhotos)
                    LabeledContent("保存位置", value: "文件 › 我的 iPhone › 云析")
                } header: {
                    Text("下载")
                } footer: {
                    Text("每文件连接数越多越快（网盘 CDN 按连接限速），但太大可能触发风控；迅雷自动限制为 8 路。完成自动存入相册后，图片和视频会同时保存一份到系统相册。")
                }

                Section("解析") {
                    Toggle("识别剪贴板中的链接", isOn: $settings.clipboardDetect)
                    Button("清空解析历史", role: .destructive) {
                        history.clear()
                        toast.show("已清空解析历史", .success)
                    }
                    .disabled(history.entries.isEmpty)
                }

                Section {
                    NavigationLink {
                        VaultView()
                    } label: {
                        Label("隐私空间", systemImage: "lock.shield")
                    }
                    NavigationLink {
                        DecryptLabView()
                    } label: {
                        Label("解密实验室", systemImage: "lock.open.trianglebadge.exclamationmark")
                    }
                    NavigationLink {
                        AppDataView()
                    } label: {
                        Label("应用数据（实验性）", systemImage: "folder.badge.gearshape")
                    }
                } header: {
                    Text("工具")
                } footer: {
                    Text("隐私空间：文件用 AES-256-GCM 加密保存在本机，密钥在钥匙串，不进备份、不随换机迁移。解密实验室：本机 FairPlay 解密，只处理本机账号已购买并下载的加密 IPA，不需要越狱。")
                }

                Section {
                    if let notice = remote.notice {
                        Text(notice).font(.footnote)
                    }
                    LabeledContent("接口配置", value: remote.lastRefresh == nil ? "内置" : "已更新")
                    Button {
                        Task { await remote.refresh(force: true) }
                    } label: {
                        HStack {
                            Text("检查配置更新")
                            Spacer()
                            if remote.refreshing { ProgressView() }
                        }
                    }
                    .disabled(remote.refreshing)
                    if let error = remote.lastError, remote.lastRefresh == nil {
                        Text(error).font(.caption2).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("服务")
                }

                Section {
                    licenseHeader
                    LabeledContent("授权设备", value: deviceCode)
                    if let info = licenseInfo {
                        LabeledContent("到期时间") {
                            Text(info.expiryText)
                                .font(info.isPermanent ? .body : .body.monospacedDigit())
                                .foregroundStyle(expiryColor(info))
                                .multilineTextAlignment(.trailing)
                        }
                    } else {
                        LabeledContent("到期时间", value: "未获取到")
                    }
                    Button {
                        refreshLicense()
                    } label: {
                        HStack {
                            Text("刷新授权状态")
                            Spacer()
                            if refreshingLicense { ProgressView() }
                        }
                    }
                    .disabled(refreshingLicense)
                } header: {
                    Text("授权")
                } footer: {
                    Text("卡密激活后绑定当前设备，到期后需要购买新卡密或联系作者续期。时间以服务器为准，点「刷新授权状态」可同步续期结果。")
                }

                Section("关于") {
                    LabeledContent("版本", value: version)
                    Link(destination: URL(string: "https://github.com/CYQawa/YunX")!) {
                        LabeledContent("原项目（Android）") { Image(systemName: "arrow.up.right.square") }
                    }
                    LabeledContent("开源协议", value: "GNU AGPL-3.0")
                }

                Section {
                    Text("云析永远免费开源。原作者不更新，后续开发者为 Taylor eDward，收费属于后续开发者行为，一次性买断，无二次收费。本应用仅供学习交流，所解析内容的版权归原作者，二次开发者及平台所有，请遵守各平台用户协议。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .background(AppBackground())
            .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
            .onAppear { licenseInfo = LicenseGate.shared.info }
            .onReceive(NotificationCenter.default.publisher(for: .licenseInfoUpdated)) { _ in
                licenseInfo = LicenseGate.shared.info
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                licenseInfo = LicenseGate.shared.info
            }
        }
    }

    // MARK: - 授权

    private var deviceCode: String { String(Device.fingerprint.prefix(16)).uppercased() }

    private func expiryColor(_ info: LicenseInfo) -> Color {
        if info.isPermanent { return .green }
        if let date = info.expiryDate, date.timeIntervalSinceNow <= 3 * 86400 { return .orange }
        return .primary
    }

    private func refreshLicense() {
        refreshingLicense = true
        LicenseGate.shared.refreshLicenseInfo()
        // 心跳是静默的，给 3 秒让服务端回包后再读一次
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            licenseInfo = LicenseGate.shared.info
            refreshingLicense = false
            toast.show("授权状态已刷新", .success)
        }
    }

    @ViewBuilder
    private var licenseHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: licenseInfo == nil ? "key.slash" : "key.horizontal.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(settings.accent.color)
                .frame(width: 34, height: 34)
                .background(settings.accent.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(licenseInfo?.maskedCode ?? "未激活")
                    .font(.subheadline.monospaced())
                Text(licenseInfo == nil ? "未检测到有效卡密" : (licenseInfo!.isPermanent ? "永久卡" : "限时卡"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var aboutCard: some View {
        HStack(spacing: 14) {
            Image("AppLogo")
                .resizable()
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text("云析 YunX").font(.title3.bold())
                Text("网盘 / 视频解析下载 · iOS 版").font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Tag(text: "已完成 \(downloads.completed.count)", color: settings.accent.color)
                    Tag(text: "开源免费", color: .green)
                }
            }
            Spacer()
        }
        .padding(16)
        .background(settings.accent.gradient.opacity(0.12), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
