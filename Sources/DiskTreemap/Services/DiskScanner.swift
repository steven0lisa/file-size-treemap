import Foundation
import Darwin

// MARK: - 取消令牌

/// 轻量取消令牌：扫描与聚合各自持有独立令牌，互不干扰。
final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    private var onCancel: (() -> Void)?

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return flag
    }

    func cancel() {
        lock.lock()
        guard !flag else { lock.unlock(); return }
        flag = true
        let callback = onCancel
        onCancel = nil
        lock.unlock()
        callback?()
    }

    func setOnCancel(_ callback: @escaping () -> Void) {
        lock.lock()
        if flag {
            lock.unlock()
            callback()
        } else {
            onCancel = callback
            lock.unlock()
        }
    }
}

/// 一次扫描的会话：持有取消令牌、进度计数与复用的 bulk 缓冲区。
final class ScanSession: @unchecked Sendable {
    let token = CancelToken()
    private let onEvent: @Sendable (ScanEvent) -> Void
    private let lock = NSLock()
    private var files = 0
    private var directories = 0
    private var bytes: Int64 = 0
    private var lastEmit = Date.distantPast.timeIntervalSinceReferenceDate
    private var buffers: [UnsafeMutableRawBufferPointer] = []

    init(onEvent: @escaping @Sendable (ScanEvent) -> Void) {
        self.onEvent = onEvent
        token.setOnCancel { [weak self] in
            guard let self else { return }
            self.onEvent(.cancelled)
        }
    }

    var isCancelled: Bool { token.isCancelled }

    /// 复用 bulk 缓冲区：反复分配 256 KiB 会让全盘扫描慢一个数量级。
    func borrowBuffer() -> UnsafeMutableRawBufferPointer {
        lock.lock()
        if let buffer = buffers.popLast() {
            lock.unlock()
            return buffer
        }
        lock.unlock()
        return UnsafeMutableRawBufferPointer.allocate(byteCount: 256 * 1024, alignment: 16)
    }

    func returnBuffer(_ buffer: UnsafeMutableRawBufferPointer) {
        lock.lock()
        if buffers.count < 16 {
            buffers.append(buffer)
        } else {
            buffer.deallocate()
        }
        lock.unlock()
    }

    /// 线程安全地累加计数；每 120ms 才发一次进度事件，避免刷爆主线程。
    func add(files fileCount: Int, directories dirCount: Int, bytes byteCount: Int64) {
        lock.lock()
        files += fileCount
        directories += dirCount
        bytes += byteCount
        let now = Date.timeIntervalSinceReferenceDate
        let shouldEmit = now - lastEmit > 0.12
        if shouldEmit { lastEmit = now }
        let snapshotFiles = files
        let snapshotBytes = bytes
        lock.unlock()

        if shouldEmit { onEvent(.progress(scanned: snapshotFiles, bytes: snapshotBytes)) }
    }

    var counters: (files: Int, directories: Int) {
        lock.lock(); defer { lock.unlock() }
        return (files, directories)
    }

    func emit(_ event: ScanEvent) { onEvent(event) }

    deinit {
        for buffer in buffers { buffer.deallocate() }
    }
}

// MARK: - Darwin 常量（Swift 未导出）

private let ATTR_BIT_MAP_COUNT_VALUE: UInt16 = 5
private let ATTR_CMN_RETURNED_ATTRS_VALUE: attrgroup_t = 0x8000_0000
private let ATTR_CMN_ERROR_VALUE: attrgroup_t = 0x2000_0000

/// vnode 类型，取自 <sys/vnode.h>
private enum VType: UInt32 {
    case VNON = 0
    case VREG = 1
    case VDIR = 2
    case VBLK = 3
    case VCHR = 4
    case VLNK = 5
    case VSOCK = 6
    case VFIFO = 7
}

/// 去重键：硬链接 / APFS clone 的 (dev, ino)
private struct InodeKey: Hashable {
    let dev: UInt64
    let ino: UInt64
}

// MARK: - 扫描服务

/// 磁盘扫描服务。
///
/// 性能策略：
/// 1. `getattrlistbulk` 一次系统调用批量拿到整目录的名字 + 类型（缓冲区复用）。
/// 2. 常规文件用一次 `lstat` 补齐逻辑大小与物理占用；不跟随符号链接。
/// 3. 子目录通过 OperationQueue 有限并发（最多 8 个 worker），避免线程爆炸。
/// 4. 全局 (dev, ino) 去重，避免硬链接 / APFS clone 重复计数。
/// 5. 进度事件节流到 120ms；所有工作线程定期检查取消令牌。
final class DiskScanner: @unchecked Sendable {
    struct Options: Sendable {
        var includeHiddenFiles = true
        var maxDepth = 40
        /// 单个目录最多保留多少个子节点进入树图（超出聚合为“其他”，统计仍准确）
        var maxChildrenKept = 2000
        /// 并发扫描 worker 数上限。0 表示按 CPU 核数自动（上限 8）。
        /// 设为 1 即退化为单线程，可用于对比测试。
        var maxConcurrency = 0
    }

