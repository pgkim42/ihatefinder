import AppKit

/// File URLs on a pasteboard, plus this app's intent to move them. The intent lives exactly as long as the
/// pasteboard holds what the cut wrote, so any other copy, here or in another app, ends it.
@MainActor
final class FileClipboard {
    struct Contents: Equatable {
        let urls: [URL]
        let isCut: Bool
        fileprivate let changeCount: Int
    }

    static let changed = Notification.Name("IHateFinder.clipboardDidChange")
    private let pasteboard: NSPasteboard
    /// The paths a cut wrote, and the change count that says the pasteboard still holds them.
    private var cut: (changeCount: Int, paths: Set<String>)?
    /// The last change count seen holding files. Reading thousands of files on every selection change is slow.
    private var filesCount: Int?

    init(_ pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    @discardableResult
    func write(_ urls: [URL], cut: Bool) -> Bool {
        guard !urls.isEmpty, urls.allSatisfy(Self.isLocal) else { return false }
        pasteboard.clearContents()
        let written = pasteboard.writeObjects(urls.map { $0.standardizedFileURL as NSURL })
        self.cut = written && cut ? (pasteboard.changeCount, Set(urls.map(\.standardizedFileURL.path))) : nil
        NotificationCenter.default.post(name: Self.changed, object: self)
        return written
    }

    /// Plain text replaces any files and ends a cut.
    @discardableResult
    func write(text: String) -> Bool {
        pasteboard.clearContents()
        NotificationCenter.default.post(name: Self.changed, object: self)
        return pasteboard.setString(text, forType: .string)
    }

    /// Nil unless every item is a local file URL; text and web URLs never become file operations.
    func read() -> Contents? {
        let count = pasteboard.changeCount
        let urls = pasteboard.pasteboardItems?.map { $0.string(forType: .fileURL).flatMap(URL.init(string:)) } ?? []
        guard !urls.isEmpty, let files = urls as? [URL], files.allSatisfy(Self.isLocal) else { return nil }
        return Contents(urls: files.map(\.standardizedFileURL), isCut: cut?.changeCount == count, changeCount: count)
    }

    /// Whether `read` would return files. Only a yes is remembered: another app can still be writing after it clears the pasteboard.
    var hasFiles: Bool {
        let count = pasteboard.changeCount
        if filesCount != count, read() != nil { filesCount = count }
        return filesCount == count
    }

    private static let pictures: [NSPasteboard.PasteboardType] = [.png, .tiff]

    /// A picture without a file of its own, such as a screenshot.
    var hasPicture: Bool { !hasFiles && pasteboard.availableType(from: Self.pictures) != nil }

    /// The picture as a PNG file.
    var picture: Data? {
        guard hasPicture else { return nil }
        if let data = pasteboard.data(forType: .png) { return data }
        return pasteboard.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
    }

    func isCut(_ url: URL) -> Bool {
        cut?.changeCount == pasteboard.changeCount && cut?.paths.contains(url.standardizedFileURL.path) == true
    }

    /// Escape keeps the files as a copy and drops only the intent to move them.
    func cancelCut() -> Bool {
        guard cut?.changeCount == pasteboard.changeCount else { return false }
        cut = nil
        NotificationCenter.default.post(name: Self.changed, object: self)
        return true
    }

    /// Keeps the files as a copy when nothing was moved.
    func release(_ contents: Contents) {
        if contents.isCut, cut?.changeCount == contents.changeCount { _ = cancelCut() }
    }

    /// Drops moved sources from the cut it was pasted from; a newer clipboard is left alone.
    func consume(_ moved: [URL], from contents: Contents) {
        guard contents.isCut, cut?.changeCount == contents.changeCount, pasteboard.changeCount == contents.changeCount else { return }
        let gone = Set(moved.map(\.standardizedFileURL.path))
        let remaining = contents.urls.filter { !FileOperation.isInside($0, gone) }
        guard remaining.count != contents.urls.count else { return }
        if remaining.isEmpty {
            pasteboard.clearContents()
            cut = nil
            NotificationCenter.default.post(name: Self.changed, object: self)
        } else {
            write(remaining, cut: true)
        }
    }

    private static func isLocal(_ url: URL) -> Bool {
        url.isFileURL && url.path.hasPrefix("/") && url.query == nil && url.fragment == nil && url.user == nil
            && url.password == nil && url.port == nil && ["", "localhost", nil].contains(url.host?.lowercased())
    }
}
