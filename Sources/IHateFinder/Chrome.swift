import AppKit

/// Warm-ink chrome. Deliberately not a system toolbar, source list, or accent-blue selection.
@MainActor
enum Studio {
    static let accent = NSColor(srgbRed: 1, green: 0.361, blue: 0.224, alpha: 1)
    static let canvas = dynamic(0xF3EFE7, 0x141210)
    static let rail = dynamic(0xEAE4DA, 0x1A1816)
    static let card = dynamic(0xFFFDF9, 0x221F1C)
    static let chip = dynamic(0xE5DED3, 0x302C28)
    static let well = dynamic(0xEEE8DF, 0x2D2925)
    static let ink = dynamic(0x1C1917, 0xF4EFE6)
    static let muted = dynamic(0x7A726A, 0xA89F96)
    static let hairline = dynamic(0xD8D0C4, 0x3F3933)
    static let selection = NSColor(name: nil) { $0.isDark ? accent.withAlphaComponent(0.36) : accent.withAlphaComponent(0.22) }
    static let nameFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let metaFont = NSFont.systemFont(ofSize: 12)
    static let pathFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
    static let headerFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    private static func dynamic(_ light: Int, _ dark: Int) -> NSColor {
        func color(_ rgb: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        return NSColor(name: nil) { $0.isDark ? color(dark) : color(light) }
    }

    static func label(_ text: String, font: NSFont = metaFont, color: NSColor = muted) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        return label
    }

    static func row(_ views: [NSView], spacing: CGFloat = 8, inset: CGFloat = 0) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.alignment = .centerY
        stack.spacing = spacing
        stack.edgeInsets = NSEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
        return stack
    }

    /// A column whose items span its full width.
    static func column(_ views: [NSView], spacing: CGFloat = 8, inset: CGFloat = 0) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        NSLayoutConstraint.activate(views.map { $0.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -inset) })
        return stack
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension NSView {
    func size(width: CGFloat? = nil, height: CGFloat? = nil) -> Self {
        if let width { widthAnchor.constraint(equalToConstant: width).isActive = true }
        if let height { heightAnchor.constraint(equalToConstant: height).isActive = true }
        return self
    }

    func pin(_ child: NSView, inset: CGFloat = 0) {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            child.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            child.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
        ])
    }
}

/// A filled, optionally rounded surface: backgrounds, cards, rules and dots.
final class StudioCanvas: NSView {
    var fill: NSColor { didSet { needsDisplay = true } }
    private let radius: CGFloat

    init(_ fill: NSColor = Studio.canvas, radius: CGFloat = 0) {
        self.fill = fill
        self.radius = radius
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

/// A borderless button: a tinted symbol, or a title on a chip.
final class StudioButton: NSButton {
    convenience init(_ title: String, symbol: String? = nil, action: Selector, hint: String? = nil) {
        self.init(frame: .zero)
        self.title = title
        self.action = action
        isBordered = false
        focusRingType = .none
        refusesFirstResponder = true
        font = .systemFont(ofSize: 12, weight: .semibold)
        image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: title) }
        toolTip = hint.map { "\(title) (\($0))" } ?? title
        setAccessibilityLabel(title)
        _ = image == nil ? size(width: max(52, CGFloat(title.count) * 13 + 20), height: 28) : size(width: 30, height: 28)
    }

    override func draw(_ dirtyRect: NSRect) {
        (isHighlighted ? Studio.selection : image == nil ? Studio.chip : .clear).setFill()
        let inset: CGFloat = image == nil ? 0 : 2
        NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 8, yRadius: 8).fill()
        let color = isEnabled ? Studio.ink : Studio.muted
        guard let image else {
            let text = NSAttributedString(string: title, attributes: [.font: font ?? Studio.metaFont, .foregroundColor: color])
            text.draw(at: NSPoint(x: (bounds.width - text.size().width) / 2, y: (bounds.height - text.size().height) / 2))
            return
        }
        let rect = NSRect(x: bounds.midX - 7.5, y: bounds.midY - 7.5, width: 15, height: 15)
        NSImage(size: rect.size, flipped: false) { frame in
            color.setFill()
            frame.fill()
            image.draw(in: frame, from: .zero, operation: .destinationIn, fraction: 1)
            return true
        }.draw(in: rect)
    }
}

/// The rounded well behind the path field.
final class StudioFieldCell: NSTextFieldCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        Studio.well.setFill()
        NSBezierPath(roundedRect: cellFrame, xRadius: 10, yRadius: 10).fill()
        drawInterior(withFrame: cellFrame.insetBy(dx: 12, dy: 6), in: controlView)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: rect.insetBy(dx: 12, dy: 4), in: controlView, editor: editor, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: rect.insetBy(dx: 12, dy: 4), in: controlView, editor: editor, delegate: delegate, start: start, length: length)
    }
}

final class StudioHeaderCell: NSTableHeaderCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        Studio.card.setFill()
        cellFrame.fill()
        let title = NSAttributedString(string: stringValue, attributes: [.font: Studio.headerFont, .foregroundColor: Studio.muted])
        title.draw(at: NSPoint(x: cellFrame.minX + 10, y: cellFrame.midY - title.size().height / 2))
    }

    override func drawSortIndicator(withFrame cellFrame: NSRect, in controlView: NSView, ascending: Bool, priority: Int) {
        guard priority == 0 else { return }
        let (x, y, dy) = (cellFrame.maxX - 16, cellFrame.midY, ascending ? 3.0 : -3.0)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: y - dy))
        path.line(to: NSPoint(x: x + 4, y: y + dy))
        path.line(to: NSPoint(x: x + 8, y: y - dy))
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        Studio.accent.setStroke()
        path.stroke()
    }
}

/// A rounded selection pill with an accent bar instead of the system highlight.
final class StudioRowView: NSTableRowView {
    var surface = Studio.card

    override var isSelected: Bool { didSet { needsDisplay = true } }

    override func drawSelection(in dirtyRect: NSRect) {}

    override func draw(_ dirtyRect: NSRect) {
        surface.setFill()
        bounds.fill()
        guard isSelected else { return }
        let pill = bounds.insetBy(dx: 6, dy: 3)
        Studio.selection.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 8, yRadius: 8).fill()
        Studio.accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: pill.minX, y: pill.minY + 4, width: 3, height: max(4, pill.height - 8)), xRadius: 1.5, yRadius: 1.5).fill()
    }
}
