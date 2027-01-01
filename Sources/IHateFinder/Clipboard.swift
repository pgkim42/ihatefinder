import AppKit
import IHateFinderCore

/// File URLs on a pasteboard, plus this app's intent to move them. The intent lives exactly as long as the
/// pasteboard holds what the cut wrote, so any other copy, here or in another app, ends it.
@MainActor
final class FileClipboard {
    struct Contents: Equatable {
        let urls: [URL]
        let cut: [Mark]
        var isCut: Bool { !cut.isEmpty }
        fileprivate let changeCount: Int
    }

    static let changed = Notification.Name("IHateFinder.clipboardDidChange")
    private let pasteboard: NSPasteboard
    /// The original items by path, and the change count that says the pasteboard still holds them.
    private var cut: (changeCount: Int, items: [String: Mark])?
    /// The last change count seen holding files. Reading thousands of files on every selection change is slow.
    private var filesCount: Int?

    init(_ pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    @discardableResult
    func write(_ urls: [URL], cut: Bool) -> Bool {
        guard !urls.isEmpty, urls.allSatisfy(\.isLocalFile) else { return false }
        let files = urls.map(\.standardizedFileURL)
        return write(files, keeping: cut ? files.map(Mark.init) : [])
    }

    private func write(_ urls: [URL], keeping items: [Mark]) -> Bool {
        pasteboard.clearContents()
        let written = pasteboard.writeObjects(urls.map { $0 as NSURL })
        let originals = Dictionary(items.map { ($0.url.path, $0) }, uniquingKeysWith: { first, _ in first })
        cut = written && !items.isEmpty ? (pasteboard.changeCount, originals) : nil
        NotificationCenter.default.post(name: Self.changed, object: self)
        return written
    }

    /// Plain text replaces any files and ends a cut.
    @discardableResult
    func write(text: String) -> Bool {
        pasteboard.clearContents()
        cut = nil
        NotificationCenter.default.post(name: Self.changed, object: self)
        return pasteboard.setString(text, forType: .string)
    }

    /// Nil unless every item is a local file URL; text and web URLs never become file operations.
    func read() -> Contents? {
        let count = pasteboard.changeCount
        let urls = pasteboard.pasteboardItems?.map { $0.string(forType: .fileURL).flatMap(URL.init(string:)) } ?? []
        guard !urls.isEmpty, let files = urls as? [URL], files.allSatisfy(\.isLocalFile) else { return nil }
        let places = files.map(\.standardizedFileURL)
        guard let cut, cut.changeCount == count else {
            return Contents(urls: places, cut: [], changeCount: count)
        }
        let originals = places.compactMap { cut.items[$0.path] }
        guard originals.count == places.count else { return nil }
        return Contents(urls: places, cut: originals, changeCount: count)
    }

    /// Whether `read` would return files. Only a yes is remembered: another app can still be writing after it clears the pasteboard.
    var hasFiles: Bool {
        let count = pasteboard.changeCount
        if filesCount != count, read() != nil { filesCount = count }
        return filesCount == count
    }

    private static let pictures: [NSPasteboard.PasteboardType] = [.png, .tiff]

    /// A picture without a file of its own, such as a screenshot.
    private var imageItem: NSPasteboardItem? {
        guard let items = pasteboard.pasteboardItems, items.count == 1, let item = items.first,
              !item.types.contains(.fileURL), item.availableType(from: Self.pictures) != nil else { return nil }
        return item
    }

    var hasPicture: Bool { imageItem != nil }

    /// The picture as a PNG file.
    var picture: Data? {
        guard let item = imageItem else { return nil }
        if let data = item.data(forType: .png) { return data }
        return item.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
    }

    func isCut(_ url: URL) -> Bool {
        guard let cut, cut.changeCount == pasteboard.changeCount, let item = cut.items[url.standardizedFileURL.path] else { return false }
        return item == Mark(item.url)
    }

    /// Escape keeps the files as a copy and drops only the intent to move them.
    func cancelCut() -> Bool {
        guard cut?.changeCount == pasteboard.changeCount else { return false }
        cut = nil
        NotificationCenter.default.post(name: Self.changed, object: self)
        return true
    }

    /// Drops moved sources and explicitly excluded entries from the cut; a newer clipboard is left alone.
    func consume(_ moved: [URL], from contents: Contents, inPlace: [URL] = [], excluding: [URL] = []) {
        guard contents.isCut, cut?.changeCount == contents.changeCount, pasteboard.changeCount == contents.changeCount else { return }
        let gone = Set(moved.map(\.standardizedFileURL.path))
        let excluded = Set(excluding.map(\.standardizedFileURL.path))
        let unmoved = contents.cut.filter { !excluded.contains($0.url.path) && !FileOperation.isInside($0.url, gone) }
        // Items already here become a copy only when there is nothing else to retry.
        let here = Set(inPlace.map(\.standardizedFileURL.path))
        let retry = here.isEmpty ? unmoved : unmoved.filter { !FileOperation.isInside($0.url, here) }
        let remaining = retry.isEmpty ? unmoved : retry
        guard remaining.count != contents.cut.count else {
            if retry.isEmpty { _ = cancelCut() }
            return
        }
        if remaining.isEmpty {
            pasteboard.clearContents()
            cut = nil
            NotificationCenter.default.post(name: Self.changed, object: self)
        } else {
            // A retry must not adopt a replacement that caused the first move to fail.
            _ = write(remaining.map(\.url), keeping: retry)
        }
    }
}

extension URL {
    /// A URL received from another app must name the local file, not merely have the same path.
    var isLocalFile: Bool {
        guard isFileURL, path.hasPrefix("/"), query == nil, fragment == nil, user == nil, password == nil, port == nil,
              ["", "localhost", nil].contains(host(percentEncoded: true)?.lowercased()) else { return false }
        // Foundation leaves escaped separators and NUL in the file name, which would address a different, literal "%2F" or "%00" file.
        let decoded = path(percentEncoded: false)
        return decoded == path || decoded == path + "/"
    }
}
