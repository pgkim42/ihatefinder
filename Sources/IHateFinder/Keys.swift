import AppKit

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

    private static let commandOrControl: [NSEvent.ModifierFlags] = [.command, .control]
    private typealias Browser = BrowserWindowController

    static let all: [KeyBinding] = commandOrControl.flatMap { modifier in
        [
            KeyBinding(key: .character("r"), modifiers: modifier, scope: .anywhere, action: #selector(Browser.refresh)),
            KeyBinding(key: .character("l"), modifiers: modifier, scope: .anywhere, action: #selector(Browser.focusPath)),
            KeyBinding(key: .character("f"), modifiers: modifier, scope: .anywhere, action: #selector(Browser.find)),
        ]
    } + [
        KeyBinding(key: .character("d"), modifiers: .option, scope: .anywhere, action: #selector(Browser.focusPath)),
        KeyBinding(key: .code(99), modifiers: [], scope: .anywhere, action: #selector(Browser.find)),
        KeyBinding(key: .character("f"), modifiers: [.control, .shift], scope: .anywhere, action: #selector(Browser.search)),
        KeyBinding(key: .character("f"), modifiers: [.control, .option], scope: .anywhere, action: #selector(Browser.searchMac)),
        KeyBinding(key: .character("t"), modifiers: .control, scope: .anywhere, action: #selector(NSResponder.newWindowForTab(_:))),
        KeyBinding(key: .character("w"), modifiers: .control, scope: .outsideText, action: #selector(Browser.closeTab(_:))),
        KeyBinding(key: .code(48), modifiers: .control, scope: .anywhere, action: #selector(NSWindow.selectNextTab(_:))),
        KeyBinding(key: .code(48), modifiers: [.control, .shift], scope: .anywhere, action: #selector(NSWindow.selectPreviousTab(_:))),
        KeyBinding(key: .character("z"), modifiers: .control, scope: .anywhere, action: #selector(FileTableView.undo(_:))),
        KeyBinding(key: .character("z"), modifiers: [.control, .shift], scope: .anywhere, action: #selector(FileTableView.redo(_:))),
        KeyBinding(key: .character("c"), modifiers: .control, scope: .anywhere, action: #selector(NSText.copy(_:))),
        KeyBinding(key: .character("x"), modifiers: .control, scope: .anywhere, action: #selector(NSText.cut(_:))),
        KeyBinding(key: .character("v"), modifiers: .control, scope: .anywhere, action: #selector(NSText.paste(_:))),
        KeyBinding(key: .character("a"), modifiers: .control, scope: .anywhere, action: #selector(NSText.selectAll(_:))),
        KeyBinding(key: .character("n"), modifiers: [.control, .shift], scope: .outsideText, action: #selector(Browser.newFolder)),
        KeyBinding(key: .character("n"), modifiers: [.control, .option], scope: .outsideText, action: #selector(Browser.newTextFile)),
        KeyBinding(key: .code(47), modifiers: [.control, .shift], scope: .outsideText, action: #selector(Browser.toggleHidden)),
        KeyBinding(key: .code(126), modifiers: .option, scope: .outsideText, action: #selector(Browser.goUp)),
        KeyBinding(key: .code(123), modifiers: .option, scope: .outsideText, action: #selector(Browser.goBack)),
        KeyBinding(key: .code(124), modifiers: .option, scope: .outsideText, action: #selector(Browser.goForward)),
        KeyBinding(key: .code(96), modifiers: [], scope: .outsideText, action: #selector(Browser.copyToOther)),
        KeyBinding(key: .code(97), modifiers: [], scope: .outsideText, action: #selector(Browser.moveToOther)),
        KeyBinding(key: .code(120), modifiers: [], scope: .list, action: #selector(Browser.beginRename)),
        KeyBinding(key: .code(51), modifiers: [], scope: .list, action: #selector(Browser.goBack)),
        KeyBinding(key: .code(51), modifiers: .command, scope: .list, action: #selector(Browser.trash)),
        KeyBinding(key: .code(117), modifiers: [], scope: .list, action: #selector(Browser.trash)),
        KeyBinding(key: .code(36), modifiers: [], scope: .list, action: #selector(Browser.openSelection)),
        KeyBinding(key: .code(36), modifiers: .option, scope: .list, action: #selector(Browser.showInfo)),
        KeyBinding(key: .code(125), modifiers: .command, scope: .list, action: #selector(Browser.openSelection)),
    ]

    // A Korean input source can report Jamo instead of the underlying shortcut letter.
    private static let shortcutLetters: [UInt16: String] = [
        0: "a", 2: "d", 3: "f", 6: "z", 7: "x", 8: "c", 9: "v", 13: "w", 15: "r", 17: "t", 37: "l", 45: "n",
    ]

    /// The action for a key press, given whether text or the file list has keyboard focus.
    static func action(code: UInt16, characters: String, flags: NSEvent.ModifierFlags, inText: Bool, inList: Bool) -> Selector? {
        let modifiers = flags.intersection([.command, .control, .option, .shift])
        let letter = characters.first?.isASCII == true ? characters.lowercased() : shortcutLetters[code] ?? characters
        return all.first { binding in
            binding.modifiers == modifiers && [.code(code), .character(letter)].contains(binding.key)
                && (binding.scope == .anywhere || (binding.scope == .outsideText && !inText) || (binding.scope == .list && inList))
        }?.action
    }
}
