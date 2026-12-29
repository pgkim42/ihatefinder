import Foundation

/// Hangul taken apart into the letters a two-set keyboard types. Works on UTF-16 units: every syllable and letter has one.
enum Hangul {
    private static let initials = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ".utf16)
    private static let vowels = units(["ㅏ", "ㅐ", "ㅑ", "ㅒ", "ㅓ", "ㅔ", "ㅕ", "ㅖ", "ㅗ", "ㅗㅏ", "ㅗㅐ", "ㅗㅣ", "ㅛ", "ㅜ", "ㅜㅓ", "ㅜㅔ", "ㅜㅣ", "ㅠ", "ㅡ", "ㅡㅣ", "ㅣ"])
    private static let finals = units(["", "ㄱ", "ㄲ", "ㄱㅅ", "ㄴ", "ㄴㅈ", "ㄴㅎ", "ㄷ", "ㄹ", "ㄹㄱ", "ㄹㅁ", "ㄹㅂ", "ㄹㅅ", "ㄹㅌ", "ㄹㅍ", "ㄹㅎ",
                                       "ㅁ", "ㅂ", "ㅂㅅ", "ㅅ", "ㅆ", "ㅇ", "ㅈ", "ㅊ", "ㅋ", "ㅌ", "ㅍ", "ㅎ"])
    /// Letters that take two keys. An input source joins them by itself, so ㄱㅅ arrives as ㄳ.
    private static let joined: [UInt16: [UInt16]] = Dictionary(uniqueKeysWithValues: zip(
        "ㄳㄵㄶㄺㄻㄼㄽㄾㄿㅀㅄㅘㅙㅚㅝㅞㅟㅢ".utf16,
        units(["ㄱㅅ", "ㄴㅈ", "ㄴㅎ", "ㄹㄱ", "ㄹㅁ", "ㄹㅂ", "ㄹㅅ", "ㄹㅌ", "ㄹㅍ", "ㄹㅎ", "ㅂㅅ", "ㅗㅏ", "ㅗㅐ", "ㅗㅣ", "ㅜㅓ", "ㅜㅔ", "ㅜㅣ", "ㅡㅣ"])))
    private static let keys = Dictionary(uniqueKeysWithValues: zip(
        "ㅂㅈㄷㄱㅅㅛㅕㅑㅐㅔㅁㄴㅇㄹㅎㅗㅓㅏㅣㅋㅌㅊㅍㅠㅜㅡㅃㅉㄸㄲㅆㅒㅖ".utf16, "qwertyuiopasdfghjklzxcvbnmqwertop".utf16))

    private static func units(_ texts: [String]) -> [[UInt16]] { texts.map { Array($0.utf16) } }

    static func isSyllable(_ unit: UInt16) -> Bool { (0xAC00...0xD7A3).contains(unit) }
    static func isConsonant(_ unit: UInt16) -> Bool { (0x3131...0x314E).contains(unit) }
    static func isLetter(_ unit: UInt16) -> Bool { (0x3131...0x3163).contains(unit) }

    /// The consonant a syllable begins with; anything else as it is.
    static func initial(_ unit: UInt16) -> UInt16 {
        isSyllable(unit) ? initials[Int(unit - 0xAC00) / 588] : unit
    }

    /// What was typed to get this character: 한 is ㅎㅏㄴ.
    static func letters(_ unit: UInt16) -> [UInt16] {
        guard isSyllable(unit) else { return joined[unit] ?? [unit] }
        let index = Int(unit - 0xAC00)
        return [initials[index / 588]] + vowels[index % 588 / 28] + finals[index % 28]
    }

    /// The keys that type `text`, whichever input source is on: 한 and gks are both `gks`.
    static func strokes(_ text: some Sequence<UInt16>) -> [UInt16] {
        text.flatMap(letters).map { keys[$0] ?? $0 }
    }

    /// Standalone modern jamo use the same letters as a keyboard's compatibility jamo.
    fileprivate static func modernLetter(_ unit: UInt16) -> UInt16 {
        switch unit {
        case 0x1100...0x1112: initials[Int(unit - 0x1100)]
        case 0x1161...0x1175: modernVowels[Int(unit - 0x1161)]
        case 0x11A8...0x11C2: modernFinals[Int(unit - 0x11A8)]
        default: unit
        }
    }

    private static let modernVowels = Array("ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ".utf16)
    private static let modernFinals = Array("ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ".utf16)
}

extension String {
    /// Composed and folded so Hangul and neighboring text follow the same name rules.
    var plainUnits: [UInt16] {
        folding(options: .diacriticInsensitive, locale: nil).precomposedStringWithCanonicalMapping.lowercased().utf16.map(Hangul.modernLetter)
    }
    /// Wildcards count whole characters, including those spanning several UTF-16 units.
    var bareUnits: [Character] { Array(folding(options: .diacriticInsensitive, locale: nil).lowercased()) }
}
