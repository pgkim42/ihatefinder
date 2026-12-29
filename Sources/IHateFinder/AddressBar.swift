import AppKit
import IHateFinderCore
import NetFS

/// Typing a place to go: suggestions, and what the text turns out to mean.
extension FilePaneController {
    /// The folder's subfolders that match, then folders visited lately. For the address of a server, those connected to before.
    func updateCompletions() {
        completionTicket += 1
        let (ticket, text, base, hidden) = (completionTicket, pathField.stringValue, session.url, session.includeHidden)
        let recent = settings.current.recentFolders
        setCandidates([])
        guard !text.isEmpty else { return }
        let servers = servers(like: text)
        guard servers.isEmpty else { return setCandidates(servers) }
        background({
            let near = (try? folderCompletions(text, base: base, includeHidden: hidden)) ?? []
            // A word alone may be the name of a folder somewhere else.
            let pattern = NamePattern(text.contains("/") || text == "~" ? "" : text)
            let known = Set(near.map(\.path) + [base.path])
            let far = pattern.isEmpty ? [] : recent.filter { !known.contains($0) && pattern.matches(($0 as NSString).lastPathComponent) }
            return (near, far.prefix(5).filter { FileOps().isFolder(URL(fileURLWithPath: $0)) }.map { URL(fileURLWithPath: $0, isDirectory: true) })
        }, then: { [weak self] (result: Result<([URL], [URL]), Error>) in
            guard let self, ticket == completionTicket, case let .success((near, far)) = result else { return }
            completionFolder = near.first?.deletingLastPathComponent()
            setCandidates(near + far)
        })
    }

    /// Someone who has not changed the address offered at first may want another one.
    private func servers(like text: String) -> [URL] {
        let known = settings.current.recentServers
        guard text.contains("://") else { return [] }
        let isOffered = known.contains(text)
        return known.filter { $0 != text && (isOffered || $0.lowercased().hasPrefix(text.lowercased())) }.compactMap { URL(string: $0) }
    }

    func dismissCompletions() {
        completionTicket += 1
        setCandidates([])
    }

    func setCandidates(_ urls: [URL]) {
        candidates = urls
        if completionFolder == nil { completionFolder = urls.first?.deletingLastPathComponent() }
        completions.reloadData()
        completionScroll.isHidden = urls.isEmpty
        completionHeight.constant = CGFloat(min(8, urls.count)) * (completions.rowHeight + completions.intercellSpacing.height) + 2
        completionHeight.isActive = true
        if !urls.isEmpty {
            view.layoutSubtreeIfNeeded()
            completions.sizeToFit()
        }
    }

    func acceptCompletion() -> Bool {
        let row = max(0, completions.selectedRow)
        guard candidates.indices.contains(row) else { return false }
        callOff()
        let candidate = candidates[row]
        pathField.stringValue = candidate.isFileURL ? candidate.path + "/" : candidate.absoluteString
        pathField.currentEditor()?.selectedRange = NSRange(location: pathField.stringValue.utf16.count, length: 0)
        dismissCompletions()
        return true
    }

    @objc func commitCompletion() {
        if acceptCompletion() { commitPath() }
    }

