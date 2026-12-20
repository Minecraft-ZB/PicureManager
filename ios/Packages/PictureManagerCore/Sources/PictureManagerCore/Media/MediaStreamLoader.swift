import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Diagnostic/UI stream event emitted by `MediaStreamLoader` (e.g. cold storage stream tier or HTTP failures).
public enum MediaStreamEvent: Sendable, Equatable {
    case coldStreamDetected
    case httpError(statusCode: Int)
}

/// Parsed HTTP `Content-Range` header metadata (e.g. `bytes 0-65535/1048576`).
public struct ParsedContentRange: Sendable, Equatable {
    public let start: Int64?
    public let end: Int64?
    public let totalLength: Int64?

    public init(start: Int64?, end: Int64?, totalLength: Int64?) {
        self.start = start
        self.end = end
        self.totalLength = totalLength
    }
}

// MARK: - Internal Abstraction for Deterministic AVAssetResourceLoader Unit Testing

protocol StreamContentInfoHandling: AnyObject {
    var contentType: String? { get set }
    var contentLength: Int64 { get set }
    var isByteRangeAccessSupported: Bool { get set }
}

protocol StreamDataRequestHandling: AnyObject {
    var requestedOffset: Int64 { get }
    var currentOffset: Int64 { get }
    var requestedLength: Int { get }
    var requestsAllDataToEndOfResource: Bool { get }
    func respond(with data: Data)
}

protocol StreamLoadingRequestHandling: AnyObject {
    var requestID: ObjectIdentifier { get }
    var requestURL: URL? { get }
    var contentInfo: (any StreamContentInfoHandling)? { get }
    var dataRequest: (any StreamDataRequestHandling)? { get }
    func finishLoading()
    func finishLoading(with error: (any Error)?)
}

private final class AVContentInfoBox: StreamContentInfoHandling {
    private let wrapped: AVAssetResourceLoadingContentInformationRequest

    init(_ wrapped: AVAssetResourceLoadingContentInformationRequest) {
        self.wrapped = wrapped
    }

    var contentType: String? {
        get { wrapped.contentType }
        set { wrapped.contentType = newValue }
    }

    var contentLength: Int64 {
        get { wrapped.contentLength }
        set { wrapped.contentLength = newValue }
    }

    var isByteRangeAccessSupported: Bool {
        get { wrapped.isByteRangeAccessSupported }
        set { wrapped.isByteRangeAccessSupported = newValue }
    }
}

private final class AVDataRequestBox: StreamDataRequestHandling {
    private let wrapped: AVAssetResourceLoadingDataRequest

    init(_ wrapped: AVAssetResourceLoadingDataRequest) {
        self.wrapped = wrapped
    }

    var requestedOffset: Int64 { wrapped.requestedOffset }
    var currentOffset: Int64 { wrapped.currentOffset }
    var requestedLength: Int { wrapped.requestedLength }
    var requestsAllDataToEndOfResource: Bool { wrapped.requestsAllDataToEndOfResource }

    func respond(with data: Data) {
        wrapped.respond(with: data)
    }
}

private final class AVLoadingRequestBox: StreamLoadingRequestHandling {
    private let wrapped: AVAssetResourceLoadingRequest
    let contentInfo: (any StreamContentInfoHandling)?
    let dataRequest: (any StreamDataRequestHandling)?

    init(_ wrapped: AVAssetResourceLoadingRequest) {
        self.wrapped = wrapped
        self.contentInfo = wrapped.contentInformationRequest.map { AVContentInfoBox($0) }
        self.dataRequest = wrapped.dataRequest.map { AVDataRequestBox($0) }
    }

    var requestID: ObjectIdentifier { ObjectIdentifier(wrapped) }
    var requestURL: URL? { wrapped.request.url }

    func finishLoading() {
        wrapped.finishLoading()
    }

    func finishLoading(with error: (any Error)?) {
        wrapped.finishLoading(with: error)
    }
}

// MARK: - MediaStreamLoader

