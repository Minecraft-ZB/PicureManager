import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// OOM-safe ImageIO thumbnail/preview downsampler, video first-frame extractor,
/// and 64 KiB streaming `FileHandle` SHA-256 calculator.
///
/// Strictly avoids decoding full-resolution bitmaps into memory (`ShouldCacheImmediately = false`),
/// applies EXIF orientation transforms automatically (`CreateThumbnailWithTransform = true`),
/// and stays 100% extension-safe (zero `UIKit` imports).
public enum ImageDownsampler {
    public static let thumbnailMaxPixelSize = 400
    public static let thumbnailJPEGQuality = 0.82
    public static let previewMaxPixelSize = 2048
    public static let previewJPEGQuality = 0.84
    public static let previewMinBytes = 1024
    public static let previewMaxBytes = 4 * 1024 * 1024
    public static let streamingHashBufferSize = 64 * 1024

    // MARK: - ImageIO Downsampling

    /// Downsamples an image file URL to at most `maxPixelSize` on its longest edge,
    /// applying EXIF orientation without decoding the full-size image into memory.
    public static func downsampleImage(from url: URL, maxPixelSize: Int) -> CGImage? {
        guard maxPixelSize > 0,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return downsampleImage(from: source, maxPixelSize: maxPixelSize)
    }

    /// Downsamples encoded image bytes to at most `maxPixelSize` on its longest edge.
    public static func downsampleImage(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard maxPixelSize > 0,
              !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return downsampleImage(from: source, maxPixelSize: maxPixelSize)
    }

    /// Downsamples from an existing `CGImageSource` with EXIF transform and no eager caching.
    public static func downsampleImage(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        guard maxPixelSize > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceShouldCache: false,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Encodes a `CGImage` as JPEG data using ImageIO (`CGImageDestination`).
    public static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let clampedQuality = min(1.0, max(0.05, quality))
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: clampedQuality,
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return mutableData as Data
    }

    /// Generates a `400px Q82` JPEG thumbnail (~25 KiB) from a local image file URL.
    public static func generateThumbnailJPEG(
        fromImageURL url: URL,
        maxPixelSize: Int = thumbnailMaxPixelSize,
        quality: Double = thumbnailJPEGQuality
    ) -> Data? {
        guard let cgImage = downsampleImage(from: url, maxPixelSize: maxPixelSize) else {
            return nil
        }
        return encodeJPEG(cgImage, quality: quality)
    }

    /// Generates a `400px Q82` JPEG thumbnail from encoded image bytes.
    public static func generateThumbnailJPEG(
        fromImageData data: Data,
        maxPixelSize: Int = thumbnailMaxPixelSize,
        quality: Double = thumbnailJPEGQuality
    ) -> Data? {
        guard let cgImage = downsampleImage(from: data, maxPixelSize: maxPixelSize) else {
            return nil
        }
        return encodeJPEG(cgImage, quality: quality)
    }

    /// Generates a `2048px Q84` HD JPEG preview for static images, validating `1 KiB .. 4 MiB` byte bounds.
    /// Returns `nil` if decoding fails or the encoded JPEG falls outside `[minBytes, maxBytes]`.
    public static func generatePreviewJPEG(
        fromImageURL url: URL,
        maxPixelSize: Int = previewMaxPixelSize,
        quality: Double = previewJPEGQuality,
        minBytes: Int = previewMinBytes,
        maxBytes: Int = previewMaxBytes
    ) -> Data? {
        guard let cgImage = downsampleImage(from: url, maxPixelSize: maxPixelSize),
              let jpegData = encodeJPEG(cgImage, quality: quality) else {
            return nil
        }
        guard jpegData.count >= minBytes && jpegData.count <= maxBytes else {
            return nil
        }
        return jpegData
    }

