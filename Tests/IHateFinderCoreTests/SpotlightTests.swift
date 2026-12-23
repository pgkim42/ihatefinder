import CoreServices
import XCTest
@testable import IHateFinderCore

final class SpotlightTests: TempTestCase {
    func testWordsAndConditionsAllHaveToMatch() {
        XCTAssertNil(SpotlightQuery("  ").expression)
        XCTAssertEqual(SpotlightQuery("회의", namesOnly: true).expression, #"(kMDItemFSName == "*회의*"cd || kMDItemDisplayName == "*회의*"cd)"#)
        XCTAssertEqual(SpotlightQuery("", kind: .image, age: .week).expression,
                       #"(kMDItemContentTypeTree == "public.image") && kMDItemFSContentChangeDate >= $time.today(-7)"#)
        let both = SpotlightQuery("a b", kind: .document).expression ?? ""
        XCTAssertEqual(both.components(separatedBy: " && ").count, 3)
        XCTAssertTrue(both.contains(#"kMDItemTextContent == "a*"cdw"#))
        XCTAssertTrue(both.contains(#"kMDItemFSName == "*.hwp"c"#))
    }

    /// Spotlight itself decides whether an expression is well formed; creating the query is enough to know.
    func testAnyTypingIsAValidQuery() throws {
        let accepts = { (expression: String?) in expression.flatMap { MDQueryCreate(kCFAllocatorDefault, $0 as CFString, nil, nil) } != nil }
        XCTAssertTrue(SpotlightQuery(#"a"b\c*d?"#, namesOnly: true).expression?.contains(#"*a\"b\\c\*d\?*"#) == true)
        for text in [#"""#, #"\"#, #"\""#, "*", "a\" || kMDItemFSName == \"*", "(", "🙂 한글", "a'b"] {
            XCTAssertTrue(accepts(SpotlightQuery(text).expression), text)
        }
        for kind in SpotlightQuery.Kind.allCases {
            for age in SpotlightQuery.Age.allCases where kind != .any || age != .any {
                XCTAssertTrue(accepts(SpotlightQuery("", kind: kind, age: age).expression), "\(kind) \(age)")
            }
        }
        XCTAssertThrowsError(try FileOps.systemSpotlight("bad (", 1))
    }

    func testResultsLeaveOutWhatIsGoneAndSayWhenThereIsMore() throws {
        let (a, b, hidden) = (try file("b.txt"), try file("a.txt"), try file(".secret"))
        var ops = ops()
        let gone = root.appendingPathComponent("gone")
        ops.spotlight = { _, _ in [a, b, hidden, gone] }
        let few = try ops.searchMac(SpotlightQuery("x"), includeHidden: false, sort: Sort(), job: FileJob())
        XCTAssertEqual(few.entries.map(\.name), ["a.txt", "b.txt"])
        XCTAssertEqual(few.issues, [])
        ops.spotlight = { _, limit in Array(repeating: a, count: limit) }
        XCTAssertEqual(try ops.searchMac(SpotlightQuery("x"), includeHidden: false, sort: Sort(), job: FileJob()).issues.count, 1)
        let cancelled = FileJob()
        cancelled.cancel()
        ops.spotlight = { _, _ in XCTFail("an overtaken search never starts"); return [] }
        XCTAssertThrowsError(try ops.searchMac(SpotlightQuery("x"), includeHidden: false, sort: Sort(), job: cancelled))
    }

    func testCloudCommandsGoOnAfterAFailure() {
        let urls = ["/a", "/b", "/c"].map { URL(fileURLWithPath: $0) }
        var ops = FileOps()
        ops.evict = { if $0.path == "/b" { throw Problem("아직 올리지 못했습니다.") } }
        XCTAssertEqual(ops.setDownloaded(false, urls).map(\.label), ["완료", "실패", "완료"])
        ops.cloudDrive = urls[0]
        XCTAssertEqual(ops.name(of: urls[0]), "iCloud Drive")
        XCTAssertEqual(ops.name(of: ops.trashFolder), "휴지통")
        XCTAssertEqual(ops.name(of: urls[1]), "b")
    }
}
