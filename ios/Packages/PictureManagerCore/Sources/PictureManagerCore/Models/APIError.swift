import Foundation

/// Structured error type shared across PictureManagerCore networking, storage, sync, and download layers.
public enum APIError: Error, LocalizedError, Sendable, Equatable, Hashable {
    case notConfigured
    case invalidURL(String)
    case unauthorized(String)
    case forbidden(String)
    case notFound(String)
    case conflict(String)
    case payloadTooLarge(String)
    case unsupportedMediaType(String)
    case sessionGone(String)
    case insufficientStorage(String)
    case requirePrivateConfirm(String)
    case httpError(statusCode: Int, message: String)
    case serverError(message: String)
    case decodingFailed(String)
    case networkError(String)
    case cancelled
    case insufficientLocalDiskSpace(requiredBytes: Int64, availableBytes: Int64)
    case unsupportedLocalContainer(ext: String, message: String)
    case fileReadFailed(String)
    case photoLibraryPermissionDenied

    public var httpStatusCode: Int? {
        switch self {
        case .unauthorized:
            return 401
        case .forbidden:
            return 403
        case .notFound:
            return 404
        case .conflict:
            return 409
        case .sessionGone:
            return 410
        case .payloadTooLarge:
            return 413
        case .unsupportedMediaType:
            return 415
        case .insufficientStorage:
            return 507
        case .requirePrivateConfirm:
            return 400
        case .httpError(let statusCode, _):
            return statusCode
        default:
            return nil
        }
    }

    public var isCancelled: Bool {
        if case .cancelled = self {
            return true
        }
        return false
    }

    /// Mirrors Android LocalSyncManager abort heuristics: stop the entire sync batch immediately
    /// when hitting quota exhaustion, invalid credentials, permission denial, or missing upload target.
    public var shouldAbortSyncBatch: Bool {
        switch self {
        case .unauthorized, .forbidden, .payloadTooLarge, .insufficientStorage, .notConfigured, .cancelled:
            return true
        default:
            let msg = localizedDescription
            return msg.contains("空间")
                || msg.contains("401")
                || msg.contains("无权")
                || msg.contains("尚未勾选")
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "尚未配置服务器地址或访问口令"
        case .invalidURL(let raw):
            return raw.isEmpty ? "无效的服务器地址" : "无效的请求地址：\(raw)"
        case .unauthorized(let msg):
            return msg.isEmpty ? "登录已失效，请重新登录（401）" : msg
        case .forbidden(let msg):
            return msg.isEmpty ? "当前账号无权执行此操作（403）" : msg
        case .notFound(let msg):
            return msg.isEmpty ? "请求的资源不存在（404）" : msg
        case .conflict(let msg):
            return msg.isEmpty ? "数据冲突，请检查后重试（409）" : msg
        case .payloadTooLarge(let msg):
            return msg.isEmpty ? "文件超出大小上限或账号空间不足（413）" : msg
        case .unsupportedMediaType(let msg):
            return msg.isEmpty ? "不支持的媒体格式（415）" : msg
        case .sessionGone(let msg):
            return msg.isEmpty ? "分片上传临时文件已失效，请重新上传（410）" : msg
        case .insufficientStorage(let msg):
            return msg.isEmpty ? "服务器热缓存空间暂满，请稍后再试（507）" : msg
        case .requirePrivateConfirm(let msg):
            return msg.isEmpty ? "包含私密照片，请二次确认后再生成公开外链" : msg
        case .httpError(let statusCode, let msg):
            return msg.isEmpty ? "请求失败（HTTP \(statusCode)）" : msg
        case .serverError(let msg):
            return msg.isEmpty ? "服务器处理失败" : msg
        case .decodingFailed(let msg):
            return msg.isEmpty ? "服务器响应解析失败" : "响应解析失败：\(msg)"
        case .networkError(let msg):
            return msg.isEmpty ? "网络连接失败，请检查网络或服务器地址" : msg
        case .cancelled:
            return "已取消操作"
        case .insufficientLocalDiskSpace(let requiredBytes, let availableBytes):
            let req = ByteFormatters.formatBytes(requiredBytes)
            let avail = ByteFormatters.formatBytes(availableBytes)
            return "手机可用存储空间不足（需要约 \(req)，当前剩余 \(avail)）"
        case .unsupportedLocalContainer(let ext, let msg):
            return msg.isEmpty ? "系统相册不支持 .\(ext) 容器格式" : msg
        case .fileReadFailed(let msg):
            return msg.isEmpty ? "无法读取本地媒体文件" : msg
        case .photoLibraryPermissionDenied:
            return "未授予系统相册访问权限，请在系统设置中开启"
        }
    }

    /// Maps an HTTP status code + parsed backend error message into the appropriate `APIError` case.
    public static func fromHTTP(
        statusCode: Int,
        message: String,
        requirePrivateConfirm: Bool = false
    ) -> APIError {
        if requirePrivateConfirm {
            return .requirePrivateConfirm(message)
        }
        switch statusCode {
        case 401:
            return .unauthorized(message)
        case 403:
            return .forbidden(message)
        case 404:
            return .notFound(message)
        case 409:
            return .conflict(message)
        case 410:
            return .sessionGone(message)
        case 413:
            return .payloadTooLarge(message)
        case 415:
            return .unsupportedMediaType(message)
        case 507:
            return .insufficientStorage(message)
        default:
            return .httpError(statusCode: statusCode, message: message)
        }
    }
}
