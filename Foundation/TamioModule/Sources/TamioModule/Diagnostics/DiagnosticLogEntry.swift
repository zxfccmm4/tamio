//
//  DiagnosticLogEntry.swift
//  TamioModule
//
//  Shared diagnostic log data model, fast structured parser, composable
//  multi-facet filter, and MainActor view model used by both iOS and macOS.
//

import Combine
import Foundation

// MARK: - Session Source

public enum DiagnosticLogSource: String, CaseIterable, Identifiable, Hashable, Sendable {
    case current
    case previous
    case osLog

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .current: String(localized: "Current")
        case .previous: String(localized: "Previous")
        case .osLog: String(localized: "System Log")
        }
    }

    public var localizedFullTitle: String {
        switch self {
        case .current: String(localized: "Current Session")
        case .previous: String(localized: "Previous Session")
        case .osLog: String(localized: "System Log (OSLog)")
        }
    }

    public var systemImage: String {
        switch self {
        case .current: "bolt.horizontal.circle"
        case .previous: "clock.arrow.circlepath"
        case .osLog: "waveform.path.ecg"
        }
    }
}

// MARK: - Log Entry

public struct DiagnosticLogEntry: Identifiable, Hashable, Sendable {
    public enum Level: String, CaseIterable, Identifiable, Hashable, Sendable {
        case error
        case warning
        case info
        case debug

        public var id: String { rawValue }

        public var localizedTitle: String {
            switch self {
            case .error: String(localized: "Error")
            case .warning: String(localized: "Warning")
            case .info: String(localized: "Info")
            case .debug: String(localized: "Debug")
            }
        }

        public var shortCode: String {
            switch self {
            case .error: "ERR"
            case .warning: "WARN"
            case .info: "INFO"
            case .debug: "DBG"
            }
        }
    }

    public enum Subsystem: String, CaseIterable, Identifiable, Hashable, Sendable {
        case ssh
        case sftp
        case terminal
        case sync
        case ai
        case monitor
        case portForward
        case security
        case store
        case update
        case system

        public var id: String { rawValue }

        public var localizedTitle: String {
            switch self {
            case .ssh: String(localized: "SSH")
            case .sftp: String(localized: "SFTP")
            case .terminal: String(localized: "Terminal")
            case .sync: String(localized: "iCloud Sync")
            case .ai: String(localized: "AI & MCP")
            case .monitor: String(localized: "Monitor")
            case .portForward: String(localized: "Port Forward")
            case .security: String(localized: "Security")
            case .store: String(localized: "Store")
            case .update: String(localized: "Update")
            case .system: String(localized: "System")
            }
        }

        /// Short uppercase tag displayed on the bottom row (matching compact protocol tags).
        public var tag: String {
            switch self {
            case .ssh: "SSH"
            case .sftp: "SFTP"
            case .terminal: "TERM"
            case .sync: "SYNC"
            case .ai: "AI"
            case .monitor: "MON"
            case .portForward: "FWD"
            case .security: "KEY"
            case .store: "STORE"
            case .update: "UPD"
            case .system: "SYS"
            }
        }

        /// SF Symbol name (mapped to Lucide on macOS where present in RXIcon).
        public var systemImage: String {
            switch self {
            case .ssh: "network"
            case .sftp: "folder"
            case .terminal: "terminal"
            case .sync: "icloud"
            case .ai: "sparkles"
            case .monitor: "waveform.path.ecg"
            case .portForward: "arrow.left.arrow.right"
            case .security: "key"
            case .store: "server.rack"
            case .update: "arrow.down.circle"
            case .system: "gearshape"
            }
        }

        /// Single-letter source marker for the compact inline metadata strip.
        public var badgeLetter: String {
            switch self {
            case .ssh: "N"
            case .sftp: "F"
            case .terminal: "T"
            case .sync: "C"
            case .ai: "A"
            case .monitor: "M"
            case .portForward: "P"
            case .security: "K"
            case .store: "D"
            case .update: "U"
            case .system: "S"
            }
        }
    }

    public enum StreamKind: String, CaseIterable, Hashable, Sendable {
        case stdout
        case stderr
        case osLog
        case app
        case unknown

        public var localizedTitle: String {
            switch self {
            case .stdout: "stdout"
            case .stderr: "stderr"
            case .osLog: "OSLog"
            case .app: String(localized: "App")
            case .unknown: String(localized: "File")
            }
        }
    }

