import CryptoKit
import Foundation

/// Parsed and normalized S3-compatible endpoint target for AWS Signature Version 4 signing.
public struct S3Target: Sendable, Hashable {
    public let endpointURL: URL
    public let rawQuery: String?
    public let scheme: String
    public let authority: String
    public let basePath: String
    public let bucket: String
    public let region: String
    public let accessKey: String
    public let secretKey: String
    public let pathStyle: Bool

    public init(
        endpointURL: URL,
        rawQuery: String? = nil,
        scheme: String,
        authority: String,
        basePath: String,
        bucket: String,
        region: String,
        accessKey: String,
        secretKey: String,
        pathStyle: Bool
    ) {
        self.endpointURL = endpointURL
        self.rawQuery = rawQuery
        self.scheme = scheme
        self.authority = authority
        self.basePath = basePath
        self.bucket = bucket
        self.region = region
        self.accessKey = accessKey
        self.secretKey = secretKey
        self.pathStyle = pathStyle
    }

    /// Parses an `ImageHostProfile` into a validated `S3Target` matching Android `parseS3Target`.
    public static func parse(from profile: ImageHostProfile) -> S3Target? {
        let rawEndpoint = trimTrailingSlashes(profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines))
        let bucket = trimSlashes(profile.bucketOrRepo.trimmingCharacters(in: .whitespacesAndNewlines))
        let accessKey = profile.accessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretKey = profile.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawEndpoint.isEmpty, !bucket.isEmpty, !accessKey.isEmpty, !secretKey.isEmpty,
              let components = URLComponents(string: rawEndpoint),
              let url = URL(string: rawEndpoint),
              let rawScheme = components.scheme?.lowercased(),
              rawScheme == "http" || rawScheme == "https",
              let rawHost = components.host?.lowercased(),
              !rawHost.isEmpty
        else {
            return nil
        }

        let formattedHost: String = if rawHost.contains(":"), !rawHost.hasPrefix("[") {
            "[\(rawHost)]"
        } else {
            rawHost
        }

        let authority: String
        if let port = components.port, port > 0 {
            let isDefaultPort = (rawScheme == "http" && port == 80) || (rawScheme == "https" && port == 443)
            authority = isDefaultPort ? formattedHost : "\(formattedHost):\(port)"
        } else {
            authority = formattedHost
        }

        let trimmedRegion = profile.regionOrBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let region = trimmedRegion.isEmpty ? "auto" : trimmedRegion
        let basePath = trimTrailingSlashes(components.path)

