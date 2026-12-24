import AppKit
import IHateFinderCore

/// Building a pane: its heading, fields and the two views of its files.
extension FilePaneController {
    func makeSearchBar() -> NSStackView {
        scope.controlSize = .small
        scope.setAccessibilityLabel("검색 범위")
        let close = StudioButton("검색 닫기", symbol: "xmark", action: #selector(endSearch), hint: "Esc")
        close.target = self
        let bar = Studio.row([filterField, searchField, scope, close], spacing: 4)
        bar.distribution = .fill
        bar.isHidden = true
        return bar
    }

    func makeMacBar() -> NSView {
        reach.addItems(withTitles: ["내 Mac 전체", "이 폴더 안"])
        kinds.addItems(withTitles: SpotlightQuery.Kind.allCases.map(\.title))
        ages.addItems(withTitles: SpotlightQuery.Age.allCases.map(\.title))
        depth.addItems(withTitles: ["이름과 내용", "이름만"])
        for (popup, label) in [(reach, "찾을 범위"), (kinds, "종류"), (ages, "수정한 날짜"), (depth, "찾을 곳")] {
            (popup.controlSize, popup.font) = (.small, Studio.metaFont)
            (popup.target, popup.action) = (self, #selector(changeConditions))
            popup.setAccessibilityLabel(label)
            popup.toolTip = label
        }
        let bar = MenuRow([reach, kinds, ages, depth])
        bar.isHidden = true
        return bar
    }

    func makeView() -> NSView {
        let root = StudioCanvas()
        configureCompletions()
        configureLists()
        configure(field: pathField, placeholder: "경로를 입력하거나 Command-L을 누르세요")
        configure(search: filterField, placeholder: "이 폴더에서 이름 거르기")
        configure(search: searchField, placeholder: "찾을 말")
        pathControl.pane = self
        pathControl.isEditable = false
        pathControl.focusRingType = .none
        pathControl.setAccessibilityLabel("현재 폴더 경로")
        pathControl.target = self
        pathControl.action = #selector(openPathComponent)
        pathControl.setDraggingSourceOperationMask([], forLocal: true)
        pathControl.registerForDraggedTypes(DragReader.types)
        root.pin(listLayout())
        (emptyMessage.font, emptyMessage.textColor, emptyMessage.alignment) = (Studio.nameFont, Studio.muted, .center)
        emptyMessage.translatesAutoresizingMaskIntoConstraints = false
        emptyMessage.lineBreakMode = .byTruncatingTail
        root.addSubview(emptyMessage)
        NSLayoutConstraint.activate([
            emptyMessage.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 6),
            emptyMessage.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -6),
            emptyMessage.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        return root
    }

    private func configureCompletions() {
        let completion = NSTableColumn(identifier: .init("completion"))
        completion.resizingMask = .autoresizingMask
        completions.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        completions.addTableColumn(completion)
        completions.headerView = nil
        completions.rowHeight = 24
        completions.dataSource = self
        completions.delegate = self
        completions.target = self
        completions.action = #selector(commitCompletion)
        // A click must not take the keyboard from the address: leaving it closes this list.
        completions.refusesFirstResponder = true
        completions.backgroundColor = Studio.card
        completionScroll.documentView = completions
        completionScroll.borderType = .lineBorder
        completionScroll.isHidden = true
    }

    /// The list and the grid lie on top of each other; one of them shows.
    private func configureLists() {
        table.configure(pane: self)
        (scroll.pane, gridScroll.pane) = (self, self)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = Studio.card
        grid.configure(pane: self)
        gridScroll.documentView = grid
        gridScroll.hasVerticalScroller = true
        gridScroll.autohidesScrollers = true
        gridScroll.isHidden = !isGrid
        scroll.isHidden = isGrid
    }

    private func listLayout() -> NSView {
        pathField.isHidden = true
        heading.lineBreakMode = .byTruncatingMiddle
        status.font = Studio.metaFont
        status.lineBreakMode = .byTruncatingMiddle
        status.maximumNumberOfLines = 1
        for field in [heading, pathControl, pathField, filterField, searchField] as [NSView] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        pathControl.setContentHuggingPriority(.init(1), for: .horizontal)
        create.target = browser
        create.toolTip = "새 폴더 (Command-Shift-N)"
        empty.target = browser
        empty.toolTip = "휴지통 비우기 (Command-Shift-Delete)"
        let title = WindowTitleArea(Studio.row([heading, count, NSView(), create, empty], spacing: 10, inset: 8))
        let lists = NSView()
        lists.pin(scroll)
        lists.pin(gridScroll)
        return Studio.column([title.size(height: 44), pathField.size(height: 32), completionScroll,
                              searchBar.size(height: 30), macBar.size(height: 26), lists, status], spacing: 6, inset: 12)
    }

    private func configure(field: NSTextField, placeholder: String) {
        let cell = StudioFieldCell(textCell: "")
        cell.isEditable = true
        cell.usesSingleLineMode = true
        cell.lineBreakMode = .byTruncatingMiddle
        cell.placeholderString = placeholder
        field.cell = cell
        field.font = Studio.pathFont
        field.textColor = Studio.ink
        field.focusRingType = .none
        field.delegate = self
        field.target = self
        field.action = #selector(commitPath)
    }

    private func configure(search field: NSSearchField, placeholder: String) {
        field.placeholderString = placeholder
        field.font = Studio.metaFont
        field.focusRingType = .none
        field.sendsSearchStringImmediately = true
        field.delegate = self
        field.isHidden = true
    }
}
