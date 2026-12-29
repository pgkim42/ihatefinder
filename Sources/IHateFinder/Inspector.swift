import AppKit
import IHateFinderCore
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// What a file's own metadata adds beyond the listing row. Read off the main thread.
private struct InspectorDetails: Sendable {
    var tags: [String] = []
    var dimensions: String?
    var colorSpace: String?
    var itemCount: String?
    var thumbnail: CGImage?
}

private enum InspectorLoader {
    /// With `reads` off, only looks at what the system knows without opening the file.
    static func details(_ url: URL, isDirectory: Bool, reads: Bool) async -> InspectorDetails {
        var details = InspectorDetails()
        let values = try? url.resourceValues(forKeys: [.tagNamesKey, .contentTypeKey])
        details.tags = values?.tagNames ?? []
        if isDirectory, reads {
            do {
                details.itemCount = "\(try FileManager.default.contentsOfDirectory(atPath: url.path).count)개"
            } catch let error as CocoaError where error.code == .fileReadNoPermission {
                details.itemCount = "권한 확인 후 새로고침하세요"
            } catch {
                details.itemCount = "읽지 못했습니다. 새로고침하세요"
            }
        } else if reads, values?.contentType?.conforms(to: .image) == true,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            if let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int {
                details.dimensions = "\(width) × \(height)"
            }
            details.colorSpace = properties[kCGImagePropertyProfileName] as? String
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 512]
            details.thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        return details
    }

}

/// The right column of the window: a preview and the details of whatever is selected.
@MainActor
final class FileInspector: NSView {
    static let width: CGFloat = 294
    private static let previewHeight: CGFloat = 180

