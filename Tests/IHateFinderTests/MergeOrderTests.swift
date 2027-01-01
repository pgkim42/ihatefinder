import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

@MainActor
final class MergeOrderTests: BrowserTestCase {
    private let redundantFileReached = XCTestExpectation(description: "first merge is about to retire its identical copy")
    private let resumeMerge = DispatchGroup()
    private let contents = ["common.txt": "both folders", "left.txt": "from the left", "right.txt": "from the right"]

    override var trash: @Sendable (URL) throws -> URL {
        let (reached, resume, putInBin) = (redundantFileReached, resumeMerge, binTrash(bin))
        return { item in
            if item.lastPathComponent == "common.txt" {
                reached.fulfill()
                guard resume.wait(timeout: .now() + 15) == .success else { throw Problem("test did not release the merge") }
            }
            return try putInBin(item)
        }
    }

    func testLeftToRightMergeMakesSameTabReverseWait() async throws {
        try await exerciseMerge(leftFirst: true, acrossTabs: false)
    }

    func testRightToLeftMergeMakesSameTabReverseWait() async throws {
        try await exerciseMerge(leftFirst: false, acrossTabs: false)
    }

    func testLeftToRightMergeRefusesCrossTabReverse() async throws {
        try await exerciseMerge(leftFirst: true, acrossTabs: true)
    }

    func testRightToLeftMergeRefusesCrossTabReverse() async throws {
        try await exerciseMerge(leftFirst: false, acrossTabs: true)
    }

    private func exerciseMerge(leftFirst: Bool, acrossTabs: Bool) async throws {
        try seedMerge()
        let firstParent: URL = leftFirst ? left : right
        let reverseParent: URL = leftFirst ? right : left
        let (first, reverse) = (firstParent.appendingPathComponent("box"), reverseParent.appendingPathComponent("box"))
        let tab: BrowserWindowController = acrossTabs ? anotherTab() : browser
        defer { if acrossTabs { tab.window?.close() } }
        let merged = expectation(description: "first transfer finishes")
        let movedBack = acrossTabs ? nil : expectation(description: "queued reverse transfer finishes")

        await whileMerging(first, into: reverse, finished: merged) {
            if let movedBack {
                tab.transfer([reverse], to: first.deletingLastPathComponent(), move: true) { outcomes in
                    XCTAssertNil(report(outcomes))
                    XCTAssertEqual(outcomes.map { $0.destination?.path }, [first.path])
                    movedBack.fulfill()
                }
                XCTAssertEqual(tab.operations.count, 2)
                XCTAssertEqual(tab.operations.last?.status, "대기 중")
            } else {
                await assertReverseRefused(in: tab, from: reverse, backTo: first)
            }
            await renameIndependently(in: tab)
            if movedBack != nil { XCTAssertEqual(tab.operations.last?.status, "대기 중") }
        }
        await fulfillment(of: [merged] + [movedBack].compactMap { $0 }, timeout: 5)
        assertSurvivor(acrossTabs ? reverse : first, without: acrossTabs ? first : reverse)
    }

    private func seedMerge() throws {
        try file("left/box/common.txt", try XCTUnwrap(contents["common.txt"]))
        try file("right/box/common.txt", try XCTUnwrap(contents["common.txt"]))
        try file("left/box/left.txt", try XCTUnwrap(contents["left.txt"]))
        try file("right/box/right.txt", try XCTUnwrap(contents["right.txt"]))
        try file("independent/note.txt", "unrelated")
    }

    private func anotherTab() -> BrowserWindowController {
        let tab = BrowserWindowController(clipboard: browser.clipboard, store: nil, ops: browser.left.session.ops,
                                          workspace: browser.workspace, shared: browser.shared)
        tab.decideConflict = { _, _ in
            XCTFail("a refused operation must not ask about conflicts")
            return nil
        }
        return tab
    }

    private func whileMerging(_ source: URL, into target: URL, finished: XCTestExpectation, _ overlap: () async -> Void) async {
        browser.decideConflict = { item, existing in
            XCTAssertEqual(item.path, source.path)
            XCTAssertEqual(existing.path, target.path)
            return .merge
        }
        resumeMerge.enter()
        defer { resumeMerge.leave() }
        browser.transfer([source], to: target.deletingLastPathComponent(), move: true) { outcomes in
            XCTAssertNil(report(outcomes))
            XCTAssertEqual(outcomes.first { $0.source.path == source.path }?.destination?.path, target.path)
            finished.fulfill()
        }
        await fulfillment(of: [redundantFileReached], timeout: 5)
        await overlap()
    }

    private func assertReverseRefused(in tab: BrowserWindowController, from source: URL, backTo target: URL) async {
        let shown = expectation(forNotification: NSWindow.willBeginSheetNotification, object: tab.window)
        tab.transfer([source], to: target.deletingLastPathComponent(), move: true) { _ in
            XCTFail("a refused reverse transfer must not complete work")
        }
        XCTAssertFalse(tab.busy)
        await fulfillment(of: [shown], timeout: 5)
        await drainMainQueue()
        guard let window = tab.window, let sheet = window.attachedSheet else { return XCTFail("no refusal was shown") }
        let labels = sheet.contentView?.all(NSTextField.self).map(\.stringValue) ?? []
        XCTAssertTrue(labels.contains { $0.contains("진행 중인 작업") }, "the refusal should say the folder is in use")
        window.endSheet(sheet)
    }

    private func renameIndependently(in tab: BrowserWindowController) async {
        let folder = root.appendingPathComponent("independent")
        let renamed = folder.appendingPathComponent("renamed.txt")
        let finished = expectation(description: "independent rename finishes before the merge resumes")
        tab.rename(folder.appendingPathComponent("note.txt"), to: renamed.lastPathComponent) { outcomes in
            XCTAssertNil(report(outcomes))
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(names(folder), [renamed.lastPathComponent])
        XCTAssertEqual(try String(contentsOf: renamed, encoding: .utf8), "unrelated")
    }

    private func assertSurvivor(_ survivor: URL, without removed: URL) {
        XCTAssertFalse(fm.fileExists(atPath: removed.path))
        XCTAssertEqual(names(survivor), contents.keys.sorted())
        for (name, bytes) in contents {
            XCTAssertEqual(try String(contentsOf: survivor.appendingPathComponent(name), encoding: .utf8), bytes)
        }
    }
}
