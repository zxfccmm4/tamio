//
//  AgentRunner.swift
//  TamioModule
//
//  Runs an agent's command on servers, several at a time, over Tamio's own
//  connections and credentials: the agent never sees them. Each server's
//  exit code is read from a marker the wrapped command prints last.
//

import Foundation
import NSRemoteShell

public struct AgentRunResult: Codable, Sendable {
    public var host: String
    public var hostID: String
    public var exitCode: Int?
    public var output: String
    /// The output was longer than the cap; its end is kept.
    public var truncated: Bool
    /// Why there is no exit code: could not connect, sign in, or timed out.
    public var error: String?
    public var seconds: Double
}

enum AgentRunner {
    static let outputCap = 1_000_000
    static let marker = "__TAMIO_EXIT__"

    /// `sh -c` with the command quoted; sudo -n never waits for a password.
    static func wrap(_ command: String, sudo: Bool) -> String {
        let quoted = "'" + command.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let run = sudo ? "sudo -n sh -c \(quoted)" : "sh -c \(quoted)"
        return "\(run) 2>&1; printf '\\n\(marker)%d\\n' $?"
    }

    /// Splits the marker off the output.
    static func parse(_ raw: String) -> (output: String, exitCode: Int?) {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        guard let range = text.range(of: marker, options: .backwards) else { return (text, nil) }
        let code = Int(text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines))
        var output = String(text[..<range.lowerBound])
        if output.hasSuffix("\n") { output.removeLast() }
        return (output, code)
    }

    @MainActor
    static func run(command: String, on machines: [RDMachine], sudo: Bool, timeout: Double, concurrency: Int) async -> [AgentRunResult] {
        let store = TamioStore.shared
        let jobs = machines.map { machine in
            (machine: machine, identity: store.associatedIdentity(for: machine), timeout: store.timeoutNumber)
        }
        let script = wrap(command, sudo: sudo)
        let limit = max(1, min(concurrency, 32))
        return await withTaskGroup(of: (Int, AgentRunResult).self) { group in
            var results = [AgentRunResult?](repeating: nil, count: jobs.count)
            var next = 0
            func start(_ index: Int) {
                let job = jobs[index]
                group.addTask {
                    await (index, runOne(script: script, machine: job.machine, identity: job.identity, connectTimeout: job.timeout, timeout: timeout))
                }
            }
            while next < min(limit, jobs.count) { start(next); next += 1 }
            for await (index, result) in group {
                results[index] = result
                if next < jobs.count { start(next); next += 1 }
            }
            return results.compactMap(\.self)
        }
    }

    /// Returns the tail of `string` bounded strictly by `maxBytes` UTF-8 bytes
    /// without splitting multi-byte scalars.
    static func utf8Tail(_ string: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        let utf8 = string.utf8
        guard utf8.count > maxBytes else { return string }
        var start = utf8.index(utf8.endIndex, offsetBy: -maxBytes)
        // Advance past any UTF-8 continuation bytes (10xxxxxx) to land on a valid
        // scalar boundary while staying <= maxBytes.
        while start < utf8.endIndex, (utf8[start] & 0xC0) == 0x80 {
            start = utf8.index(after: start)
        }
        return String(string[start...])
    }

    static func runOne(script: String, machine: RDMachine, identity: RDIdentity?, connectTimeout: NSNumber, timeout: Double) async -> AgentRunResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let started = Date()
                var result = AgentRunResult(host: machine.name, hostID: machine.id.uuidString, exitCode: nil, output: "", truncated: false, error: nil, seconds: 0)
                guard identity != nil || machine.signsInWithoutCredentials else {
                    result.error = "This server has no password or key in Tamio."
                    return continuation.resume(returning: result)
                }

                let deadline = started.addingTimeInterval(timeout)
                let lock = NSLock()

                func execute(on shell: NSRemoteShell) -> (raw: String, truncated: Bool) {
                    nonisolated(unsafe) var output = ""
                    nonisolated(unsafe) var truncated = false
                    shell.beginExecute(
                        withCommand: script,
                        withTimeout: NSNumber(value: max(1.0, deadline.timeIntervalSinceNow)),
                        withOnCreate: {},
                        withOutput: { chunk in
                            lock.lock()
                            output += chunk
                            if output.utf8.count > outputCap * 2 {
                                output = utf8Tail(output, maxBytes: outputCap)
                                truncated = true
                            }
                            lock.unlock()
                        },
                        withContinuationHandler: { Date() < deadline }
                    )
                    lock.lock()
                    let raw = output
                    let wasTruncated = truncated
                    lock.unlock()
                    return (raw, wasTruncated)
                }

                var shell: NSRemoteShell
                var reusedFromPool = false
                if let pooled = SSHConnectionPool.shared.checkout(for: machine, identity: identity, connectTimeout: connectTimeout) {
                    shell = pooled
                    reusedFromPool = true
                } else {
                    let fresh = NSRemoteShell.configured(for: machine, timeout: connectTimeout)
                    if let connectError = fresh.connectWithTransientRetry(for: machine, connectTimeout: connectTimeout) {
                        fresh.requestDisconnectAndWait()
                        fresh.destroyPermanently()
                        result.error = connectError
                        return continuation.resume(returning: result)
                    }
                    fresh.authenticate(for: machine, identity: identity)
                    guard fresh.isAuthenticated else {
                        let username = machine.loginUsername(with: identity)
                        result.error = ["Could not sign in as \(username).", machine.signsInWithoutCredentials ? fresh.getLastError() : nil]
                            .compactMap(\.self).joined(separator: " ")
                        fresh.requestDisconnectAndWait()
                        fresh.destroyPermanently()
                        return continuation.resume(returning: result)
                    }
                    shell = fresh
                }

                var execution = execute(on: shell)

                // If a pooled connection died silently over an idle NAT timeout right
                // before exec opened its channel, retry once with a fresh connection.
                if reusedFromPool, execution.raw.isEmpty, !shell.isConnected, Date() < deadline {
                    shell.requestDisconnectAndWait()
                    shell.destroyPermanently()
                    let fresh = NSRemoteShell.configured(for: machine, timeout: connectTimeout)
                    if let connectError = fresh.connectWithTransientRetry(for: machine, connectTimeout: connectTimeout) {
                        fresh.requestDisconnectAndWait()
                        fresh.destroyPermanently()
                        result.error = connectError
                        return continuation.resume(returning: result)
                    }
                    fresh.authenticate(for: machine, identity: identity)
                    guard fresh.isAuthenticated else {
                        let username = machine.loginUsername(with: identity)
                        result.error = ["Could not sign in as \(username).", machine.signsInWithoutCredentials ? fresh.getLastError() : nil]
                            .compactMap(\.self).joined(separator: " ")
                        fresh.requestDisconnectAndWait()
                        fresh.destroyPermanently()
                        return continuation.resume(returning: result)
                    }
                    shell = fresh
                    execution = execute(on: shell)
                }

                let parsed = parse(execution.raw)
                let canReuse = parsed.exitCode != nil && Date() < deadline && shell.isConnected && shell.isAuthenticated
                if canReuse {
                    SSHConnectionPool.shared.checkin(shell, for: machine, identity: identity)
                } else {
                    shell.requestDisconnectAndWait()
                    shell.destroyPermanently()
                }

                result.exitCode = parsed.exitCode
                let scrubbed = SecretRedactor.redactIfEnabled(parsed.output).text
                let exceedsCap = scrubbed.utf8.count > outputCap
                result.truncated = execution.truncated || exceedsCap
                result.output = exceedsCap ? utf8Tail(scrubbed, maxBytes: outputCap) : scrubbed
                if parsed.exitCode == nil {
                    result.error = Date() >= deadline ? String(localized: "Timed out after \(Int(timeout)) s.") : String(localized: "The command ended without an exit code.")
                }
                result.seconds = Date().timeIntervalSince(started)
                continuation.resume(returning: result)
            }
        }
    }
}
