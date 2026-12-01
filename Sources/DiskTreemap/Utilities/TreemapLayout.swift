import Foundation

/// 可缩放树图中的一个矩形。
struct TreemapTile: Identifiable {
    let id: String
    let name: String
    let value: Double
    let depth: Int
    let isDirectory: Bool
    let colorIndex: Int
    var rect: CGRect = .zero
    /// 目录标题条区域（世界坐标）；文件为 .zero
    var headerRect: CGRect = .zero
    /// 标签字号（世界坐标），按矩形面积计算：面积越大字号越大
    var labelFontSize: CGFloat = 12
}

/// Squarified Treemap（Bruls / Huizing / van Wijk）+ 递归嵌套。
///
/// - 每层用 squarify 把兄弟节点铺满父矩形，长宽比尽量接近 1。复杂度 O(n log n)。
/// - 目录矩形顶部留出标题条，剩余区域递归布局其子目录，因此滚轮放大后能看到更深层。
/// - 通过最大深度、最小可见尺寸和每层子节点上限控制总矩形数量，保证交互流畅。
enum TreemapLayout {
    struct Limits: Sendable {
        /// 画布只显示当前目录的直接子项；进入子目录由导航重新扫描并重绘。
        /// 设为 0 即不递归绘制内部目录，布局更快、信息更聚焦。
        var maxDepth = 0
        var maxChildrenPerNode = 120
        var minSide: CGFloat = 3
        var maxTiles = 20_000
    }

    /// 生成整棵可见树图的世界坐标矩形（根节点自身不绘制）。
    static func buildTree(root: DiskNode, in rect: CGRect, limits: Limits = Limits()) -> [TreemapTile] {
        guard root.isDirectory, rect.width > 0, rect.height > 0 else { return [] }
        var tiles: [TreemapTile] = []
        tiles.reserveCapacity(4096)
        layoutChildren(of: root, in: rect, depth: 0, limits: limits, tiles: &tiles)
        return tiles
    }

    private static func layoutChildren(
        of parent: DiskNode,
        in rect: CGRect,
        depth: Int,
        limits: Limits,
        tiles: inout [TreemapTile]
    ) {
        guard tiles.count < limits.maxTiles, rect.width >= limits.minSide, rect.height >= limits.minSide else { return }

        let children = trimmedChildren(of: parent, limit: limits.maxChildrenPerNode)
        guard !children.isEmpty else { return }

        let values = children.map { (id: $0.id, value: Double(max(1, $0.totalSize))) }
        let laidOut = squarify(values, in: rect)
        guard laidOut.count == children.count else { return }

        // squarify 保证返回顺序与 values（即 children）一致
        for (index, child) in children.enumerated() {
            if tiles.count >= limits.maxTiles { break }
            let tile = laidOut[index]
            let colorIndex = ColorPalette.colorIndex(for: child.id)
            // 字号按矩形面积开方缩放：面积 4 倍，字号 2 倍。这样大目录名显著更大。
            let fontSize = Self.scaledFontSize(for: tile.rect)
            // 竖条瓦片不生成横条标题区——横排文字会被截成 "..."，改为在画布里竖排绘制。
            let isVertical = tile.rect.height >= tile.rect.width * 2
            let headerHeight: CGFloat = (child.isDirectory && !isVertical)
                ? min(fontSize * 1.35, tile.rect.height * 0.32)
                : 0
            var body = tile.rect
            var header: CGRect = .zero
            if headerHeight > 6, tile.rect.height > headerHeight + 2 {
                header = CGRect(x: tile.rect.minX, y: tile.rect.minY,
                                width: tile.rect.width, height: headerHeight)
                body = CGRect(x: tile.rect.minX, y: tile.rect.minY + headerHeight,
                              width: tile.rect.width, height: tile.rect.height - headerHeight)
            }
            let result = TreemapTile(
                id: child.id,
                name: child.displayName,
                value: Double(child.totalSize),
                depth: depth,
                isDirectory: child.isDirectory,
                colorIndex: colorIndex,
                rect: tile.rect,
                headerRect: header,
                labelFontSize: fontSize
            )
            tiles.append(result)

            if child.isDirectory, depth < limits.maxDepth,
               body.width >= limits.minSide * 2, body.height >= limits.minSide * 2 {
                layoutChildren(of: child, in: body, depth: depth + 1, limits: limits, tiles: &tiles)
            }
        }
    }

    /// 只保留最大的 N 个子节点，其余合成一个虚拟“其他”节点，防止单目录上万文件拖慢布局。
    private static func trimmedChildren(of parent: DiskNode, limit: Int) -> [DiskNode] {
        let children = parent.children
        guard children.count > limit else { return children }
        var result = Array(children.prefix(limit))
        let rest = children.dropFirst(limit)
        let otherSize = rest.reduce(Int64(0)) { $0 + $1.totalSize }
        let placeholder = DiskNode(
            url: parent.url.appendingPathComponent("__其他__"),
            name: "其他 \(rest.count) 项",
            isDirectory: false,
            ownSize: otherSize
        )
        result.append(placeholder)
        return result
    }

