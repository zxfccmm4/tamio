//
//  DiagnosticLogCapture.swift
//  TamioModule
//
//  Cross-platform diagnostic log capture for iOS and macOS:
//  - Rotates the previous run to `sb.moe.tamio.diag.prev.log` (only when non-empty)
//    so crash diagnostics survive a relaunch.
//  - Installs non-destructive tee pipes on stdout/stderr so every `print`,
//    `debugPrint`, and `NSLog` line is both forwarded verbatim to Xcode / Terminal
//    and timestamped into `sb.moe.tamio.diag.log`.
//  - Supports in-place truncation on Clear so live streaming never detaches from
//    the active file descriptor.
//  - Reads in-process Apple Unified Logs (`OSLogStore`) on demand.
//

import Darwin
import Foundation
import OSLog

public final class DiagnosticLogCapture: @unchecked Sendable {
    public static let shared = DiagnosticLogCapture()

    public static let currentFilename = "sb.moe.tamio.diag.log"
    public static let previousFilename = "sb.moe.tamio.diag.prev.log"

    private static let maxLogBytes: UInt64 = 6 * 1024 * 1024

    public let directoryURL: URL
    public var currentURL: URL { directoryURL.appendingPathComponent(Self.currentFilename) }
    public var previousURL: URL { directoryURL.appendingPathComponent(Self.previousFilename) }

    private let ioQueue = DispatchQueue(label: "sb.moe.tamio.diag.capture", qos: .utility)
    private let stateLock = NSLock()
    private var hasStarted = false
    private var fileHandle: FileHandle?
    private var stdoutReadSource: DispatchSourceRead?
    private var stderrReadSource: DispatchSourceRead?
    private var originalStdoutFD: Int32 = -1
    private var originalStderrFD: Int32 = -1
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()

    public init(directoryURL: URL? = nil) {
        self.directoryURL = directoryURL ?? Self.defaultDirectoryURL()
    }

