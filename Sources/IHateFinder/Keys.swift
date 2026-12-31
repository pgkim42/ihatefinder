import AppKit
import Quartz

/// Windows-switcher keys. Each binding sends its action down the responder chain, so text fields
/// keep their own copy, paste, select-all and undo, and the window controller gets the rest.
struct KeyBinding {
    enum Key: Equatable { case character(String), code(UInt16) }

    /// Where a binding applies: anywhere, outside text editing, or only in the file list.
    enum Scope { case anywhere, outsideText, list }

    let key: Key
    let modifiers: NSEvent.ModifierFlags
    let scope: Scope
    let action: Selector

    init(_ key: String, _ modifiers: NSEvent.ModifierFlags, _ scope: Scope = .anywhere, _ action: Selector) {
        (self.key, self.modifiers, self.scope, self.action) = (.character(key), modifiers, scope, action)
    }

    init(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], _ scope: Scope = .anywhere, _ action: Selector) {
        (key, self.modifiers, self.scope, self.action) = (.code(code), modifiers, scope, action)
    }

    private typealias Browser = BrowserWindowController

    static let all: [KeyBinding] = places + texts + files + looks + tabs

    private static let places: [KeyBinding] = [
        .init("l", .command, .anywhere, #selector(Browser.focusPath)), .init("l", .control, .anywhere, #selector(Browser.focusPath)),
        .init("d", .option, .anywhere, #selector(Browser.focusPath)), .init(118, [], .outsideText, #selector(Browser.focusPath)),
        .init("f", .command, .anywhere, #selector(Browser.find)), .init("f", .control, .anywhere, #selector(Browser.find)),
        .init(99, [], .anywhere, #selector(Browser.find)), .init("e", .control, .anywhere, #selector(Browser.find)),
        .init("f", [.control, .shift], .anywhere, #selector(Browser.search)), .init("f", [.control, .option], .anywhere, #selector(Browser.searchMac)),
        .init(126, .option, .outsideText, #selector(Browser.goUp)), .init(123, .option, .outsideText, #selector(Browser.goBack)),
        .init(124, .option, .outsideText, #selector(Browser.goForward)), .init(51, [], .list, #selector(Browser.goBack)),
        .init("e", [.control, .shift], .outsideText, #selector(Browser.showSidebarFolder)),
        .init("g", [.command, .shift], .anywhere, #selector(Browser.focusPath)),
    ]

    private static let texts: [KeyBinding] = [
        .init("z", .control, .anywhere, #selector(FileTableView.undo(_:))), .init("y", .control, .anywhere, #selector(FileTableView.redo(_:))),
        .init("z", [.control, .shift], .anywhere, #selector(FileTableView.redo(_:))),
        .init("c", .control, .anywhere, #selector(NSText.copy(_:))), .init("x", .control, .anywhere, #selector(NSText.cut(_:))),
        .init("v", .control, .anywhere, #selector(NSText.paste(_:))), .init("a", .control, .anywhere, #selector(NSText.selectAll(_:))),
    ]

    private static let files: [KeyBinding] = [
        .init("n", [.control, .shift], .outsideText, #selector(Browser.newFolder(_:))),
        .init("n", [.control, .option], .outsideText, #selector(Browser.newTextFile(_:))),
        .init(96, [], .outsideText, #selector(Browser.copyOrRefresh)), .init(97, [], .outsideText, #selector(Browser.moveToOther)),
        // The function keys of a MacBook want another key as well.
        .init(23, .option, .list, #selector(Browser.copyToOther)), .init(22, .option, .list, #selector(Browser.moveToOther)),
        .init(120, [], .list, #selector(Browser.beginRename)), .init(36, .shift, .list, #selector(Browser.beginRename)),
        .init(51, .command, .list, #selector(Browser.trash)), .init(117, [], .list, #selector(Browser.trash)),
        .init("d", .control, .list, #selector(Browser.trash)), .init(36, [], .list, #selector(Browser.openSelection)),
        .init(76, [], .list, #selector(Browser.openSelection)), .init(125, .command, .list, #selector(Browser.openSelection)),
        .init(36, .option, .list, #selector(Browser.showInfo(_:))), .init(36, .command, .list, #selector(Browser.openBehind)),
        .init(36, .control, .list, #selector(Browser.openBehind)), .init("c", [.control, .shift], .outsideText, #selector(Browser.copyPath(_:))),
        .init("c", [.command, .option], .outsideText, #selector(Browser.copyPath(_:))),
        .init(109, .shift, .list, #selector(Browser.showMenu)), .init(110, [], .list, #selector(Browser.showMenu)),
    ]

    private static let looks: [KeyBinding] = [
        .init("r", .command, .anywhere, #selector(Browser.refresh)), .init("r", .control, .anywhere, #selector(Browser.refresh)),
        .init(47, [.control, .shift], .outsideText, #selector(Browser.toggleHidden)), .init("p", .option, .outsideText, #selector(Browser.toggleInspector)),
        .init(103, [], .anywhere, #selector(NSWindow.toggleFullScreen(_:))),
        .init(18, [.control, .shift], .outsideText, #selector(Browser.showHugePictures)),
        .init(19, [.control, .shift], .outsideText, #selector(Browser.showLargePictures)),
        .init(20, [.control, .shift], .outsideText, #selector(Browser.showMediumPictures)),
        .init(21, [.control, .shift], .outsideText, #selector(Browser.showSmallPictures)),
        .init(23, [.control, .shift], .outsideText, #selector(Browser.showList)), .init(22, [.control, .shift], .outsideText, #selector(Browser.showList)),
    ]

    private static let tabs: [KeyBinding] = [
        .init("n", .control, .outsideText, #selector(AppDelegate.newWindow(_:))), .init("t", .control, .anywhere, #selector(NSResponder.newWindowForTab(_:))),
        .init("t", [.control, .shift], .anywhere, #selector(AppDelegate.reopenTab(_:))), .init("w", .control, .outsideText, #selector(Browser.closeTab(_:))),
        .init(118, .option, .anywhere, #selector(Browser.closeWindow(_:))), .init(118, .control, .anywhere, #selector(Browser.closeTab(_:))),
        .init(48, .control, .anywhere, #selector(NSWindow.selectNextTab(_:))),
        .init(48, [.control, .shift], .anywhere, #selector(NSWindow.selectPreviousTab(_:))),
    ]

    /// What goes on while a key is held down. Everything else happens once per press, and so never twice by accident.
    static let repeats: Set<Selector> = [
        #selector(Browser.goBack), #selector(Browser.goForward), #selector(Browser.goUp),
        #selector(NSWindow.selectNextTab(_:)), #selector(NSWindow.selectPreviousTab(_:)),
    ]
    /// These go on as well, but only in text. In a list they would change more and more files.
    static let repeatsInText: Set<Selector> = [#selector(FileTableView.undo(_:)), #selector(FileTableView.redo(_:)), #selector(NSText.paste(_:))]

    /// Whether the menus would take a key with Command again and again while it is held down, although it changes something each time.
    static func happensOnce(_ event: NSEvent, inText: Bool) -> Bool {
        if event.keyCode == 51, event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command, .shift] { return true }
        guard event.modifierFlags.contains(.command), let key = letter(event.keyCode, event.charactersIgnoringModifiers ?? "").first else { return false }
        // In text those that write go on, and the others are commands there as well.
        return key == "." || key == ">" || (key.isLetter && !(inText && "zxcva".contains(key)))
    }

    /// What one of the keys for text does in a field that is not in the window itself.
    static func textAction(_ event: NSEvent) -> Selector? {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = Key.character(letter(event.keyCode, event.charactersIgnoringModifiers ?? ""))
        return texts.first { $0.modifiers == modifiers && $0.key == key }?.action
    }

    // A Korean input source can report Jamo instead of the underlying shortcut letter.
    private static let shortcutLetters: [UInt16: String] = [
        0: "a", 2: "d", 3: "f", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t", 35: "p", 37: "l", 45: "n",
    ]

    private static func letter(_ code: UInt16, _ characters: String) -> String {
        characters.first?.isASCII == true ? characters.lowercased() : shortcutLetters[code] ?? characters
    }

    /// The action for a key press, given whether text or the file list has keyboard focus.
    static func action(code: UInt16, characters: String, flags: NSEvent.ModifierFlags, inText: Bool, inList: Bool) -> Selector? {
        let modifiers = flags.intersection([.command, .control, .option, .shift])
        let letter = letter(code, characters)
        return all.first { binding in
            binding.modifiers == modifiers && [.code(code), .character(letter)].contains(binding.key)
                && (binding.scope == .anywhere || (binding.scope == .outsideText && !inText) || (binding.scope == .list && inList))
        }?.action
    }

    /// The digit keys from 1 to 9 with Command or Control stand for tabs.
    static func tabNumber(code: UInt16, flags: NSEvent.ModifierFlags) -> Int? {
        guard [.command, .control].contains(flags.intersection([.command, .control, .option, .shift])) else { return nil }
        return [18, 19, 20, 21, 23, 22, 26, 28, 25].firstIndex(of: code).map { $0 + 1 }
    }
}

/// Keys on their way to the commands.
extension BrowserWindowController {
    func handleKey(_ event: NSEvent) -> Bool {
        // Who holds the key of a command a little longer is not typing, nor is who answers a question.
        if !event.isARepeat, event.window?.sheetParent == nil { shared.lastKey = event.timestamp }
        if let panel = event.window as? QLPreviewPanel { return panel.dataSource === focused && focused.previewCommand(event, in: panel) }
        if let sheet = window?.attachedSheet, event.window === sheet { return edit(event, in: sheet) }
        guard event.window === window else { return false }
        return perform(event, inText: window?.firstResponder is NSTextView, inList: window?.firstResponder == focused.list)
    }

    /// In a sheet only the keys for text mean something, and only in text.
    private func edit(_ event: NSEvent, in sheet: NSWindow) -> Bool {
        guard let text = sheet.firstResponder as? NSTextView, let action = KeyBinding.textAction(event) else { return false }
        return text.tryToPerform(action, with: self)
    }

    /// Runs the command of a key. False when it has none here.
    func perform(_ event: NSEvent, inText: Bool, inList: Bool) -> Bool {
        if let number = KeyBinding.tabNumber(code: event.keyCode, flags: event.modifierFlags) {
            selectTab(number)
            return true
        }
        guard let action = KeyBinding.action(code: event.keyCode, characters: event.charactersIgnoringModifiers ?? "", flags: event.modifierFlags,
                                             inText: inText, inList: inList) else {
            return event.isARepeat && KeyBinding.happensOnce(event, inText: inText)
        }
        let target = NSApp.target(forAction: action, to: nil, from: self) ?? self
        // Holding a key down repeats moving around and writing, never a change to files.
        guard !event.isARepeat || KeyBinding.repeats.contains(action) || (inText && KeyBinding.repeatsInText.contains(action)) else { return true }
        if target as? BrowserWindowController !== self || canPerform(action) { NSApp.sendAction(action, to: target, from: self) }
        return true
    }
}

/// What Home and End mean in a field of one line, for every field that has no more to say about its keys. AppKit would scroll it, and there is
/// nothing to scroll.
@MainActor
final class LineKeys: NSObject, NSTextFieldDelegate {
    static let shared = LineKeys()
    private static let actions: [Selector: Selector] = [
        #selector(NSResponder.scrollToBeginningOfDocument(_:)): #selector(NSResponder.moveToBeginningOfLine(_:)),
        #selector(NSResponder.scrollToEndOfDocument(_:)): #selector(NSResponder.moveToEndOfLine(_:)),
        #selector(NSResponder.moveToBeginningOfDocumentAndModifySelection(_:)): #selector(NSResponder.moveToBeginningOfLineAndModifySelection(_:)),
        #selector(NSResponder.moveToEndOfDocumentAndModifySelection(_:)): #selector(NSResponder.moveToEndOfLineAndModifySelection(_:)),
    ]

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard let action = Self.actions[command] else { return false }
        textView.doCommand(by: action)
        return true
    }
}
