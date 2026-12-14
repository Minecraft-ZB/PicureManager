import Foundation

/// Strict RFC 3986 percent-encoder (`A-Za-z0-9-._~` unreserved; spaces encoded as `%20`, never `+`).
///
/// Used for:
/// - `X-Folder` and `X-Filename` upload headers
/// - URL query parameter keys and values
/// - Single path segments such as `DELETE /api/quick-tags/:tag`
public enum RFC3986Encoder {
    private static let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)

    /// Encodes a string strictly according to RFC 3986 Section 2.3 unreserved characters.
    public static func encode(_ value: String) -> String {
        guard !value.isEmpty else { return "" }
        var output: [UInt8] = []
        output.reserveCapacity(value.utf8.count * 2)
        for byte in value.utf8 {
            if isUnreserved(byte) {
                output.append(byte)
            } else {
                output.append(0x25) // '%'
                output.append(hexDigits[Int(byte >> 4)])
                output.append(hexDigits[Int(byte & 0x0F)])
            }
        }
        return String(bytes: output, encoding: .utf8) ?? ""
    }

    /// Encodes each path segment according to RFC 3986 while preserving `/` path separators.
    public static func encodePath(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        return path
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { encode(String($0)) }
            .joined(separator: "/")
    }

    /// Encodes ordered `(name, value)` query pairs using strict RFC 3986 `%20` encoding.
    public static func encodeQuery(_ items: [(String, String)]) -> String {
        items
            .map { "\(encode($0.0))=\(encode($0.1))" }
            .joined(separator: "&")
    }

    private static func isUnreserved(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) // A-Z
            || (byte >= 0x61 && byte <= 0x7A) // a-z
            || (byte >= 0x30 && byte <= 0x39) // 0-9
            || byte == 0x2D // '-'
            || byte == 0x2E // '.'
            || byte == 0x5F // '_'
            || byte == 0x7E // '~'
    }
}
