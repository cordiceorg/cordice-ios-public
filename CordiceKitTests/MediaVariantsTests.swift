import XCTest
@testable import CordiceKit

/// Layer 22: server copies of a photo, a video's poster and `UpdateFileVariants`.
final class MediaVariantsTests: XCTestCase {
    private func size(_ type: String, _ w: Int32, _ h: Int32) -> Cordice_V1_PhotoSize {
        var s = Cordice_V1_PhotoSize()
        s.type = type
        s.width = w
        s.height = h
        s.size = Int64(w) * Int64(h) / 10
        return s
    }

    private func photo(_ sizes: [Cordice_V1_PhotoSize]) -> MediaRef? {
        var p = Cordice_V1_Photo()
        p.fileID = 7
        p.contentType = "image/jpeg"
        p.width = 4000
        p.height = 3000
        p.sizes = sizes
        var mp = Cordice_V1_MessageMediaPhoto()
        mp.photo = p
        var m = Cordice_V1_MessageMedia()
        m.photo = mp
        return MediaRef(m)
    }

    func testFeedTakesTheSmallestCopyThatCovers() throws {
        let ref = try XCTUnwrap(photo([size("w", 2560, 1920), size("y", 1280, 960), size("x", 800, 600), size("m", 320, 240)]))
        XCTAssertEqual(ref.sizes.map(\.type), ["w", "y", "x", "m"])
        XCTAssertEqual(ref.sizeType(forPixels: 300), "m")
        XCTAssertEqual(ref.sizeType(forPixels: 750), "x")
        XCTAssertEqual(ref.sizeType(forPixels: 1000), "y")
        // Larger than every copy: the original.
        XCTAssertNil(ref.sizeType(forPixels: 3000))
    }

    func testNoCopiesMeansTheOriginal() throws {
        let ref = try XCTUnwrap(photo([]))
        XCTAssertNil(ref.sizeType(forPixels: 750))
    }

    func testFileVariantsFillThePosterAndTheFlag() {
        var ref = MediaRef(kind: .video, fileID: 9, reference: Data(), contentType: "video/mp4", size: 1000)
        var message = ChatMessage(id: 1, conversationID: 2, authorID: 3, text: "", createdAt: Date())
        message.media = ref
        XCTAssertNil(ref.posterType)

        var u = Cordice_V1_UpdateFileVariants()
        u.fileID = 9
        u.thumbs = [size("m", 320, 180)]
        u.streamable = true
        u.size = 1016
        XCTAssertTrue(message.carries(fileID: 9))
        XCTAssertTrue(message.apply(u))
        XCTAssertEqual(message.media?.posterType, "m")
        XCTAssertEqual(message.media?.streamable, true)
        XCTAssertEqual(message.media?.size, 1016)

        // Another file: nothing changes.
        u.fileID = 10
        ref = message.media!
        XCTAssertFalse(message.apply(u))
        XCTAssertEqual(message.media, ref)
    }
}
