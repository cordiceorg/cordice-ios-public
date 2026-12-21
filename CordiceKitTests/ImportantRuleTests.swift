import XCTest
@testable import CordiceKit

final class ImportantRuleTests: XCTestCase {
    func testSuggestsThePostWordsOnce() {
        XCTAssertEqual(ImportantRule.suggestions(from: "Завтра созвон в 10, созвон обязателен"), ["завтра", "созвон", "обязателен"])
        XCTAssertEqual(ImportantRule.suggestions(from: ""), [])
    }

    func testEmptyMeansNoRule() {
        XCTAssertTrue(ImportantRule().isEmpty)
        XCTAssertFalse(ImportantRule(kinds: ["poll"]).isEmpty)
    }

    func testSummarySaysWhatTheRuleHolds() {
        XCTAssertEqual(ImportantRule.summary(ImportantRule(keywords: ["a", "b"], kinds: ["poll", "gif", "voice", "text", "link"])), "2 слова · 5 типов")
        XCTAssertEqual(ImportantRule.summary(ImportantRule(keywords: ["a"])), "1 слово")
        XCTAssertEqual(ImportantRule.summary(ImportantRule()), "Не заданы")
        XCTAssertEqual(ImportantRule.summary(nil), "…")
    }
}