    let options: Options

    init(options: Options = Options()) {
        self.options = options
    }

    func makeSession(onEvent: @escaping @Sendable (ScanEvent) -> Void) -> ScanSession {
        ScanSession(onEvent: onEvent)
    }

    /// 运行扫描。返回 nil 表示失败或取消（具体原因通过 session 的事件通知）。
    func run(session: ScanSession, rootURL: URL) async -> ScanResult? {
        let start = Date.timeIntervalSinceReferenceDate
        var statInfo = stat()
        guard lstat(rootURL.path, &statInfo) == 0, (statInfo.st_mode & S_IFMT) == S_IFDIR else {
            session.emit(.failed(message: "无法读取该目录，请检查权限或路径是否正确。"))
            return nil
        }

        let root = DiskNode(
            url: rootURL,
            name: rootURL.lastPathComponent.isEmpty ? rootURL.path : rootURL.lastPathComponent,
            isDirectory: true,
            ownSize: 0
        )

        let queue = OperationQueue()
        let workers: Int
        if options.maxConcurrency > 0 {
            workers = options.maxConcurrency
        } else {
            workers = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
        }
        queue.maxConcurrentOperationCount = workers
        queue.qualityOfService = .userInitiated
        let group = DispatchGroup()
        let dedup = DedupSet()

        // 允许系统卷与数据卷这两个 dev：macOS 的 /Users 等是 firmlink，
        // 数据同时出现在两个视角；其他 dev（外接盘、挂载点）不遍历。
        var allowedDevices: Set<Int32> = [statInfo.st_dev]
        var dataInfo = stat()
        if lstat("/System/Volumes/Data", &dataInfo) == 0 {
            allowedDevices.insert(dataInfo.st_dev)
        }
        let context = ScanContext(session: session, queue: queue, group: group,
                                  dedup: dedup, options: options,
                                  allowedDevices: allowedDevices)

        // 根目录本身先入组；每个目录在结束前把自己发现的子目录入组，
        // 因此 notify 触发时整棵树的写入都已结束。
        group.enter()
        queue.addOperation {
            Self.scanDirectory(root, depth: 0, context: context)
            group.leave()
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            group.notify(queue: .global(qos: .userInitiated)) {
                continuation.resume()
            }
        }

        guard !session.isCancelled else { return nil }

        root.summarize()
        var index: [String: DiskNode] = [:]
        index.reserveCapacity(4096)
        root.buildIndex(&index)
        let counters = session.counters
        return ScanResult(
            root: root,
            index: index,
            scannedFiles: counters.files,
            scannedDirectories: counters.directories,
            elapsed: Date.timeIntervalSinceReferenceDate - start
        )
    }

    // MARK: 目录枚举

    private struct ScanContext: @unchecked Sendable {
        let session: ScanSession
        let queue: OperationQueue
        let group: DispatchGroup
        let dedup: DedupSet
        let options: Options
        let allowedDevices: Set<Int32>
    }

    /// 跳过虚拟文件系统与跨卷挂载点，避免重复统计 / 无限循环。
    private static func shouldSkip(_ url: URL) -> Bool {
        let path = url.path
        // 虚拟文件系统，以及 macOS 系统卷/数据卷的 firmlink 投影。
        // 扫描 / 时 /Users 已经是数据卷视图，不能再从 /System/Volumes/Data 重复计入。
        let excluded: Set<String> = [
            "/.vol", "/dev", "/private/var/vm",
            "/System/Volumes/Data", "/System/Volumes/Preboot",
            "/System/Volumes/VM", "/System/Volumes/Update"
        ]
        if excluded.contains(path) { return true }
        if path.hasPrefix("/Volumes/") {
            let components = path.split(separator: "/")
            if components.count == 2 { return true }   // /Volumes/SomeDisk 本身（挂载点）
        }
        return false
    }

    private static func scanDirectory(_ node: DiskNode, depth: Int, context: ScanContext) {
        let session = context.session
        guard !session.isCancelled, depth <= context.options.maxDepth else { return }
        // 根节点总是扫描；排除规则只作用于子目录，方便用户直接钻取被排除路径。
        guard depth == 0 || !Self.shouldSkip(node.url) else { return }

        let fd = node.url.path.withCString { open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else { return }
        defer { close(fd) }

        var attrList = attrlist()
        attrList.bitmapcount = ATTR_BIT_MAP_COUNT_VALUE
        attrList.commonattr =
            attrgroup_t(ATTR_CMN_RETURNED_ATTRS_VALUE)
            | attrgroup_t(ATTR_CMN_ERROR_VALUE)
            | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_DEVID)
            | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_FILEID)
        // 一次批量拿到大小、链接数、inode；不再对每个文件调用 lstat。
        attrList.fileattr =
            attrgroup_t(ATTR_FILE_TOTALSIZE)
            | attrgroup_t(ATTR_FILE_ALLOCSIZE)
            | attrgroup_t(ATTR_FILE_LINKCOUNT)

