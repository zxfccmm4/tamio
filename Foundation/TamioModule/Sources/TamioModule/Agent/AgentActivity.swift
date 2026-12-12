//
//  AgentActivity.swift
//  TamioModule
//
//  What agents did, server by server: every change and run through the MCP
//  server, and what agents report doing over their own SSH connections
//  (log_activity). Kept so the next agent, on this Mac or another, can read
//  what the last one did (get_activity). Entries sync with iCloud like the
//  servers they belong to; they never hold a secret.
//
//  An agent names the task a step serves ("Install nginx"), and every step
//  toward it goes in one entry: its apt update, its repository, its install.
//  The entry reads as what was done, with the steps under it.
//

import Foundation

public struct AgentActivity: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var date = Date()
    /// The Mac it happened on.
    public var device: String
    /// The MCP client ("claude-code", "codex"…).
    public var client: String
    /// The tool, or "report" for what an agent says it did itself.
    public var tool: String
    /// The servers it concerns, by id, and their names at the time.
    public var hosts: [String]
    public var hostNames: [String]
    /// One line: "Ran apt-get upgrade", "Added server prod-web-01".
    public var summary: String
    /// The command, what changed, or the agent's account.
    public var detail: String
    /// "ok", "declined", an error, or "exit 0 on 3, exit 1 on 1".
    public var outcome: String
    /// Per server, for runs: exit code and the output's last lines.
    public var results: [Result]
    /// The goal the steps served, when the agent named one; then `summary`
    /// is the task and `steps` hold what was done toward it.
    public var task: String?
    public var steps: [Step]?
    /// When the last step was added; a newer copy of the entry replaces an
    /// older one in sync.
    public var updated: Date?

    public struct Result: Codable, Equatable, Sendable {
        public var host: String
        public var exitCode: Int?
        public var tail: String
    }

    /// One action toward a task, as it would be an entry of its own.
    public struct Step: Codable, Equatable, Sendable {
        public var date: Date
        public var tool: String
        public var summary: String
        public var detail: String
        public var outcome: String
        public var results: [Result]
    }

    public var lastChange: Date { updated ?? date }

    /// The entry as a step of a task.
    var asStep: Step {
        Step(date: date, tool: tool, summary: summary, detail: detail, outcome: outcome, results: results)
    }

    /// One line per step: the command for a run, else what was done.
    public static func line(_ step: Step) -> String {
        (step.tool.hasPrefix("run_") || step.tool == "start_command") && !step.detail.isEmpty
            ? step.detail.split(separator: "\n").map { "$ " + $0 }.joined(separator: "\n")
            : step.summary
    }
}

@MainActor
public final class AgentActivityLog: ObservableObject {
    public static let limit = 5000

    @Published public private(set) var entries: [AgentActivity] = []

    /// Called with each new entry; iCloud sync sends it on.
    public var onRecord: ((AgentActivity) -> Void)?

    private let file: URL?
    private let writer = ActivityFileWriter()
    private var entriesByHostCache: [String: [AgentActivity]]?
    private var loadGeneration: UInt64 = 0
    private var loadTask: Task<Void, Never>?

    public init(file: URL? = AgentActivityLog.defaultFile) {
        self.file = file
        guard let file else { return }
        let generation = loadGeneration
        loadTask = Task.detached(priority: .utility) { [weak self] in
            guard let data = try? Data(contentsOf: file),
                  let read = try? JSONDecoder.activity.decode([AgentActivity].self, from: data)
            else { return }
            await MainActor.run {
                guard let self, self.loadGeneration == generation else { return }
                self.applyLoadedEntries(read)
            }
        }
    }

    /// Waits for the initial background disk load to finish, if still in flight.
    public func ensureLoaded() async {
        await loadTask?.value
    }

    private func applyLoadedEntries(_ loaded: [AgentActivity]) {
        guard !loaded.isEmpty else { return }
        if entries.isEmpty {
            var sorted = loaded
            sorted.sort { $0.date < $1.date }
            if sorted.count > Self.limit {
                sorted.removeFirst(sorted.count - Self.limit)
            }
            entries = sorted
            entriesByHostCache = nil
            return
        }
        var byID: [UUID: AgentActivity] = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
        for current in entries {
            if let existing = byID[current.id] {
                if current.lastChange >= existing.lastChange {
                    byID[current.id] = current
                }
            } else {
                byID[current.id] = current
            }
        }
        var merged = Array(byID.values)
        merged.sort { $0.date < $1.date }
        if merged.count > Self.limit {
            merged.removeFirst(merged.count - Self.limit)
        }
        entries = merged
        entriesByHostCache = nil
        save()
    }

