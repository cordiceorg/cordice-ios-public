import XCTest
@testable import CordiceKit

final class PhotoQuoteTests: XCTestCase {
    func testRoundTripsThroughContentJSON() {
        let q = PhotoQuote(index: 2, rect: [0.2, 0.3, 0.4, 0.4])
        XCTAssertEqual(PhotoQuote.parse(json: PhotoQuote.merge(q, into: nil)), q)
        XCTAssertEqual(PhotoQuote.parse(json: PhotoQuote.merge(PhotoQuote(index: 1), into: nil))?.rect, nil)
    }

    func testLabels() {
        XCTAssertEqual(PhotoQuote(index: 2).label(count: 4), "Фото 3 из 4")
        XCTAssertEqual(PhotoQuote(index: 0, rect: [0, 0, 0.5, 0.5]).label(count: 1), "Фрагмент фото")
    }

    func testIgnoresBrokenAreas() {
        XCTAssertNil(PhotoQuote.parse(json: "{\"photo_quote\":{\"index\":-1}}"))
        XCTAssertNil(PhotoQuote.parse(json: "{\"photo_quote\":{\"index\":0,\"x\":2,\"y\":0,\"w\":1,\"h\":1}}")?.rect)
    }
}