    /// 单层 squarified 布局：贪心凑条带，使每个矩形长宽比尽量接近 1。
    /// - values: (id, value)，value 必须 > 0
    /// - 返回顺序与 `values` 一致（否则贪心的条带顺序会与 children 错配）。
    static func squarify(_ values: [(id: String, value: Double)], in rect: CGRect) -> [TreemapTile] {
        guard !values.isEmpty, rect.width > 0, rect.height > 0 else { return [] }

        // 记录原始下标，最后按输入顺序回填；squarify 内部的条带顺序是排序后的顺序。
        let indexed = values.enumerated().map { (slot: $0.offset, id: $0.element.id, value: $0.element.value) }
        let sorted = indexed
            .filter { $0.value > 0 }
            .sorted { abs($0.value - $1.value) > 1e-9 ? $0.value > $1.value : $0.id < $1.id }
        guard !sorted.isEmpty else { return [] }

        let total = sorted.reduce(0) { $0 + $1.value }
        guard total > 0 else { return [] }

        // 缩放成面积单位，使面积之和恰为 rect 面积。
        let scale = Double(rect.width * rect.height) / total
        let areas = sorted.map { $0.value * scale }
        var placed = [TreemapTile?](repeating: nil, count: values.count)
        var index = 0
        var frame = rect

        while index < areas.count, frame.width > 0, frame.height > 0 {
            let dx = Double(frame.width)
            let dy = Double(frame.height)
            // 目标长宽比取黄金比（D3 / ECharts 默认），比 1:1 更便于人眼比较面积。
            let alpha = max(dy / dx, dx / dy) / (dx * dy * goldenRatio)

            var row: [Double] = []
            var rowSum: Double = 0
            var vmin = Double.infinity
            var vmax: Double = 0
            var currentWorst = Double.infinity
            while index < areas.count {
                let next = areas[index]
                let candidate = rowSum + next
                let candidateWorst = worstAspect(vmin: min(vmin, next), vmax: max(vmax, next),
                                                 sum: candidate, alpha: alpha)
                if candidateWorst <= currentWorst {
                    row.append(next)
                    vmin = min(vmin, next)
                    vmax = max(vmax, next)
                    index += 1
                    rowSum = candidate
                    currentWorst = candidateWorst
                } else {
                    break
                }
            }
            if row.isEmpty {
                row = [areas[index]]
                vmin = row[0]; vmax = row[0]
                index += 1
                rowSum = row[0]
            }

            if frame.width >= frame.height {
                // 短边是高度：条带内每个矩形铺满整条高度，宽度按面积分配，沿 x 推进。
                // 条带厚度 = 面积和 / 高度，推进量必须等于它，才能正好铺满父矩形。
                let thickness = CGFloat(rowSum / dy)
                guard thickness > 0 else { break }
                var x = frame.minX
                for (offset, area) in row.enumerated() {
                    let w = CGFloat(area / dy)
                    let entry = sorted[index - row.count + offset]
                    placed[entry.slot] = TreemapTile(
                        id: entry.id, name: "", value: entry.value,
                        depth: 0, isDirectory: false, colorIndex: 0,
                        rect: CGRect(x: x, y: frame.minY, width: w, height: frame.height))
                    x += w
                }
                frame = CGRect(x: frame.minX + thickness, y: frame.minY,
                               width: frame.width - thickness, height: frame.height)
            } else {
                // 短边是宽度：条带内每个矩形铺满整条宽度，高度按面积分配，沿 y 推进。
                let thickness = CGFloat(rowSum / dx)
                guard thickness > 0 else { break }
                var y = frame.minY
                for (offset, area) in row.enumerated() {
                    let h = CGFloat(area / dx)
                    let entry = sorted[index - row.count + offset]
                    placed[entry.slot] = TreemapTile(
                        id: entry.id, name: "", value: entry.value,
                        depth: 0, isDirectory: false, colorIndex: 0,
                        rect: CGRect(x: frame.minX, y: y, width: frame.width, height: h))
                    y += h
                }
                frame = CGRect(x: frame.minX, y: frame.minY + thickness,
                               width: frame.width, height: frame.height - thickness)
            }
        }
        return placed.compactMap { $0 }
    }

    private static let goldenRatio = (1 + sqrt(5)) / 2

    /// 标签字号（世界坐标）：按矩形面积开方缩放，夹在 [11, 96] 之间。
    /// 面积 4 倍 → 字号 2 倍，避免小矩形文字溢出、大矩形文字过小。
    private static func scaledFontSize(for rect: CGRect) -> CGFloat {
        guard rect.width > 0, rect.height > 0 else { return 11 }
        let linear = sqrt(Double(rect.width) * Double(rect.height))
        return min(max(CGFloat(linear * 0.11), 11), 96)
    }

    /// D3 squarify 的 worst 评分：beta = sum²·alpha，取 max(rmax/beta, beta/rmin)。
    /// alpha 已包含目标长宽比与当前剩余区域的长宽比。
    private static func worstAspect(vmin: Double, vmax: Double, sum: Double, alpha: Double) -> Double {
        guard vmin > 0, sum > 0, alpha > 0 else { return .infinity }
        let beta = sum * sum * alpha
        return max(vmax / beta, beta / vmin)
    }
}
