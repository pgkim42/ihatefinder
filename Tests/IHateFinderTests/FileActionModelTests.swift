import AppKit
import XCTest
import IHateFinderCore
import SafetySupport
@testable import IHateFinder

/// A flat file tree with one folder per tab. History stores values, not the app's undo steps.
private struct FileModel {
    enum Reply: String, Codable, Equatable { case skip, cancel, replace }
    enum Action: Codable, Equatable {
        case cut([String]), switchTab, paste(Reply, newCut: [String] = []), undo, redo, trash(String), restore(String)
    }

    static let initialFiles = ["left/photo": "photo", "left/doc": "existing", "other/doc": "incoming", "other/note": "note"]
    var files: [String: String]
    var folder = "left"
    var board: [String] = []
    var cutting = false
    var past: [[String: String]] = []
    var future: [[String: String]] = []
    var results: [String] = []

    mutating func apply(_ action: Action) {
        let before = files
        results = []
        switch action {
        case .cut(let paths):
            board = paths
            cutting = true
        case .switchTab: folder = folder == "left" ? "right" : "left"
        case let .paste(reply, newCut):
            paste(reply)
            if !newCut.isEmpty { board = newCut; cutting = true }
        case .undo:
            future.append(before)
            files = past.removeLast()
            return
        case .redo:
            past.append(before)
            files = future.removeLast()
            return
        case .trash(let name): files["bin/" + name] = files.removeValue(forKey: folder + "/" + name)
        case .restore(let name): files[folder + "/" + name] = files.removeValue(forKey: "bin/" + name)
        }
        if files != before {
            past.append(before)
            future.removeAll()
        }
    }

    private mutating func paste(_ reply: Reply) {
        var retry: [String] = []
        var here: [String] = []
        var cancelled = false
        for path in board {
            let name = (path as NSString).lastPathComponent
            let target = folder + "/" + name
            if cancelled {
                retry.append(path)
                results.append("미처리")
            } else if target == path {
                here.append(path)
                results.append("완료")
            } else if files[target] != nil && reply != .replace {
                cancelled = reply == .cancel
                retry.append(path)
                results.append(cancelled ? "취소" : "건너뜀")
            } else {
                if let old = files[target] { files["bin/" + name] = old }
                files[target] = files.removeValue(forKey: path)
                results.append("완료")
            }
        }
        board = retry.isEmpty ? here : retry
        cutting = !retry.isEmpty
    }
}

private enum FileActionScript: CaseIterable {
    case retrySkipped, cancelPending, replaceInPlace, newCut, trashHistory

    var actions: [FileModel.Action] {
        switch self {
        case .retrySkipped:
            [.cut(["left/photo", "other/doc"]), .paste(.skip), .switchTab, .paste(.skip), .switchTab, .undo, .redo]
        case .cancelPending:
            [.cut(["other/note", "other/doc", "left/photo"]), .paste(.cancel), .switchTab, .paste(.skip), .undo, .undo, .redo]
        case .replaceInPlace:
            [.cut(["other/doc", "left/photo"]), .paste(.replace), .undo, .redo]
        case .newCut:
            [.cut(["other/note"]), .paste(.skip, newCut: ["left/photo"]), .switchTab, .paste(.skip), .undo]
        case .trashHistory:
            [.trash("photo"), .switchTab, .undo, .redo, .switchTab, .restore("photo"), .undo, .redo, .undo, .trash("doc")]
        }
    }
}

private struct FileActionInput: Codable {
    let files: [String: String]
    let actions: [FileModel.Action]

    // Check the complete sequence as well as the paths: undo and redo require valid history.
    var isSupported: Bool {
        files == FileModel.initialFiles && FileActionScript.allCases.contains { $0.actions == actions }
    }
}

@MainActor
final class FileActionModelTests: BrowserTestCase {
    private static let suite = "actions"

    override var trash: @Sendable (URL) throws -> URL {
        let bin: URL = bin
        return { item in
            let to = bin.appendingPathComponent(item.lastPathComponent)
            try FileManager.default.moveItem(at: item, to: to)
            return to
        }
    }

    func testRetryMovesOnlyTheSkippedDocument() async throws {
        try await play(.retrySkipped)
    }

    func testCancellationRetainsPendingItemsButNotCompletedOnes() async throws {
        try await play(.cancelPending)
    }

    func testInPlaceRemainderBecomesACopyAfterReplacement() async throws {
        try await play(.replaceInPlace)
    }

    func testEarlierPasteLeavesTheNewCutAlone() async throws {
        try await play(.newCut)
    }

    func testTrashRestoreAndHistoryAcrossTabs() async throws {
        try await play(.trashHistory)
    }

