//
//  AssistantImageProcessor.swift
//  AssistantKit
//
//  Cross-platform ImageIO image normalization & privacy scrubbing inspired by
//  FlowDown's `ImageAttachmentProcessor`:
//  - Decodes directly to a bounded bitmap (`maxPixelSize = 2048`) via ImageIO
//    thumbnail APIs so huge photos are never decoded at full resolution.
//  - Bakes EXIF orientation into pixels and strips EXIF/GPS/TIFF/IPTC/XMP
//    metadata on re-encode.
//  - Emits PNG only when real translucent pixels are present; opaque images
//    encode as compact JPEG (`0.8`).
//  - Generates lightweight `480px` JPEG previews for attachment strips.
//

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public nonisolated enum AssistantImageProcessor {
    /// Longest edge of a normalized image attachment, in pixels.
    public static let maxPixelSize: Int = 2048
    public static let jpegCompressionQuality: CGFloat = 0.8
    /// Longest edge of the lightweight thumbnail shown in attachment chips.
    public static let previewPixelSize: Int = 480
    public static let previewCompressionQuality: CGFloat = 0.7
    private static let deviceRGBColorSpace = CGColorSpaceCreateDeviceRGB()

    public struct Result: Equatable, Sendable {
        public let data: Data
        public let mimeType: String
        public let fileExtension: String
        public let pixelSize: CGSize

        public init(data: Data, mimeType: String, fileExtension: String, pixelSize: CGSize) {
            self.data = data
            self.mimeType = mimeType
            self.fileExtension = fileExtension
            self.pixelSize = pixelSize
        }
    }

    /// Returns true if `data` decodes as a raster image (excluding PDFs).
    public static func isImageData(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let typeID = CGImageSourceGetType(source) as String?,
              let utType = UTType(typeID)
        else {
            return false
        }
        return utType.conforms(to: .image) && !utType.conforms(to: .pdf)
    }

    /// Normalizes encoded image bytes off the main thread without decoding the
    /// full-resolution bitmap when the source exceeds `maxPixelSize`.
    public static func process(
        data: Data,
        maxPixelSize: Int = Self.maxPixelSize,
        jpegQuality: CGFloat = Self.jpegCompressionQuality
    ) -> Result? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0
        else { return nil }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let sourceWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let sourceHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let cappedEdge = max(1, maxPixelSize)

        let image: CGImage? = if sourceWidth > 0, sourceHeight > 0, max(sourceWidth, sourceHeight) <= cappedEdge {
            // Keep native dimensions for smaller images while still baking EXIF transform.
            CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceThumbnailMaxPixelSize: max(sourceWidth, sourceHeight),
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        } else {
            CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceThumbnailMaxPixelSize: cappedEdge,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        }

        guard let cgImage = image else { return nil }
        let pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
        let hasAlpha = hasTranslucentPixels(cgImage)
        guard let encoded = encode(cgImage, hasAlpha: hasAlpha, jpegQuality: jpegQuality) else {
            return nil
        }

        // Keep original bytes only when re-encoding grew the file AND the original
        // needed no scaling, no rotation, and carries no privacy-sensitive metadata.
        if encoded.data.count >= data.count,
           sourceWidth > 0, sourceHeight > 0,
           max(sourceWidth, sourceHeight) <= cappedEdge,
           metadataIsClean(properties),
           let original = originalPayload(source: source, data: data, pixelSize: pixelSize)
        {
            return original
        }

        return encoded
    }

    /// Normalizes an already-decoded `CGImage` (e.g., rendered PDF page or clipboard bitmap).
    public static func process(
        cgImage: CGImage,
        maxPixelSize: Int = Self.maxPixelSize,
        jpegQuality: CGFloat = Self.jpegCompressionQuality
    ) -> Result? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let cappedEdge = max(1, maxPixelSize)
        let longest = max(width, height)
        let hasAlpha = hasTranslucentPixels(cgImage)

        let targetImage: CGImage
        if longest > cappedEdge {
            let scale = CGFloat(cappedEdge) / CGFloat(longest)
            let targetW = max(1, Int((CGFloat(width) * scale).rounded()))
            let targetH = max(1, Int((CGFloat(height) * scale).rounded()))
            let colorSpace = Self.deviceRGBColorSpace
            let bitmapInfo: UInt32 = hasAlpha
                ? CGImageAlphaInfo.premultipliedLast.rawValue
                : CGImageAlphaInfo.noneSkipLast.rawValue
            guard let ctx = CGContext(
                data: nil,
                width: targetW,
                height: targetH,
                bitsPerComponent: 8,
                bytesPerRow: targetW * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return nil
            }
            ctx.interpolationQuality = .high
            if !hasAlpha {
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            guard let scaled = ctx.makeImage() else { return nil }
            targetImage = scaled
        } else {
            targetImage = cgImage
        }

        return encode(targetImage, hasAlpha: hasAlpha, jpegQuality: jpegQuality)
    }

    /// Normalizes encoded image bytes and generates its lightweight preview thumbnail
    /// in a single ImageIO decode pass, avoiding a redundant second decode.
    public static func processWithPreview(
        data: Data,
        maxPixelSize: Int = Self.maxPixelSize,
        jpegQuality: CGFloat = Self.jpegCompressionQuality,
        previewPixelSize: Int = Self.previewPixelSize,
        previewQuality: CGFloat = Self.previewCompressionQuality
    ) -> (result: Result, previewData: Data?)? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0
        else { return nil }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let sourceWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let sourceHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let cappedEdge = max(1, maxPixelSize)

        let targetEdge = (sourceWidth > 0 && sourceHeight > 0 && max(sourceWidth, sourceHeight) <= cappedEdge)
            ? max(sourceWidth, sourceHeight)
            : cappedEdge

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceThumbnailMaxPixelSize: targetEdge,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
        else { return nil }

        let pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
        let hasAlpha = hasTranslucentPixels(cgImage)
        guard let encoded = encode(cgImage, hasAlpha: hasAlpha, jpegQuality: jpegQuality) else {
            return nil
        }

        let finalResult: Result = if encoded.data.count >= data.count,
                                     sourceWidth > 0, sourceHeight > 0,
                                     max(sourceWidth, sourceHeight) <= cappedEdge,
                                     metadataIsClean(properties),
                                     let original = originalPayload(source: source, data: data, pixelSize: pixelSize)
        {
            original
        } else {
            encoded
        }

        let preview = Self.previewData(for: cgImage, maxPixelSize: previewPixelSize, quality: previewQuality)
        return (finalResult, preview)
    }

    /// Generates a small upright JPEG thumbnail directly from an already-decoded `CGImage`.
    public static func previewData(
        for cgImage: CGImage,
        maxPixelSize: Int = Self.previewPixelSize,
        quality: CGFloat = Self.previewCompressionQuality
    ) -> Data? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }
        let cappedEdge = max(1, maxPixelSize)
        let longest = max(width, height)

        let previewImage: CGImage
        if longest > cappedEdge {
            let scale = CGFloat(cappedEdge) / CGFloat(longest)
            let targetW = max(1, Int((CGFloat(width) * scale).rounded()))
            let targetH = max(1, Int((CGFloat(height) * scale).rounded()))
            guard let ctx = CGContext(
                data: nil,
                width: targetW,
                height: targetH,
                bitsPerComponent: 8,
                bytesPerRow: targetW * 4,
                space: Self.deviceRGBColorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return nil }
            ctx.interpolationQuality = .medium
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            guard let scaled = ctx.makeImage() else { return nil }
            previewImage = scaled
        } else {
            previewImage = cgImage
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination,
            previewImage,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// Generates a small upright JPEG thumbnail for attachment bars.
    public static func previewData(
        for data: Data,
        maxPixelSize: Int = Self.previewPixelSize,
        quality: CGFloat = Self.previewCompressionQuality
    ) -> Data? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary)
        else { return nil }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination,
            preview,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    // MARK: - Helpers

    private static func encode(_ image: CGImage, hasAlpha: Bool, jpegQuality: CGFloat) -> Result? {
        let utType: UTType = hasAlpha ? .png : .jpeg
        var options: [CFString: Any] = [:]
        if !hasAlpha {
            options[kCGImageDestinationLossyCompressionQuality] = jpegQuality
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            utType.identifier as CFString,
            1,
            nil
        ) else { return nil }

        CGImageDestinationAddImage(
            destination,
            image,
            options.isEmpty ? nil : (options as CFDictionary)
        )
        guard CGImageDestinationFinalize(destination) else { return nil }

        return Result(
            data: output as Data,
            mimeType: hasAlpha ? "image/png" : "image/jpeg",
            fileExtension: hasAlpha ? "png" : "jpeg",
            pixelSize: CGSize(width: image.width, height: image.height)
        )
    }

    private static func hasTranslucentPixels(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }

        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return false }

        // Draw into a compact RGBA8 buffer to check whether any pixel actually has alpha < 255.
        let sampleEdge = 512
        let scale = max(width, height) > sampleEdge ? CGFloat(sampleEdge) / CGFloat(max(width, height)) : 1
        let sampleW = max(1, Int((CGFloat(width) * scale).rounded()))
        let sampleH = max(1, Int((CGFloat(height) * scale).rounded()))

        let colorSpace = Self.deviceRGBColorSpace
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return true
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        return withExtendedLifetime(ctx) {
            guard let base = ctx.data else { return true }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let bytesPerRow = ctx.bytesPerRow
            let rowByteWidth = sampleW * 4
            for row in 0 ..< sampleH {
                let rowStart = row * bytesPerRow
                var col = 3
                while col < rowByteWidth {
                    if bytes[rowStart + col] < 255 {
                        return true
                    }
                    col += 4
                }
            }
            return false
        }
    }

    private static func metadataIsClean(_ properties: [CFString: Any]?) -> Bool {
        guard let properties else { return true }
        if let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue,
           orientation != 1
        {
            return false
        }
        let sensitiveKeys: [CFString] = [
            kCGImagePropertyGPSDictionary,
            kCGImagePropertyExifAuxDictionary,
            kCGImagePropertyIPTCDictionary,
            kCGImagePropertyTIFFDictionary,
            kCGImagePropertyMakerAppleDictionary,
        ]
        for key in sensitiveKeys {
            if let dict = properties[key] as? [AnyHashable: Any], !dict.isEmpty {
                return false
            }
        }
        if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            let benignExifKeys: Set<CFString> = [
                kCGImagePropertyExifColorSpace,
                kCGImagePropertyExifPixelXDimension,
                kCGImagePropertyExifPixelYDimension,
            ]
            if exif.keys.contains(where: { !benignExifKeys.contains($0) }) {
                return false
            }
        }
        return true
    }

    private static func originalPayload(
        source: CGImageSource,
        data: Data,
        pixelSize: CGSize
    ) -> Result? {
        guard let typeID = CGImageSourceGetType(source) as String?,
              let utType = UTType(typeID)
        else { return nil }
        if utType.conforms(to: .jpeg) {
            return Result(data: data, mimeType: "image/jpeg", fileExtension: "jpeg", pixelSize: pixelSize)
        }
        if utType.conforms(to: .png) {
            return Result(data: data, mimeType: "image/png", fileExtension: "png", pixelSize: pixelSize)
        }
        return nil
    }
}
