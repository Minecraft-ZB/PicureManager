import CryptoKit
import Foundation
import PictureManagerCore
import XCTest

final class ChunkUploadTests: XCTestCase {
    private static let token = "tok_test_chunk_12345678"

    // MARK: - Direct Upload (<= 32 MiB) & Size Routing

    func testDirectUploadHeadersRFC3986RawBinaryBodyAndRouting() async throws {
        let payload = makeDeterministicData(size: 100_000)
        let sha256 = sha256Hex(payload)
        let (workDir, fileURL) = try makeTempFile(named: "大G 前杠 01.jpg", data: payload)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let state = DirectUploadRecorder()
        let (uploader, serverUrl, cleanup) = makeUploader(tempDir: workDir) { request, body in
            state.record(request: request, body: body)
            guard request.url?.path == "/api/sync/upload" else {
                return chunkJSON(404, #"{"ok":false,"error":"unexpected path"}"#)
            }
            return chunkJSON(201, """
            {
              "ok": true,
              "deduplicated": false,
              "id": "\(String(sha256.prefix(16)))",
              "sha256": "\(sha256)",
              "library_id": "lib_1",
              "library_ids": ["lib_1", "lib_2"],
              "thumb_upload_url": "/api/sync/thumb?id=\(String(sha256.prefix(16)))",
              "preview_upload_url": "/api/sync/preview?id=\(String(sha256.prefix(16)))"
            }
            """)
        }
        defer { cleanup() }

        let metadata = UploadMetadata(
            sha256: sha256,
            folder: "改装 相册+测试",
            filename: "大G 前杠 01.jpg",
            mimeType: "image/jpeg",
            width: 4032,
            height: 3024,
            durationMs: 0,
            takenAtMs: 1_710_000_000_000,
            sizeBytes: Int64(payload.count),
            libraryIds: ["lib_1", "lib_2"],
            dhash: "0123456789abcdef"
        )

        let bytesCounter = AtomicByteCounter()
        // Default threshold is 32 MiB -> 100 KB routes directly to /api/sync/upload
        let result = try await uploader.uploadFile(
            serverUrl: serverUrl,
            token: Self.token,
            fileURL: fileURL,
            metadata: metadata,
            onBytesWritten: { delta in
                bytesCounter.add(delta)
            }
        )

        XCTAssertTrue(result.ok)
        XCTAssertFalse(result.deduplicated)
        XCTAssertEqual(result.assetId, String(sha256.prefix(16)))
        XCTAssertEqual(result.libraryIds, ["lib_1", "lib_2"])
        XCTAssertEqual(bytesCounter.total, Int64(payload.count))

        let req = try XCTUnwrap(state.lastRequest)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.path, "/api/sync/upload")
        XCTAssertEqual(req.timeoutInterval, 180)
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-API-Token"), Self.token)
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Library-Ids"), "lib_1,lib_2")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Mime-Type"), "image/jpeg")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-File-Sha256"), sha256)
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-File-Dhash"), "0123456789abcdef")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Width"), "4032")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Height"), "3024")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Taken-At"), "1710000000000")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Folder"), "%E6%94%B9%E8%A3%85%20%E7%9B%B8%E5%86%8C%2B%E6%B5%8B%E8%AF%95")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Filename"), "%E5%A4%A7G%20%E5%89%8D%E6%9D%A0%2001.jpg")
        XCTAssertFalse((req.value(forHTTPHeaderField: "X-Folder") ?? "").contains("+"))
        XCTAssertEqual(state.lastBody, payload, "Direct upload must send raw binary body, not multipart")
    }

    // MARK: - Instant CAS Deduplication (0 bytes transferred)

    func testChunkUploadInstantDedupSkipsAllChunkPuts() async throws {
        let payload = makeDeterministicData(size: 160_000)
        let sha256 = sha256Hex(payload)
        let (workDir, fileURL) = try makeTempFile(named: "dedup_video.mp4", data: payload)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let server = ChunkMockServerState()
        let (uploader, serverUrl, cleanup) = makeUploader(tempDir: workDir) { request, _ in
            server.log(method: request.httpMethod ?? "GET", path: request.url?.path ?? "")
            if request.url?.path == "/api/sync/chunk/init" {
                return chunkJSON(200, """
                {
                  "ok": true,
                  "instant_dedup": true,
                  "deduplicated": true,
                  "id": "\(String(sha256.prefix(16)))",
                  "sha256": "\(sha256)",
                  "library_ids": ["lib_1"],
                  "thumb_upload_url": "/api/sync/thumb?id=\(String(sha256.prefix(16)))",
                  "preview_upload_url": ""
                }
                """)
            }
            return chunkJSON(500, #"{"ok":false,"error":"should not upload chunks on instant_dedup"}"#)
        }
        defer { cleanup() }

        let metadata = UploadMetadata(
            sha256: sha256,
            folder: "Camera",
            filename: "dedup_video.mp4",
            mimeType: "video/mp4",
            durationMs: 12_000,
            sizeBytes: Int64(payload.count),
            libraryIds: ["lib_1"]
        )

        let bytesCounter = AtomicByteCounter()
        let response = try await uploader.uploadChunked(
            serverUrl: serverUrl,
            token: Self.token,
            fileURL: fileURL,
            metadata: metadata,
            chunkSize: 65_536,
            onBytesWritten: { delta in
                bytesCounter.add(delta)
            }
        )

        XCTAssertTrue(response.ok)
        XCTAssertTrue(response.deduplicated)
        XCTAssertEqual(response.assetId, String(sha256.prefix(16)))
        XCTAssertEqual(bytesCounter.total, Int64(payload.count))
        XCTAssertEqual(server.recordedPaths, ["/api/sync/chunk/init"])
        assertNoTempChunkFilesRemain(in: workDir)
    }

    // MARK: - Full Multi-Chunk Upload + Per-Chunk SHA-256 + Complete 300s Timeout

    func testChunkUploadMultiChunkEndToEndBitExactAndTempFileCleaned() async throws {
        let chunkSize = 65_536
        let payload = makeDeterministicData(size: chunkSize * 2 + 17_321) // 3 chunks
        let fullSha = sha256Hex(payload)
        let (workDir, fileURL) = try makeTempFile(named: "road_trip.mp4", data: payload)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let sessionId = "up_0123456789abcdef0123"
        let server = ChunkMockServerState()

        let (uploader, serverUrl, cleanup) = makeUploader(tempDir: workDir) { request, body in
            let path = request.url?.path ?? ""
            server.log(method: request.httpMethod ?? "GET", path: path, timeout: request.timeoutInterval)

            if path == "/api/sync/chunk/init" {
                return chunkJSON(201, """
                {
                  "ok": true,
                  "resumed": false,
                  "session_id": "\(sessionId)",
                  "chunk_size": \(chunkSize),
                  "total_chunks": 3,
                  "received_chunks": [],
                  "total_bytes": \(payload.count)
                }
                """)
            }

            if path.hasPrefix("/api/sync/chunk/\(sessionId)/"), request.httpMethod == "PUT" {
                let idxStr = String(path.split(separator: "/").last ?? "")
                guard let idx = Int(idxStr) else {
                    return chunkJSON(400, #"{"ok":false,"error":"bad index"}"#)
                }
                let headerSha = (request.value(forHTTPHeaderField: "X-Chunk-Sha256") ?? "").lowercased()
                let actualSha = sha256Hex(body)
                guard headerSha == actualSha else {
                    return chunkJSON(400, #"{"ok":false,"error":"chunk sha mismatch"}"#)
                }
                guard request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream" else {
                    return chunkJSON(400, #"{"ok":false,"error":"bad content type"}"#)
                }
                server.storeChunk(index: idx, data: body)
                return chunkJSON(200, """
                {"ok":true,"session_id":"\(sessionId)","chunk_index":\(idx),"bytes":\(body.count),"chunk_sha256":"\(actualSha)","received_count":\(server.storedChunkCount),"total_chunks":3}
                """)
            }

            if path == "/api/sync/chunk/\(sessionId)/complete" {
                return chunkJSON(201, """
                {
                  "ok": true,
                  "deduplicated": false,
                  "id": "\(String(fullSha.prefix(16)))",
                  "sha256": "\(fullSha)",
                  "library_id": "lib_1",
                  "library_ids": ["lib_1"]
                }
                """)
            }

            return chunkJSON(404, #"{"ok":false,"error":"not found"}"#)
        }
        defer { cleanup() }

        let metadata = UploadMetadata(
            sha256: fullSha,
            folder: "Videos",
            filename: "road_trip.mp4",
            mimeType: "video/mp4",
            width: 1920,
            height: 1080,
            durationMs: 45_000,
            takenAtMs: 1_720_000_000_000,
            sizeBytes: Int64(payload.count),
            libraryIds: ["lib_1"]
        )

        let bytesCounter = AtomicByteCounter()
        // Force chunked path via low threshold
        let result = try await uploader.uploadFile(
            serverUrl: serverUrl,
            token: Self.token,
            fileURL: fileURL,
            metadata: metadata,
            chunkThresholdBytes: 65_536,
            chunkSize: chunkSize,
            onBytesWritten: { delta in
                bytesCounter.add(delta)
            }
        )

        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.assetId, String(fullSha.prefix(16)))
        XCTAssertEqual(bytesCounter.total, Int64(payload.count))
        XCTAssertEqual(server.reassembledData(totalChunks: 3), payload)
        XCTAssertEqual(server.timeout(for: "/api/sync/chunk/\(sessionId)/complete"), 300)
        assertNoTempChunkFilesRemain(in: workDir)
    }

    // MARK: - Resume Session (Skip `received_chunks`)

    func testChunkUploadResumedSessionSkipsReceivedChunks() async throws {
        let chunkSize = 65_536
        let payload = makeDeterministicData(size: chunkSize * 3)
        let fullSha = sha256Hex(payload)
        let (workDir, fileURL) = try makeTempFile(named: "resume.mp4", data: payload)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let sessionId = "up_resumed_0123456789ab"
        let server = ChunkMockServerState()

        let (uploader, serverUrl, cleanup) = makeUploader(tempDir: workDir) { request, body in
            let path = request.url?.path ?? ""
            server.log(method: request.httpMethod ?? "GET", path: path)

            if path == "/api/sync/chunk/init" {
                return chunkJSON(200, """
                {
                  "ok": true,
                  "resumed": true,
                  "session_id": "\(sessionId)",
                  "chunk_size": \(chunkSize),
                  "total_chunks": 3,
                  "received_chunks": [0, 1],
                  "total_bytes": \(payload.count)
                }
                """)
            }
            if path == "/api/sync/chunk/\(sessionId)/2", request.httpMethod == "PUT" {
                server.storeChunk(index: 2, data: body)
                return chunkJSON(200, #"{"ok":true,"chunk_index":2}"#)
            }
            if path == "/api/sync/chunk/\(sessionId)/complete" {
                return chunkJSON(201, """
                {"ok":true,"deduplicated":false,"id":"\(String(fullSha.prefix(16)))","sha256":"\(fullSha)","library_ids":["lib_1"]}
                """)
            }
            return chunkJSON(500, #"{"ok":false,"error":"unexpected chunk uploaded"}"#)
        }
        defer { cleanup() }

        let metadata = UploadMetadata(
            sha256: fullSha,
            folder: "Camera",
            filename: "resume.mp4",
            mimeType: "video/mp4",
            sizeBytes: Int64(payload.count),
            libraryIds: ["lib_1"]
        )

        let bytesCounter = AtomicByteCounter()
        let result = try await uploader.uploadChunked(
            serverUrl: serverUrl,
            token: Self.token,
            fileURL: fileURL,
            metadata: metadata,
            chunkSize: chunkSize,
            onBytesWritten: { delta in
                bytesCounter.add(delta)
            }
        )

        XCTAssertTrue(result.ok)
        XCTAssertEqual(bytesCounter.total, Int64(payload.count))
        XCTAssertEqual(
            server.recordedPaths,
            [
                "/api/sync/chunk/init",
                "/api/sync/chunk/\(sessionId)/2",
                "/api/sync/chunk/\(sessionId)/complete",
            ]
        )
        XCTAssertEqual(server.chunk(at: 2), payload.subdata(in: (chunkSize * 2)..<(chunkSize * 3)))
        assertNoTempChunkFilesRemain(in: workDir)
    }

    // MARK: - 3-Attempt Retry With Backoff & No Double Counting

    func testChunkPutRetriesUpToThreeTimesWithBackoff() async throws {
        let chunkSize = 65_536
        let payload = makeDeterministicData(size: chunkSize * 2)
        let fullSha = sha256Hex(payload)
        let (workDir, fileURL) = try makeTempFile(named: "retry.mp4", data: payload)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let sessionId = "up_retry_0123456789abcd"
        let server = ChunkMockServerState()

        let (uploader, serverUrl, cleanup) = makeUploader(
            tempDir: workDir,
            retryBaseDelayNanoseconds: 25_000_000 // 25ms -> 25ms + 50ms = 75ms total backoff
        ) { request, body in
            let path = request.url?.path ?? ""
            server.log(method: request.httpMethod ?? "GET", path: path)

            if path == "/api/sync/chunk/init" {
                return chunkJSON(201, """
                {"ok":true,"resumed":false,"session_id":"\(sessionId)","chunk_size":\(chunkSize),"total_chunks":2,"received_chunks":[],"total_bytes":\(payload.count)}
                """)
            }
            if path == "/api/sync/chunk/\(sessionId)/0" {
                server.storeChunk(index: 0, data: body)
                return chunkJSON(200, #"{"ok":true,"chunk_index":0}"#)
            }
            if path == "/api/sync/chunk/\(sessionId)/1" {
                let attempt = server.incrementAttempt(for: 1)
                if attempt == 1 {
                    return chunkJSON(502, #"{"ok":false,"error":"transient upstream gateway"}"#)
                }
                if attempt == 2 {
                    return chunkJSON(400, #"{"ok":false,"error":"chunk checksum glitch"}"#)
                }
                server.storeChunk(index: 1, data: body)
                return chunkJSON(200, #"{"ok":true,"chunk_index":1}"#)
            }
            if path == "/api/sync/chunk/\(sessionId)/complete" {
                return chunkJSON(201, """
                {"ok":true,"deduplicated":false,"id":"\(String(fullSha.prefix(16)))","sha256":"\(fullSha)","library_ids":["lib_1"]}
                """)
            }
            return chunkJSON(404, #"{"ok":false}"#)
        }
        defer { cleanup() }

        let metadata = UploadMetadata(
            sha256: fullSha,
            folder: "Camera",
            filename: "retry.mp4",
            mimeType: "video/mp4",
            sizeBytes: Int64(payload.count),
            libraryIds: ["lib_1"]
        )

        let start = Date()
        let bytesCounter = AtomicByteCounter()
        let result = try await uploader.uploadChunked(
            serverUrl: serverUrl,
            token: Self.token,
            fileURL: fileURL,
            metadata: metadata,
            chunkSize: chunkSize,
            onBytesWritten: { delta in
                bytesCounter.add(delta)
            }
        )
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertTrue(result.ok)
        XCTAssertEqual(server.attempts(for: 1), 3)
        XCTAssertGreaterThanOrEqual(elapsed, 0.06, "Expected 1x + 2x backoff delay across retries")
        XCTAssertEqual(bytesCounter.total, Int64(payload.count), "Retries must not double-count reported bytes")
        assertNoTempChunkFilesRemain(in: workDir)
    }

    // MARK: - HTTP 410 Session Gone -> Automatic Re-Init

    func testChunkPut410SessionGoneTriggersAutomaticReInit() async throws {
        let chunkSize = 65_536
        let payload = makeDeterministicData(size: chunkSize * 2)
        let fullSha = sha256Hex(payload)
        let (workDir, fileURL) = try makeTempFile(named: "reinit410.mp4", data: payload)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let oldSid = "up_old_0000000000000001"
        let newSid = "up_new_0000000000000002"
        let server = ChunkMockServerState()

        let (uploader, serverUrl, cleanup) = makeUploader(tempDir: workDir) { request, body in
            let path = request.url?.path ?? ""
            server.log(method: request.httpMethod ?? "GET", path: path)

            if path == "/api/sync/chunk/init" {
                let initCount = server.incrementInitCount()
                let sid = initCount == 1 ? oldSid : newSid
                return chunkJSON(201, """
                {"ok":true,"resumed":false,"session_id":"\(sid)","chunk_size":\(chunkSize),"total_chunks":2,"received_chunks":[],"total_bytes":\(payload.count)}
                """)
            }
            if path == "/api/sync/chunk/\(oldSid)/0" {
                return chunkJSON(200, #"{"ok":true,"chunk_index":0}"#)
            }
            if path == "/api/sync/chunk/\(oldSid)/1" {
                // Simulate lost .part temp file on server -> 410 Gone
                return chunkJSON(410, #"{"ok":false,"error":"临时分片文件已失效，请重新初始化上传"}"#)
            }
            if path.hasPrefix("/api/sync/chunk/\(newSid)/"), request.httpMethod == "PUT" {
                let idx = Int(String(path.split(separator: "/").last ?? "")) ?? -1
                server.storeChunk(index: idx, data: body)
                return chunkJSON(200, #"{"ok":true}"#)
            }
            if path == "/api/sync/chunk/\(newSid)/complete" {
                return chunkJSON(201, """
                {"ok":true,"deduplicated":false,"id":"\(String(fullSha.prefix(16)))","sha256":"\(fullSha)","library_ids":["lib_1"]}
                """)
            }
            return chunkJSON(404, #"{"ok":false}"#)
        }
        defer { cleanup() }

        let metadata = UploadMetadata(
            sha256: fullSha,
            folder: "Camera",
            filename: "reinit410.mp4",
            mimeType: "video/mp4",
            sizeBytes: Int64(payload.count),
            libraryIds: ["lib_1"]
        )

        let result = try await uploader.uploadChunked(
            serverUrl: serverUrl,
            token: Self.token,
            fileURL: fileURL,
            metadata: metadata,
            chunkSize: chunkSize
        )

        XCTAssertTrue(result.ok)
        XCTAssertEqual(server.initCount, 2, "410 must trigger automatic re-init")
        XCTAssertEqual(server.reassembledData(totalChunks: 2), payload)
        assertNoTempChunkFilesRemain(in: workDir)
    }

    // MARK: - Fatal 403 Aborts Immediately Without Retry

    func testChunkPut403ForbiddenDoesNotRetry() async throws {
        let chunkSize = 65_536
        let payload = makeDeterministicData(size: chunkSize)
        let fullSha = sha256Hex(payload)
        let (workDir, fileURL) = try makeTempFile(named: "forbidden.mp4", data: payload)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let sid = "up_forbid_0000000000001"
        let server = ChunkMockServerState()

        let (uploader, serverUrl, cleanup) = makeUploader(tempDir: workDir) { request, _ in
            let path = request.url?.path ?? ""
            server.log(method: request.httpMethod ?? "GET", path: path)
            if path == "/api/sync/chunk/init" {
                return chunkJSON(201, """
                {"ok":true,"resumed":false,"session_id":"\(sid)","chunk_size":\(chunkSize),"total_chunks":1,"received_chunks":[],"total_bytes":\(payload.count)}
                """)
            }
            _ = server.incrementAttempt(for: 0)
            return chunkJSON(403, #"{"ok":false,"error":"无权写入他人的上传会话"}"#)
        }
        defer { cleanup() }

        let metadata = UploadMetadata(
            sha256: fullSha,
            folder: "Camera",
            filename: "forbidden.mp4",
            mimeType: "video/mp4",
            sizeBytes: Int64(payload.count),
            libraryIds: ["lib_1"]
        )

        do {
            _ = try await uploader.uploadChunked(
                serverUrl: serverUrl,
                token: Self.token,
                fileURL: fileURL,
                metadata: metadata,
                chunkSize: chunkSize
            )
            XCTFail("Expected APIError.forbidden")
        } catch let error as APIError {
            guard case .forbidden = error else {
                XCTFail("Expected forbidden, got \(error)")
                return
            }
            XCTAssertTrue(error.shouldAbortSyncBatch)
        }

        XCTAssertEqual(server.attempts(for: 0), 1, "403 must fail fast without retrying")
        assertNoTempChunkFilesRemain(in: workDir)
    }

    // MARK: - Cancellation Stops Pipeline & Cleans Temporary Chunk File

    func testChunkUploadCancellationStopsImmediatelyAndCleansTempFile() async throws {
        let chunkSize = 65_536
        let payload = makeDeterministicData(size: chunkSize * 4)
        let fullSha = sha256Hex(payload)
        let (workDir, fileURL) = try makeTempFile(named: "cancel.mp4", data: payload)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let sid = "up_cancel_0000000000001"
        let server = ChunkMockServerState()
        let taskBox = TaskCancelBox()

        let (uploader, serverUrl, cleanup) = makeUploader(tempDir: workDir) { request, _ in
            let path = request.url?.path ?? ""
            server.log(method: request.httpMethod ?? "GET", path: path)
            if path == "/api/sync/chunk/init" {
                return chunkJSON(201, """
                {"ok":true,"resumed":false,"session_id":"\(sid)","chunk_size":\(chunkSize),"total_chunks":4,"received_chunks":[],"total_bytes":\(payload.count)}
                """)
            }
            if path == "/api/sync/chunk/\(sid)/0" {
                // Cancel enclosing Task as soon as chunk 0 completes
                taskBox.cancel()
                return chunkJSON(200, #"{"ok":true,"chunk_index":0}"#)
            }
            return chunkJSON(200, #"{"ok":true}"#)
        }
        defer { cleanup() }

        let metadata = UploadMetadata(
            sha256: fullSha,
            folder: "Camera",
            filename: "cancel.mp4",
            mimeType: "video/mp4",
            sizeBytes: Int64(payload.count),
            libraryIds: ["lib_1"]
        )

        let uploadTask = Task {
            try await uploader.uploadChunked(
                serverUrl: serverUrl,
                token: Self.token,
                fileURL: fileURL,
                metadata: metadata,
                chunkSize: chunkSize
            )
        }
        taskBox.set(uploadTask)

        do {
            _ = try await uploadTask.value
            XCTFail("Expected APIError.cancelled")
        } catch let error as APIError {
            XCTAssertTrue(error.isCancelled, "Expected APIError.cancelled, got \(error)")
        }

        XCTAssertFalse(server.recordedPaths.contains("/api/sync/chunk/\(sid)/complete"))
        XCTAssertLessThan(server.recordedPaths.count, 4)
        assertNoTempChunkFilesRemain(in: workDir)
    }

    // MARK: - Query & Abort Session Endpoints

    func testQueryAndAbortChunkSession() async throws {
        let sid = "up_status_0000000000001"
        let server = ChunkMockServerState()
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pm-status-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let (uploader, serverUrl, cleanup) = makeUploader(tempDir: workDir) { request, _ in
            let path = request.url?.path ?? ""
            server.log(method: request.httpMethod ?? "GET", path: path)
            if request.httpMethod == "GET", path == "/api/sync/chunk/\(sid)" {
                return chunkJSON(200, """
                {"ok":true,"session_id":"\(sid)","status":"uploading","chunk_size":16777216,"total_chunks":4,"received_chunks":[0,2],"total_bytes":60000000}
                """)
            }
            if request.httpMethod == "DELETE", path == "/api/sync/chunk/\(sid)" {
                return chunkJSON(200, #"{"ok":true,"aborted":true}"#)
            }
            return chunkJSON(404, #"{"ok":false}"#)
        }
        defer { cleanup() }

        let status = try await uploader.queryChunkSessionStatus(
            serverUrl: serverUrl,
            token: Self.token,
            sessionId: sid
        )
        XCTAssertTrue(status.ok)
        XCTAssertEqual(status.status, "uploading")
        XCTAssertEqual(status.receivedChunks, [0, 2])
        XCTAssertEqual(status.totalChunks, 4)

        await uploader.abortChunkSession(serverUrl: serverUrl, token: Self.token, sessionId: sid)
        XCTAssertEqual(server.recordedMethods, ["GET", "DELETE"])
    }

    // MARK: - Helpers

    private func makeUploader(
        tempDir: URL,
        retryBaseDelayNanoseconds: UInt64 = 10_000_000,
        handler: @escaping @Sendable (URLRequest, Data) -> (Int, [String: String], Data)
    ) -> (ChunkUploader, String, () -> Void) {
        let host = "chunk-\(UUID().uuidString.lowercased()).invalid"
        ChunkMockURLProtocol.register(host: host, handler: handler)
        let factory = URLSessionFactory(protocolClasses: [ChunkMockURLProtocol.self])
        let uploader = ChunkUploader(
            sessions: factory,
            retryBaseDelayNanoseconds: retryBaseDelayNanoseconds,
            temporaryDirectory: tempDir
        )
        return (uploader, "http://\(host)", { ChunkMockURLProtocol.unregister(host: host) })
    }

    private func makeTempFile(named name: String, data: Data) throws -> (URL, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pm-chunk-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(name)
        try data.write(to: fileURL)
        return (dir, fileURL)
    }

    private func makeDeterministicData(size: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: size)
        var x: UInt32 = 0x1234_5678
        for i in 0..<size {
            x = x &* 1_664_525 &+ 1_013_904_223
            bytes[i] = UInt8((x >> 24) & 0xFF)
        }
        return Data(bytes)
    }

    private func assertNoTempChunkFilesRemain(in directory: URL, file: StaticString = #filePath, line: UInt = #line) {
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let leftover = contents.filter { $0.hasPrefix("pm_sync_chunk_") }
        XCTAssertTrue(leftover.isEmpty, "Temporary chunk files must be removed by defer: \(leftover)", file: file, line: line)
    }
}

// MARK: - Private Test Infrastructure

private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func chunkJSON(_ status: Int, _ body: String) -> (Int, [String: String], Data) {
    (status, ["Content-Type": "application/json; charset=utf-8"], Data(body.utf8))
}

private final class AtomicByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 0

    func add(_ delta: Int64) {
        lock.lock()
        value += delta
        lock.unlock()
    }

    var total: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class DirectUploadRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _request: URLRequest?
    private var _body: Data?

    func record(request: URLRequest, body: Data) {
        lock.lock()
        _request = request
        _body = body
        lock.unlock()
    }

    var lastRequest: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return _request
    }

    var lastBody: Data? {
        lock.lock()
        defer { lock.unlock() }
        return _body
    }
}

private final class TaskCancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pendingCancel = false
    private var task: Task<UploadResponse, any Error>?

    func set(_ task: Task<UploadResponse, any Error>) {
        lock.lock()
        self.task = task
        let shouldCancel = pendingCancel
        lock.unlock()
        if shouldCancel {
            task.cancel()
        }
    }

    func cancel() {
        lock.lock()
        pendingCancel = true
        let active = task
        lock.unlock()
        active?.cancel()
    }
}

private final class ChunkMockServerState: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    private var methods: [String] = []
    private var timeouts: [String: TimeInterval] = [:]
    private var chunks: [Int: Data] = [:]
    private var chunkAttempts: [Int: Int] = [:]
    private var _initCount = 0

    func log(method: String, path: String, timeout: TimeInterval? = nil) {
        lock.lock()
        methods.append(method)
        paths.append(path)
        if let timeout {
            timeouts[path] = timeout
        }
        lock.unlock()
    }

    func storeChunk(index: Int, data: Data) {
        lock.lock()
        chunks[index] = data
        lock.unlock()
    }

    func incrementAttempt(for index: Int) -> Int {
        lock.lock()
        let next = (chunkAttempts[index] ?? 0) + 1
        chunkAttempts[index] = next
        lock.unlock()
        return next
    }

    func attempts(for index: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return chunkAttempts[index] ?? 0
    }

    func incrementInitCount() -> Int {
        lock.lock()
        _initCount += 1
        let val = _initCount
        lock.unlock()
        return val
    }

    var initCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _initCount
    }

    var storedChunkCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return chunks.count
    }

    var recordedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }

    var recordedMethods: [String] {
        lock.lock()
        defer { lock.unlock() }
        return methods
    }

    func timeout(for path: String) -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return timeouts[path]
    }

    func chunk(at index: Int) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return chunks[index]
    }

    func reassembledData(totalChunks: Int) -> Data {
        lock.lock()
        defer { lock.unlock() }
        var out = Data()
        for idx in 0..<totalChunks {
            if let part = chunks[idx] {
                out.append(part)
            }
        }
        return out
    }
}

private final class ChunkMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Data) -> (Int, [String: String], Data)

    private static let store = HandlerRegistry()

    static func register(host: String, handler: @escaping Handler) {
        store.set(host: host, handler: handler)
    }

    static func unregister(host: String) {
        store.remove(host: host)
    }

    override static func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return store.has(host: host)
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let host = url.host, let handler = Self.store.get(host: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let body = readAllBodyBytes(from: request)
        let (status, headers, data) = handler(request, body)
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private func readAllBodyBytes(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        let bufferSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read <= 0 { break }
            result.append(buffer, count: read)
        }
        return result
    }

    private final class HandlerRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [String: Handler] = [:]

        func set(host: String, handler: @escaping Handler) {
            lock.lock()
            handlers[host] = handler
            lock.unlock()
        }

        func remove(host: String) {
            lock.lock()
            handlers.removeValue(forKey: host)
            lock.unlock()
        }

        func has(host: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return handlers[host] != nil
        }

        func get(host: String) -> Handler? {
            lock.lock()
            defer { lock.unlock() }
            return handlers[host]
        }
    }
}
