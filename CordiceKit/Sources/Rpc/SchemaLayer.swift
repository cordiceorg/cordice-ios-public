import Foundation

public enum SchemaLayer {
    /// The layer this client was generated from: the highest `SchemaLayer` value.
    public static let client: UInt32 = {
        UInt32(Cordice_V1_SchemaLayer.allCases.map(\.rawValue).max() ?? 1)
    }()

    /// The server's accepted range from a `LAYER_INVALID` message. The server words it
    /// as «Слой 7 не поддерживается: сервер принимает слои 1–6. Обновите приложение»
    /// (cordice-rpc `layer_invalid`); the error carries no structured range.
    public static func supportedRange(fromMessage message: String) -> ClosedRange<UInt32>? {
        let pattern = #"(\d+)\s*[–—-]\s*(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = message as NSString
        guard let match = regex.matches(in: message, range: NSRange(location: 0, length: ns.length)).last,
              match.numberOfRanges == 3,
              let low = UInt32(ns.substring(with: match.range(at: 1))),
              let high = UInt32(ns.substring(with: match.range(at: 2))),
              low <= high
        else { return nil }
        return low...high
    }

    /// The layer to retry `rpc.initConnection` with after `LAYER_INVALID`, if any: an
    /// older server's highest layer when it is below ours.
    public static func fallback(after error: RpcError, current: UInt32) -> UInt32? {
        guard error.type == "LAYER_INVALID",
              let range = supportedRange(fromMessage: error.message),
              range.upperBound >= 1, range.upperBound < current
        else { return nil }
        return range.upperBound
    }
}
