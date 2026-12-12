//
//  AssistantAudioProcessor.swift
//  AssistantKit
//
//  Zero-dependency cross-platform audio normalization helper built on
//  AVFoundation: detects WAV/MP3/M4A/AIFF/CAF/FLAC/OGG inputs, computes
//  duration, and converts container formats into compact 16 kHz mono 16-bit
//  PCM WAV suitable for multimodal LLM `input_audio` payloads.
//

import AVFoundation
import Foundation
import UniformTypeIdentifiers

public nonisolated enum AssistantAudioProcessor {
    /// Maximum raw audio attachment size accepted (25 MB).
    public static let maxByteSize: Int = 25 * 1024 * 1024
    /// Supported audio filename extensions.
    public static let supportedExtensions: Set<String> = [
        "wav", "mp3", "m4a", "aac", "aiff", "aif", "caf", "flac", "ogg", "opus", "webm",
    ]

    public struct Result: Equatable, Sendable {
        public let data: Data
        public let format: String
        public let mimeType: String
        public let duration: TimeInterval?

        public init(data: Data, format: String, mimeType: String, duration: TimeInterval?) {
            self.data = data
            self.format = format
            self.mimeType = mimeType
            self.duration = duration
        }
    }

    /// Returns true if the URL's extension or UTType identifies an audio file.
    public static func isAudioURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if supportedExtensions.contains(ext) {
            return true
        }
        if !ext.isEmpty, let type = UTType(filenameExtension: ext), type.conforms(to: .audio) {
            return true
        }
        return false
    }

    /// Returns true if raw bytes match a known audio magic header or audio file extension.
    public static func isAudioData(_ data: Data, fileExtension: String? = nil) -> Bool {
        guard !data.isEmpty, data.count <= maxByteSize else { return false }
        if detectMagicFormat(data) != nil {
            return true
        }
        if let ext = fileExtension?.lowercased(), supportedExtensions.contains(ext) {
            return true
        }
        return false
    }

    /// Infers short wire format (`"wav"`, `"mp3"`, ...) and MIME type from magic bytes or extension.
    public static func detectFormat(
        data: Data,
        suggestedExtension: String? = nil
    ) -> (format: String, mimeType: String)? {
        if let magic = detectMagicFormat(data) {
            return magic
        }
        guard let ext = suggestedExtension?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !ext.isEmpty
        else { return nil }
        return formatInfo(forExtension: ext)
    }

    /// Maps an audio MIME type (e.g. `"audio/mpeg"`, `"audio/wav"`) to a short format token.
    public static func formatToken(fromMIMEType mimeType: String) -> String {
        let lower = mimeType.lowercased()
        if lower.contains("mpeg") || lower.contains("mp3") { return "mp3" }
        if lower.contains("wav") || lower.contains("wave") { return "wav" }
        if lower.contains("ogg") || lower.contains("opus") { return "ogg" }
        if lower.contains("flac") { return "flac" }
        if lower.contains("aac") || lower.contains("mp4") || lower.contains("m4a") { return "m4a" }
        if lower.contains("webm") { return "webm" }
        return "wav"
    }

    /// Normalizes an audio file on disk into an LLM-ready payload.
    /// WAV and MP3 payloads pass through without re-encoding; other Apple-supported
    /// containers (M4A, CAF, AIFF, AAC, FLAC) convert to 16 kHz mono 16-bit PCM WAV.
    public static func process(url: URL) -> Result? {
        guard let rawData = try? Data(contentsOf: url, options: .mappedIfSafe),
              !rawData.isEmpty,
              rawData.count <= maxByteSize
        else { return nil }
        return process(data: rawData, suggestedExtension: url.pathExtension, sourceURL: url)
    }

    /// Normalizes raw audio bytes into an LLM-ready payload.
    public static func process(data: Data, suggestedExtension: String? = nil) -> Result? {
        process(data: data, suggestedExtension: suggestedExtension, sourceURL: nil)
    }

    /// Builds an `.audio` `AssistantAttachment` from a local audio file URL.
    public static func makeAttachment(from url: URL) -> AssistantAttachment? {
        guard let processed = process(url: url) else { return nil }
        return buildAttachment(from: processed, name: url.lastPathComponent)
    }

    /// Builds an `.audio` `AssistantAttachment` from raw audio bytes.
    public static func makeAttachment(
        from data: Data,
        name: String,
        suggestedExtension: String? = nil
    ) -> AssistantAttachment? {
        guard let processed = process(data: data, suggestedExtension: suggestedExtension) else { return nil }
        return buildAttachment(from: processed, name: name)
    }

    /// Formats duration into a concise `m:ss` badge string.
    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    // MARK: - Internal Conversion

    private static func buildAttachment(from processed: Result, name: String) -> AssistantAttachment {
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(processed.data.count), countStyle: .file)
        let formatLabel = processed.format.uppercased()
        let subtitle = if let duration = processed.duration, duration > 0 {
            "\(formatDuration(duration)) · \(formatLabel) · \(sizeText)"
        } else {
            "\(formatLabel) · \(sizeText)"
        }
        return AssistantAttachment(
            kind: .audio,
            name: name,
            audioData: processed.data,
            audioFormat: processed.format,
            audioDuration: processed.duration,
            mimeType: processed.mimeType,
            subtitle: subtitle
        )
    }

    private static func process(
        data: Data,
        suggestedExtension: String?,
        sourceURL: URL?
    ) -> Result? {
        guard !data.isEmpty, data.count <= maxByteSize, let detected = detectFormat(data: data, suggestedExtension: suggestedExtension) else {
            return nil
        }

        // OpenAI/Gemini `input_audio` directly accepts WAV and MP3 without transcoding.
        if detected.format == "wav" || detected.format == "mp3" {
            let duration = detected.format == "wav"
                ? (parseWAVDuration(data) ?? probeDuration(data: data, ext: detected.format, existingURL: sourceURL))
                : probeDuration(data: data, ext: detected.format, existingURL: sourceURL)
            return Result(
                data: data,
                format: detected.format,
                mimeType: detected.mimeType,
                duration: duration
            )
        }

        // Convert containers like M4A/CAF/AIFF/AAC/FLAC to 16 kHz mono 16-bit PCM WAV when possible.
        switch convertToMonoPCM16WAV(data: data, ext: detected.format, existingURL: sourceURL) {
        case let .converted(result):
            return result
        case .unreadableSource:
            return Result(
                data: data,
                format: detected.format,
                mimeType: detected.mimeType,
                duration: nil
            )
        case let .failed(duration):
            return Result(
                data: data,
                format: detected.format,
                mimeType: detected.mimeType,
                duration: duration
            )
        }
    }

    private static func detectMagicFormat(_ data: Data) -> (format: String, mimeType: String)? {
        guard data.count >= 4 else { return nil }
        return data.withUnsafeBytes { raw -> (format: String, mimeType: String)? in
            let count = raw.count
            guard count >= 4 else { return nil }
            // RIFF....WAVE
            if count >= 12,
               raw[0] == 0x52, raw[1] == 0x49, raw[2] == 0x46, raw[3] == 0x46,
               raw[8] == 0x57, raw[9] == 0x41, raw[10] == 0x56, raw[11] == 0x45
            {
                return ("wav", "audio/wav")
            }
            // ID3 tag or MPEG Layer-3 frame sync
            if (raw[0] == 0x49 && raw[1] == 0x44 && raw[2] == 0x33)
                || (raw[0] == 0xFF && (raw[1] & 0xE0) == 0xE0)
            {
                return ("mp3", "audio/mpeg")
            }
            // OggS
            if raw[0] == 0x4F, raw[1] == 0x67, raw[2] == 0x67, raw[3] == 0x53 {
                return ("ogg", "audio/ogg")
            }
            // fLaC
            if raw[0] == 0x66, raw[1] == 0x4C, raw[2] == 0x61, raw[3] == 0x43 {
                return ("flac", "audio/flac")
            }
            // FORM....AIFF / AIFC
            if count >= 12,
               raw[0] == 0x46, raw[1] == 0x4F, raw[2] == 0x52, raw[3] == 0x4D,
               raw[8] == 0x41, raw[9] == 0x49, raw[10] == 0x46
            {
                return ("aiff", "audio/aiff")
            }
            // caff
            if raw[0] == 0x63, raw[1] == 0x61, raw[2] == 0x66, raw[3] == 0x66 {
                return ("caf", "audio/x-caf")
            }
            return nil
        }
    }

    private static func formatInfo(forExtension ext: String) -> (format: String, mimeType: String)? {
        switch ext {
        case "wav": ("wav", "audio/wav")
        case "mp3": ("mp3", "audio/mpeg")
        case "m4a": ("m4a", "audio/mp4")
        case "aac": ("aac", "audio/aac")
        case "aiff", "aif": ("aiff", "audio/aiff")
        case "caf": ("caf", "audio/x-caf")
        case "flac": ("flac", "audio/flac")
        case "ogg", "opus": ("ogg", "audio/ogg")
        case "webm": ("webm", "audio/webm")
        default: nil
        }
    }

    /// Lightweight pure-Swift RIFF/WAVE header duration parser (works synchronously without disk I/O).
    public static func parseWAVDuration(_ data: Data) -> TimeInterval? {
        guard data.count >= 44 else { return nil }
        return data.withUnsafeBytes { raw -> TimeInterval? in
            let count = raw.count
            guard count >= 44,
                  raw[0] == 0x52, raw[1] == 0x49, raw[2] == 0x46, raw[3] == 0x46,
                  raw[8] == 0x57, raw[9] == 0x41, raw[10] == 0x56, raw[11] == 0x45
            else { return nil }

            func readUInt32LE(at offset: Int) -> UInt32 {
                UInt32(raw[offset])
                    | (UInt32(raw[offset + 1]) << 8)
                    | (UInt32(raw[offset + 2]) << 16)
                    | (UInt32(raw[offset + 3]) << 24)
            }

            var offset = 12
            var byteRate: UInt32 = 0
            var dataChunkSize: UInt32 = 0

            while offset + 8 <= count {
                let chunkSize = Int(readUInt32LE(at: offset + 4))
                let bodyStart = offset + 8
                // "fmt "
                if raw[offset] == 0x66, raw[offset + 1] == 0x6D, raw[offset + 2] == 0x74, raw[offset + 3] == 0x20,
                   bodyStart + 12 <= count
                {
                    byteRate = readUInt32LE(at: bodyStart + 8)
                } else if raw[offset] == 0x64, raw[offset + 1] == 0x61, raw[offset + 2] == 0x74, raw[offset + 3] == 0x61 {
                    // "data"
                    dataChunkSize = UInt32(min(chunkSize, max(0, count - bodyStart)))
                    break
                }
                let (padded, padOverflow) = chunkSize.addingReportingOverflow(chunkSize & 1)
                guard !padOverflow, padded >= 0 else { break }
                let (nextOffset, nextOverflow) = bodyStart.addingReportingOverflow(padded)
                guard !nextOverflow, nextOffset > offset else { break }
                offset = nextOffset
            }

            guard byteRate > 0, dataChunkSize > 0 else { return nil }
            return TimeInterval(dataChunkSize) / TimeInterval(byteRate)
        }
    }

    private static func probeDuration(data: Data, ext: String, existingURL: URL?) -> TimeInterval? {
        if let existingURL, let file = try? AVAudioFile(forReading: existingURL) {
            let rate = file.processingFormat.sampleRate
            if rate > 0, file.length > 0 {
                return TimeInterval(file.length) / rate
            }
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("assistantkit-audio-probe-\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard (try? data.write(to: tempURL)) != nil,
              let file = try? AVAudioFile(forReading: tempURL)
        else { return nil }
        let rate = file.processingFormat.sampleRate
        guard rate > 0, file.length > 0 else { return nil }
        return TimeInterval(file.length) / rate
    }

    private enum ConversionOutcome {
        case converted(Result)
        case unreadableSource
        case failed(duration: TimeInterval?)
    }

    private static func convertToMonoPCM16WAV(
        data: Data,
        ext: String,
        existingURL: URL?
    ) -> ConversionOutcome {
        let inputURL: URL
        var ownsTempInput = false
        if let existingURL {
            inputURL = existingURL
        } else {
            inputURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("assistantkit-audio-in-\(UUID().uuidString).\(ext)")
            guard (try? data.write(to: inputURL)) != nil else { return .unreadableSource }
            ownsTempInput = true
        }
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("assistantkit-audio-out-\(UUID().uuidString).wav")
        defer {
            if ownsTempInput { try? FileManager.default.removeItem(at: inputURL) }
            try? FileManager.default.removeItem(at: outputURL)
        }

        guard let sourceFile = try? AVAudioFile(forReading: inputURL) else { return .unreadableSource }
        let sourceFormat = sourceFile.processingFormat
        let duration: TimeInterval? = sourceFormat.sampleRate > 0 && sourceFile.length > 0
            ? TimeInterval(sourceFile.length) / sourceFormat.sampleRate
            : nil

        let targetSampleRate: Double = min(sourceFormat.sampleRate, 16000)
        guard let targetFormat = AVAudioFormat(
                  commonFormat: .pcmFormatInt16,
                  sampleRate: targetSampleRate > 0 ? targetSampleRate : 16000,
                  channels: 1,
                  interleaved: true
              ),
              let converter = AVAudioConverter(from: sourceFormat, to: targetFormat)
        else { return .failed(duration: duration) }

        let inputChunkFrames: AVAudioFrameCount = 8192
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: inputChunkFrames) else {
            return .failed(duration: duration)
        }
        let ratio = targetFormat.sampleRate / max(1, sourceFormat.sampleRate)
        let outputChunkFrames = max(AVAudioFrameCount(1024), AVAudioFrameCount(Double(inputChunkFrames) * ratio) + 512)
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputChunkFrames) else {
            return .failed(duration: duration)
        }

        var writtenPCMBytes = 0
        let maxPCMBytes = max(0, maxByteSize - 44)
        var conversionSucceeded = true

        do {
            let outputFile = try AVAudioFile(
                forWriting: outputURL,
                settings: targetFormat.settings,
                commonFormat: .pcmFormatInt16,
                interleaved: true
            )
            var reachedEOF = false
            while !reachedEOF {
                outputBuffer.frameLength = 0
                var convError: NSError?
                let status = converter.convert(to: outputBuffer, error: &convError) { _, outStatus in
                    if reachedEOF {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    do {
                        inputBuffer.frameLength = 0
                        try sourceFile.read(into: inputBuffer)
                        if inputBuffer.frameLength == 0 {
                            reachedEOF = true
                            outStatus.pointee = .endOfStream
                            return nil
                        }
                        outStatus.pointee = .haveData
                        return inputBuffer
                    } catch {
                        reachedEOF = true
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                }
                if convError != nil {
                    conversionSucceeded = false
                    break
                }
                if outputBuffer.frameLength > 0 {
                    // Mono 16-bit PCM writes 2 bytes per frame.
                    writtenPCMBytes += Int(outputBuffer.frameLength) * 2
                    if writtenPCMBytes > maxPCMBytes {
                        conversionSucceeded = false
                        break
                    }
                    try outputFile.write(from: outputBuffer)
                }
                if status == .endOfStream || status == .error {
                    if status == .error { conversionSucceeded = false }
                    break
                }
            }
            // `outputFile` closes and flushes finalized RIFF/WAVE header sizes on scope exit.
        } catch {
            return .failed(duration: duration)
        }

        guard conversionSucceeded,
              let wavData = try? Data(contentsOf: outputURL),
              !wavData.isEmpty,
              wavData.count <= maxByteSize
        else { return .failed(duration: duration) }

        return .converted(
            Result(
                data: wavData,
                format: "wav",
                mimeType: "audio/wav",
                duration: duration ?? parseWAVDuration(wavData)
            )
        )
    }
}
