//
//  SSHConnectionPool.swift
//  TamioModule
//
//  Short-lived pool of authenticated SSH connections for bursty non-interactive
//  work (MCP / AI tool runs). Avoids paying a full TCP + SSH + auth handshake
//  on every consecutive command against the same host while invalidating keys
//  whenever host, jump chain, or credential settings change.
//

import CryptoKit
import Foundation
import NSRemoteShell

public final class SSHConnectionPool: @unchecked Sendable {
    public static let shared = SSHConnectionPool()

    /// Hash key identifying a unique (host, jump chain, auth material) tuple
    /// without retaining raw passwords or private keys in memory.
    public struct PoolKey: Hashable, Sendable {
        public let machineID: RDMachine.ID
        public let fingerprint: String

        public init(
            machine: RDMachine,
            identity: RDIdentity?,
            resolveJumpChain: ((RDMachine) -> [(RDMachine, RDIdentity?)])? = nil
        ) {
            machineID = machine.id
            var hasher = SHA256()
            func feed(_ text: String) {
                hasher.update(data: Data(text.utf8))
                hasher.update(data: Data([0]))
            }
            feed(machine.id.uuidString)
            feed(machine.remoteAddress)
            feed(machine.remotePort)
            feed(machine.proxyCommand)
            feed(machine.signsInWithoutCredentials ? "auth:none" : "auth:cred")
            feed(machine.loginUsername(with: identity))
            feed(machine.jumpHostIDs.map(\.uuidString).joined(separator: ","))
            if let identity {
                feed(identity.id.uuidString)
                feed(identity.username)
                feed(identity.password)
                feed(identity.privateKey)
                feed(identity.publicKey)
                feed(identity.usesAgent ? "agent:1" : "agent:0")
                feed(identity.agentSocket ?? "")
            } else {
                feed("no-identity")
            }
            if !machine.jumpHostIDs.isEmpty {
                let hops: [(RDMachine, RDIdentity?)]
                if let resolveJumpChain {
                    hops = resolveJumpChain(machine)
                } else {
                    let chain = (try? machine.resolvedJumpChain { id in
                        let candidate = TamioStore.shared.workerMachine(for: id)
                        return candidate.isNotPlaceholder() ? candidate : nil
                    }) ?? []
                    hops = chain.map { ($0, TamioStore.shared.workerAssociatedIdentity(for: $0)) }
                }
                for (hop, hopIdentity) in hops {
                    feed("hop:\(hop.id.uuidString)")
                    feed(hop.remoteAddress)
                    feed(hop.remotePort)
                    feed(hop.proxyCommand)
                    feed(hop.signsInWithoutCredentials ? "auth:none" : "auth:cred")
                    feed(hop.loginUsername(with: hopIdentity))
                    if let hopIdentity {
                        feed(hopIdentity.id.uuidString)
                        feed(hopIdentity.password)
                        feed(hopIdentity.privateKey)
                        feed(hopIdentity.publicKey)
                        feed(hopIdentity.usesAgent ? "agent:1" : "agent:0")
                        feed(hopIdentity.agentSocket ?? "")
                    }
                }
            }
            let digest = hasher.finalize()
            fingerprint = digest.map { String(format: "%02x", $0) }.joined()
        }
    }

    private struct Entry {
        let key: PoolKey
        nonisolated(unsafe) let shell: NSRemoteShell
        let lastUsed: Date
    }

    private let maxIdleCount: Int
    private let idleTTL: TimeInterval
    private let lock = NSLock()
    private let cleanupQueue = DispatchQueue(label: "sb.moe.tamio.sshpool.cleanup", qos: .utility)
    private var entries: [Entry] = []
    private var sweepTimer: DispatchSourceTimer?

    public init(maxIdleCount: Int = 8, idleTTL: TimeInterval = 60) {
        self.maxIdleCount = max(1, maxIdleCount)
        self.idleTTL = max(1, idleTTL)
    }

    /// Number of currently idle pooled connections (useful for diagnostics and tests).
    public var idleCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    /// Returns a warm, authenticated shell for `machine` and `identity` if one
    /// is available and still passes a non-blocking socket liveness check.
    public func checkout(
        for machine: RDMachine,
        identity: RDIdentity?,
        connectTimeout: NSNumber? = nil
    ) -> NSRemoteShell? {
        let key = PoolKey(machine: machine, identity: identity)
        return checkout(forKey: key, connectTimeout: connectTimeout)
    }