    public let id: Int
    public let sequence: Int
    public let timestamp: Date?
    public let timeString: String?
    public let fullTimestampString: String?
    public let level: Level
    public let subsystem: Subsystem
    public let stream: StreamKind
    public let sourceTag: String
    public let contextLabel: String?
    public let headline: String
    public let rawLine: String
    public let byteCount: Int

    public init(
        id: Int,
        sequence: Int,
        timestamp: Date?,
        timeString: String?,
        fullTimestampString: String?,
        level: Level,
        subsystem: Subsystem,
        stream: StreamKind,
        sourceTag: String,
        contextLabel: String?,
        headline: String,
        rawLine: String,
        byteCount: Int
    ) {
        self.id = id
        self.sequence = sequence
        self.timestamp = timestamp
        self.timeString = timeString
        self.fullTimestampString = fullTimestampString
        self.level = level
        self.subsystem = subsystem
        self.stream = stream
        self.sourceTag = sourceTag
        self.contextLabel = contextLabel
        self.headline = headline
        self.rawLine = rawLine
        self.byteCount = byteCount
    }

    /// Compact bottom-row footer like `#18 10:11:32`.
    public var sequenceAndTimeText: String {
        if let timeString, !timeString.isEmpty {
            return "#\(sequence) \(timeString)"
        }
        return "#\(sequence)"
    }

    /// Compact byte length text like `142 B` or `1.4 KB`.
    public var formattedByteCount: String {
        if byteCount < 1024 {
            return "\(byteCount) B"
        }
        let kb = Double(byteCount) / 1024.0
        if kb < 10 {
            return String(format: "%.1f KB", kb)
        }
        return "\(Int(kb.rounded())) KB"
    }
}

// MARK: - Snapshot

public struct DiagnosticLogSnapshot: Equatable, Sendable {
    public let source: DiagnosticLogSource
    public let entries: [DiagnosticLogEntry]
    public let fileSizeBytes: Int64
    public let totalLineCount: Int
    public let errorCount: Int
    public let warningCount: Int
    public let infoCount: Int
    public let debugCount: Int
    public let hasPreviousLog: Bool
    public let refreshedAt: Date

    public init(
        source: DiagnosticLogSource,
        entries: [DiagnosticLogEntry],
        fileSizeBytes: Int64,
        totalLineCount: Int,
        errorCount: Int,
        warningCount: Int,
        infoCount: Int,
        debugCount: Int,
        hasPreviousLog: Bool,
        refreshedAt: Date
    ) {
        self.source = source
        self.entries = entries
        self.fileSizeBytes = fileSizeBytes
        self.totalLineCount = totalLineCount
        self.errorCount = errorCount
        self.warningCount = warningCount
        self.infoCount = infoCount
        self.debugCount = debugCount
        self.hasPreviousLog = hasPreviousLog
        self.refreshedAt = refreshedAt
    }

    public static let empty = DiagnosticLogSnapshot(
        source: .current,
        entries: [],
        fileSizeBytes: 0,
        totalLineCount: 0,
        errorCount: 0,
        warningCount: 0,
        infoCount: 0,
        debugCount: 0,
        hasPreviousLog: false,
        refreshedAt: .distantPast
    )
}

// MARK: - Composable Filter

public enum DiagnosticLogFilterChip: Identifiable, Hashable, Sendable {
    case level(DiagnosticLogEntry.Level)
    case subsystem(DiagnosticLogEntry.Subsystem)
    case stderrOnly

    public var id: String {
        switch self {
        case let .level(level): "level.\(level.rawValue)"
        case let .subsystem(subsystem): "subsystem.\(subsystem.rawValue)"
        case .stderrOnly: "stream.stderr"
        }
    }
}

public struct DiagnosticLogFilter: Equatable, Sendable {
    public var levels: Set<DiagnosticLogEntry.Level> = []
    public var subsystems: Set<DiagnosticLogEntry.Subsystem> = []
    public var stderrOnly = false

    public init(
        levels: Set<DiagnosticLogEntry.Level> = [],
        subsystems: Set<DiagnosticLogEntry.Subsystem> = [],
        stderrOnly: Bool = false
    ) {
        self.levels = levels
        self.subsystems = subsystems
        self.stderrOnly = stderrOnly
    }

