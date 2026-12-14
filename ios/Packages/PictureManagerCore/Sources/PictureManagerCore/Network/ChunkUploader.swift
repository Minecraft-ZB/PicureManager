import CryptoKit
import Foundation

/// Lossless direct (`<= 32 MiB`) and resumable 16 MiB chunked (`> 32 MiB`, up to `12 GiB`) uploader.
///
/// Memory & disk guarantees:
/// - Uses 64 KiB streaming slices to cut chunks into a single reused temporary chunk file.
/// - Computes per-chunk `X-Chunk-Sha256` during the same streaming pass.
/// - Uploads raw binary payloads via `URLSession.upload(for:fromFile:delegate:)` (zero multipart overhead).
/// - Cleans up the temporary chunk file unconditionally via `defer` on success, error, or cancellation.
public actor ChunkUploader: ChunkUploaderProtocol {
    private static let streamBufferSize = 64 * 1024 // 64 KiB
    private static let minChunkSizeBytes = 64 * 1024 // 64 KiB
    private static let maxChunkSizeBytes = 32 * 1024 * 1024 // 32 MiB
    private static let maxChunkAttempts = 3

    private let sessions: URLSessionFactory
    private let retryBaseDelayNanoseconds: UInt64
    private let temporaryDirectory: URL
    private let maxSessionReInits: Int
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(
        sessions: URLSessionFactory = .shared,
        retryBaseDelayNanoseconds: UInt64 = 1_000_000_000,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        maxSessionReInits: Int = 2
    ) {
        self.sessions = sessions
        self.retryBaseDelayNanoseconds = retryBaseDelayNanoseconds
        self.temporaryDirectory = temporaryDirectory
        self.maxSessionReInits = max(0, maxSessionReInits)
    }

    // MARK: - Unified Size-Based Router

    /// Automatically routes `<= 32 MiB` files to direct upload (`POST /api/sync/upload`)
    /// and `32 MiB .. 12 GiB` files to 16 MiB resumable chunked upload (`/api/sync/chunk/*`).
    public func uploadFile(
        serverUrl: String,
        token: String,
        fileURL: URL,
        metadata: UploadMetadata,
        chunkThresholdBytes: Int64 = MediaFormatSets.chunkedUploadThresholdBytes,
        chunkSize: Int = MediaFormatSets.defaultChunkSizeBytes,
        onBytesWritten: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> UploadResponse {
        try NetworkHelpers.checkCancellation()
        let fileSize = try resolveFileSize(at: fileURL, fallback: metadata.sizeBytes)
        guard fileSize > 0 else {
            throw APIError.fileReadFailed("不能上传空文件")
        }
        guard fileSize <= MediaFormatSets.maxUploadBytes else {
            throw APIError.payloadTooLarge("单个文件超过 12 GiB 上限")
        }
        if fileSize <= chunkThresholdBytes {
            return try await uploadOriginalDirect(
                serverUrl: serverUrl,
                token: token,
                fileURL: fileURL,
                metadata: metadata,
                onBytesWritten: onBytesWritten
            )
        }
        return try await uploadChunked(
            serverUrl: serverUrl,
            token: token,
            fileURL: fileURL,
            metadata: metadata,
            chunkSize: chunkSize,
            onBytesWritten: onBytesWritten
        )
    }

    // MARK: - Direct Upload (<= 32 MiB)

    public func uploadOriginalDirect(
        serverUrl: String,
        token: String,
        fileURL: URL,
        metadata: UploadMetadata,
        onBytesWritten: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> UploadResponse {
        try NetworkHelpers.checkCancellation()

        let fileSize = try resolveFileSize(at: fileURL, fallback: metadata.sizeBytes)
        guard fileSize > 0 else {
            throw APIError.fileReadFailed("不能上传空文件")
        }

        let url = try NetworkHelpers.buildURL(serverUrl: serverUrl, path: "/api/sync/upload")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = URLSessionFactory.originalTransferTimeout

        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            request.setValue(trimmedToken, forHTTPHeaderField: "X-API-Token")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let cleanLibIds = metadata.libraryIds
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanLibIds.isEmpty {
            request.setValue(cleanLibIds.joined(separator: ","), forHTTPHeaderField: "X-Library-Ids")
        }

        let mime = metadata.mimeType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "application/octet-stream"
            : metadata.mimeType.trimmingCharacters(in: .whitespacesAndNewlines)
        request.setValue(mime, forHTTPHeaderField: "Content-Type")
        request.setValue(mime, forHTTPHeaderField: "X-Mime-Type")

        let sha = metadata.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !sha.isEmpty {
            request.setValue(sha, forHTTPHeaderField: "X-File-Sha256")
        }
        let dhash = metadata.dhash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if dhash.count == 16 {
            request.setValue(dhash, forHTTPHeaderField: "X-File-Dhash")
        }

        request.setValue(RFC3986Encoder.encode(metadata.folder), forHTTPHeaderField: "X-Folder")
        request.setValue(RFC3986Encoder.encode(metadata.filename), forHTTPHeaderField: "X-Filename")

        if metadata.width > 0 {
            request.setValue(String(metadata.width), forHTTPHeaderField: "X-Width")
        }
        if metadata.height > 0 {
            request.setValue(String(metadata.height), forHTTPHeaderField: "X-Height")
        }
        if metadata.durationMs > 0 {
            request.setValue(String(metadata.durationMs), forHTTPHeaderField: "X-Duration-Ms")
        }
        if metadata.takenAtMs > 0 {
            request.setValue(String(metadata.takenAtMs), forHTTPHeaderField: "X-Taken-At")
        }
        request.setValue(String(fileSize), forHTTPHeaderField: "Content-Length")

        let progressDelegate = UploadProgressDelegate(maxBytes: fileSize, onBytesWritten: onBytesWritten)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await sessions.transferSession.upload(
                for: request,
                fromFile: fileURL,
                delegate: progressDelegate
            )
        } catch {
            throw NetworkHelpers.mapTransportError(error)
        }

        try NetworkHelpers.checkCancellation()
        let decoded = try parseUploadResponse(
            data: data,
            response: response,
            fallbackLibraryIds: cleanLibIds,
            fallbackError: "上传失败"
        )
        progressDelegate.flushRemaining()
        return decoded
    }

    // MARK: - Resumable Chunked Upload (32 MiB .. 12 GiB)

    public func uploadChunked(
        serverUrl: String,
        token: String,
        fileURL: URL,
        metadata: UploadMetadata,
        chunkSize: Int = MediaFormatSets.defaultChunkSizeBytes,
        onBytesWritten: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> UploadResponse {
        try NetworkHelpers.checkCancellation()

        let totalBytes = try resolveFileSize(at: fileURL, fallback: metadata.sizeBytes)
        guard totalBytes > 0 else {
            throw APIError.fileReadFailed("不能上传空文件")
        }
        guard totalBytes <= MediaFormatSets.maxUploadBytes else {
            throw APIError.payloadTooLarge("单个文件超过 12 GiB 上限")
        }

        let effectiveMetadata = UploadMetadata(
            sha256: metadata.sha256,
            folder: metadata.folder,
            filename: metadata.filename,
            mimeType: metadata.mimeType,
            width: metadata.width,
            height: metadata.height,
            durationMs: metadata.durationMs,
            takenAtMs: metadata.takenAtMs,
            sizeBytes: totalBytes,
            libraryIds: metadata.libraryIds,
            dhash: metadata.dhash
        )
        let clampedChunkSize = max(Self.minChunkSizeBytes, min(Self.maxChunkSizeBytes, chunkSize))

        // Single reusable temporary chunk file (~16 MiB peak disk usage even for 12 GiB files).
        try ensureDirectoryExists(temporaryDirectory)
        let tempChunkURL = temporaryDirectory.appendingPathComponent("pm_sync_chunk_\(UUID().uuidString).bin")
        defer {
            try? FileManager.default.removeItem(at: tempChunkURL)
        }

        var reInitAttempt = 0
        var totalReportedBytes: Int64 = 0

        while true {
            try NetworkHelpers.checkCancellation()

            let initRequest = ChunkInitRequest(metadata: effectiveMetadata, chunkSize: clampedChunkSize)
            let initResponse = try await initChunkSession(
                serverUrl: serverUrl,
                token: token,
                request: initRequest
            )

            // Branch 1: Instant global CAS deduplication (0 bytes transferred).
            if initResponse.instantDedup {
                let remaining = max(0, totalBytes - totalReportedBytes)
                if remaining > 0 {
                    totalReportedBytes += remaining
                    onBytesWritten?(remaining)
                }
                let resolvedIds = initResponse.libraryIds.isEmpty ? effectiveMetadata.libraryIds : initResponse.libraryIds
                return UploadResponse(
                    ok: true,
                    deduplicated: true,
                    assetId: initResponse.assetId,
                    sha256: initResponse.sha256.isEmpty ? effectiveMetadata.sha256 : initResponse.sha256,
                    libraryId: resolvedIds.first ?? "",
                    libraryIds: resolvedIds,
                    thumbUploadUrl: initResponse.thumbUploadUrl,
                    previewUploadUrl: initResponse.previewUploadUrl,
                    item: initResponse.item,
                    items: initResponse.items
                )
            }

            let sessionId = initResponse.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
            let serverChunkSize = max(Self.minChunkSizeBytes, initResponse.chunkSize)
            let totalChunks = initResponse.totalChunks
            guard !sessionId.isEmpty, totalChunks > 0 else {
                throw APIError.serverError(message: "服务器返回无效上传会话")
            }

            let receivedSet = Set(initResponse.receivedChunks)
            let shouldContinueAfter410 = try await uploadPendingChunks(
                serverUrl: serverUrl,
                token: token,
                fileURL: fileURL,
                tempChunkURL: tempChunkURL,
                sessionId: sessionId,
                serverChunkSize: serverChunkSize,
                totalChunks: totalChunks,
                totalBytes: totalBytes,
                receivedSet: receivedSet,
                isFirstSessionLifecycle: reInitAttempt == 0,
                totalReportedBytes: &totalReportedBytes,
                onBytesWritten: onBytesWritten
            )

            if shouldContinueAfter410 {
                if reInitAttempt < maxSessionReInits {
                    reInitAttempt += 1
                    continue
                }
                throw APIError.sessionGone("临时分片文件多次失效，请重新上传（410）")
            }

            do {
                let result = try await completeChunkSession(
                    serverUrl: serverUrl,
                    token: token,
                    sessionId: sessionId,
                    fallbackLibraryIds: effectiveMetadata.libraryIds
                )
                let remaining = max(0, totalBytes - totalReportedBytes)
                if remaining > 0 {
                    totalReportedBytes += remaining
                    onBytesWritten?(remaining)
                }
                return result
            } catch let apiError as APIError {
                if case .sessionGone = apiError, reInitAttempt < maxSessionReInits {
                    reInitAttempt += 1
                    continue
                }
                throw apiError
            }
        }
    }

    // MARK: - Chunk Session Control Endpoints

    public func initChunkSession(
        serverUrl: String,
        token: String,
        request: ChunkInitRequest
    ) async throws -> ChunkInitResponse {
        try NetworkHelpers.checkCancellation()
        let url = try NetworkHelpers.buildURL(serverUrl: serverUrl, path: "/api/sync/chunk/init")
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = URLSessionFactory.ordinaryWriteTimeout
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            urlRequest.setValue(trimmedToken, forHTTPHeaderField: "X-API-Token")
        }
        urlRequest.httpBody = try encoder.encode(request)

        let (data, response) = try await performDataRequest(urlRequest, on: sessions.standardSession)
        let http = try requireHTTPResponse(response)
        guard (200...299).contains(http.statusCode) else {
            let err = NetworkHelpers.parseErrorBody(
                from: data,
                fallback: "初始化分片上传失败（HTTP \(http.statusCode)）"
            )
            throw APIError.fromHTTP(statusCode: http.statusCode, message: err.message)
        }
        let decoded: ChunkInitResponse
        do {
            decoded = try decoder.decode(ChunkInitResponse.self, from: data)
        } catch {
            throw APIError.decodingFailed(error.localizedDescription)
        }
        guard decoded.ok else {
            let msg = decoded.error.isEmpty ? "初始化分片上传失败（HTTP \(http.statusCode)）" : decoded.error
            throw APIError.serverError(message: msg)
        }
        return decoded
    }

    public func queryChunkSessionStatus(
        serverUrl: String,
        token: String,
        sessionId: String
    ) async throws -> ChunkStatusResponse {
        try NetworkHelpers.checkCancellation()
        let encodedId = RFC3986Encoder.encode(sessionId.trimmingCharacters(in: .whitespacesAndNewlines))
        let url = try NetworkHelpers.buildURL(serverUrl: serverUrl, path: "/api/sync/chunk/\(encodedId)")
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "GET"
        urlRequest.timeoutInterval = URLSessionFactory.ordinaryGETTimeout
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            urlRequest.setValue(trimmedToken, forHTTPHeaderField: "X-API-Token")
        }

        let (data, response) = try await performDataRequest(urlRequest, on: sessions.standardSession)
        let http = try requireHTTPResponse(response)
        guard (200...299).contains(http.statusCode) else {
            let err = NetworkHelpers.parseErrorBody(
                from: data,
                fallback: "查询分片会话失败（HTTP \(http.statusCode)）"
            )
            throw APIError.fromHTTP(statusCode: http.statusCode, message: err.message)
        }
        let decoded: ChunkStatusResponse
        do {
            decoded = try decoder.decode(ChunkStatusResponse.self, from: data)
        } catch {
            throw APIError.decodingFailed(error.localizedDescription)
        }
        guard decoded.ok else {
            throw APIError.serverError(message: "查询分片会话失败")
        }
        return decoded
    }

    public func abortChunkSession(
        serverUrl: String,
        token: String,
        sessionId: String
    ) async {
        let trimmedId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { return }
        guard let url = try? NetworkHelpers.buildURL(
            serverUrl: serverUrl,
            path: "/api/sync/chunk/\(RFC3986Encoder.encode(trimmedId))"
        ) else {
            return
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "DELETE"
        urlRequest.timeoutInterval = URLSessionFactory.ordinaryWriteTimeout
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            urlRequest.setValue(trimmedToken, forHTTPHeaderField: "X-API-Token")
        }
        _ = try? await sessions.standardSession.data(for: urlRequest)
    }

    // MARK: - Private Chunk Pipeline Helpers

    private enum ChunkPutOutcome {
        case uploaded
        case sessionGone
    }

    private func uploadPendingChunks(
        serverUrl: String,
        token: String,
        fileURL: URL,
        tempChunkURL: URL,
        sessionId: String,
        serverChunkSize: Int,
        totalChunks: Int,
        totalBytes: Int64,
        receivedSet: Set<Int>,
        isFirstSessionLifecycle: Bool,
        totalReportedBytes: inout Int64,
        onBytesWritten: (@Sendable (Int64) -> Void)?
    ) async throws -> Bool {
        let sourceHandle: FileHandle
        do {
            sourceHandle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw APIError.fileReadFailed("无法打开本地大文件：\(error.localizedDescription)")
        }
        defer {
            try? sourceHandle.close()
        }

        for chunkIndex in 0..<totalChunks {
            try NetworkHelpers.checkCancellation()

            let offset = Int64(chunkIndex) * Int64(serverChunkSize)
            let remainingInFile = totalBytes - offset
            guard remainingInFile > 0 else { break }
            let expectedLen = Int(min(Int64(serverChunkSize), remainingInFile))

            if receivedSet.contains(chunkIndex) {
                if isFirstSessionLifecycle {
                    let delta = min(Int64(expectedLen), max(0, totalBytes - totalReportedBytes))
                    if delta > 0 {
                        totalReportedBytes += delta
                        onBytesWritten?(delta)
                    }
                }
                continue
            }

            let chunkSha256 = try writeChunkSliceAndHash(
                from: sourceHandle,
                offset: UInt64(offset),
                length: expectedLen,
                to: tempChunkURL,
                chunkIndex: chunkIndex
            )

            let budget = max(0, totalBytes - totalReportedBytes)
            let chunkProgressBudget = min(Int64(expectedLen), budget)
            let outcome = try await uploadSingleChunkWithRetry(
                serverUrl: serverUrl,
                token: token,
                sessionId: sessionId,
                chunkIndex: chunkIndex,
                chunkFileURL: tempChunkURL,
                expectedLen: expectedLen,
                chunkSha256: chunkSha256,
                progressBudget: chunkProgressBudget,
                onBytesWritten: onBytesWritten
            )

            switch outcome {
            case .uploaded:
                totalReportedBytes += chunkProgressBudget
            case .sessionGone:
                return true
            }
        }
        return false
    }

    private func writeChunkSliceAndHash(
        from sourceHandle: FileHandle,
        offset: UInt64,
        length: Int,
        to tempChunkURL: URL,
        chunkIndex: Int
    ) throws -> String {
        do {
            try sourceHandle.seek(toOffset: offset)
        } catch {
            throw APIError.fileReadFailed("定位本地分片 #\(chunkIndex) 失败：\(error.localizedDescription)")
        }

        guard FileManager.default.createFile(atPath: tempChunkURL.path, contents: nil) else {
            throw APIError.fileReadFailed("无法创建临时分片文件")
        }

        let outHandle: FileHandle
        do {
            outHandle = try FileHandle(forWritingTo: tempChunkURL)
        } catch {
            throw APIError.fileReadFailed("无法写入临时分片文件：\(error.localizedDescription)")
        }
        defer {
            try? outHandle.close()
        }

        var hasher = SHA256()
        var remaining = length

        while remaining > 0 {
            try NetworkHelpers.checkCancellation()
            let toRead = min(Self.streamBufferSize, remaining)
            let slice: Data?
            do {
                slice = try sourceHandle.read(upToCount: toRead)
            } catch {
                throw APIError.fileReadFailed("读取本地分片 #\(chunkIndex) 失败：\(error.localizedDescription)")
            }
            guard let chunk = slice, !chunk.isEmpty else {
                throw APIError.fileReadFailed("读取本地分片 #\(chunkIndex) 提前结束")
            }
            hasher.update(data: chunk)
            do {
                try outHandle.write(contentsOf: chunk)
            } catch {
                throw APIError.fileReadFailed("写入临时分片 #\(chunkIndex) 失败：\(error.localizedDescription)")
            }
            remaining -= chunk.count
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func uploadSingleChunkWithRetry(
        serverUrl: String,
        token: String,
        sessionId: String,
        chunkIndex: Int,
        chunkFileURL: URL,
        expectedLen: Int,
        chunkSha256: String,
        progressBudget: Int64,
        onBytesWritten: (@Sendable (Int64) -> Void)?
    ) async throws -> ChunkPutOutcome {
        let encodedSid = RFC3986Encoder.encode(sessionId)
        let url = try NetworkHelpers.buildURL(serverUrl: serverUrl, path: "/api/sync/chunk/\(encodedSid)/\(chunkIndex)")
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)

        var lastError: APIError = .networkError("分片 #\(chunkIndex) 上传失败")
        var reportedForChunk: Int64 = 0

        for attempt in 1...Self.maxChunkAttempts {
            try NetworkHelpers.checkCancellation()

            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            request.timeoutInterval = URLSessionFactory.originalTransferTimeout
            if !trimmedToken.isEmpty {
                request.setValue(trimmedToken, forHTTPHeaderField: "X-API-Token")
            }
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue(chunkSha256, forHTTPHeaderField: "X-Chunk-Sha256")
            request.setValue(String(expectedLen), forHTTPHeaderField: "Content-Length")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let attemptDelegate: UploadProgressDelegate?
            if attempt == 1 && progressBudget > 0 {
                attemptDelegate = UploadProgressDelegate(maxBytes: progressBudget, onBytesWritten: onBytesWritten)
            } else {
                attemptDelegate = nil
            }

            do {
                let (data, response) = try await sessions.transferSession.upload(
                    for: request,
                    fromFile: chunkFileURL,
                    delegate: attemptDelegate
                )
                if let attemptDelegate {
                    reportedForChunk += attemptDelegate.reportedBytes
                }

                let http = try requireHTTPResponse(response)
                if (200...299).contains(http.statusCode) {
                    let remaining = max(0, progressBudget - reportedForChunk)
                    if remaining > 0 {
                        reportedForChunk += remaining
                        onBytesWritten?(remaining)
                    }
                    return .uploaded
                }

                let errBody = NetworkHelpers.parseErrorBody(
                    from: data,
                    fallback: "分片 #\(chunkIndex) 上传失败（HTTP \(http.statusCode)）"
                )
                let apiError = APIError.fromHTTP(statusCode: http.statusCode, message: errBody.message)

                if http.statusCode == 410 {
                    return .sessionGone
                }
                // Fatal non-retryable errors abort immediately without wasting retry backoff.
                if http.statusCode == 401
                    || http.statusCode == 403
                    || http.statusCode == 413
                    || http.statusCode == 415
                    || http.statusCode == 507
                {
                    throw apiError
                }
                lastError = apiError
            } catch let apiError as APIError {
                if let attemptDelegate {
                    reportedForChunk += attemptDelegate.reportedBytes
                }
                if apiError.isCancelled || apiError.shouldAbortSyncBatch {
                    throw apiError
                }
                lastError = apiError
            } catch {
                if let attemptDelegate {
                    reportedForChunk += attemptDelegate.reportedBytes
                }
                let mapped = NetworkHelpers.mapTransportError(error)
                if mapped.isCancelled {
                    throw mapped
                }
                lastError = mapped
            }

            if attempt < Self.maxChunkAttempts {
                let backoff = retryBaseDelayNanoseconds * UInt64(attempt) // 1s, then 2s
                if backoff > 0 {
                    do {
                        try await Task.sleep(nanoseconds: backoff)
                    } catch {
                        throw APIError.cancelled
                    }
                }
            }
        }

        throw lastError
    }

    private func completeChunkSession(
        serverUrl: String,
        token: String,
        sessionId: String,
        fallbackLibraryIds: [String]
    ) async throws -> UploadResponse {
        try NetworkHelpers.checkCancellation()
        let encodedSid = RFC3986Encoder.encode(sessionId)
        let url = try NetworkHelpers.buildURL(serverUrl: serverUrl, path: "/api/sync/chunk/\(encodedSid)/complete")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = URLSessionFactory.chunkCompleteTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            request.setValue(trimmedToken, forHTTPHeaderField: "X-API-Token")
        }
        request.httpBody = Data("{}".utf8)

        let (data, response) = try await performDataRequest(request, on: sessions.chunkCompleteSession)
        return try parseUploadResponse(
            data: data,
            response: response,
            fallbackLibraryIds: fallbackLibraryIds,
            fallbackError: "合并分片失败"
        )
    }

    private func performDataRequest(
        _ request: URLRequest,
        on session: URLSession
    ) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch {
            throw NetworkHelpers.mapTransportError(error)
        }
    }

    private func requireHTTPResponse(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else {
            throw APIError.networkError("服务器响应格式异常")
        }
        return http
    }

    private func parseUploadResponse(
        data: Data,
        response: URLResponse,
        fallbackLibraryIds: [String],
        fallbackError: String
    ) throws -> UploadResponse {
        let http = try requireHTTPResponse(response)
        guard (200...299).contains(http.statusCode) else {
            let errBody = NetworkHelpers.parseErrorBody(
                from: data,
                fallback: "\(fallbackError)（HTTP \(http.statusCode)）"
            )
            throw APIError.fromHTTP(statusCode: http.statusCode, message: errBody.message)
        }

        let decoded: UploadResponse
        do {
            decoded = try decoder.decode(UploadResponse.self, from: data)
        } catch {
            throw APIError.decodingFailed(error.localizedDescription)
        }

        guard decoded.ok else {
            let msg = decoded.error.isEmpty ? "\(fallbackError)（HTTP \(http.statusCode)）" : decoded.error
            throw APIError.serverError(message: msg)
        }

        if decoded.libraryIds.isEmpty && !fallbackLibraryIds.isEmpty {
            return UploadResponse(
                ok: decoded.ok,
                deduplicated: decoded.deduplicated,
                assetId: decoded.assetId,
                sha256: decoded.sha256,
                libraryId: decoded.libraryId.isEmpty ? (fallbackLibraryIds.first ?? "") : decoded.libraryId,
                libraryIds: fallbackLibraryIds,
                thumbUploadUrl: decoded.thumbUploadUrl,
                previewUploadUrl: decoded.previewUploadUrl,
                item: decoded.item,
                items: decoded.items,
                error: decoded.error
            )
        }
        return decoded
    }

    private func resolveFileSize(at fileURL: URL, fallback: Int64) throws -> Int64 {
        guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
            throw APIError.fileReadFailed("无法读取本地文件：\(fileURL.lastPathComponent)")
        }
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            if let num = attrs[.size] as? NSNumber {
                return num.int64Value
            }
            return fallback
        } catch {
            throw APIError.fileReadFailed("无法读取本地文件属性：\(error.localizedDescription)")
        }
    }

    private func ensureDirectoryExists(_ directory: URL) throws {
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw APIError.fileReadFailed("无法创建临时目录：\(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Upload Progress Task Delegate

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int64
    private let onBytesWritten: (@Sendable (Int64) -> Void)?
    private var _reportedBytes: Int64 = 0

    init(maxBytes: Int64, onBytesWritten: (@Sendable (Int64) -> Void)?) {
        self.maxBytes = max(0, maxBytes)
        self.onBytesWritten = onBytesWritten
    }

    var reportedBytes: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return _reportedBytes
    }

    func flushRemaining() {
        let remaining: Int64
        lock.lock()
        remaining = max(0, maxBytes - _reportedBytes)
        _reportedBytes += remaining
        lock.unlock()
        if remaining > 0 {
            onBytesWritten?(remaining)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard bytesSent > 0 else { return }
        let delta: Int64
        lock.lock()
        let allowed = max(0, maxBytes - _reportedBytes)
        delta = min(bytesSent, allowed)
        _reportedBytes += delta
        lock.unlock()
        if delta > 0 {
            onBytesWritten?(delta)
        }
    }
}