    public static var defaultFile: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let folder = support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "sb.moe.tamio", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("agent-activity.json")
    }

    public static var deviceName: String {
        #if DEBUG
            // Screenshots and tests name the Mac themselves.
            if let name = ProcessInfo.processInfo.environment["TAMIO_DEVICE_NAME"] { return name }
        #endif
        let name = ProcessInfo.processInfo.hostName
        return name.hasSuffix(".local") ? String(name.dropLast(6)) : name
    }

    /// A task's steps go in one entry while they keep coming: no more than
    /// this apart, from the same agent on the same Mac.
    public static let taskGap: TimeInterval = 3 * 3600
    public static let stepLimit = 100

    public func add(_ entry: AgentActivity, task: String? = nil) {
        let task = task?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !task.isEmpty else {
            insert(entry)
            onRecord?(entry)
            return
        }
        if let index = entries.lastIndex(where: {
            $0.task?.caseInsensitiveCompare(task) == .orderedSame && $0.client == entry.client
                && $0.device == entry.device && entry.date.timeIntervalSince($0.lastChange) < Self.taskGap
        }) {
            var grouped = entries[index]
            grouped.steps = Array(((grouped.steps ?? []) + [entry.asStep]).suffix(Self.stepLimit))
            Self.fill(&grouped, adding: entry)
            entries[index] = grouped
            entriesByHostCache = nil
            save()
            onRecord?(grouped)
            return
        }
        var grouped = entry
        grouped.task = task
        grouped.steps = [entry.asStep]
        grouped.hosts = []
        grouped.hostNames = []
        Self.fill(&grouped, adding: entry)
        insert(grouped)
        onRecord?(grouped)
    }

    /// The task's entry after a step: its servers, all its commands, and how
    /// the last step went.
    private static func fill(_ grouped: inout AgentActivity, adding step: AgentActivity) {
        for (id, name) in zip(step.hosts, step.hostNames) where !grouped.hosts.contains(id) {
            grouped.hosts.append(id)
            grouped.hostNames.append(name)
        }
        let steps = grouped.steps ?? []
        grouped.summary = grouped.task ?? step.summary
        grouped.detail = steps.map(AgentActivity.line).joined(separator: "\n")
        let count = steps.count
        grouped.outcome = count == 1 ? step.outcome : "\(count) steps · last: \(step.outcome)"
        grouped.results = step.results
        grouped.updated = step.date
    }

    /// An entry from another device, or a newer copy of one; not sent on
    /// again.
    public func merge(_ entry: AgentActivity) {
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            guard entry.lastChange > entries[index].lastChange else { return }
            entries[index] = entry
            entriesByHostCache = nil
            save()
            return
        }
        insert(entry)
    }

    private func insert(_ entry: AgentActivity) {
        if let last = entries.last, entry.date >= last.date {
            entries.append(entry)
        } else {
            // Binary search preserves ascending `date` order in O(log N) comparisons.
            var low = 0
            var high = entries.count
            while low < high {
                let mid = (low + high) >> 1
                if entries[mid].date <= entry.date {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            entries.insert(entry, at: low)
        }
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        entriesByHostCache = nil
        save()
    }

    public func entries(for machine: RDMachine.ID) -> [AgentActivity] {
        if entriesByHostCache == nil {
            var index: [String: [AgentActivity]] = [:]
            for entry in entries {
                for hostID in entry.hosts {
                    index[hostID, default: []].append(entry)
                }
            }
            entriesByHostCache = index
        }
        return entriesByHostCache?[machine.uuidString] ?? []
    }

    /// When this device's log was last cleared: sync brings back nothing
    /// from before then.
    public var clearedAt: Date? {
        UserDefaults.standard.object(forKey: Self.clearedKey) as? Date
    }

    private static let clearedKey = "sb.moe.tamio.agentActivity.clearedAt"

    public func clear() {
        loadGeneration &+= 1
        entries = []
        entriesByHostCache = nil
        UserDefaults.standard.set(Date(), forKey: Self.clearedKey)
        save()
    }

    private func save() {
        guard let file else { return }
        writer.enqueue(entries: entries, to: file)
    }
}

/// Coalesces and writes `agent-activity.json` off `@MainActor` so recording tool
/// calls never stalls the UI with large JSON encoding or atomic disk flushes.
private final class ActivityFileWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "sb.moe.tamio.agentActivity.io", qos: .utility)
    private let lock = NSLock()
    private var pending: (url: URL, entries: [AgentActivity])?
    private var scheduled = false

    func enqueue(entries: [AgentActivity], to url: URL) {
        lock.lock()
        pending = (url, entries)
        let shouldSchedule = !scheduled
        scheduled = true
        lock.unlock()

        guard shouldSchedule else { return }
        queue.async { [weak self] in
            guard let self else { return }
            while true {
                lock.lock()
                let next = pending
                pending = nil
                if next == nil {
                    scheduled = false
                    lock.unlock()
                    return
                }
                lock.unlock()
                if let next, let data = try? JSONEncoder.activity.encode(next.entries) {
                    try? data.write(to: next.url, options: .atomic)
                }
            }
        }
    }
}

extension JSONEncoder {
    static var activity: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var activity: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