        let buffer = session.borrowBuffer()
        defer { session.returnBuffer(buffer) }

        var childNodes: [DiskNode] = []
        var pendingDirs: [(DiskNode, Int)] = []
        var addedFiles = 0
        var addedBytes: Int64 = 0

        while !session.isCancelled {
            let count = getattrlistbulkWithRetry(fd, &attrList, buffer)
            if count < 0 { break }
            if count == 0 { break }

            guard let base = buffer.baseAddress else { break }
            var cursor = 0
            for _ in 0..<count {
                if session.isCancelled { break }
                guard cursor + MemoryLayout<UInt32>.size <= buffer.count else { break }
                let entryLength = Int(base.load(fromByteOffset: cursor, as: UInt32.self))
                guard entryLength >= 28, cursor + entryLength <= buffer.count else { break }
                let end = cursor + entryLength

                var field = cursor + MemoryLayout<UInt32>.size
                let returned = base.load(fromByteOffset: field, as: attribute_set_t.self)
                field += MemoryLayout<attribute_set_t>.size

                var entryError: UInt32 = 0
                if (returned.commonattr & attrgroup_t(ATTR_CMN_ERROR_VALUE)) != 0 {
                    guard field + MemoryLayout<UInt32>.size <= end else { cursor = end; continue }
                    entryError = base.load(fromByteOffset: field, as: UInt32.self)
                    field += MemoryLayout<UInt32>.size
                }

                guard (returned.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0 else {
                    cursor = end; continue
                }
                guard field + MemoryLayout<attrreference_t>.size <= end else { cursor = end; continue }
                let nameRefOffset = field
                let nameRef = base.load(fromByteOffset: field, as: attrreference_t.self)
                field += MemoryLayout<attrreference_t>.size
                let nameStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                let nameLength = Int(nameRef.attr_length)
                guard nameLength > 0, nameStart >= 0, nameStart + nameLength <= end else {
                    cursor = end; continue
                }
                let nameBytes = UnsafeRawBufferPointer(start: base + nameStart, count: nameLength)
                var name = String(decoding: nameBytes, as: UTF8.self)
                if name.last == "\0" { name.removeLast() }

                var devID: Int32 = 0
                if (returned.commonattr & attrgroup_t(ATTR_CMN_DEVID)) != 0 {
                    guard field + MemoryLayout<Int32>.size <= end else { cursor = end; continue }
                    devID = base.load(fromByteOffset: field, as: Int32.self)
                    field += MemoryLayout<Int32>.size
                }
                var objectType: VType = .VNON
                if (returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE)) != 0 {
                    guard field + MemoryLayout<fsobj_type_t>.size <= end else { cursor = end; continue }
                    objectType = VType(rawValue: base.load(fromByteOffset: field, as: fsobj_type_t.self)) ?? .VNON
                    field += MemoryLayout<fsobj_type_t>.size
                }
                var fileID: UInt64 = 0
                if (returned.commonattr & attrgroup_t(ATTR_CMN_FILEID)) != 0 {
                    guard field + MemoryLayout<UInt64>.size <= end else { cursor = end; continue }
                    fileID = base.load(fromByteOffset: field, as: UInt64.self)
                    field += MemoryLayout<UInt64>.size
                }

                var linkCount: UInt32 = 1
                var logical: Int64 = -1
                var allocated: Int64 = -1
                if (returned.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT)) != 0 {
                    guard field + MemoryLayout<UInt32>.size <= end else { cursor = end; continue }
                    linkCount = base.load(fromByteOffset: field, as: UInt32.self)
                    field += MemoryLayout<UInt32>.size
                }
                if (returned.fileattr & attrgroup_t(ATTR_FILE_TOTALSIZE)) != 0 {
                    guard field + MemoryLayout<Int64>.size <= end else { cursor = end; continue }
                    logical = base.load(fromByteOffset: field, as: Int64.self)
                    field += MemoryLayout<Int64>.size
                }
                if (returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE)) != 0 {
                    guard field + MemoryLayout<Int64>.size <= end else { cursor = end; continue }
                    allocated = base.load(fromByteOffset: field, as: Int64.self)
                }
                cursor = end