    public static func defaultDirectoryURL() -> URL {
        #if os(macOS)
            if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                let bundleID = Bundle.main.bundleIdentifier ?? "sb.moe.tamio"
                return support
                    .appendingPathComponent(bundleID, isDirectory: true)
                    .appendingPathComponent("Logs", isDirectory: true)
            }
        #else
            if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                return docs
            }
        #endif
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("TamioDiagnostics", isDirectory: true)
    }

    /// Starts log rotation, file capture, and stdout/stderr teeing. Safe to call multiple times.
    public func start(redirectStandardStreams: Bool = true) {
        stateLock.lock()
        guard !hasStarted else {
            stateLock.unlock()
            return
        }
        hasStarted = true
        stateLock.unlock()

        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        rotateIfNeeded()

        if !FileManager.default.fileExists(atPath: currentURL.path) {
            FileManager.default.createFile(atPath: currentURL.path, contents: nil, attributes: nil)
        }
        let handle = try? FileHandle(forWritingTo: currentURL)
        _ = try? handle?.seekToEnd()

        ioQueue.sync {
            self.fileHandle = handle
        }

        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if redirectStandardStreams, !isRunningTests {
            installTeePipes()
        }

        record(Self.sessionBanner(), level: .info, subsystem: .system, target: Self.platformSummary())
    }

    /// Appends a structured diagnostic record directly to the current log file.
    public func record(
        _ message: String,
        level: DiagnosticLogEntry.Level = .info,
        subsystem: DiagnosticLogEntry.Subsystem = .system,
        target: String? = nil
    ) {
        let timestamp = DiagnosticLogParser.formatTimestamp(Date()).full
        let targetTag = if let target, !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            " [target:\(target.replacingOccurrences(of: "]", with: ")"))]"
        } else {
            ""
        }
        let singleLine = message
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLine.isEmpty else { return }
        let formatted = "[\(timestamp)] [diag:\(level.rawValue):\(subsystem.rawValue)]\(targetTag) \(singleLine)\n"
        guard let data = formatted.data(using: .utf8) else { return }

        ioQueue.async { [weak self] in
            self?.appendToFileLocked(data)
        }
    }

    /// Truncates the current session log file in-place so live writes continue into the same inode.
    public func clearCurrentLog() {
        ioQueue.sync {
            if let handle = self.fileHandle {
                try? handle.truncate(atOffset: 0)
                try? handle.seek(toOffset: 0)
            } else if FileManager.default.fileExists(atPath: currentURL.path) {
                try? Data().write(to: currentURL, options: [])
            }
            self.stdoutBuffer.removeAll(keepingCapacity: true)
            self.stderrBuffer.removeAll(keepingCapacity: true)
        }
    }

    /// Flushes any queued capture writes. Useful in tests before reading the log file.
    public func flush() {
        ioQueue.sync {}
    }

    public var hasPreviousLog: Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: previousURL.path),
              let size = attrs[.size] as? NSNumber
        else { return false }
        return size.int64Value > 0
    }

    public func fileURL(for source: DiagnosticLogSource) -> URL? {
        switch source {
        case .current: currentURL
        case .previous: previousURL
        case .osLog: nil
        }
    }

    public func fileFingerprint(for source: DiagnosticLogSource) -> String? {
        guard let url = fileURL(for: source),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        else { return nil }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mod = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(url.lastPathComponent):\(size):\(mod)"
    }

    public func loadSnapshot(from source: DiagnosticLogSource, limit: Int = 4000) async -> DiagnosticLogSnapshot {
        let current = currentURL
        let previous = previousURL
        return await Task.detached(priority: .utility) {
            let prevExists = Self.fileSize(at: previous) > 0
            switch source {
            case .current:
                return Self.readFileSnapshot(source: .current, url: current, hasPrevious: prevExists, limit: limit)
            case .previous:
                return Self.readFileSnapshot(source: .previous, url: previous, hasPrevious: prevExists, limit: limit)
            case .osLog:
                return Self.readOSLogSnapshot(hasPrevious: prevExists, limit: min(limit, 2000))
            }
        }.value
    }

    // MARK: - Rotation & Tee Pipes

    private func rotateIfNeeded() {
        let fm = FileManager.default
        let currentSize = Self.fileSize(at: currentURL)
        guard currentSize > 0 else {
            // Leave an existing previous crash log intact if the current log was empty.
            return
        }
        try? fm.removeItem(at: previousURL)
        try? fm.moveItem(at: currentURL, to: previousURL)
    }

    private func installTeePipes() {
        // Ignore SIGPIPE so forwarding to a closed parent stdout/stderr never terminates a GUI app.
        signal(SIGPIPE, SIG_IGN)

        if let installed = makeTeePipe(targetFD: STDOUT_FILENO, streamName: "stdout") {
            originalStdoutFD = installed.originalFD
            stdoutReadSource = installed.source
            setvbuf(stdout, nil, _IOLBF, 0)
        }
        if let installed = makeTeePipe(targetFD: STDERR_FILENO, streamName: "stderr") {
            originalStderrFD = installed.originalFD
            stderrReadSource = installed.source
            setvbuf(stderr, nil, _IONBF, 0)
        }
    }

    private func makeTeePipe(
        targetFD: Int32,
        streamName: String
    ) -> (originalFD: Int32, source: DispatchSourceRead)? {
        let savedOriginal = dup(targetFD)
        guard savedOriginal >= 0 else { return nil }
        _ = fcntl(savedOriginal, F_SETFD, FD_CLOEXEC)
        _ = fcntl(savedOriginal, F_SETNOSIGPIPE, 1)

        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else {
            close(savedOriginal)
            return nil
        }
        let readFD = fds[0]
        let writeFD = fds[1]

        _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)
        let currentFlags = fcntl(readFD, F_GETFL)
        if currentFlags >= 0 {
            _ = fcntl(readFD, F_SETFL, currentFlags | O_NONBLOCK)
        }

        guard dup2(writeFD, targetFD) >= 0 else {
            close(readFD)
            close(writeFD)
            close(savedOriginal)
            return nil
        }
        close(writeFD)

        let source = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: ioQueue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            var chunk = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = Darwin.read(readFD, &chunk, chunk.count)
                if count > 0 {
                    // Forward verbatim to original stdout/stderr so Xcode / Terminal output stays intact.
                    _ = chunk.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return 0 }
                        return Darwin.write(savedOriginal, base, count)
                    }
                    let data = Data(chunk[0 ..< count])
                    ingestStreamDataLocked(data, streamName: streamName)
                } else {
                    break
                }
            }
        }
        source.setCancelHandler {
            close(readFD)
            close(savedOriginal)
        }
        source.resume()
        return (savedOriginal, source)
    }

    private func ingestStreamDataLocked(_ data: Data, streamName: String) {
        let isStdout = streamName == "stdout"
        if isStdout {
            stdoutBuffer.append(data)
            drainLinesLocked(buffer: &stdoutBuffer, streamName: streamName)
        } else {
            stderrBuffer.append(data)
            drainLinesLocked(buffer: &stderrBuffer, streamName: streamName)
        }
    }

    private func drainLinesLocked(buffer: inout Data, streamName: String) {
        let newline: UInt8 = 0x0A
        var output = Data()
        var cursor = buffer.startIndex
        while cursor < buffer.endIndex, let newlineIndex = buffer[cursor...].firstIndex(of: newline) {
            let lineSlice = buffer[cursor ..< newlineIndex]
            cursor = buffer.index(after: newlineIndex)

            let raw = String(decoding: lineSlice, as: UTF8.self)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            guard !raw.trimmingCharacters(in: .whitespaces).isEmpty else { continue }

            let lineToWrite: String
            if Self.alreadyHasTimestamp(raw) {
                lineToWrite = raw + "\n"
            } else {
                let ts = DiagnosticLogParser.formatTimestamp(Date()).full
                lineToWrite = "[\(ts)] [\(streamName)] \(raw)\n"
            }
            if let encoded = lineToWrite.data(using: .utf8) {
                output.append(encoded)
            }
        }
        if cursor > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex ..< cursor)
        }
        if !output.isEmpty {
            appendToFileLocked(output)
        }
    }

    private func appendToFileLocked(_ data: Data) {
        guard let handle = fileHandle else { return }
        if let offset = try? handle.offset(), offset > Self.maxLogBytes {
            trimFileKeepingRecentHalfLocked(handle)
        }
        try? handle.write(contentsOf: data)
    }

    private func trimFileKeepingRecentHalfLocked(_ handle: FileHandle) {
        guard let allData = try? Data(contentsOf: currentURL), allData.count > 1024 else { return }
        let midpoint = allData.count / 2
        let tailSlice: Data = if let nl = allData[midpoint...].firstIndex(of: 0x0A), nl + 1 < allData.endIndex {
            allData.subdata(in: (nl + 1) ..< allData.endIndex)
        } else {
            allData.suffix(allData.count / 2)
        }
        try? handle.truncate(atOffset: 0)
        try? handle.seek(toOffset: 0)
        try? handle.write(contentsOf: tailSlice)
    }

    private static func alreadyHasTimestamp(_ line: String) -> Bool {
        if line.hasPrefix("["), line.count >= 21 {
            let chars = Array(line.prefix(21))
            if chars[5] == "-", chars[8] == "-", chars[14] == ":", chars[17] == ":" {
                return true
            }
        }
        if line.count >= 19 {
            let chars = Array(line.prefix(19))
            if chars[4] == "-", chars[7] == "-", chars[10] == " " || chars[10] == "T", chars[13] == ":", chars[16] == ":" {
                return true
            }
        }
        return false
    }

    // MARK: - Snapshot Readers

    private static func fileSize(at url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let num = attrs[.size] as? NSNumber
        else { return 0 }
        return num.int64Value
    }

    private static func readFileSnapshot(
        source: DiagnosticLogSource,
        url: URL,
        hasPrevious: Bool,
        limit: Int
    ) -> DiagnosticLogSnapshot {
        let size = fileSize(at: url)
        guard size > 0, let data = try? Data(contentsOf: url) else {
            return DiagnosticLogSnapshot(
                source: source,
                entries: [],
                fileSizeBytes: size,
                totalLineCount: 0,
                errorCount: 0,
                warningCount: 0,
                infoCount: 0,
                debugCount: 0,
                hasPreviousLog: hasPrevious,
                refreshedAt: Date()
            )
        }

        let content = String(decoding: data, as: UTF8.self)
        let rawLines = content.split(whereSeparator: \.isNewline)
        let tail = rawLines.suffix(limit)
        let baseLine = max(1, rawLines.count - tail.count + 1)

        var parsed: [DiagnosticLogEntry] = []
        parsed.reserveCapacity(tail.count)
        var errors = 0
        var warnings = 0
        var infos = 0
        var debugs = 0

        for (offset, sub) in tail.enumerated() {
            let entry = DiagnosticLogParser.parse(rawLine: String(sub), sequence: baseLine + offset)
            switch entry.level {
            case .error: errors += 1
            case .warning: warnings += 1
            case .info: infos += 1
            case .debug: debugs += 1
            }
            parsed.append(entry)
        }

        return DiagnosticLogSnapshot(
            source: source,
            entries: parsed,
            fileSizeBytes: size,
            totalLineCount: rawLines.count,
            errorCount: errors,
            warningCount: warnings,
            infoCount: infos,
            debugCount: debugs,
            hasPreviousLog: hasPrevious,
            refreshedAt: Date()
        )
    }

    private static func readOSLogSnapshot(hasPrevious: Bool, limit: Int) -> DiagnosticLogSnapshot {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let position = store.position(timeIntervalSinceLatestBoot: 0)
            let rawEntries = try store.getEntries(at: position)

            var collected: [OSLogEntryLog] = []
            for item in rawEntries {
                if let logEntry = item as? OSLogEntryLog {
                    collected.append(logEntry)
                }
            }

            let tail = collected.suffix(limit)
            let baseLine = max(1, collected.count - tail.count + 1)

            var parsed: [DiagnosticLogEntry] = []
            parsed.reserveCapacity(tail.count)
            var totalBytes: Int64 = 0
            var errors = 0
            var warnings = 0
            var infos = 0
            var debugs = 0

            for (offset, item) in tail.enumerated() {
                let level: DiagnosticLogEntry.Level = switch item.level {
                case .error, .fault: .error
                case .debug: .debug
                case .info, .notice, .undefined:
                    DiagnosticLogParser.classifyLevel(item.composedMessage) == .warning ? .warning : .info
                @unknown default: .info
                }
                let entry = DiagnosticLogParser.makeOSLogEntry(
                    sequence: baseLine + offset,
                    date: item.date,
                    level: level,
                    osSubsystem: item.subsystem,
                    osCategory: item.category,
                    message: item.composedMessage
                )
                totalBytes += Int64(entry.byteCount)
                switch entry.level {
                case .error: errors += 1
                case .warning: warnings += 1
                case .info: infos += 1
                case .debug: debugs += 1
                }
                parsed.append(entry)
            }

            return DiagnosticLogSnapshot(
                source: .osLog,
                entries: parsed,
                fileSizeBytes: totalBytes,
                totalLineCount: collected.count,
                errorCount: errors,
                warningCount: warnings,
                infoCount: infos,
                debugCount: debugs,
                hasPreviousLog: hasPrevious,
                refreshedAt: Date()
            )
        } catch {
            return DiagnosticLogSnapshot(
                source: .osLog,
                entries: [],
                fileSizeBytes: 0,
                totalLineCount: 0,
                errorCount: 0,
                warningCount: 0,
                infoCount: 0,
                debugCount: 0,
                hasPreviousLog: hasPrevious,
                refreshedAt: Date()
            )
        }
    }

    // MARK: - Session Banner

    private static func sessionBanner() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let verLabel = (build.isEmpty || build == version) ? version : "\(version) (\(build))"
        #if DEBUG
            let mode = "Debug"
        #else
            let mode = "Release"
        #endif
        return "Session started · Tamio \(verLabel) (\(mode))"
    }

    private static func platformSummary() -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let ver = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        #if os(macOS)
            #if arch(arm64)
                return "macOS \(ver) · arm64"
            #else
                return "macOS \(ver) · x86_64"
            #endif
        #else
            return "iOS \(ver)"
        #endif
    }
}