    public var isActive: Bool {
        !levels.isEmpty || !subsystems.isEmpty || stderrOnly
    }

    public var activeChips: [DiagnosticLogFilterChip] {
        var chips: [DiagnosticLogFilterChip] = []
        for level in DiagnosticLogEntry.Level.allCases where levels.contains(level) {
            chips.append(.level(level))
        }
        for subsystem in DiagnosticLogEntry.Subsystem.allCases where subsystems.contains(subsystem) {
            chips.append(.subsystem(subsystem))
        }
        if stderrOnly {
            chips.append(.stderrOnly)
        }
        return chips
    }

    public mutating func toggle(_ level: DiagnosticLogEntry.Level) {
        if levels.contains(level) {
            levels.remove(level)
        } else {
            levels.insert(level)
        }
    }

    public mutating func toggle(_ subsystem: DiagnosticLogEntry.Subsystem) {
        if subsystems.contains(subsystem) {
            subsystems.remove(subsystem)
        } else {
            subsystems.insert(subsystem)
        }
    }

    public mutating func remove(_ chip: DiagnosticLogFilterChip) {
        switch chip {
        case let .level(level): levels.remove(level)
        case let .subsystem(subsystem): subsystems.remove(subsystem)
        case .stderrOnly: stderrOnly = false
        }
    }

    public mutating func reset() {
        levels.removeAll()
        subsystems.removeAll()
        stderrOnly = false
    }

    public func matches(_ entry: DiagnosticLogEntry, query: String) -> Bool {
        if !levels.isEmpty, !levels.contains(entry.level) {
            return false
        }
        if !subsystems.isEmpty, !subsystems.contains(entry.subsystem) {
            return false
        }
        if stderrOnly, entry.stream != .stderr {
            return false
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        if trimmed.hasPrefix("#"), let targetLine = Int(trimmed.dropFirst()) {
            return entry.sequence == targetLine
        }

        let needle = trimmed.lowercased()
        if entry.headline.lowercased().contains(needle) { return true }
        if entry.rawLine.lowercased().contains(needle) { return true }
        if entry.sourceTag.lowercased().contains(needle) { return true }
        if entry.subsystem.rawValue.lowercased().contains(needle) { return true }
        if let ctx = entry.contextLabel, ctx.lowercased().contains(needle) { return true }
        return false
    }
}

// MARK: - Parser

public enum DiagnosticLogParser {
    public static func parse(rawLine: String, sequence: Int) -> DiagnosticLogEntry {
        let trimmedLine = rawLine.trimmingCharacters(in: .newlines)
        var working = trimmedLine.trimmingCharacters(in: .whitespaces)

        var timestamp: Date?
        var timeString: String?
        var fullTimestampString: String?
        var stream: DiagnosticLogEntry.StreamKind = .unknown
        var explicitLevel: DiagnosticLogEntry.Level?
        var explicitSubsystem: DiagnosticLogEntry.Subsystem?
        var contextLabel: String?

        // 1. Structured capture prefix:
        //    [2026-12-03 10:11:32.456] [stdout] ...
        //    [2026-12-03 10:11:32.456] [diag:error:sftp] [target:prod-01] ...
        if working.hasPrefix("["), let closeBracket = working.firstIndex(of: "]") {
            let bracketed = String(working[working.index(after: working.startIndex) ..< closeBracket])
            if let parsed = parseTimestampPrefix(bracketed) {
                timestamp = parsed.date
                timeString = parsed.timeString
                fullTimestampString = parsed.fullString
                working = String(working[working.index(after: closeBracket)...]).trimmingCharacters(in: .whitespaces)
            }
        }

        // Consume optional bracketed capture metadata tags ([stdout], [stderr], [diag:level:sub], [target:...]).
        while working.hasPrefix("["), let closeBracket = working.firstIndex(of: "]") {
            let token = String(working[working.index(after: working.startIndex) ..< closeBracket])
            let remainder = String(working[working.index(after: closeBracket)...]).trimmingCharacters(in: .whitespaces)

            if token == "stdout" {
                stream = .stdout
                working = remainder
            } else if token == "stderr" {
                stream = .stderr
                working = remainder
            } else if token == "app" {
                stream = .app
                working = remainder
            } else if token.hasPrefix("diag:") {
                let parts = token.split(separator: ":")
                if parts.count >= 2 {
                    explicitLevel = DiagnosticLogEntry.Level(rawValue: String(parts[1]))
                }
                if parts.count >= 3 {
                    explicitSubsystem = DiagnosticLogEntry.Subsystem(rawValue: String(parts[2]))
                }
                stream = .app
                working = remainder
            } else if token.hasPrefix("target:") {
                let target = String(token.dropFirst("target:".count)).trimmingCharacters(in: .whitespaces)
                if !target.isEmpty { contextLabel = target }
                working = remainder
            } else {
                break
            }
        }

        // 2. NSLog prefix (may also appear after tee-pipe [stderr]):
        //    2026-12-03 10:11:32.456789+0800 Tamio[1234:5678] message
        if let nsLog = parseNSLogPrefix(working) {
            if timestamp == nil { timestamp = nsLog.date }
            if timeString == nil { timeString = nsLog.timeString }
            if fullTimestampString == nil { fullTimestampString = nsLog.fullString }
            if stream == .unknown { stream = .stderr }
            working = nsLog.remainder
        } else if timestamp == nil, let iso = parseLeadingISOOrDate(working) {
            timestamp = iso.date
            timeString = iso.timeString
            fullTimestampString = iso.fullString
            working = iso.remainder
        }

        // 3. Unwrap Swift debugPrint outer quotes ("...") cleanly.
        working = unwrapDebugPrintQuotes(working)

        // 4. Classify level and subsystem from explicit tags or content.
        let level = explicitLevel ?? classifyLevel(working)
        let subsystem = explicitSubsystem ?? classifySubsystem(working)

        // 5. Extract readable context (host:port, SFTP machine, module prefix) and clean headline.
        let extracted = extractContextAndHeadline(from: working, existingContext: contextLabel, subsystem: subsystem)
        let finalHeadline = extracted.headline.isEmpty ? trimmedLine : extracted.headline

        return DiagnosticLogEntry(
            id: sequence,
            sequence: sequence,
            timestamp: timestamp,
            timeString: timeString,
            fullTimestampString: fullTimestampString,
            level: level,
            subsystem: subsystem,
            stream: stream,
            sourceTag: subsystem.tag,
            contextLabel: extracted.context,
            headline: finalHeadline,
            rawLine: trimmedLine,
            byteCount: trimmedLine.utf8.count
        )
    }

