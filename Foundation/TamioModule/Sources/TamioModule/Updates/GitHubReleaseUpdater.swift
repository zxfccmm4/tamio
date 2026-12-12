//
//  GitHubReleaseUpdater.swift
//  TamioModule
//
//  Shared GitHub Releases parser, semver comparator, streaming download
//  session, and SHA-256 verifier used by both macOS UpdateCenter and
//  iOS MobileUpdateCenter.
//

import CryptoKit
import Foundation

public struct GitHubReleaseInfo: Equatable, Sendable {
    public let version: String
    public let tagName: String
    public let title: String
    public let notes: String
    public let htmlURL: URL
    public let downloadURL: URL
    public let assetName: String
    public let assetSize: Int64
    public let sha256: String?
    public let publishedAt: Date?

    public init(
        version: String,
        tagName: String,
        title: String,
        notes: String,
        htmlURL: URL,
        downloadURL: URL,
        assetName: String,
        assetSize: Int64,
        sha256: String?,
        publishedAt: Date?
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.notes = notes
        self.htmlURL = htmlURL
        self.downloadURL = downloadURL
        self.assetName = assetName
        self.assetSize = assetSize
        self.sha256 = sha256
        self.publishedAt = publishedAt
    }
}

public enum GitHubReleaseUpdater {
    public static let defaultRepository = "zxfccmm4/tamio"

    private static let isoLock = NSLock()
    private nonisolated(unsafe) static let iso8601Formatter = ISO8601DateFormatter()
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    public static func normalizedVersion(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("v") {
            cleaned.removeFirst()
        }
        if let dash = cleaned.firstIndex(of: "-") {
            cleaned = String(cleaned[..<dash])
        }
        return cleaned
    }

    public static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let leftParts = normalizedVersion(lhs).split(separator: ".").map { Int($0) ?? 0 }
        let rightParts = normalizedVersion(rhs).split(separator: ".").map { Int($0) ?? 0 }
        let count = max(leftParts.count, rightParts.count)
        for i in 0 ..< count {
            let l = i < leftParts.count ? leftParts[i] : 0
            let r = i < rightParts.count ? rightParts[i] : 0
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
        }
        return .orderedSame
    }

    public static func parseError(data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["message"] as? String
    }

    /// Parses a GitHub Releases API JSON payload, choosing an asset whose name
    /// ends with `assetExtension` (preferring names containing any keyword in
    /// `preferredNameKeywords`).
    public static func parseRelease(
        data: Data,
        assetExtension: String,
        preferredNameKeywords: [String] = []
    ) -> GitHubReleaseInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = json["tag_name"] as? String,
              let htmlStr = json["html_url"] as? String,
              let htmlURL = URL(string: htmlStr),
              let assets = json["assets"] as? [[String: Any]]
        else { return nil }

        let suffix = assetExtension.lowercased()
        let matchingAssets = assets.filter { asset in
            guard let name = asset["name"] as? String else { return false }
            return name.lowercased().hasSuffix(suffix)
        }
        let chosen: [String: Any]? = if preferredNameKeywords.isEmpty {
            matchingAssets.first
        } else {
            matchingAssets.first { asset in
                let lower = (asset["name"] as? String ?? "").lowercased()
                return preferredNameKeywords.contains { lower.contains($0.lowercased()) }
            } ?? matchingAssets.first
        }

        guard let chosen,
              let assetName = chosen["name"] as? String,
              let dlStr = chosen["browser_download_url"] as? String,
              let dlURL = URL(string: dlStr)
        else { return nil }

        let size = (chosen["size"] as? NSNumber)?.int64Value ?? 0
        let rawDigest = chosen["digest"] as? String
        let sha256: String? = {
            guard let rawDigest, rawDigest.lowercased().hasPrefix("sha256:") else { return nil }
            return String(rawDigest.dropFirst(7))
        }()

        let publishedAt: Date? = {
            guard let str = json["published_at"] as? String else { return nil }
            isoLock.lock()
            defer { isoLock.unlock() }
            return iso8601Formatter.date(from: str)
        }()

        let title = (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Tamio \(tagName)"
        let notes = (json["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        return GitHubReleaseInfo(
            version: normalizedVersion(tagName),
            tagName: tagName,
            title: title,
            notes: notes,
            htmlURL: htmlURL,
            downloadURL: dlURL,
            assetName: assetName,
            assetSize: size,
            sha256: sha256,
            publishedAt: publishedAt
        )
    }

    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        var out = [UInt8]()
        out.reserveCapacity(SHA256.Digest.byteCount * 2)
        for byte in digest {
            out.append(hexDigits[Int(byte >> 4)])
            out.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Shared streaming download session with throttled progress & smoothed speed
/// reporting for both macOS DMG and iOS IPA updates.
public final class UpdateDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let tempFileExtension: String
    private let errorDomain: String
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var onProgress: (@Sendable (Int64, Int64, Double) -> Void)?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var lastSampleTime: CFAbsoluteTime = 0
    private var lastSampleBytes: Int64 = 0
    private var smoothedSpeed: Double = 0

    public init(tempFileExtension: String, errorDomain: String = "TamioUpdater") {
        self.tempFileExtension = tempFileExtension
        self.errorDomain = errorDomain
        super.init()
    }

    public func download(
        from url: URL,
        onProgress: @escaping @Sendable (Int64, Int64, Double) -> Void
    ) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            self.continuation = cont
            self.onProgress = onProgress
            self.lastSampleTime = CFAbsoluteTimeGetCurrent()
            self.lastSampleBytes = 0
            self.smoothedSpeed = 0
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 600
            let sess = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            self.session = sess
            let dlTask = sess.downloadTask(with: url)
            self.task = dlTask
            lock.unlock()
            dlTask.resume()
        }
    }

    public func cancel() {
        lock.lock()
        let dlTask = task
        let cont = continuation
        continuation = nil
        let sess = session
        session = nil
        lock.unlock()
        dlTask?.cancel()
        sess?.invalidateAndCancel()
        cont?.resume(throwing: CancellationError())
    }

    public func urlSession(
        _: URLSession,
        downloadTask _: URLSessionDownloadTask,
        didWriteData _: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let dt = now - lastSampleTime
        let isComplete = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
        guard isComplete || dt >= 0.08 else {
            lock.unlock()
            return
        }
        if dt > 0 {
            let instant = Double(max(0, totalBytesWritten - lastSampleBytes)) / dt
            smoothedSpeed = smoothedSpeed == 0 ? instant : (smoothedSpeed * 0.65 + instant * 0.35)
        }
        lastSampleTime = now
        lastSampleBytes = totalBytesWritten
        let speed = smoothedSpeed
        let handler = onProgress
        lock.unlock()
        handler?(totalBytesWritten, totalBytesExpectedToWrite, speed)
    }

    public func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200 ..< 300).contains(http.statusCode)
        {
            let err = NSError(domain: errorDomain, code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Download failed with HTTP \(http.statusCode)."),
            ])
            finish(with: .failure(err))
            return
        }

        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("tamio-dl-\(UUID().uuidString).\(tempFileExtension)")
        do {
            try FileManager.default.copyItem(at: location, to: tempCopy)
            finish(with: .success(tempCopy))
        } catch {
            finish(with: .failure(error))
        }
    }

    public func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
        }
    }

    private func finish(with result: Result<URL, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let sess = session
        session = nil
        task = nil
        lock.unlock()
        sess?.finishTasksAndInvalidate()
        cont?.resume(with: result)
    }
}
