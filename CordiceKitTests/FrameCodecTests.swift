import XCTest
@testable import CordiceKit

final class FrameCodecTests: XCTestCase {
    /// The golden vector from cordice-server/docs/rpc.md §4 (also checked by the server's
    /// `codec::golden_vector_matches_clients` and the web client's codec.test.ts).
    func testGoldenVector() throws {
        var request = Cordice_V1_RpcRequest()
        request.id = 1
        request.method = "messages.send"
        request.payload = Data([0x01, 0x02, 0x03])
        var frame = Cordice_V1_RpcFrame()
        frame.request = request

        let bytes = try FrameCodec.encode(frame, threshold: 0)
        let expected: [UInt8] = [0x0A, 0x16, 0x08, 0x01, 0x12, 0x0D] + Array("messages.send".utf8) + [0x22, 0x03, 0x01, 0x02, 0x03]
        XCTAssertEqual(Array(bytes), expected)
        XCTAssertEqual(try FrameCodec.decode(bytes), frame)
    }

    func testSmallFramesAreNotCompressed() throws {
        var frame = Cordice_V1_RpcFrame()
        frame.ping = Cordice_V1_Ping()
        let bytes = try FrameCodec.encode(frame, threshold: 16)
        let decoded = try Cordice_V1_RpcFrame(serializedBytes: bytes)
        if case .compressed? = decoded.kind { XCTFail("tiny frame must go out raw") }
    }

    func testLargeFramesRoundTripCompressed() throws {
        var request = Cordice_V1_RpcRequest()
        request.id = 7
        request.method = "messages.send"
        request.payload = Data(String(repeating: "привет, Cordice! ", count: 4000).utf8)
        var frame = Cordice_V1_RpcFrame()
        frame.request = request

        let bytes = try FrameCodec.encode(frame, threshold: 1024)
        let outer = try Cordice_V1_RpcFrame(serializedBytes: bytes)
        guard case .compressed(let c)? = outer.kind else { return XCTFail("expected Compressed") }
        XCTAssertEqual(c.codec, .deflateRaw)
        XCTAssertLessThan(bytes.count, request.payload.count)
        XCTAssertEqual(try FrameCodec.decode(bytes), frame)
    }

    func testDecodeRejectsLyingOriginalSize() throws {
        let raw = Data(repeating: 0x41, count: 10_000)
        let packed = try XCTUnwrap(Deflate.compress(raw))
        var compressed = Cordice_V1_Compressed()
        compressed.codec = .deflateRaw
        compressed.originalSize = 100
        compressed.data = packed
        var frame = Cordice_V1_RpcFrame()
        frame.compressed = compressed
        let bytes: Data = try frame.serializedBytes()
        XCTAssertThrowsError(try FrameCodec.decode(bytes))
    }

    func testDecodeRejectsZipBomb() throws {
        var compressed = Cordice_V1_Compressed()
        compressed.codec = .deflateRaw
        compressed.originalSize = UInt32(FrameCodec.maxInboundFrame + 1)
        compressed.data = Data([0x03, 0x00])
        var frame = Cordice_V1_RpcFrame()
        frame.compressed = compressed
        let bytes: Data = try frame.serializedBytes()
        XCTAssertThrowsError(try FrameCodec.decode(bytes)) { error in
            XCTAssertEqual(error as? FrameCodec.Failure, .tooLarge)
        }
    }

    func testPackUsesContainersOfAtMost100() {
        let frames: [Cordice_V1_RpcFrame] = (0..<250).map { i in
            var ping = Cordice_V1_Ping()
            ping.pingID = UInt64(i)
            var frame = Cordice_V1_RpcFrame()
            frame.ping = ping
            return frame
        }
        let packed = FrameCodec.pack(frames)
        XCTAssertEqual(packed.count, 3)
        XCTAssertEqual(packed.flatMap(FrameCodec.items).count, 250)
        XCTAssertEqual(FrameCodec.items(packed[0]).count, 100)
        XCTAssertEqual(FrameCodec.pack(Array(frames.prefix(1))), Array(frames.prefix(1)))
    }

    func testDeflateIsRawDeflate() throws {
        // `printf 'hello hello hello' | python3 -c "import zlib,sys; c=zlib.compressobj(9, zlib.DEFLATED, -15);
        // sys.stdout.buffer.write(c.compress(sys.stdin.buffer.read())+c.flush())" | xxd -i`
        let stream: [UInt8] = [0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x57, 0xC8, 0x40, 0x90, 0x00]
        let out = try Deflate.decompress(Data(stream), originalSize: 17, maxSize: 1024)
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "hello hello hello")
    }
}