    public static func makeOSLogEntry(
        sequence: Int,
        date: Date,
        level: DiagnosticLogEntry.Level,
        osSubsystem: String,
        osCategory: String,
        message: String
    ) -> DiagnosticLogEntry {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let combinedForClassification = "\(osSubsystem) \(osCategory) \(trimmed)"
        let subsystem = classifySubsystem(combinedForClassification)
        let tag: String = {
            if !osCategory.isEmpty, osCategory.count <= 10, osCategory.lowercased() != "default" {
                return osCategory.uppercased()
            }
            return subsystem.tag
        }()
        let context: String? = {
            if !osSubsystem.isEmpty {
                return osSubsystem.replacingOccurrences(of: "sb.moe.tamio.", with: "")
            }
            if !osCategory.isEmpty { return osCategory }
            return nil
        }()
        let formatted = formatTimestamp(date)
        let rawLine = "[\(formatted.full)] [OSLog/\(osSubsystem.isEmpty ? "default" : osSubsystem)\(osCategory.isEmpty ? "" : ":\(osCategory)")] \(trimmed)"

        return DiagnosticLogEntry(
            id: sequence,
            sequence: sequence,
            timestamp: date,
            timeString: formatted.time,
            fullTimestampString: formatted.full,
            level: level,
            subsystem: subsystem,
            stream: .osLog,
            sourceTag: tag,
            contextLabel: context,
            headline: trimmed.isEmpty ? rawLine : trimmed,
            rawLine: rawLine,
            byteCount: rawLine.utf8.count
        )
    }

    // MARK: - Classification

