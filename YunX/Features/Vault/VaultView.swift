// YunX iOS —— 隐私空间界面（密码版）
import SwiftUI
import PhotosUI
import QuickLook
import UIKit
import UniformTypeIdentifiers

struct VaultView: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var store = VaultStore.shared
    @State private var pickedPhotos: [PickedPhoto] = []
    @State private var showPhotoPicker = false
    @State private var showImport = false
    @State private var inbox: [URL] = []
    @State private var showFileImporter = false
    @State private var previewBox: PreviewSession?
    @State private var shareBox: ShareBox?
    @State private var pendingDelete: VaultItem?
    @State private var showError = false
    @State private var renaming: VaultItem?
    @State private var renameText = ""

    // 认证
    @State private var password = ""
    @State private var password2 = ""
    @State private var busyAuth = false
    @State private var showRecovery = false
    @State private var showNewCode = false
    @State private var recoveryCode = ""
    @State private var recoveryInput = ""
    @State private var recoveryNewPassword = ""
    @State private var showChangePassword = false
    @State private var changeNew = ""

    var body: some View {
        Group {
            if store.unlocked {
                content
            } else if store.isConfigured {
                unlockView
            } else {
                setupView
            }
        }
        .background(AppBackground())
        .navigationTitle("隐私空间")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase) { phase in
            store.handleScenePhase(phase == .active)
        }
        .alert("出错了", isPresented: $showError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(store.errorText ?? "未知错误")
        }
        .fullScreenCover(item: $previewBox) { session in
            PreviewScreen(session: session,
                          onShare: { Task { await share(session.item) } },
                          onDelete: {
                              previewBox = nil
                              pendingDelete = session.item
                          },
                          onClose: { previewBox = nil })
        }
        .sheet(item: $shareBox) { box in
            ActivityView(items: [box.url]).ignoresSafeArea()
        }
        .confirmationDialog("删除后无法恢复（加密副本会被直接抹掉）",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let item = pendingDelete {
                    try? store.delete(item)
                    previewBox = nil
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        }
        .sheet(isPresented: $showRecovery) {
            recoverySheet
        }
        .sheet(isPresented: $showNewCode) {
            newCodeSheet
        }
        .sheet(isPresented: $showImport) {
            importSheet
        }
        .sheet(isPresented: $showChangePassword) {
            changePasswordSheet
        }
        .alert("重命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名称", text: $renameText)
            Button("取消", role: .cancel) { renaming = nil }
            Button("保存") {
                if let item = renaming { try? store.rename(item, to: renameText) }
                renaming = nil
            }
        }
    }

    // MARK: - 首次设置

    private var setupView: some View {
        ScrollView {
            VStack(spacing: 16) {
                GlassCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("设置隐私空间密码", systemImage: "lock.shield")
                            .font(.headline)
                        Text("密码只用来在本机解开文件，不上传、不存明文。忘记后只能用设置完成时给你的恢复码找回。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        SecureField("密码（至少 6 位）", text: $password)
                            .textContentType(.newPassword)
                            .padding(10)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        SecureField("再输一次", text: $password2)
                            .textContentType(.newPassword)
                            .padding(10)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        Button {
                            Task { await setup() }
                        } label: {
                            HStack {
                                if busyAuth { ProgressView().tint(.white) }
                                Text("创建隐私空间")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(settings.accent.color)
                        .disabled(busyAuth || password.count < 6 || password != password2)
                    }
                }
                GlassCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("加密方式", systemImage: "key.horizontal")
                            .font(.subheadline.weight(.medium))
                        Text("AES-256-GCM 分块加密 · PBKDF2-SHA256 21 万次派生 · 与设备码绑定。换机或改设备码后，旧密码包无法解开。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
        }
    }

    // MARK: - 解锁

    private var unlockView: some View {
        ScrollView {
            VStack(spacing: 16) {
                GlassCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("输入密码解锁", systemImage: "lock.fill")
                            .font(.headline)
                        SecureField("隐私空间密码", text: $password)
                            .textContentType(.password)
                            .padding(10)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onSubmit { Task { await unlock() } }
                        Button {
                            Task { await unlock() }
                        } label: {
                            HStack {
                                if busyAuth { ProgressView().tint(.white) }
                                Text("解锁")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(settings.accent.color)
                        .disabled(busyAuth || password.isEmpty)
                    }
                }

                GlassCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("忘记密码？", systemImage: "questionmark.circle")
                            .font(.subheadline.weight(.medium))
                        Text("用设置时保存的 20 位恢复码找回，并顺便重设密码。恢复包也在服务器上留了一份（按设备码绑定）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("用恢复码找回") {
                            recoveryInput = ""
                            recoveryNewPassword = ""
                            showRecovery = true
                        }
                        .font(.subheadline)
                    }
                }
            }
            .padding(16)
        }
    }

    // MARK: - 已解锁

    private var content: some View {
        ScrollView {
            VStack(spacing: 14) {
                statsCard
                if store.working { progressCard }
                if store.items.isEmpty { emptyCard } else { itemList }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    refreshInbox()
                    showImport = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                .disabled(store.working)
            }
        }
        .onChange(of: pickedPhotos) { newValue in
            guard !newValue.isEmpty else { return }
            Task { await importPhotos(newValue) }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await importFiles(urls) }
            case .failure(let error): fail(error.localizedDescription)
            }
        }
    }

    private var statsCard: some View {
        GlassCard {
            HStack(spacing: 14) {
                Image(systemName: "lock.shield.fill")
                    .font(.title2)
                    .foregroundStyle(settings.accent.color)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(store.items.count) 个文件").font(.headline)
                    Text(ByteCountFormatter.string(fromByteCount: store.totalBytes, countStyle: .file) + " · AES-256-GCM")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private var progressCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(store.currentTask.isEmpty ? "处理中" : store.currentTask)
                    .font(.subheadline.weight(.medium))
                ProgressCapsule(value: store.progress)
            }
        }
    }

    private var emptyCard: some View {
        GlassCard {
            VStack(spacing: 8) {
                Image(systemName: "tray").font(.title2).foregroundStyle(.secondary)
                Text("还没有文件").font(.subheadline.weight(.medium))
                Text("右上角 ＋ 可以从相册或文件导入，导入时立即加密。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    private var itemList: some View {
        VStack(spacing: 8) {
            ForEach(store.items) { item in
                HStack(spacing: 10) {
                    Button {
                        Task { await openPreview(item) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.icon)
                                .font(.title3)
                                .foregroundStyle(settings.accent.color)
                                .frame(width: 34, height: 34)
                                .background(settings.accent.color.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.displayName).font(.subheadline.weight(.medium)).lineLimit(1)
                                Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file)
                                     + " · " + Date(timeIntervalSince1970: item.createdAt)
                                        .formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Menu {
                        Button { Task { await openPreview(item) } } label: {
                            Label("查看", systemImage: "eye")
                        }
                        Button { Task { await share(item) } } label: {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            renaming = item
                            renameText = item.name
                        } label: { Label("重命名", systemImage: "pencil") }
                        Divider()
                        Button(role: .destructive) { pendingDelete = item } label: {
                            Label("删除", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    // MARK: - 弹层

    private var recoverySheet: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    GlassCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("输入恢复码").font(.headline)
                            TextField("XXXX-XXXX-XXXX-XXXX-XXXX", text: $recoveryInput)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .font(.body.monospaced())
                                .padding(10)
                                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            SecureField("设置新密码（至少 6 位）", text: $recoveryNewPassword)
                                .padding(10)
                                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            Button {
                                Task { await recover() }
                            } label: {
                                HStack {
                                    if busyAuth { ProgressView().tint(.white) }
                                    Text("恢复并进入")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(settings.accent.color)
                            .disabled(busyAuth || recoveryInput.isEmpty || recoveryNewPassword.count < 6)
                        }
                    }
                    GlassCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("恢复包在服务器上").font(.subheadline.weight(.medium))
                            Text("如果本机是重装或换机导致 meta 丢失，可以先把服务器上按设备码保存的恢复包拉回来。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("从服务器拉回恢复包") {
                                Task { await restoreEscrow() }
                            }
                            .font(.subheadline)
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle("用恢复码找回")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showRecovery = false }
                }
            }
        }
    }

    private var importSheet: some View {
        NavigationView {
            List {
                Section {
                    if inbox.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("收件箱是空的").font(.subheadline.weight(.medium))
                            Text("把文件或照片拖进「文件 › 我的 iPhone › 云析 › 隐私空间」，回到这里下拉刷新即可。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else {
                        ForEach(inbox, id: \.self) { url in
                            Button {
                                Task { await importInboxFile(url) }
                            } label: {
                                HStack {
                                    Image(systemName: icon(for: url))
                                        .foregroundStyle(settings.accent.color)
                                        .frame(width: 26)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(url.lastPathComponent).font(.subheadline).lineLimit(1)
                                        Text(sizeText(url)).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            Task { await importAllInbox() }
                        } label: {
                            Label("全部导入（\(inbox.count) 个）", systemImage: "tray.and.arrow.down.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(settings.accent.color)
                    }
                } header: {
                    Text("收件箱 · 文件 › 我的 iPhone › 云析 › 隐私空间")
                } footer: {
                    Text("导入成功后源文件会被删除，只保留加密副本。这也是从「文件」App 或电脑直接传文件进来的入口。")
                }

                Section {
                    Button {
                        showPhotoPicker = true
                    } label: {
                        Label("从相册选择照片 / 视频", systemImage: "photo.on.rectangle")
                    }
                    .sheet(isPresented: $showPhotoPicker) {
                        PhotoPicker { pickedPhotos = $0 }
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("从其他位置选择…", systemImage: "folder")
                    }
                } header: {
                    Text("其他方式")
                }
            }
            .navigationTitle("导入到隐私空间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showImport = false }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        refreshInbox()
                    } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .onAppear { refreshInbox() }
            .refreshable { refreshInbox() }
        }
    }

    private var changePasswordSheet: some View {
        NavigationView {
            Form {
                Section {
                    SecureField("新密码（至少 6 位）", text: $changeNew)
                } footer: {
                    Text("只重新包裹密钥，不会重新加密已有文件，速度很快。恢复码保持不变。")
                }
                Section {
                    Button("保存") {
                        Task { await changePassword() }
                    }
                    .disabled(changeNew.count < 6)
                }
            }
            .navigationTitle("修改密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showChangePassword = false }
                }
            }
        }
    }

    /// 设置完成后展示恢复码
    private var newCodeSheet: some View {
        VStack(spacing: 18) {
            Image(systemName: "key.viewfinder")
                .font(.system(size: 44))
                .foregroundStyle(settings.accent.color)
            Text("保存好恢复码").font(.title3.bold())
            Text(recoveryCode)
                .font(.title3.monospaced().weight(.semibold))
                .padding()
                .frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("这是忘记密码后唯一的找回方式，也上传了一份到服务器（绑定设备码）。请抄在纸上或存到密码管理器。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                UIPasteboard.general.string = recoveryCode
            } label: {
                Label("复制", systemImage: "doc.on.doc")
            }
        }
        .padding(24)
    }

    // MARK: - 动作

    private func setup() async {
        busyAuth = true
        defer { busyAuth = false }
        do {
            let code = try await store.setup(password: password)
            recoveryCode = code
            password = ""
            password2 = ""
            showNewCode = true
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func unlock() async {
        busyAuth = true
        defer { busyAuth = false }
        do {
            try await store.unlock(password: password)
            password = ""
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func recover() async {
        busyAuth = true
        defer { busyAuth = false }
        do {
            try await store.resetPassword(newPassword: recoveryNewPassword, recoveryCode: recoveryInput)
            recoveryInput = ""
            recoveryNewPassword = ""
            showRecovery = false
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func changePassword() async {
        busyAuth = true
        defer { busyAuth = false }
        do {
            try await store.changePassword(changeNew)
            changeNew = ""
            showChangePassword = false
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func restoreEscrow() async {
        busyAuth = true
        defer { busyAuth = false }
        do {
            try await store.restoreFromEscrow()
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func importPhotos(_ picks: [PickedPhoto]) async {
        for pick in picks {
            do {
                let data = pick.data
                let ext = pick.ext.isEmpty ? "jpg" : pick.ext
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(ext)
                try data.write(to: tmp, options: .atomic)
                defer { try? FileManager.default.removeItem(at: tmp) }
                try await store.importFile(at: tmp, displayName: "图片 " + Date().formatted(date: .numeric, time: .shortened))
            } catch {
                fail(error.localizedDescription)
            }
        }
        pickedPhotos = []
        refreshInbox()
    }

    private func refreshInbox() {
        inbox = store.inboxFiles
    }

    private func importAllInbox() async {
        do {
            let n = try await store.importInbox()
            refreshInbox()
            if n > 0 { showImport = false }
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func importInboxFile(_ url: URL) async {
        do {
            try await store.importInboxFile(url)
            refreshInbox()
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func sizeText(_ url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    private func icon(for url: URL) -> String {
        switch VaultStore.kind(for: url.pathExtension.lowercased()) {
        case "photo": return "photo"
        case "video": return "video"
        default: return "doc"
        }
    }

    private func importFiles(_ urls: [URL]) async {
        for url in urls {
            do { try await store.importFile(at: url) } catch { fail(error.localizedDescription) }
        }
    }

    private func openPreview(_ item: VaultItem) async {
        do {
            let url = try await store.export(item)
            previewBox = PreviewSession(item: item, url: url)
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func share(_ item: VaultItem) async {
        do {
            let url = try await store.export(item)
            shareBox = ShareBox(url: url)
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func fail(_ message: String) {
        store.presentError(message)
        showError = true
    }
}

// MARK: - 预览

struct PreviewSession: Identifiable {
    let item: VaultItem
    let url: URL
    var id: String { item.id.uuidString }
}

struct ShareBox: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
    init(url: URL) { self.url = url }
}

/// 全屏预览：自带关闭 / 分享 / 删除，不依赖 QuickLook 自己的 Done 按钮
private struct PreviewScreen: View {
    let session: PreviewSession
    var onShare: () -> Void
    var onDelete: () -> Void
    var onClose: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            QuickLookPreview(url: session.url)
                .ignoresSafeArea(edges: .bottom)

            HStack {
                Button(action: onClose) {
                    Label("关闭", systemImage: "chevron.left")
                        .labelStyle(.titleAndIcon)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                Spacer()
                Text(session.item.displayName)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                Spacer()
                Menu {
                    Button { onShare() } label: { Label("分享", systemImage: "square.and.arrow.up") }
                    Button(role: .destructive) { onDelete() } label: { Label("删除", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.title3.weight(.semibold))
                        .frame(width: 40, height: 36)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
        }
        .preferredColorScheme(.dark)
    }
}

private struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}



// MARK: - 相册选择（iOS 15 没有 PhotosPicker，用 PHPickerViewController）

/// 选中的照片/视频（已经读出 Data，导入流程保持不变）
struct PickedPhoto: Identifiable, Equatable {
    let id = UUID()
    let data: Data
    let ext: String
}

struct PhotoPicker: UIViewControllerRepresentable {
    let onPick: ([PickedPhoto]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .any(of: [.images, .videos])
        config.selectionLimit = 20
        config.preferredAssetRepresentationMode = .current
        let controller = PHPickerViewController(configuration: config)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let parent: PhotoPicker
        init(_ parent: PhotoPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard !results.isEmpty else { return }
            let group = DispatchGroup()
            let lock = NSLock()
            var picked: [PickedPhoto] = []
            for result in results {
                let provider = result.itemProvider
                let typeID: UTType = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                    ? .movie : .image
                guard let identifier = provider.registeredTypeIdentifiers.first(where: {
                    UTType($0)?.conforms(to: typeID) == true
                }) else { continue }
                group.enter()
                provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                    defer { group.leave() }
                    guard let url, let data = try? Data(contentsOf: url) else { return }
                    let ext = url.pathExtension.isEmpty
                        ? (UTType(identifier)?.preferredFilenameExtension ?? (typeID == .movie ? "mov" : "jpg"))
                        : url.pathExtension
                    lock.lock(); picked.append(PickedPhoto(data: data, ext: ext)); lock.unlock()
                }
            }
            group.notify(queue: .main) {
                self.parent.onPick(picked)
            }
        }
    }
}
