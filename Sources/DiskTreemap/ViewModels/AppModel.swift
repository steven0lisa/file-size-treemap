import Foundation
import SwiftUI
import AppKit

@MainActor
final class AppModel: ObservableObject {
    // MARK: - 扫描状态
    @Published private(set) var currentNode: DiskNode?
    @Published private(set) var tiles: [TreemapTile] = []
    @Published private(set) var scanPhase: ScanPhase = .idle
    /// 刷新期间保留旧视图，只显示轻量进度，避免全盘重扫时画布空白 + 全屏遮罩造成“卡死”错觉。
    @Published private(set) var isRefreshing = false
    @Published private(set) var progress: ScanProgress = ScanProgress(scanned: 0, bytes: 0, elapsed: 0)
    @Published private(set) var errorMessage: String?

    // MARK: - 选择 / 抽屉状态
    @Published private(set) var selectedNode: DiskNode?
    @Published var isDrawerOpen = false
    @Published private(set) var buckets: [ExtensionBucket] = []
    @Published private(set) var drawerPhase: DrawerPhase = .idle

    // MARK: - 路径导航历史
    private var history: [URL] = []
    private var historyIndex = -1
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false

    // MARK: - 任务（可取消）
    private var scanTask: Task<Void, Never>?
    private var scanSession: ScanSession?
    private var aggregateTask: Task<Void, Never>?
    private var aggregateToken: CancelToken?
    private var generation: UInt64 = 0
    private var scanStartedAt: Date?
    private let scanner = DiskScanner()
    private let worldSize = CGSize(width: 1600, height: 1000)
    init() {
        // 应用退出时中断所有扫描 / 聚合任务。
        // AppModel 与 App 同生命周期，闭包弱引用 self，无需手动移除观察者。
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.cancelAllTasks() }
        }
    }

    enum ScanPhase {
        case idle, scanning, done, failed, cancelled
    }
    enum DrawerPhase {
        case idle, loading, loaded, cancelled
    }
    struct ScanProgress {
        var scanned: Int
        var bytes: Int64
        var elapsed: TimeInterval
    }

    // MARK: - 启动：默认查看根目录
    func start() {
        guard scanPhase == .idle else { return }
        navigate(to: URL(fileURLWithPath: "/"))
    }

    /// 导航到某个目录；会先取消正在进行的扫描与聚合任务。
    func navigate(to url: URL) {
        startScan(to: url, recordHistory: true)
    }

    /// 重新扫描当前目录（强制走磁盘，不使用缓存树），用于刷新统计。
    /// 刷新期间保留旧视图与旧选中态，避免画布空白 + 全屏遮罩看起来像卡死。
    func refreshCurrentDirectory() {
        guard let url = currentNode?.url else { return }
        // 二次点击刷新直接忽略，避免重复投递扫描任务、加剧卡顿。
        guard scanPhase != .scanning else { return }
        startScan(to: url, recordHistory: false, keepView: true)

        // 超时保险：极端情况下扫描可能因权限 / I/O 阻塞不返回，
        // 3 分钟后强制停止并恢复旧视图，避免永久卡在“刷新中”。
        let targetGeneration = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000_000)
            guard let self, self.generation == targetGeneration, self.isRefreshing else { return }
            self.generation &+= 1   // 让旧扫描的事件回调失效
            self.cancelAllTasks()
            self.scanPhase = .done
        }
    }

    /// 在系统 Finder 中打开当前正在查看的目录。
    func revealCurrentDirectoryInFinder() {
        guard let url = currentNode?.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func startScan(to url: URL, recordHistory: Bool, keepView: Bool = false) {
        cancelAllTasks()
        generation &+= 1
        let currentGeneration = generation
        if recordHistory { recordHistoryLocked(url) }

        isRefreshing = keepView
        if !keepView {
            currentNode = nil
            tiles = []
            selectedNode = nil
            isDrawerOpen = false
            buckets = []
            drawerPhase = .idle
        }
        errorMessage = nil
        scanStartedAt = Date()
        progress = ScanProgress(scanned: 0, bytes: 0, elapsed: 0)
        scanPhase = .scanning

        let session = scanner.makeSession { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                switch event {
                case .progress(let scanned, let bytes):
                    let elapsed = self.scanStartedAt.map { Date().timeIntervalSince($0) } ?? 0
                    self.progress = ScanProgress(scanned: scanned, bytes: bytes, elapsed: elapsed)
                case .failed(let message):
                    if self.isRefreshing {
                        // 刷新失败：保留旧视图，只记录错误状态，不弹全屏遮罩
                        self.errorMessage = message
                        self.isRefreshing = false
                        self.scanPhase = .done
                    } else {
                        self.errorMessage = message
                        self.scanPhase = .failed
                    }
                case .cancelled:
                    if self.isRefreshing {
                        self.isRefreshing = false
                        self.scanPhase = .done
                    } else {
                        self.scanPhase = .cancelled
                    }
                case .finished:
                    break
                }
            }
        }
        scanSession = session

        let task = Task { [weak self] in
            guard let self else { return }
            let result = await self.scanner.run(session: session, rootURL: url)
            guard !Task.isCancelled, self.generation == currentGeneration else { return }
            guard let result else {
                if !session.isCancelled && self.scanPhase != .failed {
                    self.errorMessage = "无法读取该目录，请检查权限或路径是否正确。"
                    self.scanPhase = self.isRefreshing ? .done : .failed
                }
                self.isRefreshing = false
                return
            }
            self.currentNode = result.root
            self.indexCache = result.index
            self.refreshTiles()
            self.progress = ScanProgress(scanned: result.scannedFiles,
                                         bytes: result.root.totalSize,
                                         elapsed: result.elapsed)
            self.isRefreshing = false
            self.scanPhase = .done
        }
        scanTask = task
    }

    /// 只重绘当前目录的一层。显示深度由 TreemapLayout.Limits.maxDepth 控制。
    private func refreshTiles() {
        guard let root = currentNode else { return }
        tiles = TreemapLayout.buildTree(root: root, in: CGRect(origin: .zero, size: worldSize))
    }

    /// 进入已扫描树内的子目录：直接用缓存的树重绘那一层，无需重新扫描。
    func enterDirectory(_ node: DiskNode) {
        guard node.isDirectory, indexCache[node.id] != nil else {
            navigate(to: node.url)
            return
        }
        cancelAllTasks()
        generation &+= 1
        recordHistoryLocked(node.url)
        currentNode = node
        selectedNode = nil
        isDrawerOpen = false
        buckets = []
        drawerPhase = .idle
        errorMessage = nil
        scanPhase = .done
        refreshTiles()
    }

    /// 取消当前所有任务（用户离开界面 / 切换目录 / 关闭窗口时调用）
    func cancelAllTasks() {
        isRefreshing = false
        scanTask?.cancel()
        scanTask = nil
        scanSession?.token.cancel()
        scanSession = nil
        aggregateTask?.cancel()
        aggregateTask = nil
        aggregateToken?.cancel()
        aggregateToken = nil
    }

    deinit {
        // deinit 在 MainActor 上，直接置空即可触发 Task 取消
        scanTask?.cancel()
        aggregateTask?.cancel()
    }

    // MARK: - 选中节点 → 触发后缀聚合（可取消）
    func select(node: DiskNode) {
        aggregateTask?.cancel()
        aggregateToken?.cancel()
        selectedNode = node
        isDrawerOpen = true
        buckets = []
        drawerPhase = .loading

        let token = scanner.makeToken()
        aggregateToken = token
        let task = Task { [weak self] in
            guard let self else { return }
            // 让 UI 先渲染一帧 loading，避免瞬时完成看不到反馈
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled, !token.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) {
                self.scanner.aggregateExtensions(for: node, token: token)
            }.value
            guard !Task.isCancelled, !token.isCancelled else { return }
            self.buckets = result
            self.drawerPhase = .loaded
        }
        aggregateTask = task
    }

    func closeDrawer() {
        aggregateTask?.cancel()
        aggregateTask = nil
        aggregateToken?.cancel()
        aggregateToken = nil
        isDrawerOpen = false
        selectedNode = nil
        drawerPhase = .idle
        buckets = []
    }

    // MARK: - 导航历史
    private func recordHistoryLocked(_ url: URL) {
        if historyIndex >= 0, history[historyIndex] == url { return }
        if historyIndex < history.count - 1 {
            history = Array(history.prefix(historyIndex + 1))
        }
        history.append(url)
        historyIndex = history.count - 1
        updateNavFlags()
    }

    func goBack() {
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        updateNavFlags()
        goToHistoryURL(history[historyIndex])
    }

    func goForward() {
        guard historyIndex < history.count - 1 else { return }
        historyIndex += 1
        updateNavFlags()
        goToHistoryURL(history[historyIndex])
    }

    /// 历史跳转：目标仍在已缓存的树里就直接重绘，否则才重新扫描。
    private func goToHistoryURL(_ url: URL) {
        if let node = indexCache[url.path], node.isDirectory {
            cancelAllTasks()
            generation &+= 1
            currentNode = node
            selectedNode = nil
            isDrawerOpen = false
            buckets = []
            drawerPhase = .idle
            errorMessage = nil
            scanPhase = .done
            refreshTiles()
        } else {
            startScan(to: url, recordHistory: false)
        }
    }

    private func updateNavFlags() {
        canGoBack = historyIndex > 0
        canGoForward = historyIndex < history.count - 1
    }

    /// 点击矩形时通过预建索引 O(1) 找到节点。
    func findNode(byID id: String) -> DiskNode? {
        guard let root = currentNode, let node = indexCache[id], node.id.hasPrefix(root.id) else { return nil }
        return node
    }

    private var indexCache: [String: DiskNode] = [:]

    // MARK: - 外部操作
    func openInFinder(_ node: DiskNode) {
        NSWorkspace.shared.activateFileViewerSelecting([node.url])
    }

    func openFolderPicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择要分析的文件夹"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                self?.navigate(to: url)
            }
        }
    }
}
