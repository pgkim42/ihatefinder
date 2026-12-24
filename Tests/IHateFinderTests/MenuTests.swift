import AppKit
import XCTest
import IHateFinderCore
@testable import IHateFinder

/// The menu bar, the menus under the pointer, and the keys.
@MainActor
final class MenuTests: BrowserTestCase {
    private typealias Browser = BrowserWindowController
    override var initialFiles: [String] { ["left/a.txt", "left/b.zip", "left/box/inner.txt"] }

    private func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
    private func titles(onItems: Bool = true) -> [String] { browser.listMenu(onItems: onItems).flatMap { $0 }.map(\.title) }

    func testEveryCommandOfTheMenuBarIsUnderstoodSomewhere() {
        let app = AppDelegate(clipboard: browser.clipboard, store: Store(UserDefaults()), ops: browser.left.session.ops)
        let answering: [NSObject] = [browser, browser.left.table, NSText(), app, NSApp] + [browser.window].compactMap { $0 }
        for item in items(AppDelegate.mainMenu(target: app)) where item.submenu == nil && !item.isSeparatorItem {
            XCTAssertTrue(answering.contains { $0.responds(to: item.action) }, item.title)
        }
    }

    func testNoKeyStandsForTwoCommands() {
        let app = AppDelegate(clipboard: browser.clipboard, store: Store(UserDefaults()), ops: browser.left.session.ops)
        let keyed = items(AppDelegate.mainMenu(target: app)).filter { !$0.keyEquivalent.isEmpty }
        let keys = keyed.map { "\($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent)" }
        XCTAssertEqual(keys.count, Set(keys).count, "two items of the menu bar share a key")
        for (index, binding) in KeyBinding.all.enumerated() {
            for other in KeyBinding.all.dropFirst(index + 1) where other.key == binding.key && other.modifiers == binding.modifiers {
                XCTAssertNotEqual(other.scope, binding.scope, "\(binding.action) and \(other.action)")
            }
        }
        // A key that both know has to do the same: which of them is asked first depends on the focus.
        for item in keyed {
            for binding in KeyBinding.all where binding.key == .character(item.keyEquivalent) && binding.modifiers == item.keyEquivalentModifierMask {
                XCTAssertEqual(binding.action, item.action, item.title)
            }
        }
    }

    func testDigitsStandForTabs() {
        XCTAssertEqual([18, 19, 20, 21, 23, 22, 26, 28, 25].map { KeyBinding.tabNumber(code: $0, flags: .command) }, Array(1...9))
        XCTAssertEqual(KeyBinding.tabNumber(code: 18, flags: .control), 1)
        XCTAssertNil(KeyBinding.tabNumber(code: 18, flags: [.control, .shift]), "with Shift they choose how the folder looks")
        XCTAssertNil(KeyBinding.tabNumber(code: 18, flags: []))
        XCTAssertNil(KeyBinding.tabNumber(code: 29, flags: .command))
    }

    func testMenusOfferWhatFitsTheSelection() async throws {
        select("a.txt")
        XCTAssertFalse(titles().contains("새 탭에서 열기"))
        XCTAssertFalse(titles().contains("압축 풀기"))
        select("b.zip")
        XCTAssertTrue(titles().contains("압축 풀기"))
        select("box")
        XCTAssertTrue(Set(titles()).isSuperset(of: ["새 탭에서 열기", "새 창에서 열기", "‘box’에 붙여넣기", "즐겨찾기에 추가"]))
        XCTAssertFalse(titles().contains("반대쪽 창에서 열기"))
        browser.setDual(true)
        XCTAssertTrue(titles().contains("반대쪽 창에서 열기"))
        XCTAssertEqual(titles(onItems: false).prefix(4), ["보기", "정렬 기준", "새로 고침", "붙여넣기"])
        try file("bin/old.txt")
        await open(bin, until: { self.browser.left.rows.count == 1 })
        select("old.txt")
        XCTAssertTrue(titles().contains("원래 위치로 되돌리기"))
        XCTAssertFalse(titles().contains { $0.hasPrefix("이름 바꾸기") })
        XCTAssertEqual(titles(onItems: false), ["보기", "정렬 기준", "새로 고침", "휴지통 비우기…"])
    }

    /// A full list has no empty space to click on.
    func testSomethingNewCanBeMadeFromTheMenuOfAnItem() async throws {
        select("a.txt")
        XCTAssertTrue(titles().contains("새로 만들기"))
        let pane = browser.left
        await loaded(pane, until: { pane.rows.count == 1 }, after: { pane.runSearch(.subfolders("inner"), restoring: nil) })
        select("inner.txt")
        XCTAssertTrue(titles().contains("원래 폴더에서 보기"))
        XCTAssertFalse(titles().contains("새로 만들기"), "results have no folder of their own")
    }

    func testTheFolderAcrossIsNamedAsItIsSpoken() async throws {
        browser.setDual(true)
        select("a.txt")
        for (name, title) in [("사진", "반대쪽 사진으로 복사"), ("자료", "반대쪽 자료로 복사"), ("서울", "반대쪽 서울로 복사"), ("2023", "반대쪽 2023으로 복사")] {
            let folder = right.appendingPathComponent(name)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            await loaded(browser.right, until: { self.browser.right.session.url.path == folder.path }, after: { self.browser.right.navigate(to: folder) })
            let item = Browser.item("", #selector(Browser.copyToOther))
            XCTAssertTrue(browser.validateMenuItem(item))
            XCTAssertEqual(item.title, title + " (F5, Option-5)")
        }
    }

    func testAddingAFavoriteSaysWhichFolderThatIs() {
        let item = Browser.item("현재 폴더를 즐겨찾기에 추가", #selector(Browser.addFavorite(_:)))
        for (name, title) in [("a.txt", "현재 폴더를 즐겨찾기에 추가"), ("box", "선택한 폴더를 즐겨찾기에 추가"), ("b.zip", "현재 폴더를 즐겨찾기에 추가")] {
            select(name)
            XCTAssertTrue(browser.validateMenuItem(item))
            XCTAssertEqual(item.title, title)
        }
        select("box")
        browser.addFavorite(item)
        XCTAssertEqual(browser.favorites.map(\.lastPathComponent), ["box"])
        XCTAssertFalse(browser.validateMenuItem(item), "it is one already")
    }

    func testPastingIntoAFolderOfTheListGoesThere() async throws {
        browser.clipboard.write([left.appendingPathComponent("a.txt")], cut: false)
        select("box")
        let item = try XCTUnwrap(browser.listMenu(onItems: true).flatMap { $0 }.first { $0.title == "‘box’에 붙여넣기" })
        XCTAssertTrue(browser.validateMenuItem(item))
        await settle { self.browser.paste(item) }
        XCTAssertEqual(names(left.appendingPathComponent("box")), ["a.txt", "inner.txt"])
    }

    func testTheButtonsForGoingBackListWhereTheyLead() async throws {
        let box = left.appendingPathComponent("box")
        await open(box)
        await open(right)
        let menu = NSMenu()
        browser.fillHistory(menu, back: true)
        XCTAssertEqual(menu.items.map(\.title), ["box", "left"])
        await loaded(browser.left, until: { self.browser.left.session.url == self.left }, after: { self.browser.goBackTo(menu.items[1]) })
        browser.fillHistory(menu, back: false)
        XCTAssertEqual(menu.items.map(\.title), ["box", "right"])
    }
}