    public static func classifyLevel(_ text: String) -> DiagnosticLogEntry.Level {
        let lower = text.lowercased()
        if lower.contains("[err")
            || lower.contains("error")
            || lower.contains("failed")
            || lower.contains("fatal")
            || lower.contains("crash")
            || lower.contains("exception")
            || lower.contains("unreadable")
            || lower.contains("broken payload")
            || lower.contains("denied")
            || lower.contains("refused")
            || lower.contains("malformed")
        {
            return .error
        }
        if lower.contains("warn")
            || lower.contains("timeout")
            || lower.contains("timed out")
            || lower.contains("retry")
            || lower.contains("falling back")
            || lower.contains("ephemeral")
            || lower.contains("unavailable")
            || lower.contains("vanished")
            || lower.contains("missing ")
            || lower.contains("garbage")
        {
            return .warning
        }
        if lower.hasPrefix("bench ")
            || lower.contains("dealloc")
            || lower.contains("calling dup2")
            || lower.contains("progress setting")
            || lower.contains("defer ")
            || lower.contains("[debug")
            || lower.contains("[trace")
            || lower.contains("verbose")
        {
            return .debug
        }
        return .info
    }

    public static func classifySubsystem(_ text: String) -> DiagnosticLogEntry.Subsystem {
        let lower = text.lowercased()
        if lower.contains("sftp") || lower.contains("filetransfer") || lower.contains("filebrowser") || lower.contains("transferqueue") {
            return .sftp
        }
        if lower.contains("cloudsync") || lower.contains("icloud") || lower.contains("ckrecord") || lower.contains("syncsession") || lower.contains("synctransport") {
            return .sync
        }
        if lower.contains("ghostty") || lower.contains("terminal") || lower.contains("channel open") || lower.contains("channel begin") || lower.contains("pty") {
            return .terminal
        }
        if lower.contains("mcp") || lower.contains("agentbridge") || lower.contains("agentsocket") || lower.contains("agentserver")
            || lower.contains("assistant") || lower.contains("openai") || lower.contains("anthropic") || lower.contains("copilot")
        {
            return .ai
        }
        if lower.contains("portforward") || lower.contains("port forward") || lower.contains("socks5") || lower.contains("tunnel") {
            return .portForward
        }
        if lower.contains("livestatus") || lower.contains("monitor") || lower.contains("graphicsinfo") || lower.contains("nvidia-smi") || lower.contains("telemetry") {
            return .monitor
        }
        if lower.contains("aes:") || lower.contains("keychain") || lower.contains("knownhosts") || lower.contains("host key")
            || lower.contains("encrypt") || lower.contains("decrypt") || lower.contains("crypt data") || lower.contains("master key")
        {
            return .security
        }
        if lower.contains("tamiostore") || lower.contains("rdgroup") || lower.contains("property list") {
            return .store
        }
        if lower.contains("sparkle") || lower.contains("updatecenter") || lower.contains("release") || lower.contains("appcast") {
            return .update
        }
        if lower.contains("ssh") || lower.contains("libssh") || lower.contains("nsremoteshell") || lower.contains("auth failed")
            || lower.contains("remote machine") || lower.contains("socket") || lower.contains("connect")
        {
            return .ssh
        }
        return .system
    }

    // MARK: - Helpers

    private static func unwrapDebugPrintQuotes(_ text: String) -> String {
        guard text.count >= 2, text.first == "\"", text.last == "\"" else { return text }
        let inner = String(text.dropFirst().dropLast())
        return inner.replacingOccurrences(of: "\\\"", with: "\"")
    }

