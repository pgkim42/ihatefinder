import XCTest
@testable import IHateFinderCore

final class NamesTests: XCTestCase {
    func testANameIsOneLine() {
        XCTAssertNotNil(FileOps.nameProblem("a\nb.txt"))
        XCTAssertNil(FileOps.nameProblem("a b.txt"))
    }

    func testADotDoesNotAlwaysStartAnExtension() {
        let cases = ["보고서.hwp": "hwp", "a.tar.gz": "gz", "보고서 1.2 최종": "", "메모 v1.3": "", "mp3.7z": "7z", "사진.2024": "2024", ".env": "", "이름": ""]
        for (name, type) in cases { XCTAssertEqual(name.fileExtension, type, name) }
    }
}
