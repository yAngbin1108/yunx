// YunX iOS —— 应用数据浏览（实验性，只读）
import SwiftUI
import QuickLook
import UIKit

struct AppDataView: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var service = AppDataService.shared
    @State private var search = ""

    private var filtered: [InstalledApp] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return service.apps }
        return service.apps.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.bundleID.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        Group {
            if !service.supported {
                unsupportedView
            } else {
                list
            }
        }
        .background(AppBackground())
        .navigationTitle("应用数据")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { service.reload() } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .onAppear { if service.apps.isEmpty { service.reload() } }
    }

    private var unsupportedView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "lock.slash").font(.system(size: 46)).foregroundStyle(.secondary)
            Text("这个系统版本暂时读不到应用数据").font(.headline)
            Text(service.capabilityText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Text("只读浏览与导出；写入、删除、清理都没有做。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Spacer()
        }
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 12) {
                GlassCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("系统能力", systemImage: "checkmark.shield")
                            .font(.subheadline.weight(.medium))
                        Text(service.capabilityText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !service.groupID.isEmpty {
                            Text("App Group：\(service.groupID)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                if let error = service.errorText {
                    GlassCard {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }

                if service.apps.isEmpty {
                    GlassCard {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在读取已安装应用…").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    VStack(spacing: 8) {
                        ForEach(filtered) { app in
                            NavigationLink(destination: AnyView(
                                    AppContainerView(app: app)
                                        .environmentObject(settings)
                            )) {
                                HStack(spacing: 12) {
                                    Image(systemName: "app.dashed")
                                        .font(.title3)
                                        .foregroundStyle(settings.accent.color)
                                        .frame(width: 34, height: 34)
                                        .background(settings.accent.color.opacity(0.12),
                                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(app.name).font(.subheadline.weight(.medium)).lineLimit(1)
                                        Text(app.bundleID).font(.caption2.monospaced())
                                            .foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right")
                                        .font(.caption).foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 10)
                                .padding(.horizontal, 12)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索应用")
    }
}

// MARK: - 单个应用的容器

struct AppContainerView: View {
    let app: InstalledApp
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var service = AppDataService.shared
    @State private var path: String
    @State private var entries: [ContainerEntry] = []
    @State private var busy = false
    @State private var message: String?
    @State private var shareURL: URL?
    @State private var previewURL: URL?

    init(app: InstalledApp) {
        self.app = app
        _path = State(initialValue: app.dataPath)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                GlassCard {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.name).font(.headline)
                        Text(path).font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        if busy {
                            ProgressCapsule(value: 0.5, indeterminate: true).padding(.top, 6)
                        }
                        if let message {
                            Text(message).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }

                if entries.isEmpty {
                    GlassCard {
                        Text("空目录或没有读取权限").font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(entries) { entry in
                        Button {
                            open(entry)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: entry.isDirectory ? "folder" : "doc")
                                    .foregroundStyle(entry.isDirectory ? AnyShapeStyle(settings.accent.color) : AnyShapeStyle(Color.secondary))
                                    .frame(width: 26)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name).font(.subheadline).lineLimit(1)
                                    Text(subtitle(entry)).font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: entry.isDirectory ? "chevron.right" : "square.and.arrow.up")
                                    .font(.caption).foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 9)
                            .padding(.horizontal, 12)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
        }
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        exportCurrent()
                    } label: {
                        Label("导出这个目录（ZIP）", systemImage: "archivebox")
                    }
                    Button {
                        entries = service.entries(in: path)
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear { entries = service.entries(in: path) }
        .sheet(item: Binding(get: { shareURL.map(ShareBox.init) }, set: { _ in shareURL = nil })) { box in
            ActivityView(items: [box.url]).ignoresSafeArea()
        }
        .fullScreenCover(item: Binding(get: { previewURL.map(PreviewSession2.init) }, set: { _ in previewURL = nil })) { s in
            VStack(spacing: 0) {
                HStack {
                    Button { previewURL = nil } label: {
                        Label("关闭", systemImage: "chevron.left")
                    }
                    Spacer()
                    Text(s.url.lastPathComponent).font(.footnote).lineLimit(1)
                    Spacer()
                    Button { shareURL = s.url } label: { Image(systemName: "square.and.arrow.up") }
                }
                .padding()
                QuickLookPreview2(url: s.url)
            }
            .preferredColorScheme(.dark)
        }
    }

    private func subtitle(_ entry: ContainerEntry) -> String {
        if entry.isDirectory {
            return entry.modified.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "文件夹"
        }
        return ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
    }

    private func open(_ entry: ContainerEntry) {
        if entry.isDirectory {
            path = entry.path
            entries = service.entries(in: entry.path)
            return
        }
        busy = true
        defer { busy = false }
        do {
            let url = try service.export(entry)
            // 大文件直接预览；导出目录里也留一份
            previewURL = url
            message = "已复制到「文件 › 云析 › 应用数据」"
        } catch {
            message = error.localizedDescription
        }
    }

    private func exportCurrent() {
        busy = true
        defer { busy = false }
        let entry = ContainerEntry(name: (path as NSString).lastPathComponent,
                                   path: path, isDirectory: true, size: 0, modified: nil)
        do {
            shareURL = try service.export(entry)
            message = "已打包到「文件 › 云析 › 应用数据」"
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: - 小工具

struct PreviewSession2: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct QuickLookPreview2: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }
    func updateUIViewController(_ c: QLPreviewController, context: Context) {}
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
