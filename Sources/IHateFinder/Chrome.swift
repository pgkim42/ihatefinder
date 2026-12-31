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
    static let muted = dynamic(0x626678, 0xA7ACBC)
    static let hairline = dynamic(0xE6E8EF, 0x33353B)
    static let selection = NSColor(name: nil) { $0.isDark ? accent.withAlphaComponent(0.26) : accent.withAlphaComponent(0.11) }
    /// The selection of a list that does not have the keyboard.
    static let resting = dynamic(0xE9EAF0, 0x303238)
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
class StatusLine: NSTextField {
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height) }
}

/// Words in front of an empty list. The mouse is for the list behind them.
final class EmptyMessage: StatusLine {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Small menus side by side, which get narrower together when there is no room for them. They take the width they are given as well.
final class MenuRow: NSView {
    private let menus: [NSPopUpButton]

    init(_ menus: [NSPopUpButton]) {
        self.menus = menus
        super.init(frame: .zero)
        menus.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let (wanted, spacing) = (menus.map(\.intrinsicContentSize.width), 6.0)
        let share = min(1, (bounds.width - spacing * Double(menus.count - 1)) / max(1, wanted.reduce(0, +)))
        var x = 0.0
        for (menu, width) in zip(menus, wanted) {
            menu.frame = NSRect(x: x, y: 0, width: (width * share).rounded(.down), height: bounds.height)
            x = menu.frame.maxX + spacing
        }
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
        let color = isEnabled ? (isOn ? Studio.accent : image == nil ? Studio.ink : Studio.muted)
            : Studio.muted.withAlphaComponent(image == nil ? 1 : 0.8)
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
        drawInterior(withFrame: line(in: cellFrame), in: controlView)
    }

    /// One line of text in the middle of the well.
    private func line(in frame: NSRect) -> NSRect {
        let height = cellSize.height
        return NSRect(x: frame.minX + 12, y: frame.minY + ((frame.height - height) / 2).rounded(), width: frame.width - 24, height: height)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: line(in: rect), in: controlView, editor: editor, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: line(in: rect), in: controlView, editor: editor, delegate: delegate, start: start, length: length)
    }
}

final class StudioHeaderCell: NSTableHeaderCell {
    /// How far the text of the column is from its edge.
    var inset: CGFloat = 7

    private var heading: NSAttributedString {
        NSAttributedString(string: stringValue, attributes: [.font: Studio.headerFont, .foregroundColor: Studio.ink])
    }

    /// Titles stand over the text of their column, so those of numbers are on the right.
    private func headingStart(in frame: NSRect, of view: NSView) -> CGFloat {
        let shown = (view as? NSTableHeaderView)?.tableView?.tableColumns.filter { !$0.isHidden } ?? []
        // A table leaves more room at both of its ends.
        let room = inset + ((alignment == .right ? shown.last : shown.first)?.headerCell === self ? 6 : 0)
        return alignment == .right ? frame.maxX - room - heading.size().width : frame.minX + room
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        Studio.card.setFill()
        cellFrame.fill()
        Studio.hairline.setFill()
        NSRect(x: cellFrame.minX, y: cellFrame.maxY - 1, width: cellFrame.width, height: 1).fill()
        heading.draw(at: NSPoint(x: headingStart(in: cellFrame, of: controlView), y: cellFrame.midY - heading.size().height / 2))
        // AppKit leaves the arrow to a cell that draws itself.
        guard let table = (controlView as? NSTableHeaderView)?.tableView, let order = table.sortDescriptors.first,
              table.tableColumns.first(where: { $0.headerCell === self })?.sortDescriptorPrototype?.key == order.key else { return }
        drawSortIndicator(withFrame: cellFrame, in: controlView, ascending: order.ascending, priority: 0)
    }

    /// An arrow next to the title. Up means that the smallest comes first.
    override func drawSortIndicator(withFrame cellFrame: NSRect, in controlView: NSView, ascending: Bool, priority: Int) {
        guard priority == 0 else { return }
        let start = headingStart(in: cellFrame, of: controlView)
        let x = alignment == .right ? start - 10 : start + heading.size().width + 10
        // A header counts its points downward.
        let (y, dy) = (cellFrame.midY, ascending == controlView.isFlipped ? -1.0 : 1.0)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: y - 4.5 * dy))
        path.line(to: NSPoint(x: x, y: y + 4.5 * dy))
        path.move(to: NSPoint(x: x - 3.5, y: y + dy))
        path.line(to: NSPoint(x: x, y: y + 4.5 * dy))
        path.line(to: NSPoint(x: x + 3.5, y: y + dy))
        path.lineWidth = 1.3
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        Studio.ink.setStroke()
        path.stroke()
    }
}

/// A pale accent selection pill. With `tintsSelection`, its label and icon turn accent while selected.
final class StudioRowView: NSTableRowView {
    static let reused = NSUserInterfaceItemIdentifier("row")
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
        let hasKeyboard = superview?.hasKeyboard == true
        // The sidebar marks where the files on screen are, whoever has the keyboard. A frame says that it is the sidebar.
        (tintsSelection || hasKeyboard ? Studio.selection : Studio.resting).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 2), xRadius: 8, yRadius: 8).fill()
        guard tintsSelection, hasKeyboard else { return }
        Studio.accent.setStroke()
        let frame = NSBezierPath(roundedRect: bounds.insetBy(dx: 8.75, dy: 2.75), xRadius: 7.25, yRadius: 7.25)
        frame.lineWidth = 1.5
        frame.stroke()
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
