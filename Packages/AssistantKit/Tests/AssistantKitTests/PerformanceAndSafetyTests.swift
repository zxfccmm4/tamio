//
//  PerformanceAndSafetyTests.swift
//  AssistantKitTests
//
//  Regression tests covering Phase 1–5 safety, concurrency, storage, rendering,
//  and capture optimizations.
//

@testable import AssistantKit
@testable import AssistantUI
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class PerformanceAndSafetyTests: XCTestCase {
    // MARK: - 1. Citation Resolver CRLF & Boundary Safety

    func testCitationResolverPreservesCRLFAndFinalCharacter() {
        let markdown = "First line [^1]\r\nSecond line without trailing newline[^2]!"
        let resolved = AssistantCitationResolver.resolve(
            in: markdown,
            references: [
                1: "https://example.com/one",
                2: "https://example.com/two",
            ]
        )
        XCTAssertTrue(resolved.contains("\r\n"), "CRLF line endings should be preserved")
        XCTAssertTrue(resolved.hasSuffix("!"), "Final character must not be truncated")
        XCTAssertTrue(resolved.contains("[^1](https://example.com/one)"))
        XCTAssertTrue(resolved.contains("[^2](https://example.com/two)"))
    }

    // MARK: - 2. Model Catalog Case-Duplicate Safety

    func testModelCatalogPartitionedHandlesDuplicateCaseIDsWithoutCrashing() {
        let partitioned = AIModelCatalog.partitioned(
            models: ["GPT-4o", "gpt-4o", "claude-3-7-sonnet", "CLAUDE-3-7-SONNET"],
            pinnedModels: ["GPT-4o", "gpt-4o"],
            recommendedModels: ["gpt-4o", "GPT-4o", "claude-3-7-sonnet"],
            providerKind: .openRouter
        )
        // Case-colliding IDs must not trap inside `Dictionary(uniqueKeysWithValues:)`.
        XCTAssertEqual(partitioned.pinned.count, 2)
        XCTAssertEqual(partitioned.totalCount, 4)
    }

    // MARK: - 3. AssistantJSONValue Finite & Range Guards

    func testJSONValueHandlesNonFiniteAndOutOfRangeDoublesSafely() throws {
        let nanVal = AssistantJSONValue.number(.nan)
        let infVal = AssistantJSONValue.number(.infinity)
        let hugeVal = AssistantJSONValue.number(1e30)
        let validIntVal = AssistantJSONValue.number(42.0)

        XCTAssertNil(nanVal.int)
        XCTAssertNil(infVal.int)
        XCTAssertNil(hugeVal.int)
        XCTAssertEqual(validIntVal.int, 42)

        // String conversion must never trap on Int64 overflow or non-finite values.
        XCTAssertNotNil(nanVal.string)
        XCTAssertNotNil(infVal.string)
        XCTAssertNotNil(hugeVal.string)
        XCTAssertEqual(validIntVal.string, "42")

        let encoded = try JSONEncoder().encode(validIntVal)
        XCTAssertEqual(String(data: encoded, encoding: .utf8), "42")
    }

    // MARK: - 4. Local Inference Queue Offload Mutual Exclusion

    func testLocalInferenceQueueOffloadExcludesConcurrentAcquire() async throws {
        actor OverlapTracker {
            var inOffload = false
            var inInference = false
            var sawOverlap = false
            var offloadCompletedBeforeInference = false

            func enterOffload() {
                if inInference { sawOverlap = true }
                inOffload = true
            }

            func exitOffload() {
                inOffload = false
            }

            func enterInference() {
                if inOffload { sawOverlap = true }
                inInference = true
                if !inOffload { offloadCompletedBeforeInference = true }
            }

            func exitInference() {
                inInference = false
            }
        }

        let tracker = OverlapTracker()
        let queue = AssistantLocalInferenceQueue {
            await tracker.enterOffload()
            try? await Task.sleep(for: .milliseconds(60))
            await tracker.exitOffload()
        }

        let offloadTask = Task {
            await queue.requestOffload()
        }
        try? await Task.sleep(for: .milliseconds(15))

        let inferTask = Task {
            try await queue.run {
                await tracker.enterInference()
                try? await Task.sleep(for: .milliseconds(20))
                await tracker.exitInference()
            }
        }

        await offloadTask.value
        try await inferTask.value

        let overlap = await tracker.sawOverlap
        let ordered = await tracker.offloadCompletedBeforeInference
        XCTAssertFalse(overlap, "Inference acquire() must never overlap with active offloadHandler")
        XCTAssertTrue(ordered)
    }

    // MARK: - 5. Conversation Disk Store Coalescing, Flush & Lightweight Search

    func testConversationDiskStoreCoalescesWritesFlushesAndSearches() async {
        let dirURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AssistantKitPerfTest-\(UUID().uuidString)", isDirectory: true)
        let store = AssistantConversationDiskStore(baseDirectory: dirURL)
        defer { try? FileManager.default.removeItem(at: dirURL) }

        let convA = AssistantConversation(title: "Swift Concurrency Notes")
        let convB = AssistantConversation(title: "Grocery List")

        store.saveIndex([convA, convB])
        let msgsA = [
            AssistantChatMessage(role: .user, text: "How does actor isolation work?"),
            AssistantChatMessage(role: .assistant, text: "Actors serialize mutable state access."),
        ]
        let msgsB = [
            AssistantChatMessage(role: .user, text: "Buy avocados and sourdough."),
        ]

        // Rapid debounced writes + immediate read-your-own-writes check.
        store.saveMessages([msgsA[0]], for: convA.id)
        store.saveMessages(msgsA, for: convA.id)
        store.saveMessages(msgsB, for: convB.id)
        XCTAssertEqual(store.loadMessages(for: convA.id).count, 2)

        // Flush pending debounced index & message writes synchronously.
        store.flushPendingWrites()

        // Reload from a brand new store instance pointing at the same directory.
        let reloadedStore = AssistantConversationDiskStore(baseDirectory: dirURL)
        let loadedIndex = reloadedStore.loadIndex()
        XCTAssertEqual(loadedIndex.count, 2)
        XCTAssertEqual(reloadedStore.loadMessages(for: convA.id).count, 2)

        let matches = await reloadedStore.matchingConversationIDs(query: "avocados", in: [convA, convB])
        XCTAssertEqual(matches, [convB.id])
    }

    // MARK: - 6. Single-Pass Image Processing & Alpha Detection

    func testImageProcessorProcessWithPreviewSinglePassAndAlpha() {
        let width = 600
        let height = 400
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to create CGContext")
            return
        }
        // Leave left half transparent, fill right half opaque -> should preserve PNG alpha.
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0))
        ctx.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))

        guard let cgImage = ctx.makeImage() else {
            XCTFail("Failed to make CGImage")
            return
        }
        let pngOut = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(pngOut, UTType.png.identifier as CFString, 1, nil) else {
            XCTFail("Failed to create PNG destination")
            return
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let processed = AssistantImageProcessor.processWithPreview(
            data: pngOut as Data,
            maxPixelSize: 512,
            previewPixelSize: 200
        )
        XCTAssertNotNil(processed)
        XCTAssertEqual(processed?.result.mimeType, "image/png", "Translucent image must retain PNG alpha")
        XCTAssertLessThanOrEqual(max(processed?.result.pixelSize.width ?? 0, processed?.result.pixelSize.height ?? 0), 512)
        XCTAssertNotNil(processed?.previewData)
    }

    // MARK: - 7. Audio Processor Zero-Copy WAV Duration

    func testAudioProcessorZeroCopyWAVDuration() {
        // Construct a minimal 1-second mono 16-bit 16kHz PCM WAV header + payload.
        let sampleRate: UInt32 = 16000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let dataSize: UInt32 = byteRate // 1.0 second
        let riffSize: UInt32 = 36 + dataSize

        var wav = Data(capacity: Int(44 + dataSize))
        wav.append(contentsOf: "RIFF".utf8)
        var le = riffSize.littleEndian
        withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        wav.append(contentsOf: "WAVEfmt ".utf8)
        var fmtSize = UInt32(16).littleEndian
        withUnsafeBytes(of: &fmtSize) { wav.append(contentsOf: $0) }
        var audioFmt = UInt16(1).littleEndian
        withUnsafeBytes(of: &audioFmt) { wav.append(contentsOf: $0) }
        var ch = channels.littleEndian
        withUnsafeBytes(of: &ch) { wav.append(contentsOf: $0) }
        var sr = sampleRate.littleEndian
        withUnsafeBytes(of: &sr) { wav.append(contentsOf: $0) }
        var br = byteRate.littleEndian
        withUnsafeBytes(of: &br) { wav.append(contentsOf: $0) }
        var ba = blockAlign.littleEndian
        withUnsafeBytes(of: &ba) { wav.append(contentsOf: $0) }
        var bps = bitsPerSample.littleEndian
        withUnsafeBytes(of: &bps) { wav.append(contentsOf: $0) }
        wav.append(contentsOf: "data".utf8)
        var ds = dataSize.littleEndian
        withUnsafeBytes(of: &ds) { wav.append(contentsOf: $0) }
        wav.append(Data(count: Int(dataSize)))

        let duration = AssistantAudioProcessor.parseWAVDuration(wav)
        XCTAssertNotNil(duration)
        XCTAssertEqual(duration ?? 0, 1.0, accuracy: 0.001)
        XCTAssertNil(AssistantAudioProcessor.parseWAVDuration(Data("NOT_WAV".utf8)))
    }

    // MARK: - 8. Markdown Stream View Render Cache Opt-In

    @MainActor
    func testMarkdownStreamViewEnablesInlineDecorationCacheKey() {
        let view = AssistantMarkdownStreamView()
        XCTAssertNotNil(view.inlineDecorationCacheKey)
        XCTAssertTrue(view.defersLayoutDuringContentUpdate)
    }

    // MARK: - 9. History Grouping Deterministic Boundaries

    func testHistoryGroupingDeterministicNowBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12, minute: 0)))
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: now))
        let fiveDaysAgo = try XCTUnwrap(calendar.date(byAdding: .day, value: -5, to: now))
        let twentyDaysAgo = try XCTUnwrap(calendar.date(byAdding: .day, value: -20, to: now))

        let cPinned = AssistantConversation(title: "Pinned", isPinned: true, updatedAt: twentyDaysAgo)
        let cToday = AssistantConversation(title: "Today", updatedAt: now)
        let cYesterday = AssistantConversation(title: "Yesterday", updatedAt: yesterday)
        let cWeek = AssistantConversation(title: "Week", updatedAt: fiveDaysAgo)
        let cOld = AssistantConversation(title: "Older", updatedAt: twentyDaysAgo)

        let sections = AssistantHistoryGrouping.sections(
            for: [cPinned, cToday, cYesterday, cWeek, cOld],
            calendar: calendar,
            now: now
        )
        XCTAssertEqual(sections.map(\.bucket), [.pinned, .today, .yesterday, .previous7Days, .older])
        XCTAssertEqual(sections[0].items.map(\.id), [cPinned.id])
        XCTAssertEqual(sections[1].items.map(\.id), [cToday.id])
        XCTAssertEqual(sections[2].items.map(\.id), [cYesterday.id])
        XCTAssertEqual(sections[3].items.map(\.id), [cWeek.id])
        XCTAssertEqual(sections[4].items.map(\.id), [cOld.id])
    }

    // MARK: - 10. Async Conversation Capture & Metal Pipeline Warmup

    @MainActor
    func testAsyncConversationCaptureProducesValidPNG() async {
        let messages = [
            AssistantChatMessage(role: .user, text: "Render an async PNG snapshot"),
            AssistantChatMessage(role: .assistant, text: "### Async Capture\n\n- Fast main-actor rasterization\n- Background PNG compression"),
        ]
        let png = await AssistantConversationCapture.renderPNGDataAsync(
            title: "Async Capture Test",
            subtitle: "Unit Test",
            messages: messages,
            preset: .small
        )
        XCTAssertNotNil(png)
        XCTAssertGreaterThan(png?.count ?? 0, 1000)
        // PNG magic header: 89 50 4E 47
        XCTAssertEqual(png?.prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
    }

    func testDustMetalPipelinesWarmUpAndShared() {
        AssistantDustMetalPipelines.warmUpAsync()
        let shared = AssistantDustMetalPipelines.shared
        XCTAssertNotNil(shared)
        XCTAssertNotNil(AssistantDustMetalPipelines.sharedIfReady)
    }
}
