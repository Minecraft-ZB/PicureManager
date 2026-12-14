import CryptoKit
import Foundation
import PictureManagerCore
import XCTest

final class AWSSigV4AndImageHostTests: XCTestCase {
    private var tempDir: URL?

    override func setUp() {
        super.setUp()
        ImageHostMockURLProtocol.reset()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pm_imghost_tests_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDir = dir
    }

    override func tearDown() {
        ImageHostMockURLProtocol.reset()
        if let dir = tempDir {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDir = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeClient(fixedDate: Date = Date(timeIntervalSince1970: 1_777_638_645)) -> ImageHostClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ImageHostMockURLProtocol.self]
        return ImageHostClient(configuration: config, dateProvider: { fixedDate })
    }

    private func makeTempFile(name: String, data: Data) throws -> URL {
        let dir = try XCTUnwrap(tempDir)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func makeUTCDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) throws -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let comps = DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        return try XCTUnwrap(cal.date(from: comps))
    }

    // MARK: - 1. AWS SigV4 Deterministic Vector Tests

    func testAWSSigV4OfficialS3GetObjectVector() throws {
        // Public AWS S3 SigV4 documentation example ("Example: GET Object", 2013-05-24T00:00:00Z).
        let docAccessKey = "AKIA" + "IOSFODNN7EXAMPLE"
        let docSecretKey = "wJalrXUtnFEMI/" + "K7MDENG/bPxRfiCYEXAMPLEKEY"
        let date = try makeUTCDate(year: 2013, month: 5, day: 24, hour: 0, minute: 0, second: 0)
        let timestamps = AWSSigV4Signer.amzTimestamps(for: date)
        XCTAssertEqual(timestamps.amzDate, "20130524T000000Z")
        XCTAssertEqual(timestamps.dateStamp, "20130524")

        let signed = AWSSigV4Signer.sign(
            method: "GET",
            canonicalURI: "/test.txt",
            canonicalQuery: "",
            hostHeader: "examplebucket.s3.amazonaws.com",
            payloadHashHex: AWSSigV4Signer.emptySHA256Hex,
            accessKey: docAccessKey,
            secretKey: docSecretKey,
            region: "us-east-1",
            service: "s3",
            amzDate: timestamps.amzDate,
            dateStamp: timestamps.dateStamp,
            additionalSignedHeaders: ["Range": "bytes=0-9"]
        )

        XCTAssertEqual(signed.signedHeaders, "host;range;x-amz-content-sha256;x-amz-date")
        XCTAssertEqual(
            signed.signature,
            "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"
        )
        XCTAssertEqual(
            signed.authorization,
            "AWS4-HMAC-SHA256 Credential=\(docAccessKey)/20130524/us-east-1/s3/aws4_request, "
                + "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, "
                + "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"
        )
    }

    func testAWSSigV4PathStyleNonDefaultPortAndChineseSpaceKey() throws {
        let profile = ImageHostProfile(
            id: "s3_path",
            name: "MinIO",
            type: .s3,
            endpoint: "http://minio.example.test:9000/",
            token: "TESTSKabcdef987654",
            accessKey: "TESTAK123456",
            bucketOrRepo: "my-bucket",
            regionOrBranch: "us-east-1"
        )
        XCTAssertTrue(profile.pathStyle, "S3 profile must default to pathStyle = true")

        let target = try XCTUnwrap(S3Target.parse(from: profile))
        XCTAssertEqual(target.authority, "minio.example.test:9000")

        let encodedKey = AWSSigV4Signer.encodeObjectPath("相册 2026/大G 前杠.jpg")
        XCTAssertEqual(encodedKey, "%E7%9B%B8%E5%86%8C%202026/%E5%A4%A7G%20%E5%89%8D%E6%9D%A0.jpg")

        let spec = AWSSigV4Signer.buildObjectRequest(target: target, encodedKey: encodedKey)
        XCTAssertEqual(spec.hostHeader, "minio.example.test:9000")
        XCTAssertEqual(spec.canonicalURI, "/my-bucket/%E7%9B%B8%E5%86%8C%202026/%E5%A4%A7G%20%E5%89%8D%E6%9D%A0.jpg")
        XCTAssertEqual(
            spec.requestURL,
            "http://minio.example.test:9000/my-bucket/%E7%9B%B8%E5%86%8C%202026/%E5%A4%A7G%20%E5%89%8D%E6%9D%A0.jpg"
        )

        let payloadHash = AWSSigV4Signer.sha256Hex(data: Data("hello-s3-payload".utf8))
        XCTAssertEqual(payloadHash, "a2050371baab9d336376ff4b4a034a286b5ccbaefd662dab73868261c535ac9c")

        let date = try makeUTCDate(year: 2026, month: 5, day: 1, hour: 12, minute: 30, second: 45)
        let signed = AWSSigV4Signer.sign(
            method: "PUT",
            canonicalURI: spec.canonicalURI,
            canonicalQuery: "",
            hostHeader: spec.hostHeader,
            payloadHashHex: payloadHash,
            target: target,
            date: date
        )
        XCTAssertEqual(signed.signedHeaders, "host;x-amz-content-sha256;x-amz-date")
        XCTAssertEqual(
            signed.signature,
            "a4a109cbb2e8eaea31aa4cf10a3e26e7bbdc67df0796095e7918e9de411e4a50"
        )
        XCTAssertEqual(signed.headers["x-amz-date"], "20260501T123045Z")
        XCTAssertEqual(signed.headers["x-amz-content-sha256"], payloadHash)
    }

    func testAWSSigV4VirtualHostAndDefaultPortOmission() throws {
        // Explicit :443 on HTTPS must be omitted from Host header & authority.
        let vhostProfile = ImageHostProfile(
            id: "s3_vhost",
            name: "R2 VHost",
            type: .s3,
            endpoint: "https://s3.example.test:443",
            token: "TESTSKabcdef987654",
            accessKey: "TESTAK123456",
            bucketOrRepo: "photos-bucket",
            regionOrBranch: "",
            pathStyle: false
        )
        let target = try XCTUnwrap(S3Target.parse(from: vhostProfile))
        XCTAssertEqual(target.authority, "s3.example.test")
        XCTAssertEqual(target.region, "auto")

        let headSpec = AWSSigV4Signer.buildBucketHeadRequest(target: target)
        XCTAssertEqual(headSpec.hostHeader, "photos-bucket.s3.example.test")
        XCTAssertEqual(headSpec.canonicalURI, "/")
        XCTAssertEqual(headSpec.requestURL, "https://photos-bucket.s3.example.test/")

        let date = try makeUTCDate(year: 2026, month: 5, day: 1, hour: 12, minute: 30, second: 45)
        let signedHead = AWSSigV4Signer.sign(
            method: "HEAD",
            canonicalURI: headSpec.canonicalURI,
            canonicalQuery: "",
            hostHeader: headSpec.hostHeader,
            payloadHashHex: AWSSigV4Signer.emptySHA256Hex,
            target: target,
            date: date
        )
        XCTAssertEqual(signedHead.signature, "192a8ad5e62d22e2878872fe1db34fa2ab976a0b3e50d044ccf8698b09c16d2d")

        // Verify duplicate bucket prefix is not doubled when endpoint already begins with bucket.
        let prePrefixedProfile = ImageHostProfile(
            id: "s3_vhost_dup",
            type: .s3,
            endpoint: "https://photos-bucket.s3.example.test",
            token: "TESTSKabcdef987654",
            accessKey: "TESTAK123456",
            bucketOrRepo: "photos-bucket",
            pathStyle: false
        )
        let prePrefixedTarget = try XCTUnwrap(S3Target.parse(from: prePrefixedProfile))
        XCTAssertEqual(AWSSigV4Signer.resolveVirtualHost(for: prePrefixedTarget), "photos-bucket.s3.example.test")

        // Explicit :80 on HTTP must be omitted from Host header, and query params canonicalized.
        let http80Profile = ImageHostProfile(
            id: "s3_http80",
            type: .s3,
            endpoint: "http://oss.example.test:80?b=hello+world&a=1",
            token: "TESTSKabcdef987654",
            accessKey: "TESTAK123456",
            bucketOrRepo: "photos-bucket",
            regionOrBranch: "cn-guangzhou",
            pathStyle: true
        )
        let target80 = try XCTUnwrap(S3Target.parse(from: http80Profile))
        XCTAssertEqual(target80.authority, "oss.example.test")
        let canonicalQuery = AWSSigV4Signer.canonicalizeQuery(target80.rawQuery)
        XCTAssertEqual(canonicalQuery, "a=1&b=hello%20world")
        let delSpec = AWSSigV4Signer.buildObjectRequest(target: target80, encodedKey: "202605/demo.png")
        let signedDel = AWSSigV4Signer.sign(
            method: "DELETE",
            canonicalURI: delSpec.canonicalURI,
            canonicalQuery: canonicalQuery,
            hostHeader: delSpec.hostHeader,
            payloadHashHex: AWSSigV4Signer.emptySHA256Hex,
            target: target80,
            date: date
        )
        XCTAssertEqual(signedDel.signature, "0ee3ce5a956f239375e16821c016ee4c5135d5ded47819261521b1fcc307b9de")
    }

    func testStreamingFileSHA256AcrossMultiple64KiBChunks() throws {
        var payload = Data(capacity: 150_000)
        for idx in 0 ..< 150_000 {
            payload.append(UInt8(truncatingIfNeeded: (idx &* 31) ^ (idx >> 3)))
        }
        let fileURL = try makeTempFile(name: "stream_hash.bin", data: payload)
        let streamedHex = try AWSSigV4Signer.sha256Hex(fileURL: fileURL)
        let expectedHex = AWSSigV4Signer.sha256Hex(data: payload)
        XCTAssertEqual(streamedHex, expectedHex)
        XCTAssertEqual(streamedHex.count, 64)
    }

    // MARK: - 2. Streaming Multipart & GitHub Base64 Builder Tests

    func testMultipartStreamBuilderFramingAndCleanup() throws {
        let dir = try XCTUnwrap(tempDir)
        let payload = Data((0 ..< 140_000).map { UInt8(truncatingIfNeeded: $0 % 251) })
        let sourceURL = try makeTempFile(name: "sample.jpg", data: payload)

        let prepared = try MultipartStreamBuilder.buildMultipartFile(
            textFields: [("format", "json"), ("key", "secret\"val")],
            fileField: "source",
            fileURL: sourceURL,
            fileName: "car\"pic.jpg",
            mimeType: "image/jpeg",
            boundary: "----TestBoundary123",
            temporaryDirectory: dir
        )

        let builtData = try Data(contentsOf: prepared.fileURL)
        XCTAssertEqual(Int64(builtData.count), prepared.contentLength)
        XCTAssertEqual(prepared.contentType, "multipart/form-data; boundary=----TestBoundary123")

        let payloadRange = try XCTUnwrap(builtData.range(of: payload))
        let headerPrefix = try XCTUnwrap(String(data: builtData[..<payloadRange.lowerBound], encoding: .utf8))
        XCTAssertTrue(headerPrefix.contains("name=\"format\"\r\n\r\njson\r\n"))
        XCTAssertTrue(headerPrefix.contains("name=\"key\"\r\n\r\nsecret\"val\r\n"))
        XCTAssertTrue(headerPrefix.contains("name=\"source\"; filename=\"car_pic.jpg\""))
        XCTAssertTrue(headerPrefix.contains("Content-Type: image/jpeg\r\n\r\n"))

        let closingSuffix = try XCTUnwrap(String(data: builtData[payloadRange.upperBound...], encoding: .utf8))
        XCTAssertEqual(closingSuffix, "\r\n------TestBoundary123--\r\n")

        prepared.cleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.fileURL.path))
    }

    func testGitHubStreamingBase64JSONExactIntegrityAcrossChunkSizes() throws {
        let dir = try XCTUnwrap(tempDir)
        // Test sizes covering 0 mod 3, 1 mod 3, 2 mod 3, and multiple 48 KiB chunks + tail.
        let sizes = [0, 1, 2, 3, 49152, 49153, 49154, 123_457]
        for size in sizes {
            let payload = Data((0 ..< size).map { UInt8(truncatingIfNeeded: ($0 &* 73 + 17) & 0xFF) })
            let srcURL = try makeTempFile(name: "gh_\(size).bin", data: payload)
            let prepared = try MultipartStreamBuilder.buildGitHubContentsPutJSON(
                fileURL: srcURL,
                message: "Upload \"quote\" \\ test_\(size).png",
                branch: "main",
                temporaryDirectory: dir
            )
            defer { prepared.cleanup() }

            let jsonData = try Data(contentsOf: prepared.fileURL)
            XCTAssertEqual(Int64(jsonData.count), prepared.contentLength)
            let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: jsonData) as? [String: String])
            XCTAssertEqual(obj["message"], "Upload \"quote\" \\ test_\(size).png")
            XCTAssertEqual(obj["branch"], "main")
            let content = try XCTUnwrap(obj["content"])
            XCTAssertFalse(content.contains("\n"))
            XCTAssertFalse(content.contains("\r"))
            XCTAssertEqual(content, payload.base64EncodedString())
            XCTAssertEqual(Data(base64Encoded: content), payload)
        }
    }

    // MARK: - 3. JSONPathExtractor & Error Extractor Tests

    func testJSONPathExtractorAllSyntaxAndScalarTypes() {
        let body = """
        {
          "ok": true,
          "failed": false,
          "zero": 0,
          "one": 1,
          "count": 42,
          "ratio": 3.5,
          "empty": null,
          "data": {
            "items": [
              {"link": "  https://cdn.example.test/0.jpg  "},
              {"link": "https://cdn.example.test/1.jpg"}
            ]
          }
        }
        """
        XCTAssertEqual(
            JSONPathExtractor.extract(rawBody: body, dotPath: "data.items[0].link"),
            "https://cdn.example.test/0.jpg"
        )
        XCTAssertEqual(
            JSONPathExtractor.extract(rawBody: body, dotPath: "$.data.items[1].link"),
            "https://cdn.example.test/1.jpg"
        )
        XCTAssertEqual(JSONPathExtractor.extract(rawBody: body, dotPath: "ok"), "true")
        XCTAssertEqual(JSONPathExtractor.extract(rawBody: body, dotPath: "failed"), "false")
        XCTAssertEqual(JSONPathExtractor.extract(rawBody: body, dotPath: "zero"), "0")
        XCTAssertEqual(JSONPathExtractor.extract(rawBody: body, dotPath: "one"), "1")
        XCTAssertEqual(JSONPathExtractor.extract(rawBody: body, dotPath: "count"), "42")
        XCTAssertEqual(JSONPathExtractor.extract(rawBody: body, dotPath: "ratio"), "3.5")
        XCTAssertEqual(JSONPathExtractor.extract(rawBody: body, dotPath: "empty"), "")
        XCTAssertEqual(JSONPathExtractor.extract(rawBody: body, dotPath: "data.items[9].link"), "")

        // $raw support (quoted JSON string & plain text multiline)
        XCTAssertEqual(
            JSONPathExtractor.extract(rawBody: "\"https://cdn.example.test/quoted.png\"", dotPath: "$raw"),
            "https://cdn.example.test/quoted.png"
        )
        XCTAssertEqual(
            JSONPathExtractor.extract(rawBody: "https://cdn.example.test/raw.png\nsecond-line", dotPath: "$raw"),
            "https://cdn.example.test/raw.png"
        )
    }

    func testBoundedDecoderAndMultiFormatErrorExtractor() {
        // Multi-byte UTF-8 boundary truncation test (3-byte Chinese char "图" straddling limit)
        let chineseText = String(repeating: "图", count: 10) // 30 bytes
        let truncated = JSONPathExtractor.decodeBoundedBody(from: Data(chineseText.utf8), maxBytes: 10)
        XCTAssertEqual(truncated, "图图图")
        XCTAssertFalse(truncated.contains("\u{FFFD}"))

        // JSON error extraction priority
        XCTAssertEqual(
            JSONPathExtractor.extractErrorMessage(
                statusCode: 400,
                rawBody: #"{"error":{"message":"Nested err"},"msg":"Lower"}"#,
                fallback: "默认失败"
            ),
            "Nested err（HTTP 400）"
        )
        XCTAssertEqual(
            JSONPathExtractor.extractErrorMessage(
                statusCode: 403,
                rawBody: #"{"status_txt":"Invalid API key"}"#,
                fallback: "默认失败"
            ),
            "Invalid API key（HTTP 403）"
        )

        // S3 XML error extraction
        let xmlError = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Error>
          <Code>SignatureDoesNotMatch</Code>
          <Message>The request signature we calculated does not match</Message>
        </Error>
        """
        XCTAssertEqual(
            JSONPathExtractor.extractErrorMessage(statusCode: 403, rawBody: xmlError, fallback: "S3 失败"),
            "SignatureDoesNotMatch: The request signature we calculated does not match（HTTP 403）"
        )

        // HTML response falls back cleanly without dumping markup
        XCTAssertEqual(
            JSONPathExtractor.extractErrorMessage(
                statusCode: 502,
                rawBody: "<!DOCTYPE html><html><body>Bad Gateway</body></html>",
                fallback: "上传失败"
            ),
            "上传失败（HTTP 502）"
        )

        // Plain text response clipped to 120 chars
        let longPlain = String(repeating: "A", count: 150)
        XCTAssertEqual(
            JSONPathExtractor.extractErrorMessage(statusCode: 500, rawBody: longPlain, fallback: "上传失败"),
            "\(String(repeating: "A", count: 120))（HTTP 500）"
        )
    }

    // MARK: - 4. All 9 Providers Mock URLProtocol Tests

    func testProvider1SelfHostedUploadDeleteAndConnectionTest() async throws {
        let client = makeClient()
        let fileURL = try makeTempFile(name: "self.jpg", data: Data([0xFF, 0xD8, 0xFF, 0xD9]))
        let profile = ImageHostProfile(id: "self_1", name: "自建", type: .selfHosted)

        let upload = await client.uploadFile(
            profile: profile,
            fileURL: fileURL,
            fileName: "self.jpg",
            mimeType: "image/jpeg"
        )
        XCTAssertFalse(upload.ok)
        XCTAssertEqual(upload.error, "当前服务器图床请使用内置外链通道")

        let record = ExternalShareRecord(
            id: "r1",
            profileId: "self_1",
            profileName: "自建",
            providerType: "self_hosted",
            url: "https://self.example.test/i/abc.jpg"
        )
        let del = await client.deleteRemote(profile: profile, record: record)
        XCTAssertFalse(del.ok)
        XCTAssertEqual(del.message, "自建图床请在服务器外链页撤销")

        ImageHostMockURLProtocol.setHandler { req in
            let url = req.url?.absoluteString ?? ""
            if url == "https://self.example.test/health" {
                return (200, #"{"status":"ok"}"#, [:])
            }
            if url == "https://self.example.test/api/shares?limit=1" {
                if req.value(forHTTPHeaderField: "X-API-Token") == "valid_tok_1234" {
                    return (200, #"{"ok":true,"shares":[]}"#, [:])
                }
                return (401, #"{"error":"Authentication required"}"#, [:])
            }
            return (404, "", [:])
        }

        let okTest = await client.testConnection(
            profile: profile,
            fallbackServerUrl: "https://self.example.test/",
            fallbackToken: "valid_tok_1234"
        )
        XCTAssertTrue(okTest.ok)
        XCTAssertTrue(okTest.message.contains("正常"))

        let badTest = await client.testConnection(
            profile: profile,
            fallbackServerUrl: "https://self.example.test",
            fallbackToken: "wrong"
        )
        XCTAssertFalse(badTest.ok)
        XCTAssertTrue(badTest.message.contains("401"))
    }

    func testProvider2LskyProUploadDeleteAndTokenGuestTests() async throws {
        let client = makeClient()
        let fileURL = try makeTempFile(name: "lsky.png", data: Data("fake-png-bytes".utf8))
        let profile = ImageHostProfile(
            id: "lsky_1",
            name: "兰空",
            type: .lskyPro,
            endpoint: "https://lsky.example.test",
            token: "lsky_secret_tok",
            bucketOrRepo: "2"
        )

        let capturedAuth = LockedBox<String?>(nil)
        let capturedBodyText = LockedBox("")

        ImageHostMockURLProtocol.setHandler { req in
            let path = req.url?.path ?? ""
            let absUrl = req.url?.absoluteString ?? ""
            if req.httpMethod == "POST", path == "/api/v1/upload" {
                capturedAuth.value = req.value(forHTTPHeaderField: "Authorization")
                capturedBodyText
                    .value = String(data: ImageHostMockURLProtocol.readBody(from: req), encoding: .utf8) ?? ""
                let resp = """
                {
                  "status": true,
                  "data": {
                    "key": "abc/key 1",
                    "links": {
                      "url": "https://lsky.example.test/i/1.png",
                      "thumbnail_url": "https://lsky.example.test/t/1.png"
                    }
                  }
                }
                """
                return (200, resp, [:])
            }
            if req.httpMethod == "DELETE", absUrl.contains("/api/v1/images/abc%2Fkey%201") {
                return (200, #"{"status":true}"#, [:])
            }
            if req.httpMethod == "GET", path == "/api/v1/profile" {
                return (200, #"{"status":true,"data":{"name":"alice"}}"#, [:])
            }
            if req.httpMethod == "GET", path == "/api/v1/strategies" {
                return (200, #"{"status":true,"data":{"strategies":[]}}"#, [:])
            }
            return (404, "", [:])
        }

        let upload = await client.uploadFile(
            profile: profile,
            fileURL: fileURL,
            fileName: "lsky.png",
            mimeType: "image/png",
            title: "兰空测试"
        )
        XCTAssertTrue(upload.ok, upload.error)
        XCTAssertEqual(capturedAuth.value, "Bearer lsky_secret_tok")
        XCTAssertTrue(capturedBodyText.value.contains("name=\"strategy_id\"\r\n\r\n2\r\n"))
        XCTAssertTrue(capturedBodyText.value.contains("name=\"file\"; filename=\"lsky.png\""))
        XCTAssertEqual(upload.url, "https://lsky.example.test/i/1.png")
        XCTAssertEqual(upload.deleteToken, "abc/key 1")
        XCTAssertEqual(upload.thumbUrl, "https://lsky.example.test/t/1.png")

        let record = try XCTUnwrap(upload.record)
        let del = await client.deleteRemote(profile: profile, record: record)
        XCTAssertTrue(del.ok, del.message)

        let tokenTest = await client.testConnection(profile: profile)
        XCTAssertTrue(tokenTest.ok)
        XCTAssertTrue(tokenTest.message.contains("alice"))

        let guestProfile = ImageHostProfile(
            id: "lsky_guest",
            name: "兰空游客",
            type: .lskyPro,
            endpoint: "https://lsky.example.test/api/v1/upload",
            token: ""
        )
        let guestTest = await client.testConnection(profile: guestProfile)
        XCTAssertTrue(guestTest.ok)
        XCTAssertTrue(guestTest.message.contains("游客模式"))
    }

    func testProvider3SmmsNoBearerPrefixImageRepeatedDeleteAndTest() async throws {
        let client = makeClient()
        let fileURL = try makeTempFile(name: "smms.jpg", data: Data("smms-img".utf8))
        let profile = ImageHostProfile(
            id: "smms_1",
            name: "SM.MS",
            type: .smms,
            endpoint: "https://smms.example.test/api/v2/upload",
            token: "raw_smms_token_xyz"
        )

        let uploadAuth = LockedBox<String?>(nil)
        let uploadUA = LockedBox<String?>(nil)
        let uploadBody = LockedBox("")
        let returnRepeated = LockedBox(false)
        let testMethod = LockedBox<String?>(nil)
        let testURL = LockedBox<String?>(nil)
        let testAuth = LockedBox<String?>(nil)
        let deleteMethod = LockedBox<String?>(nil)

        ImageHostMockURLProtocol.setHandler { req in
            let url = req.url?.absoluteString ?? ""
            if url == "https://smms.example.test/api/v2/upload" {
                uploadAuth.value = req.value(forHTTPHeaderField: "Authorization")
                uploadUA.value = req.value(forHTTPHeaderField: "User-Agent")
                uploadBody.value = String(data: ImageHostMockURLProtocol.readBody(from: req), encoding: .utf8) ?? ""
                if returnRepeated.value {
                    return (
                        200,
                        #"{"success":false,"code":"image_repeated","message":"Image upload repeated limit","images":"https://cdn.smms.example.test/repeated.jpg"}"#,
                        [:]
                    )
                }
                return (
                    200,
                    #"{"success":true,"code":"success","data":{"url":"https://cdn.smms.example.test/fresh.jpg","delete":"https://smms.example.test/delete/hash123"}}"#,
                    [:]
                )
            }
            if url == "https://smms.example.test/delete/hash123" {
                deleteMethod.value = req.httpMethod
                return (200, #"{"success":true,"message":"File already deleted."}"#, [:])
            }
            if url == "https://smms.example.test/api/v2/profile" {
                testMethod.value = req.httpMethod
                testURL.value = url
                testAuth.value = req.value(forHTTPHeaderField: "Authorization")
                return (200, #"{"success":true,"data":{"username":"smms_user"}}"#, [:])
            }
            return (404, "", [:])
        }

        // Normal upload
        let res1 = await client.uploadFile(
            profile: profile,
            fileURL: fileURL,
            fileName: "smms.jpg",
            mimeType: "image/jpeg"
        )
        XCTAssertTrue(res1.ok, res1.error)
        XCTAssertEqual(uploadAuth.value, "raw_smms_token_xyz", "SM.MS MUST NOT include 'Bearer ' prefix")
        XCTAssertFalse((uploadAuth.value ?? "").hasPrefix("Bearer "))
        XCTAssertTrue((uploadUA.value ?? "").contains("Mozilla/5.0"), "SM.MS MUST send browser User-Agent")
        XCTAssertTrue(uploadBody.value.contains("name=\"smfile\"; filename=\"smms.jpg\""))
        XCTAssertEqual(res1.url, "https://cdn.smms.example.test/fresh.jpg")
        XCTAssertEqual(res1.deleteUrl, "https://smms.example.test/delete/hash123")

        // image_repeated special success branch
        returnRepeated.value = true
        let res2 = await client.uploadFile(
            profile: profile,
            fileURL: fileURL,
            fileName: "smms.jpg",
            mimeType: "image/jpeg"
        )
        XCTAssertTrue(res2.ok, "SM.MS code=='image_repeated' with non-empty images must succeed")
        XCTAssertEqual(res2.url, "https://cdn.smms.example.test/repeated.jpg")

        // Delete via GET deleteUrl
        let del = try await client.deleteRemote(profile: profile, record: XCTUnwrap(res1.record))
        XCTAssertTrue(del.ok)
        XCTAssertEqual(deleteMethod.value, "GET")

        // Test connection via POST /profile
        let test = await client.testConnection(profile: profile)
        XCTAssertTrue(test.ok)
        XCTAssertEqual(testMethod.value, "POST")
        XCTAssertEqual(testURL.value, "https://smms.example.test/api/v2/profile")
        XCTAssertEqual(testAuth.value, "raw_smms_token_xyz")
        XCTAssertTrue(test.message.contains("smms_user"))
    }

    func testProvider4ImgBbUploadManualDeleteAndTest() async throws {
        let client = makeClient()
        let fileURL = try makeTempFile(name: "bb.png", data: Data("imgbb-data".utf8))
        let profile = ImageHostProfile(
            id: "bb_1",
            name: "ImgBB",
            type: .imgbb,
            endpoint: "https://imgbb.example.test/1/upload",
            token: "key+with/special"
        )

        let capturedURL = LockedBox("")
        ImageHostMockURLProtocol.setHandler { req in
            capturedURL.value = req.url?.absoluteString ?? ""
            if req.httpMethod == "POST" {
                let body = """
                {
                  "success": true,
                  "data": {
                    "url": "https://i.ibb.example.test/full.png",
                    "delete_url": "https://ibb.example.test/del/xyz",
                    "thumb": {"url": "https://i.ibb.example.test/thumb.png"}
                  }
                }
                """
                return (200, body, [:])
            }
            if req.httpMethod == "HEAD" {
                return (405, "", [:])
            }
            if req.httpMethod == "GET" {
                return (200, "ok", [:])
            }
            return (404, "", [:])
        }

        let res = await client.uploadFile(
            profile: profile,
            fileURL: fileURL,
            fileName: "bb.png",
            mimeType: "image/png",
            expiresDays: 7
        )
        XCTAssertTrue(res.ok, res.error)
        XCTAssertTrue(capturedURL.value.contains("key=key%2Bwith%2Fspecial"))
        XCTAssertTrue(capturedURL.value.contains("expiration=604800"))
        XCTAssertEqual(res.url, "https://i.ibb.example.test/full.png")
        XCTAssertEqual(res.deleteUrl, "https://ibb.example.test/del/xyz")
        XCTAssertEqual(res.thumbUrl, "https://i.ibb.example.test/thumb.png")

        let del = try await client.deleteRemote(profile: profile, record: XCTUnwrap(res.record))
        XCTAssertFalse(del.ok)
        XCTAssertTrue(del.requiresManualDelete)
        XCTAssertEqual(del.manualDeleteUrl, "https://ibb.example.test/del/xyz")
        XCTAssertEqual(del.message, "ImgBB 需通过删除链接手动删除")

        let test = await client.testConnection(profile: profile)
        XCTAssertTrue(test.ok)
    }

    func testProvider5ImgurBearerFallbackClientIDDeleteAndCreditsTest() async throws {
        let client = makeClient()
        let fileURL = try makeTempFile(name: "imgur.jpg", data: Data("imgur-bytes".utf8))
        let bearerProfile = ImageHostProfile(
            id: "imgur_1",
            name: "Imgur",
            type: .imgur,
            endpoint: "https://imgur.example.test/3/image",
            token: "oauth_bearer_tok",
            accessKey: "client_id_fallback"
        )
        let clientIdProfile = ImageHostProfile(
            id: "imgur_2",
            name: "Imgur CID",
            type: .imgur,
            endpoint: "https://imgur.example.test/3/image",
            token: "",
            accessKey: "client_id_only"
        )

        let seenAuthHeaders = LockedBox<[String]>([])
        ImageHostMockURLProtocol.setHandler { req in
            if let auth = req.value(forHTTPHeaderField: "Authorization") {
                seenAuthHeaders.withLock { $0.append(auth) }
            }
            let path = req.url?.path ?? ""
            if req.httpMethod == "POST", path == "/3/image" {
                return (
                    200,
                    #"{"success":true,"data":{"link":"https://i.imgur.example.test/abc.jpg","deletehash":"delHash99"}}"#,
                    [:]
                )
            }
            if req.httpMethod == "DELETE", path == "/3/image/delHash99" {
                return (200, #"{"success":true}"#, [:])
            }
            if req.httpMethod == "GET", path == "/3/credits" {
                return (200, #"{"success":true,"data":{"ClientRemaining":12450}}"#, [:])
            }
            return (404, "", [:])
        }

        let resBearer = await client.uploadFile(
            profile: bearerProfile,
            fileURL: fileURL,
            fileName: "imgur.jpg",
            mimeType: "image/jpeg"
        )
        XCTAssertTrue(resBearer.ok)
        XCTAssertEqual(resBearer.url, "https://i.imgur.example.test/abc.jpg")
        XCTAssertEqual(resBearer.deleteToken, "delHash99")

        let resClientId = await client.uploadFile(
            profile: clientIdProfile,
            fileURL: fileURL,
            fileName: "imgur.jpg",
            mimeType: "image/jpeg"
        )
        XCTAssertTrue(resClientId.ok)

        let del = try await client.deleteRemote(profile: bearerProfile, record: XCTUnwrap(resBearer.record))
        XCTAssertTrue(del.ok)

        let test = await client.testConnection(profile: clientIdProfile)
        XCTAssertTrue(test.ok)
        XCTAssertTrue(test.message.contains("12450"))

        XCTAssertEqual(
            seenAuthHeaders.value,
            [
                "Bearer oauth_bearer_tok",
                "Client-ID client_id_only",
                "Bearer oauth_bearer_tok",
                "Client-ID client_id_only"
            ]
        )
    }

    func testProvider6CheveretoDualAPIKeyUploadManualDeleteAndTest() async throws {
        let client = makeClient()
        let fileURL = try makeTempFile(name: "chev.webp", data: Data("webp-bytes".utf8))
        let profile = ImageHostProfile(
            id: "chev_1",
            name: "Chevereto",
            type: .chevereto,
            endpoint: "https://chev.example.test",
            token: "chev_api_key_777"
        )

        let capturedHeaderKey = LockedBox<String?>(nil)
        let capturedMultipart = LockedBox("")
        let capturedPath = LockedBox("")

        ImageHostMockURLProtocol.setHandler { req in
            if req.httpMethod == "POST" {
                capturedPath.value = req.url?.path ?? ""
                capturedHeaderKey.value = req.value(forHTTPHeaderField: "X-API-Key")
                capturedMultipart
                    .value = String(data: ImageHostMockURLProtocol.readBody(from: req), encoding: .utf8) ?? ""
                let body = """
                {
                  "image": {
                    "url": "https://chev.example.test/images/1.webp",
                    "delete_url": "https://chev.example.test/delete/1",
                    "thumb": {"url": "https://chev.example.test/images/1.th.webp"}
                  }
                }
                """
                return (200, body, [:])
            }
            return (200, "", [:])
        }

        let res = await client.uploadFile(
            profile: profile,
            fileURL: fileURL,
            fileName: "chev.webp",
            mimeType: "image/webp"
        )
        XCTAssertTrue(res.ok, res.error)
        XCTAssertEqual(capturedPath.value, "/api/1/upload")
        XCTAssertEqual(capturedHeaderKey.value, "chev_api_key_777", "Chevereto MUST send X-API-Key header")
        XCTAssertTrue(
            capturedMultipart.value.contains("name=\"key\"\r\n\r\nchev_api_key_777\r\n"),
            "Chevereto MUST also send form field 'key'"
        )
        XCTAssertTrue(capturedMultipart.value.contains("name=\"format\"\r\n\r\njson\r\n"))
        XCTAssertTrue(capturedMultipart.value.contains("name=\"source\"; filename=\"chev.webp\""))
        XCTAssertEqual(res.url, "https://chev.example.test/images/1.webp")
        XCTAssertEqual(res.deleteUrl, "https://chev.example.test/delete/1")

        let del = try await client.deleteRemote(profile: profile, record: XCTUnwrap(res.record))
        XCTAssertFalse(del.ok)
        XCTAssertTrue(del.requiresManualDelete)
        XCTAssertEqual(del.manualDeleteUrl, "https://chev.example.test/delete/1")
        XCTAssertEqual(del.message, "Chevereto 需通过删除链接手动删除")

        let test = await client.testConnection(profile: profile)
        XCTAssertTrue(test.ok)
    }

    func testProvider7GitHubRejectOver25MBAndStreamedPutDeleteTest() async throws {
        let client = makeClient()
        let profile = ImageHostProfile(
            id: "gh_1",
            name: "GitHub",
            type: .github,
            endpoint: "https://api.github.example.test",
            token: "ghp_dummy_token_12345",
            bucketOrRepo: "demo-owner/img-repo",
            regionOrBranch: "assets",
            pathPrefix: "pics",
            customDomain: "https://cdn.example.test/gh/{repo}@{branch}/{path}"
        )

        // 1. Over 25 MB hard limit rejected locally with zero network requests.
        let oversizeURL = try XCTUnwrap(tempDir).appendingPathComponent("oversize.bin")
        FileManager.default.createFile(atPath: oversizeURL.path, contents: nil)
        let fh = try FileHandle(forWritingTo: oversizeURL)
        try fh.truncate(atOffset: UInt64(ImageHostClient.githubMaxBytes + 1))
        try fh.close()

        let networkCalled = LockedBox(false)
        ImageHostMockURLProtocol.setHandler { _ in
            networkCalled.value = true
            return (200, "{}", [:])
        }
        let oversizeRes = await client.uploadFile(
            profile: profile,
            fileURL: oversizeURL,
            fileName: "huge.jpg",
            mimeType: "image/jpeg"
        )
        XCTAssertFalse(oversizeRes.ok)
        XCTAssertEqual(oversizeRes.error, "GitHub 单文件不能超过 25 MB")
        XCTAssertFalse(networkCalled.value, "Files >25 MB must be rejected before issuing HTTP request")

        // 2. Valid multi-chunk (>100 KiB) upload verifying streamed Base64 JSON integrity
        let rawPayload = Data((0 ..< 110_005).map { UInt8(truncatingIfNeeded: ($0 &* 29 + 5) & 0xFF) })
        let validURL = try makeTempFile(name: "photo.jpg", data: rawPayload)

        let capturedPutJSON = LockedBox<[String: String]?>(nil)
        let capturedDeleteJSON = LockedBox<[String: String]?>(nil)
        let repoPermissionsMode = LockedBox("push")

        ImageHostMockURLProtocol.setHandler { req in
            let path = req.url?.path ?? ""
            if req.httpMethod == "PUT", path.hasPrefix("/repos/demo-owner/img-repo/contents/pics/") {
                let body = ImageHostMockURLProtocol.readBody(from: req)
                capturedPutJSON.value = (try? JSONSerialization.jsonObject(with: body)) as? [String: String]
                return (
                    201,
                    #"{"content":{"sha":"deadbeef123456","download_url":"https://raw.githubusercontent.com/demo-owner/img-repo/assets/fallback.jpg"}}"#,
                    [:]
                )
            }
            if req.httpMethod == "DELETE", path.hasPrefix("/repos/demo-owner/img-repo/contents/pics/") {
                let body = ImageHostMockURLProtocol.readBody(from: req)
                capturedDeleteJSON.value = (try? JSONSerialization.jsonObject(with: body)) as? [String: String]
                return (200, #"{"commit":{"sha":"del123"}}"#, [:])
            }
            if req.httpMethod == "GET", path == "/repos/demo-owner/img-repo" {
                switch repoPermissionsMode.value {
                case "push":
                    return (200, #"{"full_name":"demo-owner/img-repo","permissions":{"push":true}}"#, [:])
                case "readonly":
                    return (200, #"{"full_name":"demo-owner/img-repo","permissions":{"push":false}}"#, [:])
                case "401":
                    return (401, #"{"message":"Bad credentials"}"#, [:])
                default:
                    return (404, #"{"message":"Not Found"}"#, [:])
                }
            }
            return (404, "", [:])
        }

        let putRes = await client.uploadFile(
            profile: profile,
            fileURL: validURL,
            fileName: "photo.jpg",
            mimeType: "image/jpeg"
        )
        XCTAssertTrue(putRes.ok, putRes.error)
        let putJSON = try XCTUnwrap(capturedPutJSON.value)
        XCTAssertEqual(putJSON["branch"], "assets")
        let decodedBytes = try Data(base64Encoded: XCTUnwrap(putJSON["content"]))
        XCTAssertEqual(decodedBytes, rawPayload, "Streamed 48 KiB Base64 payload must match original bytes")
        XCTAssertTrue(putRes.url.hasPrefix("https://cdn.example.test/gh/demo-owner/img-repo@assets/pics/"))
        XCTAssertTrue(putRes.deleteToken.hasSuffix("|deadbeef123456"))

        let delRes = try await client.deleteRemote(profile: profile, record: XCTUnwrap(putRes.record))
        XCTAssertTrue(delRes.ok, delRes.message)
        XCTAssertEqual(capturedDeleteJSON.value?["sha"], "deadbeef123456")
        XCTAssertEqual(capturedDeleteJSON.value?["branch"], "assets")

        repoPermissionsMode.value = "push"
        let testPush = await client.testConnection(profile: profile)
        XCTAssertTrue(testPush.ok)

        repoPermissionsMode.value = "readonly"
        let testReadOnly = await client.testConnection(profile: profile)
        XCTAssertFalse(testReadOnly.ok)
        XCTAssertTrue(testReadOnly.message.contains("无写入权限"))

        repoPermissionsMode.value = "401"
        let test401 = await client.testConnection(profile: profile)
        XCTAssertFalse(test401.ok)
        XCTAssertTrue(test401.message.contains("401"))

        repoPermissionsMode.value = "404"
        let test404 = await client.testConnection(profile: profile)
        XCTAssertFalse(test404.ok)
        XCTAssertTrue(test404.message.contains("404"))
    }

    func testProvider8S3UploadDeleteAndRegionMismatch301And307() async throws {
        let fixedDate = try makeUTCDate(year: 2026, month: 5, day: 1, hour: 12, minute: 30, second: 45)
        let client = makeClient(fixedDate: fixedDate)
        let payload = Data("s3-streaming-upload-body".utf8)
        let fileURL = try makeTempFile(name: "s3.jpg", data: payload)
        let profile = ImageHostProfile(
            id: "s3_1",
            name: "R2",
            type: .s3,
            endpoint: "https://s3.example.test",
            token: "TESTSKabcdef987654",
            accessKey: "TESTAK123456",
            bucketOrRepo: "car-bucket",
            regionOrBranch: "auto",
            pathPrefix: "gallery",
            customDomain: "img.example.test",
            pathStyle: true
        )

        let putAuthHeader = LockedBox("")
        let putShaHeader = LockedBox("")
        let putBody = LockedBox(Data())
        let deleteAuthHeader = LockedBox("")
        let headStatusCode = LockedBox(200)

        ImageHostMockURLProtocol.setHandler { req in
            if req.httpMethod == "PUT" {
                putAuthHeader.value = req.value(forHTTPHeaderField: "Authorization") ?? ""
                putShaHeader.value = req.value(forHTTPHeaderField: "x-amz-content-sha256") ?? ""
                putBody.value = ImageHostMockURLProtocol.readBody(from: req)
                return (200, "", [:])
            }
            if req.httpMethod == "DELETE" {
                deleteAuthHeader.value = req.value(forHTTPHeaderField: "Authorization") ?? ""
                return (204, "", [:])
            }
            if req.httpMethod == "HEAD" {
                let status = headStatusCode.value
                // Include Location on 301/307 to verify S3 client does NOT auto-follow redirects.
                let extraHeaders = (status == 301 || status == 307)
                    ? ["Location": "https://other-region.example.test/car-bucket"]
                    : [:]
                return (status, "", extraHeaders)
            }
            return (404, "", [:])
        }

        let upload = await client.uploadFile(
            profile: profile,
            fileURL: fileURL,
            fileName: "s3.jpg",
            mimeType: "image/jpeg"
        )
        XCTAssertTrue(upload.ok, upload.error)
        XCTAssertEqual(putBody.value, payload)
        XCTAssertEqual(putShaHeader.value, AWSSigV4Signer.sha256Hex(data: payload))
        XCTAssertTrue(putAuthHeader.value.contains("SignedHeaders=host;x-amz-content-sha256;x-amz-date"))
        XCTAssertTrue(upload.url.hasPrefix("https://img.example.test/gallery/202605/"))
        XCTAssertTrue(upload.deleteToken.hasPrefix("gallery/202605/"))

        let del = try await client.deleteRemote(profile: profile, record: XCTUnwrap(upload.record))
        XCTAssertTrue(del.ok, del.message)
        XCTAssertTrue(
            deleteAuthHeader.value
                .contains("AWS4-HMAC-SHA256 Credential=TESTAK123456/20260501/auto/s3/aws4_request")
        )

        headStatusCode.value = 200
        let res200 = await client.testConnection(profile: profile)
        XCTAssertTrue(res200.ok)

        headStatusCode.value = 403
        let res403 = await client.testConnection(profile: profile)
        XCTAssertFalse(res403.ok)
        XCTAssertTrue(res403.message.contains("403"))

        headStatusCode.value = 404
        let res404 = await client.testConnection(profile: profile)
        XCTAssertFalse(res404.ok)
        XCTAssertTrue(res404.message.contains("car-bucket"))

        headStatusCode.value = 301
        let res301 = await client.testConnection(profile: profile)
        XCTAssertFalse(res301.ok)
        XCTAssertEqual(res301.message, "Region 可能不匹配（HTTP 301）")

        headStatusCode.value = 307
        let res307 = await client.testConnection(profile: profile)
        XCTAssertFalse(res307.ok)
        XCTAssertEqual(res307.message, "Region 可能不匹配（HTTP 307）")
    }

    func testProvider9CustomHTTPHeaderFilterJSONPathDeleteAndThreeTierProbe() async throws {
        let client = makeClient()
        let fileURL = try makeTempFile(name: "custom.png", data: Data("custom-img".utf8))
        let profile = ImageHostProfile(
            id: "custom_1",
            name: "Custom",
            type: .customHTTP,
            endpoint: "https://upload.example.test/v1/up",
            customDomain: "https://cdn.custom.example.test",
            fileField: "photo",
            headersJson: #"{"X-Custom-Auth":"tok123","Content-Type":"text/plain","content-length":"999999"}"#,
            extraFormJson: #"{"album":"cars","public":true}"#,
            urlJsonPath: "$.files[0].path",
            deleteUrlJsonPath: "$.files[0].del"
        )

        let capturedHeaders = LockedBox<[String: String]>([:])
        let capturedMultipart = LockedBox("")
        let probeMethods = LockedBox<[String]>([])
        let deleteAuthHeader = LockedBox<String?>(nil)

        ImageHostMockURLProtocol.setHandler { req in
            let url = req.url?.absoluteString ?? ""
            if req.httpMethod == "POST", url == "https://upload.example.test/v1/up" {
                capturedHeaders.value = req.allHTTPHeaderFields ?? [:]
                capturedMultipart
                    .value = String(data: ImageHostMockURLProtocol.readBody(from: req), encoding: .utf8) ?? ""
                return (
                    200,
                    #"{"files":[{"path":"/img/2026/a.png","del":"https://upload.example.test/v1/del/42"}]}"#,
                    [:]
                )
            }
            if req.httpMethod == "DELETE", url == "https://upload.example.test/v1/del/42" {
                deleteAuthHeader.value = req.value(forHTTPHeaderField: "X-Custom-Auth")
                return (200, "deleted", [:])
            }
            probeMethods.withLock { $0.append("\(req.httpMethod ?? "") \(url)") }
            if req.httpMethod == "HEAD", url == "https://upload.example.test/v1/up" {
                return (405, "", [:])
            }
            if req.httpMethod == "OPTIONS", url == "https://upload.example.test/v1/up" {
                return (500, "", [:])
            }
            if req.httpMethod == "HEAD", url == "https://upload.example.test/" {
                return (405, "", [:])
            }
            if req.httpMethod == "GET", url == "https://upload.example.test/" {
                return (200, "alive", [:])
            }
            return (404, "", [:])
        }

        let res = await client.uploadFile(
            profile: profile,
            fileURL: fileURL,
            fileName: "custom.png",
            mimeType: "image/png"
        )
        XCTAssertTrue(res.ok, res.error)
        let headers = capturedHeaders.value
        XCTAssertEqual(headers["X-Custom-Auth"], "tok123")
        let ct = headers.first { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }?.value ?? ""
        XCTAssertTrue(
            ct.hasPrefix("multipart/form-data; boundary="),
            "Content-Type from headers_json must be filtered out"
        )
        let cl = headers.first { $0.key.caseInsensitiveCompare("Content-Length") == .orderedSame }?.value ?? ""
        XCTAssertNotEqual(cl, "999999", "Content-Length from headers_json must be filtered out")
        XCTAssertTrue(capturedMultipart.value.contains("name=\"album\"\r\n\r\ncars\r\n"))
        XCTAssertTrue(capturedMultipart.value.contains("name=\"public\"\r\n\r\ntrue\r\n"))
        XCTAssertTrue(capturedMultipart.value.contains("name=\"photo\"; filename=\"custom.png\""))
        XCTAssertEqual(res.url, "https://cdn.custom.example.test/img/2026/a.png")
        XCTAssertEqual(res.deleteUrl, "https://upload.example.test/v1/del/42")

        let del = try await client.deleteRemote(profile: profile, record: XCTUnwrap(res.record))
        XCTAssertTrue(del.ok)
        XCTAssertEqual(deleteAuthHeader.value, "tok123")

        // Verify 3-tier probe: HEAD endpoint (405) -> OPTIONS endpoint (500) -> HEAD origin (405) -> GET origin (200)
        let test = await client.testConnection(profile: profile)
        XCTAssertTrue(test.ok, test.message)
        XCTAssertEqual(
            probeMethods.value,
            [
                "HEAD https://upload.example.test/v1/up",
                "OPTIONS https://upload.example.test/v1/up",
                "HEAD https://upload.example.test/",
                "GET https://upload.example.test/",
            ]
        )
    }

    func testOversizedResponseBodyIsTruncatedAt512KiB() async throws {
        let client = makeClient()
        let fileURL = try makeTempFile(name: "big_reply.jpg", data: Data("img".utf8))
        let profile = ImageHostProfile(
            id: "custom_big",
            name: "BigReply",
            type: .customHTTP,
            endpoint: "https://big.example.test/upload",
            urlJsonPath: "$raw"
        )

        ImageHostMockURLProtocol.setHandler { _ in
            let line = "https://cdn.big.example.test/ok.jpg\n"
            let padding = String(repeating: "X", count: 700_000)
            return (200, line + padding, [:])
        }

        let res = await client.uploadFile(
            profile: profile,
            fileURL: fileURL,
            fileName: "big_reply.jpg",
            mimeType: "image/jpeg"
        )
        XCTAssertTrue(res.ok, res.error)
        XCTAssertEqual(res.url, "https://cdn.big.example.test/ok.jpg")
    }

    func testConcurrentCrossSessionUploadDeleteAndTestConnectionDoNotCollide() async throws {
        // Fresh client so uploadChannel, apiChannel, and testChannel all allocate taskIdentifier == 1 simultaneously.
        let client = makeClient()
        let fileURL = try makeTempFile(name: "concurrent.jpg", data: Data("concurrent-img-bytes".utf8))

        let uploadProfile = ImageHostProfile(
            id: "conc_up",
            name: "ConcurrentLsky",
            type: .lskyPro,
            endpoint: "https://concurrent.example.test",
            token: "tok_conc"
        )
        let deleteRecord = ExternalShareRecord(
            id: "rec_conc",
            profileId: "conc_up",
            profileName: "ConcurrentLsky",
            providerType: "lsky_pro",
            url: "https://concurrent.example.test/i/old.jpg",
            deleteToken: "del_key_1"
        )
        let testProfile = ImageHostProfile(
            id: "conc_test",
            name: "ConcurrentImgur",
            type: .imgur,
            endpoint: "https://concurrent.example.test/3/image",
            token: "imgur_tok_conc"
        )

        let barrier = DispatchGroup()
        barrier.enter()
        barrier.enter()
        barrier.enter()
        let allSimultaneous = LockedBox(true)

        ImageHostMockURLProtocol.setHandler(dispatchConcurrently: true) { req in
            barrier.leave()
            if barrier.wait(timeout: .now() + 2.0) == .timedOut {
                allSimultaneous.value = false
            }

            let path = req.url?.path ?? ""
            if req.httpMethod == "POST", path == "/api/v1/upload" {
                _ = ImageHostMockURLProtocol.readBody(from: req)
                return (
                    200,
                    #"{"status":true,"data":{"key":"new_k","links":{"url":"https://concurrent.example.test/i/new.jpg"}}}"#,
                    [:]
                )
            }
            if req.httpMethod == "DELETE", path == "/api/v1/images/del_key_1" {
                return (200, #"{"status":true}"#, [:])
            }
            if req.httpMethod == "GET", path == "/3/credits" {
                return (200, #"{"success":true,"data":{"ClientRemaining":9876}}"#, [:])
            }
            return (404, "", [:])
        }

        async let uploadTask = client.uploadFile(
            profile: uploadProfile,
            fileURL: fileURL,
            fileName: "concurrent.jpg",
            mimeType: "image/jpeg"
        )
        async let deleteTask = client.deleteRemote(profile: uploadProfile, record: deleteRecord)
        async let testTask = client.testConnection(profile: testProfile)

        let (uploadRes, deleteRes, testRes) = await (uploadTask, deleteTask, testTask)

        XCTAssertTrue(allSimultaneous.value, "All three cross-session requests must be in-flight simultaneously")
        XCTAssertTrue(uploadRes.ok, uploadRes.error)
        XCTAssertEqual(uploadRes.url, "https://concurrent.example.test/i/new.jpg")
        XCTAssertTrue(deleteRes.ok, deleteRes.message)
        XCTAssertTrue(testRes.ok, testRes.message)
        XCTAssertTrue(testRes.message.contains("9876"))
    }

    // MARK: - 5. ShareLinkFormat & Extension / MIME Utility Tests

    func testShareLinkFormatAllFourFormatsAndSpecialCharEscaping() {
        let rawUrl = "https://cdn.example.test/pic.jpg?a=1&b=\"2\"<3>\r\n"
        let rawTitle = "  [奔驰] \n 大G \"碳纤维\" & <前杠>  "

        XCTAssertEqual(
            ShareLinkFormat.format(url: rawUrl, title: rawTitle, as: .directUrl),
            "https://cdn.example.test/pic.jpg?a=1&b=\"2\"<3>"
        )
        XCTAssertEqual(
            ShareLinkFormat.format(url: rawUrl, title: rawTitle, as: .markdown),
            "![奔驰 大G \"碳纤维\" & <前杠>](https://cdn.example.test/pic.jpg?a=1&b=\"2\"<3>)"
        )
        XCTAssertEqual(
            ShareLinkFormat.format(url: rawUrl, title: rawTitle, as: .html),
            "<img src=\"https://cdn.example.test/pic.jpg?a=1&amp;b=&quot;2&quot;&lt;3&gt;\" "
                + "alt=\"[奔驰] 大G &quot;碳纤维&quot; &amp; &lt;前杠&gt;\" />"
        )
        XCTAssertEqual(
            ShareLinkFormat.format(url: rawUrl, title: rawTitle, as: .bbcode),
            "[img]https://cdn.example.test/pic.jpg?a=1&b=\"2\"<3>[/img]"
        )

        // Blank title / bracket-only title -> "image", >80 chars truncated, empty URL -> ""
        XCTAssertEqual(
            ShareLinkFormat.format(url: "https://cdn.example.test/x.png", title: "[[ ]]", as: .markdown),
            "![image](https://cdn.example.test/x.png)"
        )
        let longTitle = String(repeating: "车", count: 100)
        let mdLong = ShareLinkFormat.format(url: "https://cdn.example.test/x.png", title: longTitle, as: .markdown)
        XCTAssertEqual(mdLong, "![\(String(repeating: "车", count: 80))](https://cdn.example.test/x.png)")
        XCTAssertEqual(ShareLinkFormat.format(url: "   \n ", title: "ignored", as: .html), "")
    }

    func testFileExtensionAndMimeTypeResolution() {
        XCTAssertEqual(ImageHostClient.resolveSafeFileExt(fileName: "photo.JPEG", mimeType: ""), "jpg")
        XCTAssertEqual(
            ImageHostClient.resolveSafeFileExt(fileName: "cache.tmp", mimeType: "image/webp; charset=utf-8"),
            "webp"
        )
        XCTAssertEqual(ImageHostClient.resolveSafeFileExt(fileName: "dir/sub\\noext", mimeType: "image/heic"), "heic")
        XCTAssertEqual(ImageHostClient.guessMimeType(fileName: "video.MKV"), "video/x-matroska")
        XCTAssertEqual(ImageHostClient.guessMimeType(fileName: "noext"), "image/jpeg")
    }
}

// MARK: - Thread-Safe Test Helpers

private final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        storage = initial
    }

    var value: Value {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}

private final class ImageHostMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (statusCode: Int, body: String, headers: [String: String])

    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: Handler?
    private nonisolated(unsafe) static var dispatchConcurrently = false

    private let stateLock = NSLock()
    private var isStopped = false

    static func setHandler(dispatchConcurrently: Bool = false, _ newHandler: @escaping Handler) {
        lock.lock()
        handler = newHandler
        self.dispatchConcurrently = dispatchConcurrently
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        dispatchConcurrently = false
        lock.unlock()
    }

    static func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }
        stream.open()
        defer { stream.close() }
        var out = Data()
        let bufferSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: bufferSize)
            if count > 0 {
                out.append(buffer, count: count)
            } else {
                break
            }
        }
        return out
    }

    override static func canInit(with request: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.lock()
        let currentHandler = Self.handler
        let runAsync = Self.dispatchConcurrently
        Self.lock.unlock()

        guard let currentHandler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let deliver: @Sendable () -> Void = { [self] in
            let result = currentHandler(request)
            stateLock.lock()
            let stopped = isStopped
            stateLock.unlock()
            guard !stopped else { return }

            guard let response = HTTPURLResponse(
                url: url,
                statusCode: result.statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: result.headers
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse))
                return
            }

            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !result.body.isEmpty {
                client?.urlProtocol(self, didLoad: Data(result.body.utf8))
            }
            client?.urlProtocolDidFinishLoading(self)
        }

        if runAsync {
            DispatchQueue.global(qos: .userInitiated).async(execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() {
        stateLock.lock()
        isStopped = true
        stateLock.unlock()
    }
}
