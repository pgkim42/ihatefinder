import XCTest
@testable import IHateFinderCore

final class NamesTests: XCTestCase {
    /// macOS stores Hangul in pieces when a name comes through its own frameworks, and whole when it does not.
    private func assert(_ query: String, _ name: String, _ expected: Bool, line: UInt = #line) {
        for form in [name.precomposedStringWithCanonicalMapping, name.decomposedStringWithCanonicalMapping] {
            XCTAssertEqual(NamePattern(query).matches(form), expected, "'\(query)' in \(name)", line: line)
        }
    }

    func testEveryWordHasToMatchInAnyOrder() {
        for query in ["한글", "문서 한글", "TXT", "  글  ", "\"한글 문서\"", ".txt 한", ""] { assert(query, "한글 문서.txt", true) }
        for query in ["한국", "글한", "\"문서 한글\"", "한글 pdf"] { assert(query, "한글 문서.txt", false) }
        assert("resume", "Résumé.pdf", true)
    }

    func testStarAndQuestionMarkCoverTheWholeName() {
        for (query, name) in [("*.txt", "한글 문서.TXT"), ("*문서*", "한글 문서.txt"), ("a*b*c", "axxbyyc"), ("??", "ab"), ("한?*", "한글.txt"), ("*", "x")] {
            assert(query, name, true)
        }
        for (query, name) in [("*.js", "a.json"), ("*.tx", "a.txt"), ("a*b*c", "axxbyyd"), ("??", "abc")] { assert(query, name, false) }
        for (query, name) in [("resume*", "Résumé.pdf"), ("*cafe*", "Café 메뉴.txt"), ("é*", "e.txt")] { assert(query, name, true) }
        for (query, name) in [("가*", "각하.txt"), ("*값*", "갑.txt")] { assert(query, name, false) }
    }

    func testANameIsOneLine() {
        XCTAssertNotNil(FileOps.nameProblem("a\nb.txt"))
        XCTAssertNil(FileOps.nameProblem("a b.txt"))
    }

    func testSpacesAndTypesAreForgiving() {
        for (query, name) in [("최종보고서", "최종 보고서 v2.docx"), ("ㅊㅈㅂㄱ", "최종 보고서.docx"), ("myfile", "My File.txt"), ("ext:PDF", "견적.pdf"),
                              ("ext:.xls*", "표.xlsx"), ("견적 ext:pdf", "견적서.pdf")] {
            assert(query, name, true)
        }
        for (query, name) in [("ext:pdf", "pdf 모음.txt"), ("최종본", "최종 보고서"), ("ext:do", "a.docx")] { assert(query, name, false) }
    }

    func testHangulMatchesByInitialsAndUnfinishedSyllables() {
        for (query, name) in [("ㅎㄱ", "한글 문서.txt"), ("ㅎㄱ ㅁㅅ", "한글 문서.txt"), ("하", "한글"), ("한ㄱ", "한글"), ("한그", "한글"), ("한", "하나"),
                              ("ㄳ", "감사"), ("ㄱㅅ", "감사"), ("값", "값"), ("닭", "닭"), ("달", "닭"), ("v2ㄱ", "V2기획")] {
            assert(query, name, true)
        }
        for (query, name) in [("ㅎㅁ", "한글"), ("ㅏ", "한글"), ("한강", "한글"), ("ㅎ", "readme"), ("gksrmf", "한글")] { assert(query, name, false) }
    }

    /// Types one key after another, a fifth of a second apart, and returns the name selected in the end.
    private func type(_ keys: [String], in names: [String], from start: Int? = nil) -> String {
        var (selection, row) = (TypeSelection(), start)
        for (index, key) in keys.enumerated() {
            row = selection.type(key, at: Double(index) * 0.2, in: names.map(\.decomposedStringWithCanonicalMapping), from: row) ?? row
        }
        return row.map { names[$0] } ?? ""
    }

    func testTypingFindsNamesWhateverTheInputSourceIs() {
        let names = ["apple.txt", "README.md", "가계부.xlsx", "report.pdf", "하늘.png", "한글 문서.txt", "회의록.txt"]
        for (keys, found) in [(["ㅎ", "ㅏ", "ㄴ", "ㄱ"], "한글 문서.txt"), (["ㅎ", "ㅏ", "ㄴ"], "하늘.png"), (["ㅎ", "ㅇ", "ㄹ"], "회의록.txt"),
                              (["g", "k", "s", "r"], "한글 문서.txt"), (["ㄱ", "ㄷ", "ㅁ"], "README.md"), (["R", "e", "p"], "report.pdf")] {
            XCTAssertEqual(type(keys, in: names), found, keys.joined())
        }
        XCTAssertEqual(type(["z"], in: names, from: 2), "가계부.xlsx", "nothing starts with z")
    }

    func testTheSameKeyGoesRoundTheMatches() {
        let names = ["README.md", "notes.txt", "report.pdf", "하나", "한글"]
        XCTAssertEqual(type(["r"], in: names), "README.md")
        XCTAssertEqual(type(["r", "r"], in: names), "report.pdf")
        XCTAssertEqual(type(["r", "r", "r"], in: names), "README.md")
        XCTAssertEqual(type(["ㅎ", "ㅎ"], in: names), "한글")
        XCTAssertEqual(type(["r"], in: names, from: 0), "report.pdf", "the selected one is not found again")
        XCTAssertEqual(type(["n"], in: ["notes.txt"], from: 0), "notes.txt")
    }

    func testAPauseStartsOver() {
        let names = ["ab", "b"]
        var selection = TypeSelection()
        XCTAssertEqual(selection.type("a", at: 0, in: names, from: nil), 0)
        XCTAssertEqual(selection.type("b", at: 5, in: names, from: 0), 1)
        XCTAssertNil(selection.type("a", at: 10, in: [], from: nil))
    }

    func testADotDoesNotAlwaysStartAnExtension() {
        let cases = ["보고서.hwp": "hwp", "a.tar.gz": "gz", "보고서 1.2 최종": "", "메모 v1.3": "", "mp3.7z": "7z", "사진.2024": "2024", ".env": "", "이름": ""]
        for (name, type) in cases { XCTAssertEqual(name.fileExtension, type, name) }
    }
}
