// YunX iOS —— 隐私空间界面
import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers

struct VaultView: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.scenePhase) private var scenePhase

    @State private var store = VaultStore.shared
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var previewBox: PreviewBox?
    @State private var showError = false
    @State private var renaming: VaultItem?
    @State private var renameText = ""

    var body: some View {
        Group {
            if store.unlocked {
                content
            } else {
                lockedView
            }
        }
        .background(AppBackground())
        .navigationTitle("隐私空间")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase) { _, phase in
            store.handleScenePhase(phase == .active)
        }
        .alert("出错了", isPresented: $showError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(store.errorText ?? "未知错误")
        }
        .sheet(item: $previewBox) { box in
            QuickLookPreview(url: box.url)
                .ignoresSafeArea()
        }
        .alert("重命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名称", text: $renameText)
            Button("取消", role: .cancel) { renaming = nil }
            Button("保存") {
                if let item = renaming {
                    try? store.rename(item, to: renameText)
                }
                renaming = nil
            }
        }
    }

    // MARK: 未解锁

    private var lockedView: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 56, weight: .semibold))
                .foregroundStyle(settings.accent.gradient)
            Text("隐私空间已锁定")
                .font(.title3.bold())
            Text("文件使用 AES-256-GCM 加密保存在本机，密钥存放在钥匙串，不随备份或换机迁移。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Button {
                Task { await unlock() }
            } label: {
                Label("用\(VaultKeychain.biometryDescription)解锁", systemImage: "faceid")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(settings.accent.color)
            .padding(.horizontal, 40)
            Spacer()
        }
    }

    // MARK: 已解锁

    private var content: some View {
        ScrollView {
            VStack(spacing: 14) {
                statsCard
                if store.working { progressCard }
                if store.items.isEmpty {
                    emptyCard
                } else {
                    itemList
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
        }
        .scrollContentBackground(.hidden)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    PhotosPicker(selection: $pickerItems, maxSelectionCount: 20, matching: .images) {
                        Label("从相册导入", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("从文件导入", systemImage: "folder")
                    }
                    Divider()
                    Button(role: .destructive) {
                        store.lock()
                    } label: {
                        Label("立即上锁", systemImage: "lock")
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                .disabled(store.working)
            }
        }
        .onChange(of: pickerItems) { _, newValue in
            guard !newValue.isEmpty else { return }
            Task { await importPhotos(newValue) }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task { await importFiles(urls) }
            case .failure(let error):
                store.presentError(error.localizedDescription)
                showError = true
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
                Button {
                    Task { await openPreview(item) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: item.icon)
                            .font(.title3)
                            .foregroundStyle(settings.accent.color)
                            .frame(width: 34, height: 34)
                            .background(settings.accent.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.displayName).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file)
                                 + " · " + Date(timeIntervalSince1970: item.createdAt).formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        renaming = item
                        renameText = item.name
                    } label: {
                        Label("重命名", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        try? store.delete(item)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
        }
    }

    // MARK: 动作

    private func unlock() async {
        do {
            try await store.unlock()
        } catch VaultKeychainError.cancelled {
            // 用户取消，不提示
        } catch {
            store.presentError(error.localizedDescription)
            showError = true
        }
    }

    private func importPhotos(_ picks: [PhotosPickerItem]) async {
        for pick in picks {
            do {
                guard let data = try await pick.loadTransferable(type: Data.self) else { continue }
                let ext = (pick.supportedContentTypes.first?.preferredFilenameExtension) ?? "jpg"
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(ext)
                try data.write(to: tmp, options: .atomic)
                defer { try? FileManager.default.removeItem(at: tmp) }
                try await store.importFile(at: tmp,
                                           displayName: "图片 " + Date().formatted(date: .numeric, time: .shortened))
            } catch {
                store.presentError(error.localizedDescription)
                showError = true
            }
        }
        pickerItems = []
    }

    private func importFiles(_ urls: [URL]) async {
        for url in urls {
            do {
                try await store.importFile(at: url)
            } catch {
                store.presentError(error.localizedDescription)
                showError = true
            }
        }
    }

    private func openPreview(_ item: VaultItem) async {
        do {
            let url = try await store.export(item)
            previewBox = PreviewBox(url)
        } catch {
            store.presentError(error.localizedDescription)
            showError = true
        }
    }
}

// MARK: - QuickLook

struct PreviewBox: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
    init(_ url: URL) { self.url = url }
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
