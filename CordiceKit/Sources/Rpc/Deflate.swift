import Compression
import Foundation

/// Raw DEFLATE (RFC 1951) — the `Compressed` codec `COMPRESSION_DEFLATE_RAW`.
///
/// Apple's `COMPRESSION_ZLIB` is raw DEFLATE without the zlib header/trailer (see the
/// `compression_algorithm` docs), which is exactly what the server's `flate2` and the
/// browser's `CompressionStream("deflate-raw")` produce.
public enum Deflate {
    public enum Failure: Error, Equatable {
        case tooLarge
        case corrupt
    }

    /// Compresses `data`; nil when the output would not be smaller (send it raw then).
    public static func compress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count
        var output = [UInt8](repeating: 0, count: capacity)
        let written = data.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
            guard let base = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return output.withUnsafeMutableBufferPointer { dst -> Int in
                guard let out = dst.baseAddress else { return 0 }
                return compression_encode_buffer(out, capacity, base, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0, written < data.count else { return nil }
        return Data(output.prefix(written))
    }

    /// Inflates exactly `originalSize` bytes, refusing anything above `maxSize`
    /// (zip-bomb guard) and any stream whose real size differs from the declared one.
    public static func decompress(_ data: Data, originalSize: Int, maxSize: Int) throws -> Data {
        guard originalSize <= maxSize else { throw Failure.tooLarge }
        guard originalSize > 0 else { return Data() }
        // One spare byte: a stream longer than declared fills it and is rejected.
        let capacity = originalSize + 1
        var output = [UInt8](repeating: 0, count: capacity)
        let written = data.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
            guard let base = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return output.withUnsafeMutableBufferPointer { dst -> Int in
                guard let out = dst.baseAddress else { return 0 }
                return compression_decode_buffer(out, capacity, base, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == originalSize else { throw Failure.corrupt }
        return Data(output.prefix(written))
    }
}