        return S3Target(
            endpointURL: url,
            rawQuery: components.percentEncodedQuery,
            scheme: rawScheme,
            authority: authority,
            basePath: basePath,
            bucket: bucket,
            region: region,
            accessKey: accessKey,
            secretKey: secretKey,
            pathStyle: profile.pathStyle
        )
    }

    private static func trimTrailingSlashes(_ value: String) -> String {
        var result = value
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func trimSlashes(_ value: String) -> String {
        var result = value
        while result.hasPrefix("/") {
            result.removeFirst()
        }
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}

/// Constructed S3 request URL, `Host` header value, and canonical URI path.
public struct S3RequestSpec: Sendable, Hashable {
    public let requestURL: String
    public let hostHeader: String
    public let canonicalURI: String

    public init(requestURL: String, hostHeader: String, canonicalURI: String) {
        self.requestURL = requestURL
        self.hostHeader = hostHeader
        self.canonicalURI = canonicalURI
    }
}

/// Complete AWS SigV4 signing output, including HTTP headers and deterministic signing intermediates for verification.
public struct AWSSigV4SignedRequest: Sendable, Hashable {
    public let headers: [String: String]
    public let hostHeader: String
    public let amzDate: String
    public let dateStamp: String
    public let credentialScope: String
    public let signedHeaders: String
    public let canonicalRequest: String
    public let stringToSign: String
    public let signature: String
    public let authorization: String

    public init(
        headers: [String: String],
        hostHeader: String,
        amzDate: String,
        dateStamp: String,
        credentialScope: String,
        signedHeaders: String,
        canonicalRequest: String,
        stringToSign: String,
        signature: String,
        authorization: String
    ) {
        self.headers = headers
        self.hostHeader = hostHeader
        self.amzDate = amzDate
        self.dateStamp = dateStamp
        self.credentialScope = credentialScope
        self.signedHeaders = signedHeaders
        self.canonicalRequest = canonicalRequest
        self.stringToSign = stringToSign
        self.signature = signature
        self.authorization = authorization
    }
}

/// Pure CryptoKit AWS Signature Version 4 signer matching Android `ImageHostClient.kt` byte-for-byte.
/// Supports S3, Cloudflare R2, Aliyun OSS, Tencent COS, and MinIO in both Path-Style and Virtual-Host modes.
public enum AWSSigV4Signer {
    public static let emptySHA256Hex = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    public static let streamBufferBytes = 64 * 1024

    private static let hexUpperTable: [UInt8] = Array("0123456789ABCDEF".utf8)
    private static let hexLowerTable: [UInt8] = Array("0123456789abcdef".utf8)

    private static let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return cal
    }()

    /// Resolves the virtual-hosted domain (`<bucket>.<authority>`), avoiding duplicate bucket prefixes.
    public static func resolveVirtualHost(for target: S3Target) -> String {
        let bucketLower = target.bucket.lowercased()
        if target.authority.hasPrefix("\(bucketLower).") {
            return target.authority
        }
        return "\(bucketLower).\(target.authority)"
    }

    /// Builds an object-level request (`PUT` / `DELETE` / `GET`) for either Path-Style or Virtual-Host mode.
    public static func buildObjectRequest(target: S3Target, encodedKey: String) -> S3RequestSpec {
        let encodedBase = encodeObjectPath(target.basePath)
        let basePrefix = encodedBase.isEmpty ? "" : "/\(encodedBase)"
        if target.pathStyle {
            let uriPath = "\(basePrefix)/\(rfc3986Encode(target.bucket))/\(encodedKey)"
            let url = appendQuery("\(target.scheme)://\(target.authority)\(uriPath)", rawQuery: target.rawQuery)
            return S3RequestSpec(requestURL: url, hostHeader: target.authority, canonicalURI: uriPath)
        } else {
            let host = resolveVirtualHost(for: target)
            let uriPath = "\(basePrefix)/\(encodedKey)"
            let url = appendQuery("\(target.scheme)://\(host)\(uriPath)", rawQuery: target.rawQuery)
            return S3RequestSpec(requestURL: url, hostHeader: host, canonicalURI: uriPath)
        }
    }

    /// Builds a bucket-level `HEAD` request for connectivity and region validation.
    public static func buildBucketHeadRequest(target: S3Target) -> S3RequestSpec {
        let encodedBase = encodeObjectPath(target.basePath)
        let basePrefix = encodedBase.isEmpty ? "" : "/\(encodedBase)"
        if target.pathStyle {
            let uriPath = "\(basePrefix)/\(rfc3986Encode(target.bucket))"
            let url = appendQuery("\(target.scheme)://\(target.authority)\(uriPath)", rawQuery: target.rawQuery)
            return S3RequestSpec(requestURL: url, hostHeader: target.authority, canonicalURI: uriPath)
        } else {
            let host = resolveVirtualHost(for: target)
            let uriPath = basePrefix.isEmpty ? "/" : "\(basePrefix)/"
            let url = appendQuery("\(target.scheme)://\(host)\(uriPath)", rawQuery: target.rawQuery)
            return S3RequestSpec(requestURL: url, hostHeader: host, canonicalURI: uriPath)
        }
    }

    /// Computes AWS SigV4 signature and headers (`x-amz-content-sha256`, `x-amz-date`, `Authorization`).
    /// By default signs exact canonical headers `host;x-amz-content-sha256;x-amz-date`.
    public static func sign(
        method: String,
        canonicalURI: String,
        canonicalQuery: String,
        hostHeader: String,
        payloadHashHex: String,
        target: S3Target,
        date: Date = Date(),
        service: String = "s3",
        additionalSignedHeaders: [String: String] = [:]
    ) -> AWSSigV4SignedRequest {
        let timestamps = amzTimestamps(for: date)
        return sign(
            method: method,
            canonicalURI: canonicalURI,
            canonicalQuery: canonicalQuery,
            hostHeader: hostHeader,
            payloadHashHex: payloadHashHex,
            accessKey: target.accessKey,
            secretKey: target.secretKey,
            region: target.region,
            service: service,
            amzDate: timestamps.amzDate,
            dateStamp: timestamps.dateStamp,
            additionalSignedHeaders: additionalSignedHeaders
        )
    }

    /// Low-level deterministic AWS SigV4 signer accepting explicit UTC `amzDate` / `dateStamp`.
    public static func sign(
        method: String,
        canonicalURI: String,
        canonicalQuery: String,
        hostHeader: String,
        payloadHashHex: String,
        accessKey: String,
        secretKey: String,
        region: String,
        service: String = "s3",
        amzDate: String,
        dateStamp: String,
        additionalSignedHeaders: [String: String] = [:]
    ) -> AWSSigV4SignedRequest {
        var headerMap: [String: String] = [:]
        for (rawKey, rawValue) in additionalSignedHeaders {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            headerMap[key] = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        headerMap["host"] = hostHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        headerMap["x-amz-content-sha256"] = payloadHashHex.trimmingCharacters(in: .whitespacesAndNewlines)
        headerMap["x-amz-date"] = amzDate.trimmingCharacters(in: .whitespacesAndNewlines)

        let sortedKeys = headerMap.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var canonicalHeaders = ""
        for key in sortedKeys {
            if let value = headerMap[key] {
                canonicalHeaders += "\(key):\(value)\n"
            }
        }
        let signedHeaders = sortedKeys.joined(separator: ";")
        let normalizedURI = canonicalURI.isEmpty ? "/" : canonicalURI

        let canonicalRequest =
            "\(method)\n"
                + "\(normalizedURI)\n"
                + "\(canonicalQuery)\n"
                + "\(canonicalHeaders)\n"
                + "\(signedHeaders)\n"
                + "\(payloadHashHex)"

        let credentialScope = "\(dateStamp)/\(region)/\(service)/aws4_request"
        let canonicalRequestHash = sha256Hex(data: Data(canonicalRequest.utf8))
        let stringToSign =
            "AWS4-HMAC-SHA256\n"
                + "\(amzDate)\n"
                + "\(credentialScope)\n"
                + "\(canonicalRequestHash)"

        let kDate = hmacSHA256(key: Data("AWS4\(secretKey)".utf8), message: dateStamp)
        let kRegion = hmacSHA256(key: kDate, message: region)
        let kService = hmacSHA256(key: kRegion, message: service)
        let kSigning = hmacSHA256(key: kService, message: "aws4_request")
        let signature = hexLower(hmacSHA256(key: kSigning, message: stringToSign))

        let authorization =
            "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(credentialScope), "
                + "SignedHeaders=\(signedHeaders), Signature=\(signature)"

        let headers: [String: String] = [
            "x-amz-content-sha256": payloadHashHex,
            "x-amz-date": amzDate,
            "Authorization": authorization,
        ]

        return AWSSigV4SignedRequest(
            headers: headers,
            hostHeader: hostHeader,
            amzDate: amzDate,
            dateStamp: dateStamp,
            credentialScope: credentialScope,
            signedHeaders: signedHeaders,
            canonicalRequest: canonicalRequest,
            stringToSign: stringToSign,
            signature: signature,
            authorization: authorization
        )
    }

    /// Formats UTC `(amzDate: yyyyMMdd'T'HHmmss'Z', dateStamp: yyyyMMdd)` deterministically without `DateFormatter`.
    public static func amzTimestamps(for date: Date = Date()) -> (amzDate: String, dateStamp: String) {
        let comps = utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0

        let dateStamp = String(format: "%04d%02d%02d", year, month, day)
        let amzDate = String(format: "%04d%02d%02dT%02d%02d%02dZ", year, month, day, hour, minute, second)
        return (amzDate, dateStamp)
    }

    /// Computes lowercase SHA-256 hex of a local file in 64 KiB streaming chunks (zero full-file buffering).
    public static func sha256Hex(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer {
            try? handle.close()
        }
        var hasher = SHA256()
        while true {
            guard let chunk = try handle.read(upToCount: streamBufferBytes), !chunk.isEmpty else {
                break
            }
            hasher.update(data: chunk)
        }
        return hexLower(Data(hasher.finalize()))
    }

    /// Computes lowercase SHA-256 hex of in-memory `Data`.
    public static func sha256Hex(data: Data) -> String {
        hexLower(Data(SHA256.hash(data: data)))
    }

    /// Computes raw HMAC-SHA256 bytes using CryptoKit.
    public static func hmacSHA256(key: Data, message: String) -> Data {
        let symmetricKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: symmetricKey)
        return Data(mac)
    }

    /// Encodes a slash-separated object path by RFC 3986 encoding each non-empty segment.
    public static func encodeObjectPath(_ path: String) -> String {
        var trimmed = path
        while trimmed.hasPrefix("/") {
            trimmed.removeFirst()
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { rfc3986Encode(String($0)) }
            .joined(separator: "/")
    }

    /// Strict RFC 3986 percent-encoding (`A-Z a-z 0-9 - _ . ~` unreserved, space -> `%20`, uppercase hex).
    public static func rfc3986Encode(_ value: String) -> String {
        let bytes = Array(value.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + bytes.count / 3)
        for byte in bytes {
            if isUnreservedRFC3986Byte(byte) {
                out.append(byte)
            } else {
                out.append(0x25) // '%'
                out.append(hexUpperTable[Int(byte >> 4)])
                out.append(hexUpperTable[Int(byte & 0x0F)])
            }
        }
        return String(bytes: out, encoding: .utf8) ?? ""
    }

    /// Canonicalizes an optional raw query string per AWS SigV4 spec (matching Android `canonicalizeQuery`).
    public static func canonicalizeQuery(_ rawQuery: String?) -> String {
        let query = rawQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !query.isEmpty else { return "" }

        let pairs: [(String, String)] = query
            .split(separator: "&", omittingEmptySubsequences: true)
            .map { part in
                if let eqIdx = part.firstIndex(of: "=") {
                    let rawKey = String(part[..<eqIdx])
                    let rawValue = String(part[part.index(after: eqIdx)...])
                    return (rfc3986Encode(percentDecode(rawKey)), rfc3986Encode(percentDecode(rawValue)))
                } else {
                    return (rfc3986Encode(percentDecode(String(part))), "")
                }
            }
            .sorted { lhs, rhs in
                if lhs.0 != rhs.0 {
                    return lhs.0.utf8.lexicographicallyPrecedes(rhs.0.utf8)
                }
                return lhs.1.utf8.lexicographicallyPrecedes(rhs.1.utf8)
            }

        return pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    /// Decodes `%XX` escape sequences and `+` spaces in raw query components.
    public static func percentDecode(_ value: String) -> String {
        guard value.contains("%") || value.contains("+") else {
            return value
        }
        let bytes = Array(value.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x25, index + 2 < bytes.count,
               let hi = hexNibble(bytes[index + 1]),
               let lo = hexNibble(bytes[index + 2]) {
                out.append((hi << 4) | lo)
                index += 3
                continue
            }
            if byte == 0x2B { // '+'
                out.append(0x20) // ' '
            } else {
                out.append(byte)
            }
            index += 1
        }
        return String(bytes: out, encoding: .utf8) ?? ""
    }

    private static func appendQuery(_ url: String, rawQuery: String?) -> String {
        let query = rawQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return query.isEmpty ? url : "\(url)?\(query)"
    }

    private static func isUnreservedRFC3986Byte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x41 ... 0x5A, // A-Z
             0x61 ... 0x7A, // a-z
             0x30 ... 0x39, // 0-9
             0x2D, // '-'
             0x5F, // '_'
             0x2E, // '.'
             0x7E: // '~'
            true
        default:
            false
        }
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30 ... 0x39:
            byte - 0x30
        case 0x41 ... 0x46:
            byte - 0x41 + 10
        case 0x61 ... 0x66:
            byte - 0x61 + 10
        default:
            nil
        }
    }

    private static func hexLower(_ data: Data) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(data.count * 2)
        for byte in data {
            out.append(hexLowerTable[Int(byte >> 4)])
            out.append(hexLowerTable[Int(byte & 0x0F)])
        }
        return String(bytes: out, encoding: .utf8) ?? ""
    }
}
