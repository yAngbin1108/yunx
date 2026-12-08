//
//  LicenseGateView.swift
//  云析 · 卡密激活界面（SwiftUI）
//
//  接入方式（YunXApp.swift）：
//      WindowGroup { LicenseRootView().environment(...) }
//
//  行为：
//    · 启动时同步校验（无网/被封/过期 → 直接退出）
//    · 没卡密 → 显示本页（不退出，首次用户要能输入）
//    · 已激活 → 直接进主界面
//

import SwiftUI
import UIKit
import Combine

extension Notification.Name {
    /// 卡密失效（被删/被封/过期）→ 根视图退回激活页
    static let licenseInvalidated = Notification.Name("license.invalidated")
    /// 续期成功 / 到期时间变化 → 设置页刷新显示
    static let licenseInfoUpdated = Notification.Name("license.infoUpdated")
}

// MARK: - 根视图：决定显示「校验中 / 激活页 / 主界面」
struct LicenseRootView: View {
    private enum Phase: Equatable { case checking, needKey, ready }

    @State private var phase: Phase = .checking

    var body: some View {
        Group {
            switch phase {
            case .checking:
                LicenseSplashView()
            case .needKey:
                LicenseActivationView { phase = .ready }
            case .ready:
                RootView()
                    .onAppear { LicenseGate.shared.requireAlive() }
                    .task {
                        // 卡密通过后拉一次云下发（失败不影响使用，用缓存兜底）
                        RemoteConfigService.shared.loadCached()
                        await RemoteConfigService.shared.refresh()
                    }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .licenseInvalidated)) { _ in
            withAnimation(.easeInOut(duration: 0.25)) { phase = .needKey }
        }
        .task {
            guard phase == .checking else { return }
            // 放到后台线程做阻塞式校验，避免卡住转场动画
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let ok = LicenseGate.shared.bootstrapOrDie()
                    DispatchQueue.main.async {
                        phase = ok ? .ready : .needKey
                        cont.resume()
                    }
                }
            }
        }
    }
}

// MARK: - 启动校验页
private struct LicenseSplashView: View {
    @State private var spin = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.07, green: 0.09, blue: 0.13),
                                    Color(red: 0.02, green: 0.03, blue: 0.05)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 22) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 54, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [.cyan, .blue],
                                                    startPoint: .topLeading, endPoint: .bottomTrailing))
                    .scaleEffect(spin ? 1.04 : 0.96)
                    .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: spin)

                Text("正在校验授权")
                    .font(.headline)
                    .foregroundStyle(.white)

                ProgressView()
                    .tint(.white.opacity(0.7))
            }
        }
        .onAppear { spin = true }
    }
}

// MARK: - 激活页
struct LicenseActivationView: View {
    var onSuccess: () -> Void

    @State private var code = ""
    @State private var error: String?
    @State private var loading = false
    @State private var copied = false
    @State private var copiedQQ = false
    @FocusState private var focused: Bool

    private var deviceCode: String { String(Device.fingerprint.prefix(16)).uppercased() }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.07, green: 0.09, blue: 0.13),
                                    Color(red: 0.02, green: 0.03, blue: 0.05)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            // 背景光斑
            Circle()
                .fill(Color.blue.opacity(0.22))
                .frame(width: 320, height: 320)
                .blur(radius: 90)
                .offset(x: 90, y: -180)

            ScrollView {
                VStack(spacing: 0) {
                    // 头部
                    VStack(spacing: 14) {
                        Image(systemName: "key.horizontal.fill")
                            .font(.system(size: 40, weight: .semibold))
                            .foregroundStyle(LinearGradient(colors: [.cyan, .blue],
                                                            startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 88, height: 88)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .stroke(.white.opacity(0.12), lineWidth: 1))

                        Text("卡密激活")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(.white)

                        Text("请输入购买后获得的卡密\n一机一码，激活后绑定当前设备")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 40)

                    // 输入卡片
                    VStack(spacing: 16) {
                        TextField("", text: Binding(
                            get: { code },
                            set: { code = Self.format($0) }
                        ), prompt: Text("XXXX-XXXX-XXXX-XXXX")
                            .foregroundStyle(.white.opacity(0.28)))
                            .font(.system(size: 20, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                            .submitLabel(.go)
                            .focused($focused)
                            .onSubmit { activate() }
                            .padding(.vertical, 16)
                            .padding(.horizontal, 18)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(focused ? Color.blue.opacity(0.8) : Color.white.opacity(0.1), lineWidth: 1.5))
                            .animation(.easeOut(duration: 0.18), value: focused)

                        if let error {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.42))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .transition(.opacity)
                        }

                        Button(action: activate) {
                            ZStack {
                                if loading {
                                    ProgressView().tint(.white)
                                } else {
                                    Text("立即激活")
                                        .font(.system(size: 17, weight: .semibold))
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .background(LinearGradient(colors: [.blue, .cyan.opacity(0.9)],
                                                        startPoint: .leading, endPoint: .trailing),
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.white)
                        }
                        .disabled(loading || code.count < 12)
                        .opacity(code.count < 12 ? 0.5 : 1)

                        // 设备码
                        Button {
                            UIPasteboard.general.string = deviceCode
                            copied = true
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc")
                                    .font(.caption)
                                Text(copied ? "设备码已复制" : "设备码 \(deviceCode)")
                                    .font(.system(size: 12, design: .monospaced))
                            }
                            .foregroundStyle(.white.opacity(0.45))
                        }
                    }
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(.white.opacity(0.08), lineWidth: 1))
                    .padding(.horizontal, 22)
                    .padding(.top, 34)

                    // QQ 群：一键复制
                    Button {
                        UIPasteboard.general.string = "1134062645"
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation { copiedQQ = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            withAnimation { copiedQQ = false }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "person.2.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.cyan.opacity(0.9))
                            Text(copiedQQ ? "QQ 群号已复制 ✓" : "QQ 群号：1134062645")
                                .font(.system(size: 13, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(copiedQQ ? 0.9 : 0.65))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.white.opacity(0.06), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.12), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 26)

                    Text("激活后请勿卸载重装以外的操作\n换机请联系卖家解绑")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.25))
                        .multilineTextAlignment(.center)
                        .padding(.top, 14)
                        .padding(.bottom, 40)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onAppear { focused = true }
    }

    // MARK: 激活
    private func activate() {
        guard !loading, code.count >= 12 else { return }
        focused = false
        error = nil
        loading = true
        ActivationStore.lastInput = code

        LicenseGate.shared.activate(code: code) { result in
            loading = false
            switch result {
            case .success:
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                withAnimation(.easeInOut(duration: 0.25)) { onSuccess() }
            case .failure(let err):
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                withAnimation(.easeOut(duration: 0.2)) { error = err.localizedDescription }
            }
        }
    }

    // MARK: 自动格式化 XXXX-XXXX-XXXX-XXXX
    static func format(_ raw: String) -> String {
        let clean = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        var out = ""
        for (i, ch) in clean.prefix(20).enumerated() {
            if i > 0 && i % 4 == 0 { out.append("-") }
            out.append(ch)
        }
        return out
    }
}
