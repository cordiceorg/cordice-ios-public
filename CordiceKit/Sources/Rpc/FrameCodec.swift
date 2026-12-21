import Foundation
import SwiftProtobuf

/// Wire codec: one WebSocket binary message = one serialized `RpcFrame`
/// (cordice-server/docs/rpc.md §4, reference: cordice-web/src/api/codec.ts).
public enum FrameCodec {
    /// Used until `ConnectionConfig.compression_threshold_bytes` is known.
    public static let defaultCompressionThreshold = 16 * 1024
    /// Upper bound for one inbound message after decompression.
    public static let maxInboundFrame = 16 * 1024 * 1024
    /// The server refuses containers with more items (checked before parsing).
    public static let maxContainerItems = 100

    public enum Failure: Error, Equatable {
        case unknownCodec
        case tooLarge
    }

    /// Serializes a frame, wrapping it in `Compressed` above `threshold` bytes when that
    /// makes it smaller. `threshold <= 0` means the default.
    public static func encode(_ frame: Cordice_V1_RpcFrame, threshold: Int) throws -> Data {
        let raw: Data = try frame.serializedBytes()
        let limit = threshold > 0 ? threshold : defaultCompressionThreshold
        guard raw.count > limit, let packed = Deflate.compress(raw), packed.count + 16 < raw.count else {
            return raw
        }
        var compressed = Cordice_V1_Compressed()
        compressed.codec = .deflateRaw
        compressed.originalSize = UInt32(raw.count)
        compressed.data = packed
        var outer = Cordice_V1_RpcFrame()
        outer.compressed = compressed
        return try outer.serializedBytes()
    }

    /// Decodes one WebSocket message, unwrapping `Compressed` (bounded by `maxSize`).
    public static func decode(_ data: Data, maxSize: Int = maxInboundFrame) throws -> Cordice_V1_RpcFrame {
        guard data.count <= maxSize else { throw Failure.tooLarge }
        let frame = try Cordice_V1_RpcFrame(serializedBytes: data)
        guard case .compressed(let c)? = frame.kind else { return frame }
        guard c.codec == .deflateRaw else { throw Failure.unknownCodec }
        guard Int(c.originalSize) <= maxSize else { throw Failure.tooLarge }
        let raw = try Deflate.decompress(c.data, originalSize: Int(c.originalSize), maxSize: maxSize)
        return try Cordice_V1_RpcFrame(serializedBytes: raw)
    }

    /// Packs outgoing frames into as few messages as possible: one frame as is,
    /// several as `Container`s of at most `maxContainerItems`.
    public static func pack(_ frames: [Cordice_V1_RpcFrame]) -> [Cordice_V1_RpcFrame] {
        guard frames.count > 1 else { return frames }
        return stride(from: 0, to: frames.count, by: maxContainerItems).map { start in
            let chunk = Array(frames[start..<min(start + maxContainerItems, frames.count)])
            if chunk.count == 1 { return chunk[0] }
            var container = Cordice_V1_Container()
            container.frames = chunk
            var frame = Cordice_V1_RpcFrame()
            frame.container = container
            return frame
        }
    }

    /// Splits a received frame into its items (a container yields its frames).
    public static func items(_ frame: Cordice_V1_RpcFrame) -> [Cordice_V1_RpcFrame] {
        if case .container(let c)? = frame.kind { return c.frames }
        return [frame]
    }
}