    func addressCommand(_ command: Selector) -> Bool {
        switch command {
        case #selector(moveDown(_:)), #selector(moveUp(_:)):
            guard !candidates.isEmpty else { updateCompletions(); return true }
            let row = max(0, min(candidates.count - 1, completions.selectedRow + (command == #selector(moveDown(_:)) ? 1 : -1)))
            completions.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            completions.scrollRowToVisible(row)
        case #selector(insertTab(_:)):
            if !acceptCompletion() { updateCompletions() }
        case #selector(insertNewline(_:)):
            if completions.selectedRow >= 0 { _ = acceptCompletion() }
            commitPath()
        case #selector(cancelOperation(_:)) where !candidates.isEmpty: dismissCompletions()
        case #selector(cancelOperation(_:)):
            // Nor does an address lead anywhere any more that a slow disk has not answered yet.
            callOff()
            pathField.stringValue = session.url.path
            view.window?.makeFirstResponder(list)
        default: return false
        }
        return true
    }

    func addressEnded() {
        DispatchQueue.main.async { [weak self] in
            guard let self, pathField.currentEditor() == nil else { return }
            pathField.isHidden = true
            dismissCompletions()
        }
    }

    /// Goes where the text leads. When it leads nowhere it stays, with the reason, to be put right.
    @objc func commitPath() {
        let (typed, base, asked) = (pathField.stringValue, session.url, ProcessInfo.processInfo.systemUptime)
        dismissCompletions()
        lookUp({ try Address(typed, base: base) }, then: { [weak self] result in
            guard let self else { return }
            // Who went on to something else meanwhile keeps the keyboard.
            let isWaiting = pathField.currentEditor() != nil
            switch result {
            case .success(let address):
                if isWaiting { view.window?.makeFirstResponder(list) }
                go(to: address)
            case .failure(let error) where isWaiting: hint.show(Problem(error).message, at: pathField)
            case .failure(let error): browser?.alert("‘\(typed)’에 가지 못했습니다.\n\(Problem(error).message)", since: asked)
            }
        })
    }

    private func go(to address: Address) {
        switch address {
        case .folder(let url): navigate(to: url)
        case .item(let url): show([url])
        case .terminal: browser?.launch(.terminal(session.url))
        case .server(let server): browser?.connect(to: server, in: self)
        }
    }
}

extension BrowserWindowController {
    /// Command-K: the address bar with the server of last time in it and the others below, or the beginning of an address.
    @objc func connectToServer() {
        focused.focusPath(shared.settings.current.recentServers.first ?? "smb://")
        focused.updateCompletions()
    }

    /// The system asks for a name and a password by itself. That can take long, and who has gone elsewhere by then finds the server in the sidebar.
    func connect(to server: URL, in pane: FilePaneController) {
        let (asked, arrive) = (ProcessInfo.processInfo.systemUptime, pane.setOut(isLong: true))
        footer.stringValue = "‘\(server.host ?? server.absoluteString)’에 연결하는 중…"
        mount(server) { [weak self, weak pane] result in
            guard let self, let pane else { return }
            if case .success = result {
                // A password belongs in the keychain.
                var address = URLComponents(url: server, resolvingAgainstBaseURL: false)
                address?.password = nil
                if let text = address?.string {
                    shared.settings.keep { $0.recentServers = Array(([text] + $0.recentServers.filter { $0 != text }).prefix(10)) }
                }
            }
            arrive {
                paneChanged(focused)
                switch result {
                case .success(let folder): pane.navigate(to: folder)
                case .failure(let problem) where !problem.message.isEmpty:
                    alert("‘\(server.host ?? "")’에 연결하지 못했습니다.\n\(problem.message)", since: asked)
                case .failure: break
                }
            }
        }
    }

    /// Reports where the server's folder is now, or an empty problem when someone cancelled.
    static func systemMount(_ server: URL, then done: @escaping @MainActor @Sendable (Result<URL, Problem>) -> Void) {
        var request: AsyncRequestID?
        let status = NetFSMountURLAsync(server as CFURL, nil, nil, nil, nil, nil, &request, .main) { status, _, points in
            let path = (points as? [String])?.first
            let result: Result<URL, Problem> = switch (status, path) {
            case (0, let path?), (EEXIST, let path?): .success(URL(fileURLWithPath: path, isDirectory: true))
            case (ECANCELED, _): .failure(Problem(""))
            default: .failure(Problem(status > 0 ? Problem.text(status) : "주소를 확인하십시오. (\(status))"))
            }
            MainActor.assumeIsolated { done(result) }
        }
        if status != 0 { DispatchQueue.main.async { done(.failure(Problem("주소를 확인하십시오. (\(status))"))) } }
    }
}

/// A word about what is wrong, right where it is.
@MainActor
final class Hint {
    private let popover = NSPopover()
    private let label = NSTextField(wrappingLabelWithString: "")

    init() {
        let content = NSViewController()
        content.view = NSView()
        label.preferredMaxLayoutWidth = 320
        // On first presentation AppKit would otherwise compress the wrapping label to its empty width.
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        content.view.pin(label, inset: 10)
        popover.contentViewController = content
        popover.behavior = .transient
        popover.animates = false
    }

    var text: String? { popover.isShown ? label.stringValue : nil }

    func show(_ text: String, at view: NSView) {
        guard view.window != nil else { return }
        NSSound.beep()
        label.stringValue = text
        popover.contentSize = popover.contentViewController?.view.fittingSize ?? popover.contentSize
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    func close() { popover.close() }
}
