//
//  BalancedEmitter.swift
//  AssistantKit
//
//  Streaming text pacer that smooths bursty SSE chunks into a steady cadence
//  so Markdown layout feels fluid rather than jumpy.
//

import Foundation

public actor BalancedEmitter {
    private var buffer = ""
    private var readUTF8Offset = 0
    private var bufferedCount = 0
    private var isRunning = false
    private var generation: UInt64 = 0
    private var loopTask: Task<Void, Never>?
    private var flushWaiters: [CheckedContinuation<Void, Never>] = []
    private var emittedCharCount = 0

    private let onEmit: @Sendable (String) async -> Void
    private let duration: Double
    private let baseFrequency: Int
    private let adaptiveToLength: Bool
    private var batchSize = 1

    public init(
        duration: Double = 0.35,
        frequency: Int = 30,
        adaptiveToLength: Bool = false,
        onEmit: @escaping @Sendable (String) async -> Void
    ) {
        self.duration = max(0.08, duration)
        baseFrequency = max(1, frequency)
        self.adaptiveToLength = adaptiveToLength
        self.onEmit = onEmit
    }

    private var effectiveFrequency: Int {
        guard adaptiveToLength else { return baseFrequency }
        switch emittedCharCount {
        case ..<1000: return min(baseFrequency, 20)
        case 1000 ..< 2000: return min(baseFrequency, 14)
        case 2000 ..< 5000: return min(baseFrequency, 8)
        case 5000 ..< 12000: return min(baseFrequency, 4)
        default: return min(baseFrequency, 3)
        }
    }

    public func add(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        let addedCount = chunk.count
        if bufferedCount == 0 {
            buffer = chunk
            readUTF8Offset = 0
            bufferedCount = addedCount
        } else {
            buffer += chunk
            bufferedCount += addedCount
        }
        let freq = effectiveFrequency
        batchSize = max(1, Int(ceil(Double(bufferedCount) / Double(max(1, Int(Double(freq) * duration))))))
        dispatchLoopIfRequired()
    }

    public func flushAndWait() async {
        if bufferedCount == 0, !isRunning { return }
        await withCheckedContinuation { cont in
            dispatchLoopIfRequired()
            if bufferedCount == 0, !isRunning {
                cont.resume()
            } else {
                flushWaiters.append(cont)
            }
        }
    }

    public func cancel() {
        generation &+= 1
        buffer.removeAll(keepingCapacity: false)
        readUTF8Offset = 0
        bufferedCount = 0
        emittedCharCount = 0
        batchSize = 1
        isRunning = false
        loopTask?.cancel()
        loopTask = nil
        resumeAllWaiters()
    }

    private func dispatchLoopIfRequired() {
        guard !isRunning, bufferedCount > 0 else { return }
        isRunning = true
        let activeGeneration = generation
        loopTask = Task {
            while !Task.isCancelled, activeGeneration == generation, bufferedCount > 0 {
                let freq = effectiveFrequency
                let stepDelayMs = max(25, Int(1000.0 / Double(max(1, freq))))
                let targetSteps = max(1, Int(ceil(duration * Double(freq))))
                let dynamicBatch = max(batchSize, Int(ceil(Double(bufferedCount) / Double(targetSteps))))
                let len = min(dynamicBatch, bufferedCount)
                let startIdx = buffer.utf8.index(buffer.utf8.startIndex, offsetBy: readUTF8Offset)
                let endIdx = buffer.index(startIdx, offsetBy: len, limitedBy: buffer.endIndex) ?? buffer.endIndex
                let emitText = String(buffer[startIdx ..< endIdx])
                bufferedCount -= len
                emittedCharCount += len
                if bufferedCount <= 0 || endIdx == buffer.endIndex {
                    buffer.removeAll(keepingCapacity: true)
                    readUTF8Offset = 0
                    bufferedCount = 0
                } else {
                    readUTF8Offset = buffer.utf8.distance(from: buffer.utf8.startIndex, to: endIdx)
                    if readUTF8Offset > 4096, readUTF8Offset * 2 >= buffer.utf8.count {
                        buffer = String(buffer[endIdx...])
                        readUTF8Offset = 0
                    }
                }
                await onEmit(emitText)
                if Task.isCancelled || activeGeneration != generation || bufferedCount == 0 { break }
                try? await Task.sleep(for: .milliseconds(stepDelayMs))
            }
            if activeGeneration == generation {
                isRunning = false
                loopTask = nil
                if bufferedCount > 0 {
                    dispatchLoopIfRequired()
                } else {
                    resumeAllWaiters()
                }
            }
        }
    }

    private func resumeAllWaiters() {
        guard !flushWaiters.isEmpty else { return }
        let waiters = flushWaiters
        flushWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.resume()
        }
    }
}
