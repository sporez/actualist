import Foundation

extension Sequence where Element == UInt8 {
    /// Two lowercase hex digits per byte, as for a SHA-256 digest or random bytes.
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
