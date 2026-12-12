//
//  AssistantConversationDiskStore.swift
//  AssistantKit
//
//  Two-tier atomic disk persistence (index.json + per-conversation JSON) with:
//  - Externalized sidecar binary attachment storage (`attachments/<convID>/<attID>.bin`)
//    so message JSON files stay small and full-text search never decodes Base64 images
//  - Seamless backward-compatible hydration of legacy inline-Base64 attachments
//  - Concurrent background full-text search across titles, summaries, messages,
//    tool reasons, and targets
//

import Foundation
import os

public final nonisolated class AssistantConversationDiskStore: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.assistantkit", category: "DiskStore")

    private let baseDirectory: URL
    private let conversationsDirectory: URL
    private let attachmentsDirectory: URL
    private let indexURL: URL
    private let ioQueue: DispatchQueue
    private let searchQueue: DispatchQueue
    private let stateLock = NSLock()
    private var pendingIndexWork: DispatchWorkItem?
    private var latestIndexSnapshot: [AssistantConversation]?
    private var pendingMessageWork: [UUID: DispatchWorkItem] = [:]
    private var latestMessageSnapshots: [UUID: [AssistantChatMessage]] = [:]

    /// Accessed strictly on serial `ioQueue`.
    private let ioEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private let ioDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private var attachmentDirPresenceCache: [UUID: Bool] = [:]

    public init(
        baseDirectory: URL? = nil,
        directoryName: String = "AssistantKit",
        storageNamespace: String = AssistantConfiguration.default.storageNamespace
    ) {
        let base: URL
        if let baseDirectory {
            base = baseDirectory
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let bundleID = Bundle.main.bundleIdentifier ?? storageNamespace
            base = support
                .appendingPathComponent(bundleID, isDirectory: true)
                .appendingPathComponent(directoryName, isDirectory: true)
        }
        self.baseDirectory = base
        conversationsDirectory = base.appendingPathComponent("conversations", isDirectory: true)
        attachmentsDirectory = base.appendingPathComponent("attachments", isDirectory: true)
        indexURL = base.appendingPathComponent("index.json")
        ioQueue = DispatchQueue(label: "\(storageNamespace).disk", qos: .utility)
        searchQueue = DispatchQueue(label: "\(storageNamespace).disk.search", qos: .utility, attributes: .concurrent)
        try? FileManager.default.createDirectory(at: conversationsDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)
    }

    private func messagesURL(for id: UUID) -> URL {
        conversationsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    private func conversationAttachmentsDirectory(for id: UUID) -> URL {
        attachmentsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Exposes the on-disk conversation JSON URL (useful for diagnostics and storage tests).
    public func conversationFileURL(for id: UUID) -> URL {
        messagesURL(for: id)
    }

    /// Exposes the on-disk sidecar attachment directory for `id`.
    public func attachmentsDirectoryURL(for id: UUID) -> URL {
        conversationAttachmentsDirectory(for: id)
    }

    public func loadIndex() -> [AssistantConversation] {
        ioQueue.sync {
            guard let data = try? Data(contentsOf: indexURL) else { return [] }
            return (try? ioDecoder.decode([AssistantConversation].self, from: data)) ?? []
        }
    }

    public func saveIndex(_ conversations: [AssistantConversation], immediate: Bool = false) {
        stateLock.lock()
        latestIndexSnapshot = conversations
        pendingIndexWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            stateLock.lock()
            let snapshot = latestIndexSnapshot
            latestIndexSnapshot = nil
            pendingIndexWork = nil
            stateLock.unlock()
            guard let snapshot else { return }
            writeIndexLocked(snapshot)
        }
        pendingIndexWork = work
        stateLock.unlock()

        if immediate {
            ioQueue.async(execute: work)
        } else {
            ioQueue.asyncAfter(deadline: .now() + .milliseconds(200), execute: work)
        }
    }

    public func loadMessages(for id: UUID) -> [AssistantChatMessage] {
        stateLock.lock()
        let pending = latestMessageSnapshots[id]
        stateLock.unlock()
        if let pending {
            return pending
        }
        return ioQueue.sync {
            loadAndHydrateMessagesLocked(for: id)
        }
    }

    /// Loads conversation messages asynchronously on the disk queue without blocking the caller thread.
    public func loadMessagesAsync(for id: UUID) async -> [AssistantChatMessage] {
        if let pending = stateLock.withLock({ latestMessageSnapshots[id] }) {
            return pending
        }
        return await withCheckedContinuation { continuation in
            ioQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: [])
                    return
                }
                continuation.resume(returning: loadAndHydrateMessagesLocked(for: id))
            }
        }
    }

    public func saveMessages(_ messages: [AssistantChatMessage], for id: UUID) {
        stateLock.lock()
        latestMessageSnapshots[id] = messages
        pendingMessageWork[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            stateLock.lock()
            let snapshot = latestMessageSnapshots.removeValue(forKey: id)
            pendingMessageWork.removeValue(forKey: id)
            stateLock.unlock()
            guard let snapshot else { return }
            writeMessagesLocked(snapshot, for: id)
        }
        pendingMessageWork[id] = work
        stateLock.unlock()

        ioQueue.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    /// Blocks until all queued and debounced disk writes have completed (useful for graceful shutdown and tests).
    public func flushPendingWrites() {
        stateLock.lock()
        pendingIndexWork?.cancel()
        pendingIndexWork = nil
        let pendingIndex = latestIndexSnapshot
        latestIndexSnapshot = nil

        for work in pendingMessageWork.values {
            work.cancel()
        }
        pendingMessageWork.removeAll()
        let pendingMessages = latestMessageSnapshots
        latestMessageSnapshots.removeAll()
        stateLock.unlock()

        ioQueue.sync {
            if let snapshot = pendingIndex {
                self.writeIndexLocked(snapshot)
            }
            for (id, messages) in pendingMessages {
                self.writeMessagesLocked(messages, for: id)
            }
        }
    }

    public func deleteMessages(for id: UUID) {
        stateLock.lock()
        pendingMessageWork.removeValue(forKey: id)?.cancel()
        latestMessageSnapshots.removeValue(forKey: id)
        stateLock.unlock()

        let url = messagesURL(for: id)
        let attDir = conversationAttachmentsDirectory(for: id)
        ioQueue.async { [weak self] in
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: attDir)
            self?.attachmentDirPresenceCache[id] = false
        }
    }

    public func eraseAll() {
        stateLock.lock()
        pendingIndexWork?.cancel()
        pendingIndexWork = nil
        latestIndexSnapshot = nil
        for work in pendingMessageWork.values {
            work.cancel()
        }
        pendingMessageWork.removeAll()
        latestMessageSnapshots.removeAll()
        stateLock.unlock()

        ioQueue.async { [weak self, indexURL, conversationsDirectory, attachmentsDirectory] in
            try? FileManager.default.removeItem(at: indexURL)
            try? FileManager.default.removeItem(at: conversationsDirectory)
            try? FileManager.default.removeItem(at: attachmentsDirectory)
            try? FileManager.default.createDirectory(at: conversationsDirectory, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)
            self?.attachmentDirPresenceCache.removeAll()
        }
    }

    private func writeIndexLocked(_ snapshot: [AssistantConversation]) {
        do {
            let data = try ioEncoder.encode(snapshot)
            do {
                try data.write(to: indexURL, options: .atomic)
            } catch {
                try FileManager.default.createDirectory(at: conversationsDirectory, withIntermediateDirectories: true)
                try data.write(to: indexURL, options: .atomic)
            }
        } catch {
            Self.logger.error("Failed to save conversation index: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func writeMessagesLocked(_ messages: [AssistantChatMessage], for id: UUID) {
        let url = messagesURL(for: id)
        let stripped = externalizeAttachmentBlobsLocked(messages, conversationID: id)
        do {
            let data = try ioEncoder.encode(stripped)
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                try FileManager.default.createDirectory(at: conversationsDirectory, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            }
        } catch {
            Self.logger.error("Failed to save messages for \(id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Externalized Binary Attachment Sidecars

    private func loadAndHydrateMessagesLocked(for id: UUID) -> [AssistantChatMessage] {
        let url = messagesURL(for: id)
        guard let data = try? Data(contentsOf: url), var decoded = try? ioDecoder.decode([AssistantChatMessage].self, from: data) else {
            return []
        }

        for msgIdx in decoded.indices {
            guard !decoded[msgIdx].attachments.isEmpty else { continue }
            for attIdx in decoded[msgIdx].attachments.indices {
                var att = decoded[msgIdx].attachments[attIdx]
                if att.imageData == nil, let rel = att.blobFileName, let blobURL = safeBlobURL(relativePath: rel) {
                    att.imageData = try? Data(contentsOf: blobURL)
                }
                if att.previewImageData == nil, let rel = att.previewBlobFileName, let blobURL = safeBlobURL(relativePath: rel) {
                    att.previewImageData = try? Data(contentsOf: blobURL)
                }
                if att.audioData == nil, let rel = att.audioBlobFileName, let blobURL = safeBlobURL(relativePath: rel) {
                    att.audioData = try? Data(contentsOf: blobURL)
                }
                decoded[msgIdx].attachments[attIdx] = att
            }
        }
        return decoded
    }

    private func externalizeAttachmentBlobsLocked(
        _ messages: [AssistantChatMessage],
        conversationID: UUID
    ) -> [AssistantChatMessage] {
        let convDir = conversationAttachmentsDirectory(for: conversationID)
        var referencedFiles: Set<String> = []
        var prepared = messages
        var createdDir = false

        func ensureDir() {
            guard !createdDir else { return }
            try? FileManager.default.createDirectory(at: convDir, withIntermediateDirectories: true)
            createdDir = true
            attachmentDirPresenceCache[conversationID] = true
        }

        func lastPathComponent(of relativePath: String) -> String {
            if let slash = relativePath.lastIndex(of: "/") {
                return String(relativePath[relativePath.index(after: slash)...])
            }
            return relativePath
        }

        func writeBlobIfNeeded(_ data: Data, fileName: String) -> String? {
            ensureDir()
            let fileURL = convDir.appendingPathComponent(fileName)
            let relPath = "\(conversationID.uuidString)/\(fileName)"
            if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
               let existingSize = attrs[.size] as? NSNumber,
               existingSize.intValue == data.count
            {
                referencedFiles.insert(fileName)
                return relPath
            }
            do {
                try data.write(to: fileURL, options: .atomic)
                referencedFiles.insert(fileName)
                return relPath
            } catch {
                Self.logger.error("Failed to write attachment sidecar \(fileName, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }

        for msgIdx in prepared.indices {
            guard !prepared[msgIdx].attachments.isEmpty else { continue }
            for attIdx in prepared[msgIdx].attachments.indices {
                var att = prepared[msgIdx].attachments[attIdx]
                if let imgData = att.imageData, !imgData.isEmpty {
                    let fileName = "\(att.id.uuidString).bin"
                    if let rel = writeBlobIfNeeded(imgData, fileName: fileName) {
                        att.blobFileName = rel
                        att.imageData = nil
                    }
                } else if let existingRel = att.blobFileName {
                    referencedFiles.insert(lastPathComponent(of: existingRel))
                }

                if let previewData = att.previewImageData, !previewData.isEmpty {
                    let fileName = "\(att.id.uuidString).preview.bin"
                    if let rel = writeBlobIfNeeded(previewData, fileName: fileName) {
                        att.previewBlobFileName = rel
                        att.previewImageData = nil
                    }
                } else if let existingRel = att.previewBlobFileName {
                    referencedFiles.insert(lastPathComponent(of: existingRel))
                }

                if let audioData = att.audioData, !audioData.isEmpty {
                    let fileName = "\(att.id.uuidString).audio.bin"
                    if let rel = writeBlobIfNeeded(audioData, fileName: fileName) {
                        att.audioBlobFileName = rel
                        att.audioData = nil
                    }
                } else if let existingRel = att.audioBlobFileName {
                    referencedFiles.insert(lastPathComponent(of: existingRel))
                }
                prepared[msgIdx].attachments[attIdx] = att
            }
        }

        // Skip directory stat/scan on text-only conversations that have never had sidecar files.
        let mayHaveAttachmentDir: Bool
        if createdDir || !referencedFiles.isEmpty {
            mayHaveAttachmentDir = true
        } else if let cached = attachmentDirPresenceCache[conversationID] {
            mayHaveAttachmentDir = cached
        } else {
            let exists = FileManager.default.fileExists(atPath: convDir.path)
            attachmentDirPresenceCache[conversationID] = exists
            mayHaveAttachmentDir = exists
        }

        // Prune orphaned sidecar files after message deletion or attachment removal.
        if mayHaveAttachmentDir,
           let existingFiles = try? FileManager.default.contentsOfDirectory(atPath: convDir.path)
        {
            for name in existingFiles where !referencedFiles.contains(name) {
                try? FileManager.default.removeItem(at: convDir.appendingPathComponent(name))
            }
            if referencedFiles.isEmpty {
                try? FileManager.default.removeItem(at: convDir)
                attachmentDirPresenceCache[conversationID] = false
            }
        }

        return prepared
    }

    private func safeBlobURL(relativePath: String) -> URL? {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("..")
        else { return nil }
        return attachmentsDirectory.appendingPathComponent(relativePath)
    }

    // MARK: - Background Full-Text Search

    /// Minimal decodable projection used strictly for full-text search so searching never
    /// parses dates, UUIDs, reasoning blocks, megabyte tool outputs, attachments, or reply history.
    private struct SearchableMessage: Decodable {
        struct SearchableToolExecution: Decodable {
            let toolName: String?
            let reason: String?
            let targets: [String]?
            let targetHosts: [String]?
        }

        let text: String?
        let toolExecution: SearchableToolExecution?
    }

    /// Searches titles, previews, summaries, message prose, tool names, reasons, and targets
    /// concurrently with task cancellation support. Binary attachment blobs live in sidecar files
    /// and are never decoded during search.
    public func matchingConversationIDs(query: String, in conversations: [AssistantConversation]) async -> Set<UUID> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return Set(conversations.map(\.id)) }
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return Set(conversations.map(\.id)) }

        var matches = Set<UUID>()
        var diskCandidates: [AssistantConversation] = []
        diskCandidates.reserveCapacity(conversations.count)

        let pendingSnapshots = stateLock.withLock { latestMessageSnapshots }

        for conv in conversations {
            if Task.isCancelled { return [] }
            if Self.metadataMatches(conv, tokens: tokens) {
                matches.insert(conv.id)
                continue
            }
            if let pending = pendingSnapshots[conv.id] {
                if Self.messagesMatch(pending, tokens: tokens) {
                    matches.insert(conv.id)
                }
                continue
            }
            diskCandidates.append(conv)
        }

        guard !diskCandidates.isEmpty, !Task.isCancelled else { return matches }

        let workerCount = min(4, diskCandidates.count)
        let chunkSize = (diskCandidates.count + workerCount - 1) / workerCount
        let conversationsDir = conversationsDirectory

        await withTaskGroup(of: [UUID].self) { group in
            for start in stride(from: 0, to: diskCandidates.count, by: chunkSize) {
                let end = min(start + chunkSize, diskCandidates.count)
                let slice = Array(diskCandidates[start ..< end])
                group.addTask(priority: .utility) {
                    let decoder = JSONDecoder()
                    var localMatches: [UUID] = []
                    for conv in slice {
                        if Task.isCancelled { break }
                        let url = conversationsDir.appendingPathComponent("\(conv.id.uuidString).json")
                        guard let data = try? Data(contentsOf: url),
                              let msgs = try? decoder.decode([SearchableMessage].self, from: data)
                        else { continue }
                        if Self.searchableMessagesMatch(msgs, tokens: tokens) {
                            localMatches.append(conv.id)
                        }
                    }
                    return localMatches
                }
            }
            for await batch in group {
                matches.formUnion(batch)
            }
        }

        return matches
    }

    private static func metadataMatches(_ conv: AssistantConversation, tokens: [String]) -> Bool {
        var remaining = tokens
        func check(_ text: String?) -> Bool {
            guard let text, !text.isEmpty else { return false }
            let lower = text.lowercased()
            remaining.removeAll { lower.contains($0) }
            return remaining.isEmpty
        }
        if check(conv.title) { return true }
        if check(conv.lastMessagePreview) { return true }
        if check(conv.summary) { return true }
        return false
    }

    private static func messagesMatch(_ messages: [AssistantChatMessage], tokens: [String]) -> Bool {
        var remaining = tokens
        func check(_ text: String?) -> Bool {
            guard let text, !text.isEmpty else { return false }
            let lower = text.lowercased()
            remaining.removeAll { lower.contains($0) }
            return remaining.isEmpty
        }
        for msg in messages {
            if check(msg.text) { return true }
            if let exec = msg.toolExecution {
                if check(exec.toolName) { return true }
                if check(exec.reason) { return true }
                for target in exec.targets {
                    if check(target) { return true }
                }
            }
        }
        return false
    }

    private static func searchableMessagesMatch(_ messages: [SearchableMessage], tokens: [String]) -> Bool {
        var remaining = tokens
        func check(_ text: String?) -> Bool {
            guard let text, !text.isEmpty else { return false }
            let lower = text.lowercased()
            remaining.removeAll { lower.contains($0) }
            return remaining.isEmpty
        }
        for msg in messages {
            if check(msg.text) { return true }
            if let exec = msg.toolExecution {
                if check(exec.toolName) { return true }
                if check(exec.reason) { return true }
                if let targets = exec.targets {
                    for target in targets {
                        if check(target) { return true }
                    }
                }
                if let legacyHosts = exec.targetHosts {
                    for host in legacyHosts {
                        if check(host) { return true }
                    }
                }
            }
        }
        return false
    }
}