                if entryError != 0 || name.isEmpty || name == "." || name == ".." { continue }
                if !context.options.includeHiddenFiles && name.hasPrefix(".") { continue }

                let childURL = URL(fileURLWithPath: node.url.path).appendingPathComponent(name)
                let child = createNode(url: childURL, name: name, objectType: objectType,
                                       devID: devID, fileID: fileID, linkCount: linkCount,
                                       logical: logical, allocated: allocated, dedup: context.dedup)
                switch objectType {
                case .VREG, .VLNK:
                    addedFiles += 1
                    addedBytes += child.ownSize
                case .VDIR:
                    if context.allowedDevices.contains(devID),
                       depth < context.options.maxDepth, !Self.shouldSkip(childURL) {
                        pendingDirs.append((child, depth + 1))
                    }
                default:
                    continue
                }
                if childNodes.count < context.options.maxChildrenKept {
                    childNodes.append(child)
                }
            }
        }

        if session.isCancelled { return }
        node.children = childNodes
        session.add(files: addedFiles, directories: 1, bytes: addedBytes)

        // 子目录入组并投递到有限并发队列。
        for (child, childDepth) in pendingDirs {
            if session.isCancelled { break }
            context.group.enter()
            context.queue.addOperation {
                Self.scanDirectory(child, depth: childDepth, context: context)
                context.group.leave()
            }
        }
    }

    /// EINTR 重试；其余错误直接返回 -1 由调用方跳过该目录。
    private static func getattrlistbulkWithRetry(
        _ fd: Int32,
        _ attrList: inout attrlist,
        _ buffer: UnsafeMutableRawBufferPointer
    ) -> Int {
        while true {
            let result = getattrlistbulk(fd, &attrList, buffer.baseAddress!, buffer.count, 0)
            if result >= 0 { return Int(result) }
            if errno != EINTR { return -1 }
        }
    }

    private static func createNode(url: URL, name: String, objectType: VType,
                                   devID: Int32, fileID: UInt64, linkCount: UInt32,
                                   logical bulkLogical: Int64, allocated bulkAllocated: Int64,
                                   dedup: DedupSet) -> DiskNode {
        var logical = bulkLogical
        var allocated = bulkAllocated
        // 某些文件系统不通过 bulk 返回 fileattr；此时才回退到 lstat。
        if logical < 0 || (allocated < 0 && objectType != .VDIR) {
            var info = stat()
            if lstat(url.path, &info) == 0 {
                if logical < 0 { logical = Int64(info.st_size) }
                if allocated < 0 { allocated = Int64(info.st_blocks) * 512 }
            }
        }
        let safeLogical = max(0, logical)
        let safeAllocated = max(0, allocated >= 0 ? allocated : safeLogical)

        switch objectType {
        case .VREG:
            // 只有硬链接才需要去重；避免把每个普通文件都塞进全局集合。
            if linkCount > 1 {
                let key = InodeKey(dev: UInt64(bitPattern: Int64(devID)), ino: fileID)
                if dedup.contains(key) {
                    return DiskNode(url: url, name: name, isDirectory: false, ownSize: 0)
                }
            }
            return DiskNode(url: url, name: name, isDirectory: false,
                            ownSize: safeLogical, allocatedSize: safeAllocated)
        case .VLNK:
            return DiskNode(url: url, name: name, isDirectory: false, ownSize: safeLogical)
        default:
            return DiskNode(url: url, name: name, isDirectory: objectType == .VDIR, ownSize: 0)
        }
    }

    // MARK: 后缀聚合

    func makeToken() -> CancelToken { CancelToken() }

    /// 按扩展名聚合某个子树的文件大小；可被 token 取消。
    /// 使用显式栈迭代，避免深目录递归爆栈。
    func aggregateExtensions(for node: DiskNode, token: CancelToken) -> [ExtensionBucket] {
        var totals: [String: Int64] = [:]
        var stack: [DiskNode] = [node]
        while let current = stack.popLast() {
            if token.isCancelled { return [] }
            if current.isDirectory {
                stack.append(contentsOf: current.children)
            } else {
                totals[current.fileExtension, default: 0] += current.ownSize
            }
        }
        guard !token.isCancelled else { return [] }
        return totals
            .map { ExtensionBucket(ext: $0.key, size: $0.value, colorIndex: 0) }
            .filter { $0.size > 0 }
            .sorted { $0.size > $1.size }
            .enumerated()
            .map { index, bucket in
                var result = bucket
                result.colorIndex = ColorPalette.colorIndex(for: "ext:" + bucket.ext)
                return result
            }
    }
}

/// (dev, ino) 去重集合
private final class DedupSet: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = Set<InodeKey>()

    func contains(_ key: InodeKey) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !seen.insert(key).inserted
    }
}
