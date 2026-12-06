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
    private var cutCount: Int?

    init(_ pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    @discardableResult
    func write(_ urls: [URL], cut: Bool) -> Bool {
        guard !urls.isEmpty, urls.allSatisfy(Self.isLocal) else { return false }
        pasteboard.clearContents()
        let written = pasteboard.writeObjects(urls.map { $0.standardizedFileURL as NSURL })
        cutCount = written && cut ? pasteboard.changeCount : nil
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
        return Contents(urls: files.map(\.standardizedFileURL), isCut: cutCount == count, changeCount: count)
    }

    func isCut(_ url: URL) -> Bool {
        cutCount == pasteboard.changeCount && read()?.urls.contains(url.standardizedFileURL) == true
    }

    /// Escape keeps the files as a copy and drops only the intent to move them.
    func cancelCut() -> Bool {
        guard cutCount == pasteboard.changeCount else { return false }
        cutCount = nil
        NotificationCenter.default.post(name: Self.changed, object: self)
        return true
    }

    /// Drops moved sources from the cut it was pasted from; a newer clipboard is left alone.
    func consume(_ moved: [URL], from contents: Contents) {
        guard contents.isCut, cutCount == contents.changeCount, pasteboard.changeCount == contents.changeCount else { return }
        let remaining = contents.urls.filter { !moved.map(\.standardizedFileURL).contains($0) }
        guard remaining.count != contents.urls.count else { return }
        if remaining.isEmpty {
            pasteboard.clearContents()
            cutCount = nil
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