    private let onClose: () -> Void
    let previewImage = NSImageView()
    let nameLabel = FileInspector.text(.systemFont(ofSize: 18, weight: .semibold), Studio.ink, lines: 4)
    private let kindLabel = FileInspector.text(Studio.metaFont, Studio.muted, lines: 2)
    private let infoBox = NSStackView()
    private let rowsStack = NSStackView()
    private let tagsBox = NSStackView()
    private let chipsRow = NSStackView()
    private var current: [FileEntry] = []
    private var listingRevision: Int?
    private var readAgain = false
    private(set) var work: Task<Void, Never>?
    private var request: QLThumbnailGenerator.Request?
    private var generation = 0

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 560))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        previewImage.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        build()
        showNothing()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        Studio.card.setFill()
        bounds.fill()
        Studio.hairline.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }

    /// Shows the selection without discarding an unchanged preview.
    func update(_ entries: [FileEntry], revision: Int? = nil) {
        // A new listing can have the same folder metadata. Focus and progress updates need no disk read.
        let folder = entries.count == 1 && entries[0].isDirectory
        guard entries != current || (folder && (revision == nil || revision != listingRevision)) else { return }
        listingRevision = revision
        // A changing date does not make this a different folder. Finish the read and use the latest listing for the next one.
        let sameFolder = folder && current.count == 1 && current[0].isDirectory && current[0].url == entries[0].url
        if !sameFolder {
            work?.cancel()
            work = nil
        }
        current = entries
        generation += 1
        if let request { QLThumbnailGenerator.shared.cancel(request) }
        request = nil
        switch entries.count {
        case 0: showNothing()
        case 1: showOne(entries[0])
        default: showMany(entries)
        }
    }

    // MARK: Layout

    /// Text that goes on in the next line instead of over the edge of the panel.
    private static func text(_ font: NSFont, _ color: NSColor, lines: Int) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        (label.font, label.textColor, label.isSelectable) = (font, color, false)
        (label.lineBreakMode, label.maximumNumberOfLines, label.preferredMaxLayoutWidth) = (.byCharWrapping, lines, width - 40)
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func previewWell() -> NSView {
        previewImage.imageScaling = .scaleProportionallyUpOrDown
        previewImage.wantsLayer = true
        previewImage.layer?.cornerRadius = 12
        previewImage.layer?.masksToBounds = true
        previewImage.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        let well = StudioCanvas(Studio.well, radius: 12).size(height: Self.previewHeight)
        well.pin(previewImage)
        return well
    }

    private func build() {
        let title = Studio.label("미리보기", font: .systemFont(ofSize: 14, weight: .semibold), color: Studio.ink)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let close = StudioButton("닫기", symbol: "xmark", action: #selector(closeTapped))
        close.target = self
        let header = Studio.row([title, NSView(), close])

        let well = previewWell()

        let heading = Studio.column([nameLabel, kindLabel], spacing: 4)

        let infoTitle = Studio.label("파일 정보", font: .systemFont(ofSize: 13, weight: .semibold), color: Studio.ink)
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 10
        infoBox.orientation = .vertical
        infoBox.alignment = .leading
        infoBox.spacing = 12
        infoBox.setViews([StudioCanvas(Studio.hairline).size(height: 1), infoTitle, rowsStack], in: .top)
        constrainWidth(of: infoBox)

        let tagsTitle = Studio.label("태그", font: .systemFont(ofSize: 13, weight: .semibold), color: Studio.ink)
        chipsRow.spacing = 6
        tagsBox.orientation = .vertical
        tagsBox.alignment = .leading
        tagsBox.spacing = 10
        tagsBox.setViews([StudioCanvas(Studio.hairline).size(height: 1), tagsTitle, chipsRow], in: .top)
        constrainWidth(of: tagsBox)

        let stack = Studio.column([header, well, heading, infoBox, tagsBox], spacing: 16, inset: 20)
        stack.setCustomSpacing(18, after: header)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
        ])
    }

    private func constrainWidth(of box: NSStackView) {
        for view in box.arrangedSubviews {
            view.trailingAnchor.constraint(equalTo: box.trailingAnchor).isActive = true
        }
    }

    @objc private func closeTapped() { onClose() }

    // MARK: Content

    private func showNothing() {
        show(symbol: "doc.text.magnifyingglass")
        (nameLabel.stringValue, nameLabel.toolTip) = ("선택한 항목 없음", nil)
        kindLabel.stringValue = "항목을 고르면 미리보기가 나타납니다."
        setRows([], tags: [])
    }

    private func showMany(_ entries: [FileEntry]) {
        let folders = entries.filter(\.isDirectory).count
        let files = entries.count - folders
        let size = entries.fileBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
        show(symbol: "square.stack")
        (nameLabel.stringValue, nameLabel.toolTip) = ("\(entries.count)개 항목 선택", nil)
        kindLabel.stringValue = [files > 0 ? "파일 \(files)개" : nil, folders > 0 ? "폴더 \(folders)개" : nil].compactMap { $0 }.joined(separator: ", ")
        let sizeLabel = folders > 0 ? "파일 크기 합계" : "전체 크기"
        setRows([(sizeLabel, size)], tags: [])
    }

    private func showOne(_ entry: FileEntry) {
        show(symbol: entry.isDirectory ? "folder" : "doc")
        (nameLabel.stringValue, nameLabel.toolTip) = (entry.title, entry.name)
        kindLabel.stringValue = entry.kind
        setRows(baseRows(entry, details: nil), tags: [])
        if work != nil {
            readAgain = true
            return
        }
        work = Task { [weak self] in
            while !Task.isCancelled, let item = self?.current.first {
                self?.readAgain = false
                // Looking at an item that is only in iCloud must not download it.
                let reads = item.cloud?.isAway != true
                let loaded = await InspectorLoader.details(item.url, isDirectory: item.isDirectory, reads: reads)
                guard !Task.isCancelled, let self else { return }
                if readAgain { continue }
                work = nil
                setRows(baseRows(item, details: loaded), tags: loaded.tags)
                if let image = loaded.thumbnail {
                    show(image: NSImage(cgImage: image, size: .zero))
                } else if reads, !item.isDirectory {
                    requestPreview(item.url)
                }
                return
            }
        }
    }

    private func requestPreview(_ url: URL) {
        let size = CGSize(width: Self.width - 40, height: Self.previewHeight)
        let next = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: window?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        request = next
        let ticket = generation
        QLThumbnailGenerator.shared.generateBestRepresentation(for: next) { [weak self] result, _ in
            let image = result?.nsImage
            DispatchQueue.main.async {
                guard let self, self.generation == ticket else { return }
                self.request = nil
                if let image { self.show(image: image) }
            }
        }
    }

    private func baseRows(_ entry: FileEntry, details: InspectorDetails?) -> [(String, String)] {
        var rows: [(String, String?)] = [("크기", entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")]
        rows.append(("iCloud", entry.cloud?.isAway == true ? "내려받지 않음" : nil))
        if entry.isDirectory, entry.cloud?.isAway != true {
            rows.append(("항목 수", details?.itemCount ?? "확인하는 중…"))
        }
        rows.append(("해상도", details?.dimensions))
        rows.append(("색상 공간", details?.colorSpace))
        rows.append(("수정한 날짜", Studio.modifiedDate(entry.modified)))
        rows.append(("위치", entry.url.deletingLastPathComponent().lastPathComponent))
        return rows.compactMap { label, value in value.map { (label, $0) } }
    }

    private func show(symbol: String) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        previewImage.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 48, weight: .light)
        previewImage.imageScaling = .scaleNone
        previewImage.contentTintColor = Studio.muted
        previewImage.image = image
    }

    private func show(image: NSImage) {
        previewImage.imageScaling = .scaleProportionallyUpOrDown
        previewImage.contentTintColor = nil
        previewImage.image = image
    }

    private func setRows(_ rows: [(String, String)], tags: [String]) {
        for view in rowsStack.arrangedSubviews { view.removeFromSuperview() }
        for (label, value) in rows {
            let key = Studio.label(label)
            key.setContentHuggingPriority(.required, for: .horizontal)
            let text = Studio.label(value, font: Studio.metaFont, color: Studio.ink)
            text.alignment = .right
            text.lineBreakMode = .byTruncatingMiddle
            text.setContentHuggingPriority(.defaultLow, for: .horizontal)
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let row = Studio.row([key, NSView(), text])
            rowsStack.addArrangedSubview(row)
            row.trailingAnchor.constraint(equalTo: rowsStack.trailingAnchor).isActive = true
        }
        infoBox.isHidden = rows.isEmpty
        for view in chipsRow.arrangedSubviews { view.removeFromSuperview() }
        for tag in tags.prefix(4) { chipsRow.addArrangedSubview(chip(tag)) }
        if tags.count > 4 { chipsRow.addArrangedSubview(chip("+\(tags.count - 4)")) }
        tagsBox.isHidden = tags.isEmpty
    }

    private func chip(_ text: String) -> NSView {
        let label = Studio.label(text, font: .systemFont(ofSize: 12, weight: .medium), color: Studio.ink)
        label.lineBreakMode = .byTruncatingTail
        let chip = StudioCanvas(Studio.selection, radius: 11)
        chip.pin(Studio.row([label], inset: 9))
        chip.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return chip
    }
}
