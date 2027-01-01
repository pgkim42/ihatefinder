import AppKit
import XCTest
@testable import IHateFinder

@MainActor
final class ArchiveOrderTests: BrowserTestCase {
    override var initialFiles: [String] { ["left/project/item.txt", "right/item.txt"] }

    func testArchiveCannotReadInsideAnotherTabsPendingReplacement() async throws {
        try await competingRequests(archiveFirst: false)
    }

    func testReplacementCannotChangeAnotherTabsPendingArchive() async throws {
        try await competingRequests(archiveFirst: true)
    }

    private func competingRequests(archiveFirst: Bool) async throws {
        let tab = BrowserWindowController(clipboard: browser.clipboard, store: nil, ops: browser.left.session.ops,
                                          workspace: browser.workspace, shared: browser.shared)
        defer { tab.window?.close() }
        _ = (tab.left.view, tab.right.view)
        await loaded(tab.left)
        let source = try file("right/item.txt", "replacement")
        let project = left.appendingPathComponent("project", isDirectory: true)
        let target = project.appendingPathComponent("item.txt")
        let zip = left.appendingPathComponent("project.zip")
        let first = try XCTUnwrap(browser)
        let reader = archiveFirst ? first : tab
        let writer = archiveFirst ? tab : first
        writer.decideConflict = { _, _ in .replace }
        select("project", in: reader.left)
        let gate = hold()
        if archiveFirst {
            reader.compress()
            writer.transfer([source], to: project, move: false)
        } else {
            writer.transfer([source], to: project, move: false)
            reader.compress()
        }
        XCTAssertEqual(browser.operations.map(\.status), ["진행 중", "대기 중"])
        XCTAssertFalse(tab.busy, "The second tab must refuse the overlapping request")
        if let sheet = tab.window?.attachedSheet {
            tab.window?.endSheet(sheet)
        } else {
            XCTFail("Expected a conflict notice")
            if tab.busy { await look { !tab.busy } }
        }
        await finishAll(2) { gate.signal() }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), archiveFirst ? "x" : "replacement")
        XCTAssertEqual(fm.fileExists(atPath: zip.path), archiveFirst)
        if archiveFirst { try checkArchive(zip, content: "x") }
    }

    func testSameTabArchivesTheFinishedReplacement() async throws {
        try await queuedRequests(archiveFirst: false)
    }

    func testSameTabFinishesTheArchiveBeforeReplacingItsContents() async throws {
        try await queuedRequests(archiveFirst: true)
    }

    private func queuedRequests(archiveFirst: Bool) async throws {
        let source = try file("right/item.txt", "replacement")
        let project = left.appendingPathComponent("project")
        browser.decideConflict = { _, _ in .replace }
        select("project")
        let gate = hold()
        if archiveFirst { browser.compress() }
        browser.transfer([source], to: project, move: false)
        if !archiveFirst { browser.compress() }
        XCTAssertEqual(browser.operations.map(\.status), ["진행 중", "대기 중", "대기 중"])
        await finishAll(3) { gate.signal() }
        XCTAssertEqual(try String(contentsOf: project.appendingPathComponent("item.txt"), encoding: .utf8), "replacement")
        try checkArchive(left.appendingPathComponent("project.zip"), content: archiveFirst ? "x" : "replacement")
    }

    private func checkArchive(_ zip: URL, content: String) throws {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        tool.arguments = ["-p", zip.path, "project/item.txt"]
        let pipe = Pipe()
        tool.standardOutput = pipe
        try tool.run()
        let bytes = try pipe.fileHandleForReading.readToEnd()
        tool.waitUntilExit()
        XCTAssertEqual(tool.terminationStatus, 0)
        XCTAssertEqual(bytes, Data(content.utf8))
    }
}
