import SwiftUI
import AppKit

struct MainView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ToolbarView()
                .environmentObject(model)
            Divider()
            HStack(spacing: 0) {
                ZStack {
                    TreemapContainer()
                        .environmentObject(model)

                    if model.scanPhase == .scanning && !model.isRefreshing {
                        LoadingOverlay(progress: model.progress)
                    }

                    if model.scanPhase == .cancelled {
                        statusView("扫描已取消", systemImage: "stop.circle",
                                   button: "重新扫描根目录") {
                            model.navigate(to: URL(fileURLWithPath: "/"))
                        }
                    }

                    if model.scanPhase == .failed, let message = model.errorMessage {
                        statusView(message, systemImage: "exclamationmark.triangle",
                                   button: "重试") {
                            if let root = model.currentNode { model.navigate(to: root.url) }
                            else { model.navigate(to: URL(fileURLWithPath: "/")) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                DrawerView()
                    .environmentObject(model)
            }
        }
        .onAppear { model.start() }
        .onDisappear { model.cancelAllTasks() }
    }

    private func statusView(_ text: String, systemImage: String, button: String,
                            action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(button, action: action)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct ToolbarView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 10) {
            Button { model.goBack() } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(!model.canGoBack)
            .help("后退")
            Button { model.goForward() } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!model.canGoForward)
            .help("前进")

            Divider().frame(height: 18)

            if let root = model.currentNode {
                Text(root.url.path)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("· \(formatBytes(root.totalSize))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("磁盘占用分析")
                    .font(.headline)
            }

            Spacer()

            if model.scanPhase == .scanning && !model.isRefreshing {
                Button("取消扫描") { model.cancelAllTasks() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            if model.isRefreshing {
                // 刷新期间保留旧视图，这里显示进度而非全屏遮罩
                ProgressView()
                    .scaleEffect(0.7)
                    .frame(width: 16, height: 16)
                Text("刷新中 \(model.progress.scanned) 项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("停止") { model.cancelAllTasks() }
                    .keyboardShortcut(.escape, modifiers: [])
            } else {
                Button {
                    model.refreshCurrentDirectory()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(model.currentNode == nil)
                .help("重新扫描当前目录")
            }
            Button {
                model.revealCurrentDirectoryInFinder()
            } label: {
                Label("在 Finder 中打开", systemImage: "folder")
            }
            .disabled(model.currentNode == nil)
            .help("在系统 Finder 中打开当前目录")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .buttonStyle(.borderless)
    }
}

/// SwiftUI 包装 NSView 画布
private struct TreemapContainer: NSViewRepresentable {
    @EnvironmentObject var model: AppModel

    func makeNSView(context: Context) -> TreemapCanvasView {
        let view = TreemapCanvasView()
        view.onSelect = { [weak model] id in
            guard let model, let node = model.findNode(byID: id) else { return }
            model.select(node: node)
        }
        view.onDoubleClick = { [weak model] id in
            guard let model, let node = model.findNode(byID: id) else { return }
            if node.isDirectory {
                model.enterDirectory(node)
            } else {
                model.openInFinder(node)
            }
        }
        view.onOpenInFinder = { [weak model] id in
            guard let model, let node = model.findNode(byID: id) else { return }
            model.openInFinder(node)
        }
        view.onBackgroundClick = { [weak model] in
            model?.closeDrawer()
        }
        return view
    }

    func updateNSView(_ nsView: TreemapCanvasView, context: Context) {
        nsView.tiles = model.tiles
        nsView.worldSize = CGSize(width: 1600, height: 1000)
        nsView.selectedTileID = model.selectedNode?.id
    }
}

private struct LoadingOverlay: View {
    let progress: AppModel.ScanProgress
    @EnvironmentObject var model: AppModel

    private var elapsedText: String {
        let seconds = Int(progress.elapsed)
        return seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分 \(seconds % 60) 秒"
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.16)
            VStack(spacing: 14) {
                ProgressView()
                    .scaleEffect(1.4)
                Text("正在扫描目录大小…")
                    .font(.headline)
                Text("已统计 \(progress.scanned) 个文件 · \(formatBytes(progress.bytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("耗时 \(elapsedText)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Button("取消扫描") { model.cancelAllTasks() }
                    .buttonStyle(.borderedProminent)
                Text("滚轮缩放 · 双击进入目录 · 右键菜单")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}
