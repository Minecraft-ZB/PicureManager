import Foundation

/// Temporary upload payload file prepared on disk for `URLSession.uploadTask(with:fromFile:)`.
/// Always invoke `cleanup()` in a `defer` block once the upload finishes.
public struct PreparedUploadFile: Sendable {
    public let fileURL: URL
    public let contentType: String
    public let contentLength: Int64
    public let boundary: String

    public init(
        fileURL: URL,
        contentType: String,
        contentLength: Int64,
        boundary: String = ""
    ) {
        self.fileURL = fileURL
        self.contentType = contentType
        self.contentLength = contentLength
        self.boundary = boundary
    }

    public func cleanup() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// Low-memory streaming payload builders for image host uploads:
/// 1. 64 KiB chunked `multipart/form-data` builder to temporary file;
/// 2. 48 KiB chunked Base64 JSON builder for GitHub Contents API (eliminating ~100 MB peak RAM on 25 MB uploads).
public enum MultipartStreamBuilder {
    /// 64 KiB streaming chunk size for multipart file copy.
    public static let multipartChunkBytes = 64 * 1024
    /// 48 KiB streaming chunk size (exact multiple of 3 bytes -> zero intermediate Base64 `=` padding).
    public static let githubBase64ChunkBytes = 48 * 1024

    /// Builds a `multipart/form-data` request body on disk by streaming `fileURL` in 64 KiB chunks.
    public static func buildMultipartFile(
        textFields: [(name: String, value: String)],
        fileField: String,
        fileURL: URL,
        fileName: String,
        mimeType: String,
        boundary: String? = nil,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) throws -> PreparedUploadFile {
        let resolvedBoundary = boundary ?? generateBoundary()
        let tempURL = makeTemporaryFileURL(prefix: "pm_multipart_", ext: "body", in: temporaryDirectory)
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)

