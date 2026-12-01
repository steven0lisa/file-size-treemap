import AppKit
import Foundation

/// 高性能 Treemap 画布：绘制嵌套瓦片，支持缩放/平移/命中测试。
final class TreemapCanvasView: NSView {
    var tiles: [TreemapTile] = [] {
        didSet {
            rebuildIndex()
            resetZoom()
            needsDisplay = true
        }
    }
    var worldSize: CGSize = CGSize(width: 1600, height: 1000) {
        didSet { resetZoom() }
    }
    var selectedTileID: String? {
        didSet { needsDisplay = true }
    }

    // 视图变换
    private var scale: CGFloat = 1
    private var baseScale: CGFloat = 1
    private var offset: CGPoint = .zero
    private let maxZoomFactor: CGFloat = 60

    // 空间索引：避免每次鼠标移动遍历全部瓦片
    private let cellSize: CGFloat = 80
    private var cells: [Int: [Int]] = [:]
    private var largeTiles: [Int] = []

    // 回调
    var onSelect: ((String) -> Void)?
    var onDoubleClick: ((String) -> Void)?
    var onOpenInFinder: ((String) -> Void)?
    var onBackgroundClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        installGestures()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installGestures()
    }
    private func installGestures() {
        let magnify = NSMagnificationGestureRecognizer(target: self, action: #selector(handleMagnification(_:)))
        addGestureRecognizer(magnify)
        let doubleClick = NSClickGestureRecognizer(target: self, action: #selector(handleDoubleClick(_:)))
        doubleClick.numberOfClicksRequired = 2
        addGestureRecognizer(doubleClick)
    }

    override var isFlipped: Bool { true }   // 左上为原点，与布局坐标一致

    // MARK: - 空间索引

    private func rebuildIndex() {
        cells.removeAll(keepingCapacity: true)
        largeTiles.removeAll(keepingCapacity: true)
        for (index, tile) in tiles.enumerated() {
            let minX = Int(floor(tile.rect.minX / cellSize))
            let maxX = Int(floor(tile.rect.maxX / cellSize))
            let minY = Int(floor(tile.rect.minY / cellSize))
            let maxY = Int(floor(tile.rect.maxY / cellSize))
            let count = (maxX - minX + 1) * (maxY - minY + 1)
            if count > 64 || count <= 0 {
                largeTiles.append(index)
                continue
            }
            for x in minX...maxX {
                for y in minY...maxY {
                    let key = x * 100_000 + y
                    cells[key, default: []].append(index)
                }
            }
        }
    }

    // MARK: - 布局/变换

    override func layout() {
        super.layout()
        if fitOnNextLayout {
            fitOnNextLayout = false
            fitTransform()
        }
    }
    private var fitOnNextLayout = true
    func resetZoom() {
        fitOnNextLayout = true
        needsLayout = true
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        resetZoom()
    }

    private func fitTransform() {
        let bounds = self.bounds
        guard bounds.width > 0, bounds.height > 0, worldSize.width > 0, worldSize.height > 0 else { return }
        let s = min(bounds.width / worldSize.width, bounds.height / worldSize.height)
        baseScale = s
        scale = s
        offset = CGPoint(x: (bounds.width - worldSize.width * s) / 2,
                         y: (bounds.height - worldSize.height * s) / 2)
        needsDisplay = true
    }

    private func worldToView(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * scale + offset.x, y: p.y * scale + offset.y)
    }
    private func viewToWorld(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - offset.x) / scale, y: (p.y - offset.y) / scale)
    }

    private func clampOffset() {
        let bounds = self.bounds
        let contentW = worldSize.width * scale
        let contentH = worldSize.height * scale
        // 内容比视图小的时候允许居中留白（offset > 0 有意义）；
        // 内容比视图大时才限制在 [视图宽 - 内容宽, 0]，避免拖出空白。
        if contentW <= bounds.width {
            offset.x = (bounds.width - contentW) / 2
        } else {
            offset.x = min(max(offset.x, bounds.width - contentW), 0)
        }
        if contentH <= bounds.height {
            offset.y = (bounds.height - contentH) / 2
        } else {
            offset.y = min(max(offset.y, bounds.height - contentH), 0)
        }
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setAllowsAntialiasing(true)
        NSColor.windowBackgroundColor.setFill()
        ctx.fill(bounds)

        let visible = CGRect(x: (bounds.minX - offset.x) / scale,
                             y: (bounds.minY - offset.y) / scale,
                             width: bounds.width / scale,
                             height: bounds.height / scale)

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: offset.x, y: offset.y)
        ctx.scaleBy(x: scale, y: scale)

        let lineWidth = 0.6 / scale
        // 世界坐标字号经 CTM 缩放后即为屏幕字号；这里只做最小可读性过滤。
        let minWorldFont: CGFloat = 9 / scale

        // tiles 是前序遍历：父先画、子后画，子矩形覆盖父的 body，只留标题条。
        for tile in tiles {
            guard tile.rect.intersects(visible) else { continue }
            let color = ColorPalette.nsColor(for: tile.colorIndex, depth: tile.depth)
            color.setFill()
            ctx.fill(tile.rect)

            NSColor.separatorColor.withAlphaComponent(0.6).setStroke()
            ctx.setLineWidth(lineWidth)
            ctx.stroke(tile.rect)

            // 竖条瓦片：文字旋转 90° 竖向排布，避免横排被截成 "..."
            if tile.rect.height >= tile.rect.width * 2,
               tile.rect.width >= minWorldFont, tile.rect.height >= minWorldFont * 3 {
                let size = min(tile.labelFontSize, tile.rect.width * 0.82)
                if size >= minWorldFont {
                    drawVerticalLabel(tile.name, in: tile.rect, fontSize: size, color: .white)
                }
            } else if tile.isDirectory, !tile.headerRect.isEmpty {
                ColorPalette.nsColor(for: tile.colorIndex, depth: tile.depth + 1).setFill()
                ctx.fill(tile.headerRect)
                let size = min(tile.labelFontSize, tile.headerRect.height * 0.78)
                if size >= minWorldFont {
                    drawLabel(tile.name, in: tile.headerRect, fontSize: size,
                              color: .white, alpha: 1)
                }
            } else if tile.rect.width >= minWorldFont * 4, tile.rect.height >= minWorldFont * 1.5 {
                let size = min(tile.labelFontSize, tile.rect.height * 0.34)
                if size >= minWorldFont {
                    drawLabel(tile.name, in: tile.rect, fontSize: size,
                              color: .white, alpha: 1)
                }
            }

            if tile.id == selectedTileID {
                NSColor.controlAccentColor.setStroke()
                ctx.setLineWidth(2.5 / scale)
                ctx.stroke(tile.rect.insetBy(dx: 1.2 / scale, dy: 1.2 / scale))
            }
        }
    }

    private func drawLabel(_ text: String, in rect: CGRect, fontSize: CGFloat, color: NSColor, alpha: CGFloat) {
        guard fontSize > 2, !text.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: color.withAlphaComponent(alpha),
            .paragraphStyle: style
        ]
        NSAttributedString(string: text, attributes: attrs)
            .draw(with: rect.insetBy(dx: 3 / scale, dy: 1 / scale), options: [.usesLineFragmentOrigin])
    }

    /// 竖排标签：把文字顺时针旋转 90°，从上往下读，适合又窄又高的瓦片。
    private func drawVerticalLabel(_ text: String, in rect: CGRect, fontSize: CGFloat, color: NSColor) {
        guard fontSize > 2, !text.isEmpty else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        let attrText = NSAttributedString(string: text, attributes: attrs)
        ctx.saveGState()
        // 视图是 flipped（y 向下）。平移到矩形左上角并旋转 90°后：
        // 局部 +x 指向屏幕下方（文字从上往下读），局部 +y 指向屏幕左方。
        // 因此矩形内部对应局部 y ∈ [-rect.width, 0]，必须用负值，
        // 否则文字会落到矩形左侧外部。这里再按字形高度居中。
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.rotate(by: CGFloat.pi / 2)
        let inset = 2 / scale
        let thickness = min(fontSize * 1.25, max(1, rect.width - inset * 2))
        let yStart = -(rect.width + thickness) / 2
        let layoutRect = CGRect(x: inset, y: yStart,
                                width: rect.height - inset * 2,
                                height: rect.width - inset * 2)
        attrText.draw(with: layoutRect, options: [.usesLineFragmentOrigin])
        ctx.restoreGState()
    }

    // MARK: - 交互

    private func tile(at viewPoint: CGPoint) -> TreemapTile? {
        let world = viewToWorld(viewPoint)
        let cellX = Int(floor(world.x / cellSize))
        let cellY = Int(floor(world.y / cellSize))
        let key = cellX * 100_000 + cellY

        // 候选来自大矩形表与所在格子；按绘制顺序倒序（索引越大越晚画、层级越深）命中。
        var candidates = largeTiles
        if let indices = cells[key] { candidates.append(contentsOf: indices) }
        candidates.sort(by: >)
        for index in candidates where tiles[index].rect.contains(world) {
            return tiles[index]
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let tile = tile(at: point) {
            onSelect?(tile.id)
        } else {
            onBackgroundClick?()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let cursor: NSCursor = tile(at: point) == nil ? .arrow : .pointingHand
        cursor.set()
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseDragged(with event: NSEvent) {
        // deltaX/deltaY 是鼠标拖拽的移动量；不要用 scrollingDelta（滚轮专用，拖拽时为 0）。
        // 视图是 flipped 坐标（y 向下），窗口坐标 y 向上，故 y 取反。
        offset.x += event.deltaX
        offset.y -= event.deltaY
        clampOffset()
        needsDisplay = true
    }

    /// 滚轮 / 触控板双指：以光标为中心缩放；精确触控板的横向滑动用于平移。
    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.hasPreciseScrollingDeltas, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            offset.x -= event.scrollingDeltaX
            clampOffset()
            needsDisplay = true
            return
        }
        let step = event.hasPreciseScrollingDeltas ? 0.004 : 0.12
        let factor = min(2, max(0.5, exp(event.scrollingDeltaY * step)))
        zoom(by: factor, around: point)
    }

    @objc private func handleMagnification(_ gesture: NSMagnificationGestureRecognizer) {
        // location(in: self) 已是 view 坐标，不能再 convert(from: nil) 二次转换。
        let point = gesture.location(in: self)
        let factor = min(2, max(0.5, 1 + gesture.magnification))
        zoom(by: factor, around: point)
    }

    private func zoom(by factor: CGFloat, around anchor: CGPoint) {
        let target = min(max(scale * factor, baseScale), baseScale * maxZoomFactor)
        let actual = target / scale
        guard abs(actual - 1) > 1e-5 else { return }
        let world = viewToWorld(anchor)
        scale = target
        offset = CGPoint(x: anchor.x - world.x * scale,
                         y: anchor.y - world.y * scale)
        clampOffset()
        needsDisplay = true
    }

    @objc private func handleDoubleClick(_ gesture: NSClickGestureRecognizer) {
        // location(in: self) 已是 view 坐标，不能再 convert(from: nil) 二次转换，
        // 否则命中的是偏移后的错误方块（表现为总是打开第一个目录）。
        let point = gesture.location(in: self)
        guard let tile = tile(at: point) else { return }
        onDoubleClick?(tile.id)
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let tile = tile(at: point) else { return }
        let menu = NSMenu()
        let open = NSMenuItem(title: "在 Finder 中打开", action: #selector(openInFinderAction(_:)), keyEquivalent: "")
        open.representedObject = tile.id
        open.target = self
        menu.addItem(open)

        let inspect = NSMenuItem(title: "在右侧查看构成", action: #selector(inspectAction(_:)), keyEquivalent: "")
        inspect.representedObject = tile.id
        inspect.target = self
        menu.addItem(inspect)

        if tile.isDirectory {
            let enter = NSMenuItem(title: "进入该目录", action: #selector(enterAction(_:)), keyEquivalent: "")
            enter.representedObject = tile.id
            enter.target = self
            menu.addItem(enter)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func openInFinderAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onOpenInFinder?(id)
    }
    @objc private func inspectAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onSelect?(id)
    }
    @objc private func enterAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onDoubleClick?(id)
    }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC
            onBackgroundClick?()
        } else {
            super.keyDown(with: event)
        }
    }
}

extension NSEvent {
    var deltaInViewCoordinates: CGSize {
        CGSize(width: scrollingDeltaX, height: scrollingDeltaY)
    }
}
