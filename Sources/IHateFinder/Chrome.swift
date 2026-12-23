import AppKit

/// Cool, light chrome with an indigo accent. Deliberately not a system toolbar or source list.
@MainActor
enum Studio {
    static let accent = dynamic(0x5B4BC4, 0x9B90F5)
    static let canvas = dynamic(0xFFFFFF, 0x1B1C1F)
    static let rail = dynamic(0xF5F6FA, 0x232428)
    static let card = dynamic(0xFFFFFF, 0x1B1C1F)
    static let chip = dynamic(0xEDEFF5, 0x33353B)
    static let well = dynamic(0xF0F2F7, 0x2C2E33)
    static let ink = dynamic(0x1E1F26, 0xECEDF1)
    static let muted = dynamic(0x6C7183, 0x9A9EAD)
    static let hairline = dynamic(0xE6E8EF, 0x33353B)
    static let selection = NSColor(name: nil) { $0.isDark ? accent.withAlphaComponent(0.26) : accent.withAlphaComponent(0.11) }
    static let nameFont = NSFont.systemFont(ofSize: 13, weight: .regular)
    static let metaFont = NSFont.systemFont(ofSize: 12)
    static let pathFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
    static let headerFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    private static let dateFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "ko_KR")
        format.dateStyle = .short
        format.timeStyle = .short
        format.doesRelativeDateFormatting = true
        return format
    }()

    static func modifiedDate(_ date: Date) -> String {
        date == .distantPast ? "—" : dateFormat.string(from: date)
    }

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

/// A line that takes the width it is given. A split view moves its divider for any text that asks for more, however weakly.
final class StatusLine: NSTextField {
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height) }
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

/// A borderless button: a tinted symbol (accent on a pale pill while `state == .on`), or a title on a chip.
final class StudioButton: NSButton {
    var showsState = false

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
        let isOn = showsState && state == .on
        (isHighlighted ? Studio.chip : isOn ? Studio.selection : image == nil ? Studio.chip : .clear).setFill()
        let inset: CGFloat = image == nil ? 0 : 2
        NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 7, yRadius: 7).fill()
        let color = !isEnabled ? Studio.muted.withAlphaComponent(0.5) : isOn ? Studio.accent : image == nil ? Studio.ink : Studio.muted
        guard let image else {
            let text = NSAttributedString(string: title, attributes: [.font: font ?? Studio.metaFont, .foregroundColor: color])
            text.draw(at: NSPoint(x: (bounds.width - text.size().width) / 2, y: (bounds.height - text.size().height) / 2))
            return
        }
        let rect = NSRect(x: bounds.midX - 8, y: bounds.midY - 8, width: 16, height: 16)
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
        NSBezierPath(roundedRect: cellFrame, xRadius: 8, yRadius: 8).fill()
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
        Studio.hairline.setFill()
        NSRect(x: cellFrame.minX, y: cellFrame.maxY - 1, width: cellFrame.width, height: 1).fill()
        let title = NSAttributedString(string: stringValue, attributes: [.font: Studio.headerFont, .foregroundColor: Studio.ink])
        title.draw(at: NSPoint(x: cellFrame.minX + 10, y: cellFrame.midY - title.size().height / 2))
    }

    /// An up or down arrow right after the title, as in the prototype.
    override func drawSortIndicator(withFrame cellFrame: NSRect, in controlView: NSView, ascending: Bool, priority: Int) {
        guard priority == 0 else { return }
        let titleWidth = NSAttributedString(string: stringValue, attributes: [.font: Studio.headerFont]).size().width
        let (x, y, dy) = (cellFrame.minX + 10 + titleWidth + 12, cellFrame.midY, ascending ? 1.0 : -1.0)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: y - 5 * dy))
        path.line(to: NSPoint(x: x, y: y + 5 * dy))
        path.move(to: NSPoint(x: x - 3.5, y: y + 1.5 * dy))
        path.line(to: NSPoint(x: x, y: y + 5 * dy))
        path.line(to: NSPoint(x: x + 3.5, y: y + 1.5 * dy))
        path.lineWidth = 1.3
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        Studio.ink.setStroke()
        path.stroke()
    }
}

/// A pale accent selection pill. With `tintsSelection`, its label and icon turn accent while selected.
final class StudioRowView: NSTableRowView {
    var surface = Studio.card
    var tintsSelection = false
    private var tinted = false

    override var isSelected: Bool { didSet { needsDisplay = true; restyle() } }

    override func drawSelection(in dirtyRect: NSRect) {}

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        restyle()
    }

    override func draw(_ dirtyRect: NSRect) {
        surface.setFill()
        bounds.fill()
        guard isSelected else { return }
        Studio.selection.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 2), xRadius: 8, yRadius: 8).fill()
    }

    private func restyle() {
        guard tintsSelection, isSelected || tinted else { return }
        tinted = isSelected
        recolor(self)
    }

    private func recolor(_ view: NSView) {
        if let field = view as? NSTextField { field.textColor = isSelected ? Studio.accent : Studio.ink }
        if let icon = view as? NSImageView { icon.contentTintColor = isSelected ? Studio.accent : Studio.muted }
        view.subviews.forEach(recolor)
    }
}
