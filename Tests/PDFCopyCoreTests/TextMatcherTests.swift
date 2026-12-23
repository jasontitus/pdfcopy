import XCTest
@testable import PDFCopyCore

final class TextMatcherTests: XCTestCase {
    private func matches(_ query: String, _ text: String, limit: Int = .max) -> [String] {
        TextMatcher.ranges(of: query, in: text, limit: limit).map { (text as NSString).substring(with: $0) }
    }
    func testPhraseMatchesAcrossLineBreaksAndUnevenSpacing() {
        XCTAssertEqual(matches("scanned words", "Two scanned \n words, then scanned words."),
                       ["scanned \n words", "scanned words"])
        XCTAssertEqual(matches("  scanned   words ", "scanned\r\nwords"), ["scanned\r\nwords"])
        XCTAssertEqual(matches("nowhere else", "nowhereelse"), [])
    }
    func testCaseAccentsAndMultiUnitCharactersKeepOriginalRanges() {
        XCTAssertEqual(matches("cafe", "😀  Café, CAFE\u{301} cafe"), ["Café", "CAFE\u{301}", "cafe"])
        XCTAssertEqual(matches("😀 b", "a 😀\n\nb"), ["😀\n\nb"])
    }
    func testEmptyQueriesAndLimit() {
        XCTAssertEqual(matches(" \n", "a b"), [])
        XCTAssertEqual(matches("a", ""), [])
        XCTAssertEqual(matches("a", "aaaa", limit: 3).count, 3)
        XCTAssertEqual(matches("a", "aaaa", limit: 0).count, 0)
        XCTAssertEqual(matches("aa", "aaaa"), ["aa", "aa"], "Matches do not overlap")
    }
}