/// Authenticated HTTP Range 206 streaming proxy for `AVURLAsset` (`AVAssetResourceLoaderDelegate`).
///
/// Strictly implements iOS design plan §4.3 (revised):
/// - Maps `pmstream://` -> `http://` and `pmstreams://` -> `https://` without leaking `X-API-Token` in URL queries.
/// - Confines all mutable state, `AVAssetResourceLoaderDelegate` callbacks, and `URLSessionDataDelegate`
///   callbacks to a single dedicated serial `DispatchQueue` (`loaderQueue`) for Swift 6 strict concurrency safety.
/// - Uses a dedicated `streamSession` (`timeoutIntervalForRequest = 180s`, `timeoutIntervalForResource = 604800s`).
/// - Combined requests (`dataRequest != nil`, with or without `contentInformationRequest`) issue a SINGLE
///   `GET` with `X-API-Token` + `Range`, populating metadata and streaming bytes in one round-trip.
/// - Metadata-only requests (`contentInformationRequest != nil && dataRequest == nil`) send `HEAD`,
///   automatically falling back to `GET Range: bytes=0-1` when `Content-Length` is omitted.
/// - Immediately aborts on any non-200/206 status (401/403/404/416/502/503) without feeding error JSON to `dataRequest`.
/// - Protects against unexpected `200 OK` responses (clamps `requestedLength` at offset 0, skips small offsets
///   within `unexpected200SkipLimitBytes`, aborts when requested offset exceeds the safety threshold).
/// - Immediately cancels the underlying `URLSessionDataTask` on `resourceLoader(_:didCancel:)`.
public final class MediaStreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    public static let httpCustomScheme = "pmstream"
    public static let httpsCustomScheme = "pmstreams"
    public static let requestIdleTimeoutSeconds: TimeInterval = 180
    public static let resourceTotalTimeoutSeconds: TimeInterval = 604_800
    public static let defaultUnexpected200SkipLimitBytes: Int64 = 1 * 1024 * 1024 // 1 MiB

    private final class WeakSessionDelegateProxy: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        weak var owner: MediaStreamLoader?

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            owner?.handleResponse(dataTask: dataTask, response: response, completionHandler: completionHandler)
                ?? completionHandler(.cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            owner?.handleData(dataTask: dataTask, data: data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            owner?.handleComplete(task: task, error: error)
        }
    }

    private enum ResponseMode {
        case pending
        case metadataHead
        case metadataRangeFallback
        case partial206(remainingLimit: Int64?)
        case unexpected200(bytesToSkip: Int64, remainingLimit: Int64?)
    }

    private final class ActiveContext {
        let requestID: ObjectIdentifier
        let originalURL: URL
        let loadingRequest: any StreamLoadingRequestHandling
        let requestedStartOffset: Int64
        let requestedRemainingLength: Int64?
        var currentTask: URLSessionDataTask?
        var currentTaskIdentifier: Int = -1
        var mode: ResponseMode = .pending
        var validatedOK = false
        var finished = false

        init(
            requestID: ObjectIdentifier,
            originalURL: URL,
            loadingRequest: any StreamLoadingRequestHandling,
            requestedStartOffset: Int64,
            requestedRemainingLength: Int64? = nil
        ) {
            self.requestID = requestID
            self.originalURL = originalURL
            self.loadingRequest = loadingRequest
            self.requestedStartOffset = requestedStartOffset
            self.requestedRemainingLength = requestedRemainingLength
        }
    }

    /// Dedicated serial queue driving both `AVAssetResourceLoaderDelegate` and `streamSession`.
    public let loaderQueue: DispatchQueue

    private let token: String
    private let unexpected200SkipLimitBytes: Int64
    private let onStreamEvent: (@Sendable (MediaStreamEvent) -> Void)?
    private let streamSession: URLSession
    let sessionConfigurationForTesting: URLSessionConfiguration

    // Mutable state strictly confined to `loaderQueue`.
    private var contextByRequestId: [ObjectIdentifier: ActiveContext] = [:]
    private var contextByTaskId: [Int: ActiveContext] = [:]
    private var invalidated = false

    public init(
        token: String,
        sessionConfiguration: URLSessionConfiguration? = nil,
        unexpected200SkipLimitBytes: Int64 = MediaStreamLoader.defaultUnexpected200SkipLimitBytes,
        onStreamEvent: (@Sendable (MediaStreamEvent) -> Void)? = nil
    ) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.unexpected200SkipLimitBytes = max(0, unexpected200SkipLimitBytes)
        self.onStreamEvent = onStreamEvent
        self.loaderQueue = DispatchQueue(label: "com.qubaobao.streamloader")

        let config = (sessionConfiguration?.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.timeoutIntervalForRequest = Self.requestIdleTimeoutSeconds
        config.timeoutIntervalForResource = Self.resourceTotalTimeoutSeconds
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        self.sessionConfigurationForTesting = config

        let delegateQueue = OperationQueue()
        delegateQueue.name = "com.qubaobao.streamloader.session"
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = loaderQueue

        let proxy = WeakSessionDelegateProxy()
        self.streamSession = URLSession(configuration: config, delegate: proxy, delegateQueue: delegateQueue)

        super.init()
        proxy.owner = self
    }

    deinit {
        streamSession.invalidateAndCancel()
    }

    // MARK: - Public URL Scheme & Asset Helpers

    /// Rewrites `http://` -> `pmstream://` and `https://` -> `pmstreams://` for `AVURLAsset`.
    public static func streamURL(from httpURL: URL) -> URL? {
        guard var components = URLComponents(url: httpURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased() else {
            return nil
        }
        switch scheme {
        case "http":
            components.scheme = httpCustomScheme
        case "https":
            components.scheme = httpsCustomScheme
        case httpCustomScheme, httpsCustomScheme:
            break
        default:
            return nil
        }
        return components.url
    }

    /// Restores `pmstream://` -> `http://` and `pmstreams://` -> `https://`.
    public static func originalHTTPURL(from streamURL: URL) -> URL? {
        guard var components = URLComponents(url: streamURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased() else {
            return nil
        }
        switch scheme {
        case httpCustomScheme:
            components.scheme = "http"
        case httpsCustomScheme:
            components.scheme = "https"
        default:
            return nil
        }
        return components.url
    }

    /// Parses an HTTP `Content-Range` header (e.g. `bytes 0-1/1024`, `bytes 0-1/*`, `bytes */1024`).
    public static func parseContentRange(_ header: String) -> ParsedContentRange? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
        let body = trimmed.dropFirst(6).trimmingCharacters(in: .whitespacesAndNewlines)
        let slashParts = body.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard slashParts.count == 2 else { return nil }

        let rangePart = String(slashParts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        let totalPart = String(slashParts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        let totalLength: Int64? = (totalPart == "*") ? nil : Int64(totalPart)

        if rangePart == "*" {
            return ParsedContentRange(start: nil, end: nil, totalLength: totalLength)
        }
        let dashParts = rangePart.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard dashParts.count == 2,
              let start = Int64(dashParts[0].trimmingCharacters(in: .whitespacesAndNewlines)),
              let end = Int64(dashParts[1].trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return ParsedContentRange(start: start, end: end, totalLength: totalLength)
    }

    /// Resolves an Apple `UTType` identifier from MIME type or URL path extension for `AVAssetResourceLoadingContentInformationRequest`.
    public static func resolveUTTypeIdentifier(mimeType: String?, url: URL) -> String {
        if let rawMime = mimeType {
            let cleanMime = rawMime
                .split(separator: ";")
                .first
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
            if !cleanMime.isEmpty, let utType = UTType(mimeType: cleanMime) {
                return utType.identifier
            }
        }
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
            return utType.identifier
        }
        return UTType.mpeg4Movie.identifier
    }

    /// Creates an `AVURLAsset` configured with custom streaming scheme and attached `MediaStreamLoader` on `loaderQueue`.
    public func makeStreamingAsset(from httpURL: URL) -> AVURLAsset? {
        guard let customURL = Self.streamURL(from: httpURL) else {
            return nil
        }
        let asset = AVURLAsset(url: customURL)
        asset.resourceLoader.setDelegate(self, queue: loaderQueue)
        return asset
    }

    /// Cancels all in-flight streaming requests and invalidates the underlying `URLSession`.
    public func invalidate() {
        loaderQueue.async { [weak self] in
            guard let self, !self.invalidated else { return }
            self.invalidated = true
            let pending = Array(self.contextByRequestId.values)
            self.contextByRequestId.removeAll()
            self.contextByTaskId.removeAll()
            for ctx in pending where !ctx.finished {
                ctx.finished = true
                ctx.currentTask?.cancel()
                ctx.loadingRequest.finishLoading(with: APIError.cancelled)
            }
            self.streamSession.invalidateAndCancel()
        }
    }

    // MARK: - AVAssetResourceLoaderDelegate

    public func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        _ = resourceLoader
        let boxed = AVLoadingRequestBox(loadingRequest)
        return handleLoadingRequestOnQueue(boxed)
    }

    public func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        _ = resourceLoader
        cancelLoadingRequestOnQueue(requestID: ObjectIdentifier(loadingRequest))
    }

    // MARK: - Internal Test Entry Points (Always Dispatched on `loaderQueue`)

    func enqueueLoadingRequestForTesting(_ request: any StreamLoadingRequestHandling & Sendable) {
        loaderQueue.async { [weak self] in
            _ = self?.handleLoadingRequestOnQueue(request)
        }
    }

    func cancelLoadingRequestForTesting(requestID: ObjectIdentifier) {
        loaderQueue.async { [weak self] in
            self?.cancelLoadingRequestOnQueue(requestID: requestID)
        }
    }

    // MARK: - Serial Queue State Machine

    private func handleLoadingRequestOnQueue(_ loadingRequest: any StreamLoadingRequestHandling) -> Bool {
        dispatchPrecondition(condition: .onQueue(loaderQueue))
        guard !invalidated,
              let rawURL = loadingRequest.requestURL,
              let originalURL = Self.originalHTTPURL(from: rawURL) else {
            return false
        }

        let requestID = loadingRequest.requestID

        if let dataRequest = loadingRequest.dataRequest {
            // Combined request (contentInfo + dataRequest) OR pure data request:
            // Always send a SINGLE GET Range request with X-API-Token!
            // Note: `requestedLength` is always relative to `requestedOffset`, not `currentOffset`.
            let startOffset = max(0, max(dataRequest.requestedOffset, dataRequest.currentOffset))
            let rangeHeader: String
            let remainingLength: Int64?
            if dataRequest.requestsAllDataToEndOfResource {
                rangeHeader = "bytes=\(startOffset)-"
                remainingLength = nil
            } else {
                let rawRemaining = (dataRequest.requestedOffset + Int64(dataRequest.requestedLength)) - startOffset
                if rawRemaining <= 0 {
                    loadingRequest.finishLoading()
                    return true
                }
                let reqLen = max(1, rawRemaining)
                let endOffset = startOffset + reqLen - 1
                rangeHeader = "bytes=\(startOffset)-\(endOffset)"
                remainingLength = reqLen
            }

            let urlRequest = buildAuthenticatedRequest(url: originalURL, method: "GET", rangeHeader: rangeHeader)
            let task = streamSession.dataTask(with: urlRequest)

            let ctx = ActiveContext(
                requestID: requestID,
                originalURL: originalURL,
                loadingRequest: loadingRequest,
                requestedStartOffset: startOffset,
                requestedRemainingLength: remainingLength
            )
            ctx.currentTask = task
            ctx.currentTaskIdentifier = task.taskIdentifier
            ctx.mode = .pending

            contextByRequestId[requestID] = ctx
            contextByTaskId[task.taskIdentifier] = ctx
            task.resume()
            return true
        }

        if loadingRequest.contentInfo != nil {
            // Metadata-only request (contentInfo != nil && dataRequest == nil):
            // Send HEAD first; fallback to GET Range: bytes=0-1 if Content-Length is missing.
            let urlRequest = buildAuthenticatedRequest(url: originalURL, method: "HEAD", rangeHeader: nil)
            let task = streamSession.dataTask(with: urlRequest)

            let ctx = ActiveContext(
                requestID: requestID,
                originalURL: originalURL,
                loadingRequest: loadingRequest,
                requestedStartOffset: 0
            )
            ctx.currentTask = task
            ctx.currentTaskIdentifier = task.taskIdentifier
            ctx.mode = .metadataHead

            contextByRequestId[requestID] = ctx
            contextByTaskId[task.taskIdentifier] = ctx
            task.resume()
            return true
        }

        return false
    }

    private func cancelLoadingRequestOnQueue(requestID: ObjectIdentifier) {
        dispatchPrecondition(condition: .onQueue(loaderQueue))
        guard let ctx = contextByRequestId.removeValue(forKey: requestID) else {
            return
        }
        contextByTaskId.removeValue(forKey: ctx.currentTaskIdentifier)
        ctx.finished = true
        ctx.currentTask?.cancel()
    }

    private func handleResponse(
        dataTask: URLSessionDataTask,
        response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        dispatchPrecondition(condition: .onQueue(loaderQueue))
        guard let ctx = contextByTaskId[dataTask.taskIdentifier], !ctx.finished else {
            completionHandler(.cancel)
            return
        }

        guard let http = response as? HTTPURLResponse else {
            failContext(ctx, error: APIError.networkError("无效的流媒体响应"))
            completionHandler(.cancel)
            return
        }

        let statusCode = http.statusCode
        if let tier = http.value(forHTTPHeaderField: "X-Storage-Tier"),
           tier.lowercased() == "cold-stream" {
            onStreamEvent?(.coldStreamDetected)
        }

        // Strict guard: NEVER accept non-200/206 responses and NEVER feed JSON error bodies to dataRequest.
        guard statusCode == 200 || statusCode == 206 else {
            onStreamEvent?(.httpError(statusCode: statusCode))
            let apiError = APIError.fromHTTP(
                statusCode: statusCode,
                message: "视频流式播放失败（HTTP \(statusCode)）"
            )
            failContext(ctx, error: apiError)
            completionHandler(.cancel)
            return
        }

        switch ctx.mode {
        case .metadataHead:
            handleMetadataHeadResponse(ctx: ctx, http: http, oldTask: dataTask, completionHandler: completionHandler)
        case .metadataRangeFallback:
            handleMetadataRangeFallbackResponse(ctx: ctx, http: http, completionHandler: completionHandler)
        case .pending, .partial206, .unexpected200:
            handleDataRequestResponse(ctx: ctx, http: http, completionHandler: completionHandler)
        }
    }

    private func handleMetadataHeadResponse(
        ctx: ActiveContext,
        http: HTTPURLResponse,
        oldTask: URLSessionDataTask,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let contentLength = resolveContentLength(from: http)
        if contentLength > 0 {
            if let info = ctx.loadingRequest.contentInfo {
                info.contentType = Self.resolveUTTypeIdentifier(mimeType: http.mimeType, url: ctx.originalURL)
                info.contentLength = contentLength
                let acceptRanges = http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() ?? ""
                info.isByteRangeAccessSupported = (acceptRanges != "none")
            }
            finishContextSuccessfully(ctx)
            completionHandler(.cancel)
            return
        }

        // HEAD lacked Content-Length -> seamlessly degrade to GET Range: bytes=0-1.
        contextByTaskId.removeValue(forKey: oldTask.taskIdentifier)
        let fallbackReq = buildAuthenticatedRequest(url: ctx.originalURL, method: "GET", rangeHeader: "bytes=0-1")
        let fallbackTask = streamSession.dataTask(with: fallbackReq)
        ctx.mode = .metadataRangeFallback
        ctx.currentTask = fallbackTask
        ctx.currentTaskIdentifier = fallbackTask.taskIdentifier
        contextByTaskId[fallbackTask.taskIdentifier] = ctx
        fallbackTask.resume()
        completionHandler(.cancel)
    }

    private func handleMetadataRangeFallbackResponse(
        ctx: ActiveContext,
        http: HTTPURLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let resolvedTotal: Int64
        if http.statusCode == 206,
           let crHeader = http.value(forHTTPHeaderField: "Content-Range"),
           let parsed = Self.parseContentRange(crHeader),
           let total = parsed.totalLength,
           total > 0 {
            resolvedTotal = total
        } else {
            resolvedTotal = resolveContentLength(from: http)
        }

        if let info = ctx.loadingRequest.contentInfo {
            info.contentType = Self.resolveUTTypeIdentifier(mimeType: http.mimeType, url: ctx.originalURL)
            if resolvedTotal > 0 {
                info.contentLength = resolvedTotal
            }
            let acceptRanges = http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() ?? ""
            info.isByteRangeAccessSupported = (http.statusCode == 206 || acceptRanges == "bytes")
        }
        finishContextSuccessfully(ctx)
        completionHandler(.cancel)
    }

    private func handleDataRequestResponse(
        ctx: ActiveContext,
        http: HTTPURLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let dataRequest = ctx.loadingRequest.dataRequest else {
            finishContextSuccessfully(ctx)
            completionHandler(.cancel)
            return
        }

        let remainingLimit: Int64?
        if dataRequest.requestsAllDataToEndOfResource {
            remainingLimit = nil
        } else if let precomputed = ctx.requestedRemainingLength {
            remainingLimit = precomputed
        } else {
            let computed = (dataRequest.requestedOffset + Int64(dataRequest.requestedLength)) - ctx.requestedStartOffset
            remainingLimit = max(0, computed)
        }

        if http.statusCode == 206 {
            let parsedRange = http
                .value(forHTTPHeaderField: "Content-Range")
                .flatMap { Self.parseContentRange($0) }
            let totalSize = parsedRange?.totalLength ?? resolveContentLength(from: http)

            if let info = ctx.loadingRequest.contentInfo {
                info.contentType = Self.resolveUTTypeIdentifier(mimeType: http.mimeType, url: ctx.originalURL)
                if totalSize > 0 {
                    info.contentLength = totalSize
                }
                info.isByteRangeAccessSupported = true
            }

            ctx.mode = .partial206(remainingLimit: remainingLimit)
            ctx.validatedOK = true
            completionHandler(.allow)
            return
        }

        // Unexpected 200 OK when Range was requested:
        let totalLength = resolveContentLength(from: http)
        if let info = ctx.loadingRequest.contentInfo {
            info.contentType = Self.resolveUTTypeIdentifier(mimeType: http.mimeType, url: ctx.originalURL)
            if totalLength > 0 {
                info.contentLength = totalLength
            }
            let acceptRanges = http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() ?? ""
            info.isByteRangeAccessSupported = (acceptRanges == "bytes")
        }

        // Guard against feeding offset-0 bytes to high offsets or wasting bandwidth skipping huge streams.
        if ctx.requestedStartOffset > unexpected200SkipLimitBytes {
            failContext(
                ctx,
                error: APIError.httpError(
                    statusCode: 200,
                    message: "上游返回全量 200 响应且请求偏移超出安全跳过阈值"
                )
            )
            completionHandler(.cancel)
            return
        }

        ctx.mode = .unexpected200(bytesToSkip: ctx.requestedStartOffset, remainingLimit: remainingLimit)
        ctx.validatedOK = true
        completionHandler(.allow)
    }

    private func handleData(dataTask: URLSessionDataTask, data: Data) {
        dispatchPrecondition(condition: .onQueue(loaderQueue))
        guard let ctx = contextByTaskId[dataTask.taskIdentifier],
              !ctx.finished,
              ctx.validatedOK,
              !data.isEmpty,
              let dataRequest = ctx.loadingRequest.dataRequest else {
            return
        }

        switch ctx.mode {
        case .partial206(let remainingLimit):
            if let remaining = remainingLimit {
                if remaining <= 0 {
                    finishContextSuccessfully(ctx)
                    dataTask.cancel()
                    return
                }
                let toDeliver = Int(min(Int64(data.count), remaining))
                let payload = (toDeliver == data.count) ? data : Data(data.prefix(toDeliver))
                dataRequest.respond(with: payload)
                let nextRemaining = remaining - Int64(toDeliver)
                ctx.mode = .partial206(remainingLimit: nextRemaining)
                if nextRemaining <= 0 {
                    finishContextSuccessfully(ctx)
                    dataTask.cancel()
                }
            } else {
                dataRequest.respond(with: data)
            }

        case .unexpected200(let bytesToSkip, let remainingLimit):
            if bytesToSkip >= Int64(data.count) {
                ctx.mode = .unexpected200(
                    bytesToSkip: bytesToSkip - Int64(data.count),
                    remainingLimit: remainingLimit
                )
                return
            }

            let slice = bytesToSkip > 0 ? data.dropFirst(Int(bytesToSkip)) : data[...]
            if let remaining = remainingLimit {
                if remaining <= 0 {
                    finishContextSuccessfully(ctx)
                    dataTask.cancel()
                    return
                }
                let toDeliver = Int(min(Int64(slice.count), remaining))
                dataRequest.respond(with: Data(slice.prefix(toDeliver)))
                let nextRemaining = remaining - Int64(toDeliver)
                ctx.mode = .unexpected200(bytesToSkip: 0, remainingLimit: nextRemaining)
                if nextRemaining <= 0 {
                    finishContextSuccessfully(ctx)
                    dataTask.cancel()
                }
            } else {
                dataRequest.respond(with: Data(slice))
                ctx.mode = .unexpected200(bytesToSkip: 0, remainingLimit: nil)
            }

        case .pending, .metadataHead, .metadataRangeFallback:
            return
        }
    }

    private func handleComplete(task: URLSessionTask, error: (any Error)?) {
        dispatchPrecondition(condition: .onQueue(loaderQueue))
        guard let ctx = contextByTaskId.removeValue(forKey: task.taskIdentifier) else {
            return
        }
        // Only finalize if this task is still the active task for the context.
        guard ctx.currentTaskIdentifier == task.taskIdentifier else {
            return
        }
        contextByRequestId.removeValue(forKey: ctx.requestID)

        guard !ctx.finished else {
            return
        }
        ctx.finished = true

        if let error {
            ctx.loadingRequest.finishLoading(with: error)
        } else {
            ctx.loadingRequest.finishLoading()
        }
    }

    // MARK: - Private Helpers

    private func buildAuthenticatedRequest(url: URL, method: String, rangeHeader: String?) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = Self.requestIdleTimeoutSeconds
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if !token.isEmpty {
            req.setValue(token, forHTTPHeaderField: "X-API-Token")
        }
        if let rangeHeader {
            req.setValue(rangeHeader, forHTTPHeaderField: "Range")
        }
        return req
    }

    private func resolveContentLength(from http: HTTPURLResponse) -> Int64 {
        if http.expectedContentLength > 0 {
            return http.expectedContentLength
        }
        if let raw = http.value(forHTTPHeaderField: "Content-Length"),
           let parsed = Int64(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed > 0 {
            return parsed
        }
        return 0
    }

    private func finishContextSuccessfully(_ ctx: ActiveContext) {
        guard !ctx.finished else { return }
        ctx.finished = true
        contextByRequestId.removeValue(forKey: ctx.requestID)
        contextByTaskId.removeValue(forKey: ctx.currentTaskIdentifier)
        ctx.loadingRequest.finishLoading()
    }

    private func failContext(_ ctx: ActiveContext, error: any Error) {
        guard !ctx.finished else { return }
        ctx.finished = true
        contextByRequestId.removeValue(forKey: ctx.requestID)
        contextByTaskId.removeValue(forKey: ctx.currentTaskIdentifier)
        ctx.loadingRequest.finishLoading(with: error)
    }
}
