//
//  AssistantImageCache.swift
//  AssistantUI
//
//  Shared memory-bounded decoded image cache with ImageIO thumbnail downsampling
//  and off-main-thread decoding so SwiftUI rows, attachment chips, and export
//  sheets never synchronously decode multi-megabyte image payloads inside `body`.
//

import Foundation
import ImageIO
import SwiftUI

#if os(macOS)
    import AppKit

    typealias AssistantPlatformImage = NSImage
#elseif canImport(UIKit)
    import UIKit

    typealias AssistantPlatformImage = UIImage
#endif

@MainActor
final class AssistantDecodedImageCache {
    static let shared = AssistantDecodedImageCache()

    private let cache: NSCache<NSString, AssistantPlatformImage> = {
        let cache = NSCache<NSString, AssistantPlatformImage>()
        cache.countLimit = 96
        cache.totalCostLimit = 48 * 1024 * 1024 // ~48 MB decoded pixel budget
        return cache
    }()

    private init() {}

    static func cacheKey(id: UUID? = nil, data: Data, maxPixelSize: Int) -> String {
        let fingerprint = fastContentHash(data)
        if let id {
            return "\(id.uuidString)-\(data.count)-\(fingerprint)-\(maxPixelSize)"
        }
        return "\(data.count)-\(fingerprint)-\(maxPixelSize)"
    }

    func cachedImage(forKey key: String) -> AssistantPlatformImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: AssistantPlatformImage, forKey key: String, estimatedPixelBytes: Int? = nil) {
        let cost = estimatedPixelBytes ?? Self.estimatedCost(of: image)
        cache.setObject(image, forKey: key as NSString, cost: max(1, cost))
    }

    /// Synchronously returns a cached image or decodes/downsamples immediately (for callers
    /// that already hold a small thumbnail or need an immediate image on main thread).
    func imageSync(id: UUID? = nil, data: Data, maxPixelSize: Int) -> AssistantPlatformImage? {
        let key = Self.cacheKey(id: id, data: data, maxPixelSize: maxPixelSize)
        if let hit = cachedImage(forKey: key) {
            return hit
        }
        guard let decoded = Self.decodeImage(from: data, maxPixelSize: maxPixelSize) else {
            return nil
        }
        store(decoded.image, forKey: key, estimatedPixelBytes: decoded.cost)
        return decoded.image
    }

    /// Returns a cached image immediately, or decodes/downsamples off the main thread and caches it.
    func loadImage(id: UUID? = nil, data: Data, maxPixelSize: Int) async -> AssistantPlatformImage? {
        let key = Self.cacheKey(id: id, data: data, maxPixelSize: maxPixelSize)
        if let hit = cachedImage(forKey: key) {
            return hit
        }
        let decoded = await Task.detached(priority: .userInitiated) {
            Self.decodeCGImage(from: data, maxPixelSize: maxPixelSize)
        }.value
        guard let decoded else { return nil }
        let platformImage = Self.makePlatformImage(from: decoded.cgImage)
        store(platformImage, forKey: key, estimatedPixelBytes: decoded.cost)
        return platformImage
    }

    // MARK: - Off-Main Decoding

    private nonisolated static func decodeCGImage(
        from data: Data,
        maxPixelSize: Int
    ) -> (cgImage: CGImage, cost: Int)? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }

        let cgImage: CGImage?
        if maxPixelSize > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
            ]
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
        }

        guard let cgImage else { return nil }
        let cost = max(1, cgImage.bytesPerRow * cgImage.height)
        return (cgImage, cost)
    }

    private static func decodeImage(
        from data: Data,
        maxPixelSize: Int
    ) -> (image: AssistantPlatformImage, cost: Int)? {
        if let decoded = decodeCGImage(from: data, maxPixelSize: maxPixelSize) {
            return (makePlatformImage(from: decoded.cgImage), decoded.cost)
        }
        #if os(macOS)
            guard let img = NSImage(data: data) else { return nil }
            return (img, estimatedCost(of: img))
        #elseif canImport(UIKit)
            guard let img = UIImage(data: data) else { return nil }
            return (img, estimatedCost(of: img))
        #endif
    }

    static func makePlatformImage(from cgImage: CGImage) -> AssistantPlatformImage {
        #if os(macOS)
            NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #elseif canImport(UIKit)
            UIImage(cgImage: cgImage)
        #endif
    }

    private static func estimatedCost(of image: AssistantPlatformImage) -> Int {
        #if os(macOS)
            let w = Int(max(1, image.size.width))
            let h = Int(max(1, image.size.height))
            return w * h * 4
        #elseif canImport(UIKit)
            let scale = max(1, image.scale)
            let w = Int(max(1, image.size.width * scale))
            let h = Int(max(1, image.size.height * scale))
            return w * h * 4
        #endif
    }

    /// O(1) sampled FNV-1a content hash over head, middle, and tail slices so cache lookups
    /// never scan multi-megabyte image buffers.
    private nonisolated static func fastContentHash(_ data: Data) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        let prime: UInt64 = 0x100_0000_01B3
        let count = data.count
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            func mixSlice(start: Int, length: Int) {
                let end = min(count, start + length)
                guard start < end else { return }
                for i in start ..< end {
                    hash ^= UInt64(base[i])
                    hash &*= prime
                }
            }
            if count <= 192 {
                mixSlice(start: 0, length: count)
            } else {
                mixSlice(start: 0, length: 64)
                mixSlice(start: (count - 64) / 2, length: 64)
                mixSlice(start: count - 64, length: 64)
            }
        }
        return hash
    }
}

/// Reusable SwiftUI image view backed by `AssistantDecodedImageCache`.
/// Displays synchronously on cache hit and decodes/downsamples off-main on cache miss.
struct AssistantCachedImageView<Placeholder: View>: View {
    let cacheID: UUID?
    let data: Data
    let maxPixelSize: Int
    let contentMode: ContentMode
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var loadedImage: AssistantPlatformImage?
    @State private var loadedKey: String = ""

    init(
        id: UUID? = nil,
        data: Data,
        maxPixelSize: Int,
        contentMode: ContentMode = .fit,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        cacheID = id
        self.data = data
        self.maxPixelSize = maxPixelSize
        self.contentMode = contentMode
        self.placeholder = placeholder
    }

    private var cacheKey: String {
        AssistantDecodedImageCache.cacheKey(id: cacheID, data: data, maxPixelSize: maxPixelSize)
    }

    private var displayedImage: AssistantPlatformImage? {
        if let loadedImage, loadedKey == cacheKey {
            return loadedImage
        }
        return AssistantDecodedImageCache.shared.cachedImage(forKey: cacheKey)
    }

    var body: some View {
        let key = cacheKey
        Group {
            if let image = displayedImage {
                swiftUIImage(image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: key) {
            if let hit = AssistantDecodedImageCache.shared.cachedImage(forKey: key) {
                loadedImage = hit
                loadedKey = key
                return
            }
            let decoded = await AssistantDecodedImageCache.shared.loadImage(
                id: cacheID,
                data: data,
                maxPixelSize: maxPixelSize
            )
            guard !Task.isCancelled else { return }
            loadedImage = decoded
            loadedKey = key
        }
    }

    private func swiftUIImage(_ image: AssistantPlatformImage) -> Image {
        #if os(macOS)
            Image(nsImage: image)
        #elseif canImport(UIKit)
            Image(uiImage: image)
        #endif
    }
}