    func checkout(forKey key: PoolKey, connectTimeout: NSNumber? = nil) -> NSRemoteShell? {
        let now = Date()
        var candidates: [NSRemoteShell] = []
        var stale: [NSRemoteShell] = []

        lock.lock()
        var remaining: [Entry] = []
        remaining.reserveCapacity(entries.count)
        for entry in entries {
            if now.timeIntervalSince(entry.lastUsed) >= idleTTL {
                stale.append(entry.shell)
            } else if entry.key == key {
                candidates.append(entry.shell)
            } else {
                remaining.append(entry)
            }
        }
        // Keep other entries; put back any extra matching candidates except the newest (LIFO).
        var chosen: NSRemoteShell?
        while let candidate = candidates.popLast() {
            if chosen == nil {
                chosen = candidate
            } else {
                remaining.append(Entry(key: key, shell: candidate, lastUsed: now))
            }
        }
        entries = remaining
        if entries.isEmpty {
            stopSweepTimerLocked()
        }
        lock.unlock()

        if !stale.isEmpty {
            teardown(stale)
        }

        // Verify socket liveness outside the lock; if dead, try another candidate if present.
        while let shell = chosen {
            if shell.isConnected, shell.isAuthenticated, shell.checkConnectionAlive() {
                if let connectTimeout {
                    shell.setupConnectionTimeout(connectTimeout)
                }
                return shell
            }
            teardown([shell])
            chosen = popNewestMatching(key: key, now: Date())
        }
        return nil
    }

    /// Returns an authenticated shell to the pool for reuse, or destroys it
    /// asynchronously if it is no longer healthy.
    public func checkin(_ shell: NSRemoteShell, for machine: RDMachine, identity: RDIdentity?) {
        let key = PoolKey(machine: machine, identity: identity)
        checkin(shell, forKey: key)
    }

    func checkin(_ shell: NSRemoteShell, forKey key: PoolKey) {
        guard shell.isConnected, shell.isAuthenticated, shell.checkConnectionAlive() else {
            teardown([shell])
            return
        }

        let now = Date()
        var evicted: [NSRemoteShell] = []
        lock.lock()
        // Drop expired entries first.
        entries.removeAll { entry in
            if now.timeIntervalSince(entry.lastUsed) >= idleTTL {
                evicted.append(entry.shell)
                return true
            }
            return false
        }
        entries.append(Entry(key: key, shell: shell, lastUsed: now))
        while entries.count > maxIdleCount {
            evicted.append(entries.removeFirst().shell)
        }
        startSweepTimerIfNeededLocked()
        lock.unlock()

        if !evicted.isEmpty {
            teardown(evicted)
        }
    }

    /// Evicts and closes all pooled connections belonging to `machineID`.
    public func evict(for machineID: RDMachine.ID) {
        var removed: [NSRemoteShell] = []
        lock.lock()
        entries.removeAll { entry in
            if entry.key.machineID == machineID {
                removed.append(entry.shell)
                return true
            }
            return false
        }
        if entries.isEmpty {
            stopSweepTimerLocked()
        }
        lock.unlock()
        if !removed.isEmpty {
            teardown(removed)
        }
    }

    /// Evicts and closes every pooled connection (e.g., on app termination or host-key reset).
    public func evictAll() {
        lock.lock()
        let removed = entries.map(\.shell)
        entries.removeAll()
        stopSweepTimerLocked()
        lock.unlock()
        if !removed.isEmpty {
            teardown(removed)
        }
    }

    private func popNewestMatching(key: PoolKey, now: Date) -> NSRemoteShell? {
        var stale: [NSRemoteShell] = []
        var found: NSRemoteShell?
        lock.lock()
        for idx in stride(from: entries.count - 1, through: 0, by: -1) {
            if now.timeIntervalSince(entries[idx].lastUsed) >= idleTTL {
                stale.append(entries.remove(at: idx).shell)
            } else if found == nil, entries[idx].key == key {
                found = entries.remove(at: idx).shell
            }
        }
        if entries.isEmpty {
            stopSweepTimerLocked()
        }
        lock.unlock()
        if !stale.isEmpty {
            teardown(stale)
        }
        return found
    }

    private func startSweepTimerIfNeededLocked() {
        guard sweepTimer == nil else { return }
        let interval = max(1.0, min(idleTTL / 2.0, 30.0))
        let timer = DispatchSource.makeTimerSource(queue: cleanupQueue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(min(5, Int(interval))))
        timer.setEventHandler { [weak self] in
            self?.sweepExpired()
        }
        timer.resume()
        sweepTimer = timer
    }

    private func stopSweepTimerLocked() {
        sweepTimer?.cancel()
        sweepTimer = nil
    }

    private func sweepExpired() {
        let now = Date()
        var expired: [NSRemoteShell] = []
        lock.lock()
        entries.removeAll { entry in
            if now.timeIntervalSince(entry.lastUsed) >= idleTTL {
                expired.append(entry.shell)
                return true
            }
            return false
        }
        if entries.isEmpty {
            stopSweepTimerLocked()
        }
        lock.unlock()
        if !expired.isEmpty {
            teardown(expired)
        }
    }

    private func teardown(_ shells: [NSRemoteShell]) {
        guard !shells.isEmpty else { return }
        nonisolated(unsafe) let toClose = shells
        cleanupQueue.async {
            for shell in toClose {
                shell.requestDisconnectAndWait()
                shell.destroyPermanently()
            }
        }
    }
}