    private static func extractContextAndHeadline(
        from text: String,
        existingContext: String?,
        subsystem: DiagnosticLogEntry.Subsystem
    ) -> (context: String?, headline: String) {
        var context = existingContext
        var headline = text

        // Strip common leading prefixes into cleaner context / subsystem representation.
        let knownPrefixes: [(prefix: String, context: String?)] = [
            ("<InterfaceError> ", "Interface"),
            ("<FileTransferError> ", "SFTP"),
            ("TamioStore: ", nil),
            ("CloudSync: ", nil),
            ("AES: ", "Keychain"),
            ("[GraphicsInfo] ", "GPU"),
        ]
        for item in knownPrefixes {
            if headline.hasPrefix(item.prefix) {
                let rest = String(headline.dropFirst(item.prefix.count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty {
                    headline = rest
                    if context == nil { context = item.context }
                }
                break
            }
        }

        // Extract `SFTP <machine> Error: <detail>`
        if context == nil, headline.hasPrefix("SFTP "), let range = headline.range(of: " Error: ") {
            let machine = String(headline[headline.index(headline.startIndex, offsetBy: 5) ..< range.lowerBound])
                .trimmingCharacters(in: .whitespaces)
            let detail = String(headline[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !machine.isEmpty { context = machine }
            if !detail.isEmpty { headline = detail }
        }

        // Extract `host:port` or `IPv4:port` token if context is still empty.
        if context == nil {
            context = firstHostPortToken(in: headline)
        }

        // Extract `for <name>` when descriptive (e.g. "sftp session for prod-01 is now connected").
        if context == nil, subsystem == .sftp || subsystem == .ssh, let range = headline.range(of: " for ") {
            let tail = headline[range.upperBound...]
            let candidate = tail.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }).first.map(String.init)
            if let candidate, candidate.count >= 2, candidate.count <= 40, candidate != "machine:" {
                context = candidate
            }
        }

        return (context, headline)
    }

    private static func firstHostPortToken(in text: String) -> String? {
        for rawToken in text.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == ")" || $0 == "," || $0 == "'" || $0 == "\"" }) {
            let token = String(rawToken)
            guard let colon = token.lastIndex(of: ":") else { continue }
            let host = token[..<colon]
            let portStr = token[token.index(after: colon)...]
            guard !host.isEmpty,
                  host.contains("."),
                  !host.contains("/"),
                  let port = Int(portStr),
                  (1 ... 65535).contains(port)
            else { continue }
            return token
        }
        return nil
    }

    private static func parseTimestampPrefix(_ raw: String) -> (date: Date?, timeString: String, fullString: String)? {
        // Matches `YYYY-MM-DD HH:MM:SS` or `YYYY-MM-DD HH:MM:SS.SSS`
        let chars = Array(raw)
        guard chars.count >= 19,
              chars[4] == "-", chars[7] == "-",
              chars[10] == " " || chars[10] == "T",
              chars[13] == ":", chars[16] == ":"
        else {
            return nil
        }
        let year = Int(String(chars[0 ... 3]))
        let month = Int(String(chars[5 ... 6]))
        let day = Int(String(chars[8 ... 9]))
        let hour = Int(String(chars[11 ... 12]))
        let minute = Int(String(chars[14 ... 15]))
        let second = Int(String(chars[17 ... 18]))
        guard let year, let month, let day, let hour, let minute, let second else { return nil }

        var nanosecond = 0
        var msPart = ""
        if chars.count >= 23, chars[19] == "." {
            let digits = String(chars[20 ... 22])
            if let ms = Int(digits) {
                nanosecond = ms * 1_000_000
                msPart = ".\(digits)"
            }
        }

        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        components.nanosecond = nanosecond
        let date = Calendar.current.date(from: components)

        let timeString = String(chars[11 ... 18])
        let fullString = "\(String(chars[0 ... 9])) \(timeString)\(msPart)"
        return (date, timeString, fullString)
    }

