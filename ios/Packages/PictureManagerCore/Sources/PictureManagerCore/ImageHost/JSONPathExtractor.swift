import Foundation

/// Response body parser, JSONPath extractor, 512 KiB bounded decoder, and multi-format error extractor
/// matching Android `ImageHostClient.kt` 1:1.
public enum JSONPathExtractor {
    /// Hard response read cap (512 KiB) protecting against oversized or malicious responses.
    public static let maxReplyBytes = 512 * 1024
    /// Maximum readable error snippet length returned to UI.
    public static let maxErrorSnippetChars = 120

    /// Extracts a scalar value from `rawBody` using `$raw`, optional `$.` prefix, dot-notation, and `[i]` array
    /// indices.
    /// Returns trimmed string representations for String, Bool (`"true"`/`"false"`), and Number values, or `""` on
    /// miss.
    public static func extract(rawBody: String, dotPath: String) -> String {
        let body = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = dotPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return "" }
        if path == "$raw" {
            return unwrapRawText(body)
        }
        guard !path.isEmpty else { return "" }

        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: Data(body.utf8), options: [.fragmentsAllowed])
        } catch {
            return ""
        }

        let withoutRootPrefix = path.hasPrefix("$.") ? String(path.dropFirst(2)) : path
        let normalizedPath = withoutRootPrefix.replacingOccurrences(
            of: #"\[(\d+)\]"#,
            with: ".$1",
            options: .regularExpression
        )
        let segments = normalizedPath
            .split(separator: ".")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !segments.isEmpty else { return "" }

        var current: Any? = root
        for segment in segments {
            if let dict = current as? [String: Any] {
                current = dict[segment]
            } else if let array = current as? [Any] {
                guard let idx = Int(segment), idx >= 0, idx < array.count else {
                    return ""
                }
                current = array[idx]
            } else {
                return ""
            }
            if current == nil || current is NSNull {
                return ""
            }
        }

        return scalarToString(current)
    }

    /// Decodes response bytes bounded to `maxBytes` (default 512 KiB), trimming any split trailing UTF-8 sequence.
    public static func decodeBoundedBody(from data: Data, maxBytes: Int = maxReplyBytes) -> String {
        guard !data.isEmpty, maxBytes > 0 else { return "" }
        if data.count <= maxBytes {
            return decodeUTF8Lossy(data)
        }
        var slice = data.prefix(maxBytes)
        slice = trimIncompleteTrailingUTF8(slice)
        return decodeUTF8Lossy(slice)
    }

    private static func decodeUTF8Lossy(_ bytes: Data) -> String {
        if let valid = String(data: bytes, encoding: .utf8) {
            return valid
        }
        var result = ""
        result.reserveCapacity(bytes.count)
        var decoder = UTF8()
        var iterator = bytes.makeIterator()
        while true {
            switch decoder.decode(&iterator) {
            case let .scalarValue(scalar):
                result.unicodeScalars.append(scalar)
            case .emptyInput:
                return result
            case .error:
                result.append("\u{FFFD}")
            }
        }
    }

    /// Extracts a concise human-readable error message from HTTP status code and response body.
    /// Priority: JSON (`message` -> `error.message` -> `error` -> `data.error` -> `msg` -> `status_txt`)
    /// -> non-HTML XML (`<Code>` / `<Message>`) -> non-HTML plain text (first 120 chars) -> fallback.
    public static func extractErrorMessage(
        statusCode: Int,
        rawBody: String,
        fallback: String
    ) -> String {
        let trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            if trimmed.hasPrefix("{") {
                let candidateKeys = ["message", "error.message", "error", "data.error", "msg", "status_txt"]
                for key in candidateKeys {
                    let msg = extract(rawBody: trimmed, dotPath: key)
                    if !msg.isEmpty {
                        return "\(String(msg.prefix(maxErrorSnippetChars)))（HTTP \(statusCode)）"
                    }
                }
            } else if trimmed.hasPrefix("<"), !isHTMLDocument(trimmed) {
                let xmlMsg = firstRegexCapture(in: trimmed, pattern: #"<Message>(.*?)</Message>"#)
                let xmlCode = firstRegexCapture(in: trimmed, pattern: #"<Code>(.*?)</Code>"#)
                let combined = [xmlCode, xmlMsg].filter { !$0.isEmpty }.joined(separator: ": ")
                if !combined.isEmpty {
                    return "\(String(combined.prefix(maxErrorSnippetChars)))（HTTP \(statusCode)）"
                }
            } else if !isHTMLDocument(trimmed) {
                let collapsed = trimmed.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                return "\(String(collapsed.prefix(maxErrorSnippetChars)))（HTTP \(statusCode)）"
            }
        }
        return statusCode > 0 ? "\(fallback)（HTTP \(statusCode)）" : fallback
    }

    /// Parses a JSON string safely into a dictionary if it begins with `{`.
    public static func parseJSONObjectSafe(_ raw: String) -> [String: Any]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{") else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any]
    }

    /// Parses a JSON object of stringifiable key-value pairs (used for Custom HTTP `headers_json` & `extra_form_json`).
    public static func parseKeyValueJSON(
        _ raw: String,
        label: String
    ) -> (pairs: [(String, String)], error: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], nil) }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
            return ([], "\(label)格式无效")
        }
        let sortedKeys = obj.keys.sorted()
        var pairs: [(String, String)] = []
        pairs.reserveCapacity(sortedKeys.count)
        for rawKey in sortedKeys {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            let rawValue = obj[rawKey]
            let valueStr: String = if rawValue == nil || rawValue is NSNull {
                ""
            } else if let str = rawValue as? String {
                str
            } else if let num = rawValue as? NSNumber {
                if CFGetTypeID(num) == CFBooleanGetTypeID() {
                    num.boolValue ? "true" : "false"
                } else {
                    num.stringValue
                }
            } else if let rawValue {
                String(describing: rawValue)
            } else {
                ""
            }
            pairs.append((key, valueStr))
        }
        return (pairs, nil)
    }

    /// Reads a boolean from a parsed JSON dictionary matching `org.json.JSONObject.optBoolean`.
    public static func optBool(_ json: [String: Any], key: String, default defaultValue: Bool = false) -> Bool {
        guard let raw = json[key], !(raw is NSNull) else { return defaultValue }
        if let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
            return num.boolValue
        }
        if let str = raw as? String {
            let lower = str.lowercased()
            if lower == "true" { return true }
            if lower == "false" { return false }
        }
        return defaultValue
    }

    /// Reads a string from a parsed JSON dictionary matching `org.json.JSONObject.optString`.
    public static func optString(_ json: [String: Any], key: String) -> String {
        guard let raw = json[key], !(raw is NSNull) else { return "" }
        if let str = raw as? String {
            return str
        }
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        return ""
    }

    /// Unwraps `$raw` text responses (JSON quoted string or first non-empty line).
    public static func unwrapRawText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            if let decoded = (try? JSONSerialization.jsonObject(
                with: Data(trimmed.utf8),
                options: [.fragmentsAllowed]
            )) as? String {
                return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if let firstLine = trimmed.split(whereSeparator: \.isNewline).first {
            return String(firstLine).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private static func scalarToString(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "" }
        if let str = value as? String {
            return str.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        return ""
    }

    private static func isHTMLDocument(_ trimmed: String) -> Bool {
        let prefix = trimmed.prefix(10).lowercased()
        return prefix.hasPrefix("<!doctype") || prefix.hasPrefix("<html")
    }

    private static func firstRegexCapture(in text: String, pattern: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.dotMatchesLineSeparators]
        ) else {
            return ""
        }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1
        else {
            return ""
        }
        let captureRange = match.range(at: 1)
        guard captureRange.location != NSNotFound else { return "" }
        return nsText.substring(with: captureRange).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func trimIncompleteTrailingUTF8(_ slice: Data) -> Data {
        guard !slice.isEmpty else { return slice }
        // Inspect up to the last 4 bytes to see if the final multi-byte UTF-8 character was cut off.
        let count = slice.count
        var trailingContinuations = 0
        var idx = count - 1
        while idx >= max(0, count - 4) {
            let byte = slice[slice.index(slice.startIndex, offsetBy: idx)]
            if (byte & 0xC0) == 0x80 {
                trailingContinuations += 1
                idx -= 1
            } else {
                let expectedLength: Int
                if (byte & 0x80) == 0x00 {
                    expectedLength = 1
                } else if (byte & 0xE0) == 0xC0 {
                    expectedLength = 2
                } else if (byte & 0xF0) == 0xE0 {
                    expectedLength = 3
                } else if (byte & 0xF8) == 0xF0 {
                    expectedLength = 4
                } else {
                    return slice
                }
                let actualLength = 1 + trailingContinuations
                if actualLength < expectedLength {
                    return slice.prefix(idx)
                }
                return slice
            }
        }
        return slice
    }
}