    /// Generates a `2048px Q84` HD JPEG preview from encoded image bytes, validating `1 KiB .. 4 MiB` byte bounds.
    public static func generatePreviewJPEG(
        fromImageData data: Data,
        maxPixelSize: Int = previewMaxPixelSize,
        quality: Double = previewJPEGQuality,
        minBytes: Int = previewMinBytes,
        maxBytes: Int = previewMaxBytes
    ) -> Data? {
        guard let cgImage = downsampleImage(from: data, maxPixelSize: maxPixelSize),
              let jpegData = encodeJPEG(cgImage, quality: quality) else {
            return nil
        }
        guard jpegData.count >= minBytes && jpegData.count <= maxBytes else {
            return nil
        }
        return jpegData
    }

    /// Extracts the oriented pixel dimensions of an image file without decoding its pixels.
    public static func imagePixelDimensions(from url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return imagePixelDimensions(from: source)
    }

    /// Extracts the oriented pixel dimensions from encoded image data without decoding pixels.
    public static func imagePixelDimensions(from data: Data) -> (width: Int, height: Int)? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return imagePixelDimensions(from: source)
    }

    private static func imagePixelDimensions(from source: CGImageSource) -> (width: Int, height: Int)? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = props[kCGImagePropertyPixelWidth] as? Int,
              let rawHeight = props[kCGImagePropertyPixelHeight] as? Int,
              rawWidth > 0,
              rawHeight > 0 else {
            return nil
        }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        // EXIF orientations 5..8 rotate by 90 or 270 degrees, swapping display width & height.
        if (5...8).contains(orientation) {
            return (width: rawHeight, height: rawWidth)
        }
        return (width: rawWidth, height: rawHeight)
    }

    // MARK: - Video First-Frame Thumbnail

    /// Extracts a `400px Q82` JPEG thumbnail from the first frame of a video file,
    /// applying preferred track transform (`appliesPreferredTrackTransform = true`).
    public static func generateVideoThumbnailJPEG(
        fromVideoURL url: URL,
        maxPixelSize: Int = thumbnailMaxPixelSize,
        quality: Double = thumbnailJPEGQuality
    ) async -> Data? {
        guard maxPixelSize > 0 else { return nil }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 2.0, preferredTimescale: 600)

        do {
            let result = try await generator.image(at: .zero)
            let image = result.image
            if image.width > maxPixelSize || image.height > maxPixelSize {
                if let resized = resizeCGImage(image, maxPixelSize: maxPixelSize) {
                    return encodeJPEG(resized, quality: quality)
                }
            }
            return encodeJPEG(image, quality: quality)
        } catch {
            return nil
        }
    }

    private static func resizeCGImage(_ image: CGImage, maxPixelSize: Int) -> CGImage? {
        let srcW = image.width
        let srcH = image.height
        guard srcW > 0, srcH > 0 else { return nil }
        let longest = max(srcW, srcH)
        guard longest > maxPixelSize else { return image }
        let ratio = Double(maxPixelSize) / Double(longest)
        let dstW = max(1, Int((Double(srcW) * ratio).rounded()))
        let dstH = max(1, Int((Double(srcH) * ratio).rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: dstW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
        return context.makeImage()
    }

    // MARK: - 64 KiB Streaming SHA-256

    /// Computes lowercase 64-character hexadecimal SHA-256 for an arbitrarily large file
    /// using a fixed 64 KiB `FileHandle` buffer (constant ~64 KiB memory footprint, safe for 12 GiB videos).
    public static func computeFileSHA256(
        at url: URL,
        bufferSize: Int = streamingHashBufferSize,
        checkCancellation: Bool = true
    ) throws -> String {
        let effectiveBufferSize = max(4096, bufferSize)
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw APIError.fileReadFailed("无法打开文件计算校验和：\(error.localizedDescription)")
        }
        defer {
            try? handle.close()
        }

        var hasher = SHA256()
        while true {
            if checkCancellation && Task.isCancelled {
                throw APIError.cancelled
            }
            let chunk: Data?
            do {
                chunk = try autoreleasepool {
                    try handle.read(upToCount: effectiveBufferSize)
                }
            } catch {
                throw APIError.fileReadFailed("读取文件流失败：\(error.localizedDescription)")
            }
            guard let data = chunk, !data.isEmpty else {
                break
            }
            hasher.update(data: data)
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