    func testReplayFileActions() async throws {
        guard let input = try SafetyRun.load(FileActionInput.self, suite: Self.suite) else {
            throw XCTSkip("No file action replay requested")
        }
        guard input.isSupported else {
            return XCTFail("Unsupported file action replay fixture or sequence")
        }
        try await play(input, replaying: true)
    }

    private func play(_ script: FileActionScript) async throws {
        try await play(FileActionInput(files: FileModel.initialFiles, actions: script.actions))
    }

    private func play(_ input: FileActionInput, replaying: Bool = false) async throws {
        var model = FileModel(files: input.files)
        for (path, content) in input.files { try file(path, content) }
        await reload()
        let first = try XCTUnwrap(browser)
        let workspace = Workspace(left: PaneState(path: right.path), right: PaneState(path: left.path), dual: false)
        let second = BrowserWindowController(clipboard: first.clipboard, store: nil, ops: first.left.session.ops, workspace: workspace, shared: first.shared)
        _ = (second.left.view, second.right.view)
        await loaded(second.left)
        await loaded(second.right)
        defer { browser = first; second.window?.close() }
        var recordedFailure = false
        for (index, action) in input.actions.enumerated() {
            model.apply(action)
            await perform(action, otherTab: browser === first ? second : first)
            try compare(model, step: "Action \(index)") { failure in
                guard !replaying, !recordedFailure else { return }
                recordedFailure = true
                do {
                    _ = try SafetyRun.save(suite: Self.suite, seed: 0, input: input, failure: failure)
                } catch {
                    XCTFail("Could not record file action replay: \(error)")
                }
            }
        }
    }

    private func perform(_ action: FileModel.Action, otherTab: BrowserWindowController) async {
        switch action {
        case .cut(let paths): cut(paths)
        case let .paste(reply, newCut):
            browser.decideConflict = { _, _ in
                switch reply {
                case .cancel: nil
                case .skip: .skip
                case .replace: .replace
                }
            }
            await settle { [self] in
                browser.paste(nil)
                if !newCut.isEmpty { cut(newCut) }
            }
            _ = dismissAlert()
        case .undo: await settle { self.browser.undoFileOperation() }
        case .redo: await settle { self.browser.redoFileOperation() }
        case .trash(let name):
            await reload()
            select(name)
            await settle { self.browser.trash() }
        case .restore(let name):
            let previous = browser.focused.session.url
            await open(bin, until: { self.browser.focused.rows.contains { $0.name == name } })
            select(name)
            await settle { self.browser.putBack() }
            await open(previous)
        case .switchTab: browser = otherTab
        }
    }

    private func cut(_ paths: [String]) {
        XCTAssertTrue(browser.clipboard.write(paths.map { root.appendingPathComponent($0) }, cut: true))
    }

    private func readFiles() throws -> [String: String] {
        var files: [String: String] = [:]
        for name in ["left", "right", "other", "bin"] {
            let directory = root.appendingPathComponent(name)
            for item in try fm.contentsOfDirectory(atPath: directory.path) {
                files[name + "/" + item] = try String(contentsOf: directory.appendingPathComponent(item), encoding: .utf8)
            }
        }
        return files
    }

    private func compare(_ model: FileModel, step: String, onMismatch: (SafetyFailure) -> Void) throws {
        func check<Value: Equatable>(_ field: String, _ actual: Value, _ expected: Value, line: UInt = #line) {
            let rule = "\(step): \(field)"
            if actual != expected {
                onMismatch(SafetyFailure(rule: rule, expected: String(reflecting: expected), actual: String(reflecting: actual)))
            }
            XCTAssertEqual(actual, expected, rule, line: line)
        }

        do {
            try check("files", readFiles(), model.files)
        } catch {
            onMismatch(SafetyFailure(rule: "\(step): files", expected: String(reflecting: model.files), actual: String(reflecting: error)))
            throw error
        }
        func relative(_ url: URL) -> String {
            let prefix = root.path + "/"
            return url.path.hasPrefix(prefix) ? String(url.path.dropFirst(prefix.count)) : url.path
        }
        check("focused folder", relative(browser.focused.session.url), model.folder)
        let board = browser.clipboard.read()
        check("clipboard paths", board?.urls.map(relative) ?? [], model.board)
        check("clipboard cut intent", board?.isCut ?? false, model.cutting)
        check("undo available", browser.undoTitle != nil, !model.past.isEmpty)
        check("redo available", browser.redoTitle != nil, !model.future.isEmpty)
        if !model.results.isEmpty { check("paste outcomes", browser.lastOutcomes.map(\.label), model.results) }
    }
}
