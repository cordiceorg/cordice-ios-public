import XCTest
@testable import CordiceKit

final class VoiceQuoteTests: XCTestCase {
    func testRoundTripsThroughContentJSON() {
        let q = VoiceQuote(fromMs: 10_000, toMs: 15_500, text: "и вот что важно")
        XCTAssertEqual(VoiceQuote.parse(json: VoiceQuote.merge(q, into: nil)), q)
    }

    func testKeepsWhatIsAlreadyThere() {
        let json = VoiceQuote.merge(VoiceQuote(fromMs: 0, toMs: 1000, text: "да"), into: "{\"custom_emoji\":[]}")
        XCTAssertTrue(json?.contains("custom_emoji") == true)
        XCTAssertEqual(VoiceQuote.parse(json: json)?.text, "да")
    }

    func testIgnoresBrokenQuotes() {
        XCTAssertNil(VoiceQuote.parse(json: "{\"voice_quote\":{\"from_ms\":5,\"to_ms\":1,\"text\":\"x\"}}"))
        XCTAssertNil(VoiceQuote.parse(json: "{\"voice_quote\":{\"from_ms\":1,\"to_ms\":5,\"text\":\"\"}}"))
        XCTAssertNil(VoiceQuote.parse(json: "voice_quote"))
    }
}
