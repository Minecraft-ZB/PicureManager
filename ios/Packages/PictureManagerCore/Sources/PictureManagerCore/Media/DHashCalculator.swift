import CoreGraphics
import Foundation
import ImageIO

/// Cross-platform 64-bit horizontal difference perceptual hash (`dhash`) calculator.
///
/// Strictly aligned 1:1 with Android `LocalSyncManager.computeImageDhash` and backend `server.mjs`:
/// 1. Downsample via `CGImageSourceCreateThumbnailAtIndex` to max dimension `<= 128px` (zero full-image OOM, EXIF-oriented).
/// 2. Render into a `9 x 8` 8-bit `DeviceRGB` non-premultiplied `[R, G, B, X]` bitmap context (`noneSkipLast | byteOrder32Big`).
/// 3. Compute integer luma `gray = (Int(r) * 77 + Int(g) * 150 + Int(b) * 29) >> 8`.
/// 4. For each row `y in 0..<8` and column `x in 0..<8`, shift left and set LSB to `1` when `gL > gR`.
/// 5. Format resulting `UInt64` as 16 lowercase hexadecimal characters (`"%016llx"`).
public enum DHashCalculator {
    public static let downsampleMaxPixelSize = 128
    public static let gridWidth = 9
    public static let gridHeight = 8

    /// Computes a 16-character lowercase hex `dhash` from an image file URL without decoding the full bitmap.
    /// Returns an empty string if the file cannot be decoded as a static image.
    public static func computeDHash(from url: URL) -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return ""
        }
        return computeDHash(from: source)
    }

    /// Computes a 16-character lowercase hex `dhash` from encoded image bytes without decoding the full bitmap.
    public static func computeDHash(from data: Data) -> String {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return ""
        }
        return computeDHash(from: source)
    }

    /// Computes a 16-character lowercase hex `dhash` from an ImageIO source.
    public static func computeDHash(from source: CGImageSource) -> String {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceShouldCache: false,
            kCGImageSourceThumbnailMaxPixelSize: downsampleMaxPixelSize,
        ]
        guard let downsampled = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return ""
        }
        return computeDHash(cgImage: downsampled)
    }

    /// Computes a 16-character lowercase hex `dhash` directly from a `CGImage`.
    public static func computeDHash(cgImage: CGImage) -> String {
        guard let bits = computeDHashBits(cgImage: cgImage) else {
            return ""
        }
        return String(format: "%016llx", bits)
    }

    /// Computes raw 64-bit `UInt64` `dhash` from a `CGImage`.
    public static func computeDHashBits(cgImage: CGImage) -> UInt64? {
        guard cgImage.width > 0, cgImage.height > 0 else {
            return nil
        }
        let width = gridWidth
        let height = gridHeight
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)

        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        let rendered: Bool = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        guard rendered else {
            return nil
        }

        var bits: UInt64 = 0
        for y in 0..<height {
            let rowOffset = y * bytesPerRow
            for x in 0..<(width - 1) {
                let leftOffset = rowOffset + x * bytesPerPixel
                let rightOffset = leftOffset + bytesPerPixel

                let gL = (Int(pixels[leftOffset]) * 77
                    + Int(pixels[leftOffset + 1]) * 150
                    + Int(pixels[leftOffset + 2]) * 29) >> 8
                let gR = (Int(pixels[rightOffset]) * 77
                    + Int(pixels[rightOffset + 1]) * 150
                    + Int(pixels[rightOffset + 2]) * 29) >> 8

                bits = (bits << 1) | (gL > gR ? 1 : 0)
            }
        }
        return bits
    }

    /// Computes Hamming distance between two 16-char hexadecimal `dhash` strings.
    public static func hammingDistance(_ lhs: String, _ rhs: String) -> Int? {
        guard lhs.count == 16,
              rhs.count == 16,
              let a = UInt64(lhs, radix: 16),
              let b = UInt64(rhs, radix: 16) else {
            return nil
        }
        return (a ^ b).nonzeroBitCount
    }
}