        do {
            let outputHandle = try FileHandle(forWritingTo: tempURL)
            defer {
                try? outputHandle.close()
            }

            var totalBytes: Int64 = 0

            for (key, value) in textFields {
                let part =
                    "--\(resolvedBoundary)\r\n"
                        + "Content-Disposition: form-data; name=\"\(escapeDisposition(key))\"\r\n"
                        + "\r\n"
                        + "\(value)\r\n"
                let data = Data(part.utf8)
                try outputHandle.write(contentsOf: data)
                totalBytes += Int64(data.count)
            }

            let sanitizedMime = mimeType
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
            let fileHeader =
                "--\(resolvedBoundary)\r\n"
                    + "Content-Disposition: form-data; name=\"\(escapeDisposition(fileField))\"; "
                    + "filename=\"\(escapeDisposition(fileName))\"\r\n"
                    + "Content-Type: \(sanitizedMime)\r\n"
                    + "\r\n"
            let fileHeaderData = Data(fileHeader.utf8)
            try outputHandle.write(contentsOf: fileHeaderData)
            totalBytes += Int64(fileHeaderData.count)

            let inputHandle = try FileHandle(forReadingFrom: fileURL)
            defer {
                try? inputHandle.close()
            }
            while true {
                guard let chunk = try inputHandle.read(upToCount: multipartChunkBytes), !chunk.isEmpty else {
                    break
                }
                try outputHandle.write(contentsOf: chunk)
                totalBytes += Int64(chunk.count)
            }

            let closingData = Data("\r\n--\(resolvedBoundary)--\r\n".utf8)
            try outputHandle.write(contentsOf: closingData)
            totalBytes += Int64(closingData.count)

            return PreparedUploadFile(
                fileURL: tempURL,
                contentType: "multipart/form-data; boundary=\(resolvedBoundary)",
                contentLength: totalBytes,
                boundary: resolvedBoundary
            )
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    /// Streams `fileURL` in 48 KiB (multiple of 3) chunks, Base64-encodes without line wraps,
    /// and writes a complete GitHub Contents API JSON body (`{"message":...,"branch":...,"content":"..."}`)
    /// directly to a temporary file for `URLSession.uploadTask(with:fromFile:)`.
    public static func buildGitHubContentsPutJSON(
        fileURL: URL,
        message: String,
        branch: String,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) throws -> PreparedUploadFile {
        let tempURL = makeTemporaryFileURL(prefix: "pm_github_put_", ext: "json", in: temporaryDirectory)
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)

        do {
            let outputHandle = try FileHandle(forWritingTo: tempURL)
            defer {
                try? outputHandle.close()
            }

            var totalBytes: Int64 = 0

            let prefixString = "{\"message\":\(jsonQuotedString(message)),\"branch\":\(jsonQuotedString(branch)),\"content\":\""
            let prefixData = Data(prefixString.utf8)
            try outputHandle.write(contentsOf: prefixData)
            totalBytes += Int64(prefixData.count)

            let inputHandle = try FileHandle(forReadingFrom: fileURL)
            defer {
                try? inputHandle.close()
            }

            var pending = Data()
            pending.reserveCapacity(githubBase64ChunkBytes + 3)

            while true {
                guard let readChunk = try inputHandle.read(upToCount: githubBase64ChunkBytes), !readChunk.isEmpty else {
                    break
                }
                if pending.isEmpty, readChunk.count.isMultiple(of: 3) {
                    let encoded = readChunk.base64EncodedData()
                    try outputHandle.write(contentsOf: encoded)
                    totalBytes += Int64(encoded.count)
                } else {
                    pending.append(readChunk)
                    let usableCount = (pending.count / 3) * 3
                    if usableCount > 0 {
                        let slice = Data(pending.prefix(usableCount))
                        let encoded = slice.base64EncodedData()
                        try outputHandle.write(contentsOf: encoded)
                        totalBytes += Int64(encoded.count)
                        pending.removeFirst(usableCount)
                    }
                }
            }

            if !pending.isEmpty {
                let encoded = pending.base64EncodedData()
                try outputHandle.write(contentsOf: encoded)
                totalBytes += Int64(encoded.count)
            }

            let suffixData = Data("\"}".utf8)
            try outputHandle.write(contentsOf: suffixData)
            totalBytes += Int64(suffixData.count)

            return PreparedUploadFile(
                fileURL: tempURL,
                contentType: "application/json; charset=utf-8",
                contentLength: totalBytes
            )
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    /// Escapes a `Content-Disposition` parameter value identically to Android `escapeDisposition`.
    public static func escapeDisposition(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\"", with: "_")
    }

    /// Produces an RFC 8259 JSON string literal including surrounding double quotes.
    public static func jsonQuotedString(_ value: String) -> String {
        var out = "\""
        out.reserveCapacity(value.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: // '"'
                out += "\\\""
            case 0x5C: // '\\'
                out += "\\\\"
            case 0x08:
                out += "\\b"
            case 0x0C:
                out += "\\f"
            case 0x0A:
                out += "\\n"
            case 0x0D:
                out += "\\r"
            case 0x09:
                out += "\\t"
            case 0x00 ..< 0x20:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    /// Generates a random boundary string matching Android `----QuBaoBaoBoundary<ms>_<hex6>`.
    public static func generateBoundary() -> String {
        let ms = Int64(Date().timeIntervalSince1970 * 1000)
        return "----QuBaoBaoBoundary\(ms)_\(randomHex6())"
    }

    /// Generates 6 lowercase hex characters.
    public static func randomHex6() -> String {
        let value = UInt32.random(in: 0 ..< 0x1000000)
        return String(format: "%06x", value)
    }

    private static func makeTemporaryFileURL(prefix: String, ext: String, in directory: URL) -> URL {
        let name = "\(prefix)\(UUID().uuidString.lowercased()).\(ext)"
        return directory.appendingPathComponent(name)
    }
}
