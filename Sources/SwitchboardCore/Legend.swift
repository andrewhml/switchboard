import AppKit

struct LegendKey: Equatable {
    var label: String
    var color: Int
    var dim: Bool
    var pinned: Bool
    var onScreen: Bool
}

protocol LegendAPI: AnyObject {
    func show(_ keys: [LegendKey?], corner: String)
    func update(_ keys: [LegendKey?])
    func hide()
}

// A click-through panel that shows which session is on which Agent Key, laid out like the pad.
final class Legend: LegendAPI {
    private let (cellWidth, cellHeight, gap, padding): (CGFloat, CGFloat, CGFloat, CGFloat) = (168, 24, 4, 8)
    private var panel: NSPanel?
    private var cells: [(dot: NSTextField, name: NSTextField)] = []

    func show(_ keys: [LegendKey?], corner: String) {
        let panel = panel ?? make()
        self.panel = panel
        update(keys)
        guard let area = NSScreen.main?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(
            x: corner.hasSuffix("left") ? area.minX + 12 : area.maxX - size.width - 12,
            y: corner.hasPrefix("top") ? area.maxY - size.height - 12 : area.minY + 12))
        panel.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }

    func update(_ keys: [LegendKey?]) {
        for (cell, key) in zip(cells, keys) {
            cell.dot.stringValue = key == nil ? "" : "●"
            cell.name.stringValue = key.map { ($0.pinned ? "📌" : "") + $0.label } ?? ""
            guard let key else { continue }
            let part = { (shift: Int) in CGFloat(key.color >> shift & 255) / 255 }
            cell.dot.textColor = NSColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: key.dim ? 0.35 : 1)
            cell.name.textColor = NSColor(white: 1, alpha: key.onScreen ? 1 : 0.8)
            cell.name.font = key.onScreen ? .boldSystemFont(ofSize: 12) : .systemFont(ofSize: 12)
        }
    }

    private func make() -> NSPanel {
        let size = NSSize(width: 4 * cellWidth + 3 * gap + 2 * padding, height: 2 * cellHeight + gap + 2 * padding)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = NSColor(white: 0.08, alpha: 0.88)
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Same places as on the pad: two keys between the dial and the stick, then a row of four.
        cells = [(1, 1), (2, 1), (0, 0), (1, 0), (2, 0), (3, 0)].map { (column: Int, row: Int) in
            let add = { (x: CGFloat, width: CGFloat) -> NSTextField in
                let field = NSTextField(labelWithString: "")
                field.frame = NSRect(x: self.padding + CGFloat(column) * (self.cellWidth + self.gap) + x,
                                     y: self.padding + CGFloat(row) * (self.cellHeight + self.gap), width: width, height: self.cellHeight - 4)
                field.lineBreakMode = .byTruncatingTail
                panel.contentView?.addSubview(field)
                return field
            }
            return (add(0, 16), add(16, self.cellWidth - 16))
        }
        return panel
    }
}