    private static func parseNSLogPrefix(_ line: String) -> (date: Date?, timeString: String, fullString: String, remainder: String)? {
        // Example: `2026-12-03 10:11:32.456789+0800 Tamio[12345:67890] message`
        guard line.count >= 25 else { return nil }
        let prefix19 = String(line.prefix(23))
        guard let ts = parseTimestampPrefix(prefix19) else { return nil }
        // Find `] ` after the timestamp (process[pid:tid] )
        guard let bracketRange = line.range(of: "] ") else { return nil }
        let headerPart = line[..<bracketRange.lowerBound]
        guard headerPart.contains("[") else { return nil }
        let remainder = String(line[bracketRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        return (ts.date, ts.timeString, ts.fullString, remainder)
    }

    private static func parseLeadingISOOrDate(_ line: String) -> (date: Date?, timeString: String, fullString: String, remainder: String)? {
        guard line.count >= 20 else { return nil }
        let probe = String(line.prefix(23))
        guard let ts = parseTimestampPrefix(probe) else { return nil }
        // Advance past fractional digits / timezone offset (`Z`, `+08:00`, `+0800`) and spaces.
        var idx = line.index(line.startIndex, offsetBy: 19)
        while idx < line.endIndex {
            let c = line[idx]
            if c == "." || c == "Z" || c == "+" || c == "-" || c == ":" || c.isNumber {
                idx = line.index(after: idx)
            } else {
                break
            }
        }
        let remainder = String(line[idx...]).trimmingCharacters(in: .whitespaces)
        guard !remainder.isEmpty else { return nil }
        return (ts.date, ts.timeString, ts.fullString, remainder)
    }

    public static func formatTimestamp(_ date: Date) -> (time: String, full: String) {
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        let y = comps.year ?? 1970
        let mo = comps.month ?? 1
        let d = comps.day ?? 1
        let h = comps.hour ?? 0
        let mi = comps.minute ?? 0
        let s = comps.second ?? 0
        let ms = (comps.nanosecond ?? 0) / 1_000_000
        let time = String(format: "%02d:%02d:%02d", h, mi, s)
        let full = String(format: "%04d-%02d-%02d %02d:%02d:%02d.%03d", y, mo, d, h, mi, s, ms)
        return (time, full)
    }
}

// MARK: - Shared ViewModel

@MainActor
public final class DiagnosticLogStore: ObservableObject {
    @Published public var source: DiagnosticLogSource = .current {
        didSet {
            if oldValue != source {
                reload(force: true)
            }
        }
    }

    @Published public var filter = DiagnosticLogFilter() {
        didSet { recomputeFiltered() }
    }

    @Published public var searchText = "" {
        didSet { recomputeFiltered() }
    }

    @Published public var newestFirst = true {
        didSet { recomputeFiltered() }
    }

    @Published public var liveFollow = true

    @Published public private(set) var snapshot: DiagnosticLogSnapshot = .empty
    @Published public private(set) var filteredEntries: [DiagnosticLogEntry] = []
    @Published public private(set) var isLoading = false

    private let capture: DiagnosticLogCapture
    private var refreshTask: Task<Void, Never>?
    private var reloadGeneration = 0
    private var lastLoadedFingerprint: String?

    public init(capture: DiagnosticLogCapture = .shared) {
        self.capture = capture
    }

    public var activeFileURL: URL? {
        capture.fileURL(for: source)
    }

    public var entries: [DiagnosticLogEntry] { snapshot.entries }
    public var fileSizeBytes: Int64 { snapshot.fileSizeBytes }
    public var errorCount: Int { snapshot.errorCount }
    public var warningCount: Int { snapshot.warningCount }
    public var hasPreviousLog: Bool { snapshot.hasPreviousLog }

    /// Counts per subsystem across the current snapshot, for filter menu badges.
    public var subsystemCounts: [DiagnosticLogEntry.Subsystem: Int] {
        var counts: [DiagnosticLogEntry.Subsystem: Int] = [:]
        for entry in snapshot.entries {
            counts[entry.subsystem, default: 0] += 1
        }
        return counts
    }

    public func start() {
        reload(force: true)
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.0))
                guard !Task.isCancelled, let self, liveFollow else { continue }
                reload(force: false)
            }
        }
    }

    public func stop() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    public func reload(force: Bool = false) {
        let targetSource = source
        if !force, targetSource != .osLog {
            let currentFingerprint = capture.fileFingerprint(for: targetSource)
            if currentFingerprint == lastLoadedFingerprint {
                return
            }
        }

        reloadGeneration += 1
        let generation = reloadGeneration
        if force, snapshot.entries.isEmpty {
            isLoading = true
        }

        let captureRef = capture
        Task { [weak self] in
            let nextSnapshot = await captureRef.loadSnapshot(from: targetSource)
            let fingerprint = captureRef.fileFingerprint(for: targetSource)
            guard let self, reloadGeneration == generation else { return }
            lastLoadedFingerprint = fingerprint
            snapshot = nextSnapshot
            isLoading = false
            recomputeFiltered()
        }
    }

    public func clearCurrentLog() {
        guard source == .current else { return }
        capture.clearCurrentLog()
        lastLoadedFingerprint = nil
        reload(force: true)
    }

    public func resetFilters() {
        filter.reset()
        searchText = ""
    }

    public func rawTextForExport() -> String {
        filteredEntries.map(\.rawLine).joined(separator: "\n")
    }

    private func recomputeFiltered() {
        let matched = snapshot.entries.filter { filter.matches($0, query: searchText) }
        filteredEntries = newestFirst ? Array(matched.reversed()) : matched
    }
}
