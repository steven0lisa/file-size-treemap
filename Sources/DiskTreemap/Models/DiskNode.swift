import Foundation

/// 磁盘树中的一个节点（文件或目录）。
/// 使用 class 而非 struct：扫描时由工作线程填充子树，扫描完成后整棵树交给 UI 只读使用，
/// 避免 struct 在数百万节点场景下的复制开销。
final class DiskNode: Identifiable, @unchecked Sendable {
    let id: String                 // 绝对路径，稳定身份
    let url: URL
    let name: String
    let isDirectory: Bool
    /// 文件逻辑大小（st_size）；目录自身为 0
    let ownSize: Int64
    /// 文件实际占用（st_blocks * 512）；目录自身为 0
    let allocatedSize: Int64
    /// 整个子树逻辑大小之和
    var totalSize: Int64
    /// 整个子树实际占用之和
    var totalAllocatedSize: Int64
    /// 直接子项；文件为空
    var children: [DiskNode]
    /// 子树中的文件数量
    var fileCount: Int

    init(url: URL, name: String, isDirectory: Bool, ownSize: Int64, allocatedSize: Int64 = 0) {
        self.id = url.path
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.ownSize = ownSize
        self.allocatedSize = allocatedSize
        self.totalSize = ownSize
        self.totalAllocatedSize = allocatedSize
        self.children = []
        self.fileCount = isDirectory ? 0 : 1
    }

    var displayName: String { name.isEmpty ? url.lastPathComponent : name }
}

extension DiskNode {
    /// 文件扩展名（小写，不含点）；无扩展名返回 "无扩展名"
    var fileExtension: String {
        let ext = (url.pathExtension as NSString).lowercased
        return ext.isEmpty ? "无扩展名" : ext
    }

    /// 自底向上汇总整棵树的大小。扫描完成后单次调用，O(n)。
    func summarize() {
        guard isDirectory else { return }
        var total: Int64 = 0
        var allocated: Int64 = 0
        var count = 0
        for child in children {
            child.summarize()
            total += child.totalSize
            allocated += child.totalAllocatedSize
            count += child.fileCount
        }
        totalSize = total
        totalAllocatedSize = allocated
        fileCount = count
        children.sort { lhs, rhs in
            if lhs.totalSize != rhs.totalSize { return lhs.totalSize > rhs.totalSize }
            return lhs.id < rhs.id
        }
    }

    /// 建立 id → 节点索引，避免每次点击都递归查找整棵树。
    func buildIndex(_ index: inout [String: DiskNode]) {
        index[id] = self
        for child in children { child.buildIndex(&index) }
    }
}

/// 右侧抽屉使用：某个子树按扩展名聚合的大小统计
struct ExtensionBucket: Identifiable, Hashable {
    var id: String { ext }
    let ext: String
    var size: Int64
    var colorIndex: Int
}

/// 扫描进度事件（回调发生在工作线程，UI 层需切回主线程）
enum ScanEvent: Sendable {
    case progress(scanned: Int, bytes: Int64)
    case finished(root: DiskNode, index: [String: DiskNode])
    case failed(message: String)
    case cancelled
}

/// 扫描结果
struct ScanResult: Sendable {
    let root: DiskNode
    let index: [String: DiskNode]
    let scannedFiles: Int
    let scannedDirectories: Int
    let elapsed: TimeInterval
}
