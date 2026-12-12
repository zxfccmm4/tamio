//
//  TamioStore+Util.swift
//  Tamio
//
//  Created by Lakr Aream on 2022/3/1.
//

import Foundation
import NSRemoteShell

private let crypto: AES = .shared
private let storeQueue = DispatchQueue(label: "sb.moe.tamio.store")
/// Owned exclusively by `storeQueue`; binary plist is 3–5x faster and ~60%
/// smaller than XML while remaining 100% readable by `PropertyListDecoder`.
private let storeBinaryEncoder: PropertyListEncoder = {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    return encoder
}()

/// How long a change may wait before it is stored: monitoring touches the
/// machine group every few seconds per machine, and each touch used to be
/// a full encode + encrypt + write of the whole group.
private let storeWriteDebounce: TimeInterval = 1.5

/// Coalesces encrypted writes per key. The in-memory value changes at
/// once; only storing is deferred. Main thread only, like the store
/// itself: callers reach it through the store's main-thread write path.
private final class DeferredStoreWrites: @unchecked Sendable {
    static let shared = DeferredStoreWrites()

    private var pending: [TamioStore.UserDefaultKey: (item: DispatchWorkItem, write: @Sendable () -> Void)] = [:]
    private var order: [TamioStore.UserDefaultKey] = []

    func schedule(_ key: TamioStore.UserDefaultKey, write: @escaping @Sendable () -> Void) {
        pending[key]?.item.cancel()
        if let existing = order.firstIndex(of: key) {
            order.remove(at: existing)
        }
        order.append(key)
        let item = DispatchWorkItem { [weak self] in
            self?.pending[key] = nil
            if let idx = self?.order.firstIndex(of: key) {
                self?.order.remove(at: idx)
            }
            storeQueue.async(execute: write)
        }
        pending[key] = (item, write)
        DispatchQueue.main.asyncAfter(deadline: .now() + storeWriteDebounce, execute: item)
    }

    func cancel(_ key: TamioStore.UserDefaultKey) {
        pending[key]?.item.cancel()
        pending[key] = nil
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        }
    }

    /// Stores everything still waiting, in FIFO order. Pass `wait: false` on
    /// app resign-active to avoid blocking `@MainActor`, or `wait: true` on
    /// termination / tests so the bytes are on disk before returning.
    func flush(wait: Bool = true) {
        let keys = order
        let entries = pending
        order.removeAll()
        pending.removeAll()
        for key in keys {
            guard let entry = entries[key] else { continue }
            entry.item.cancel()
            if wait {
                // Serial and first-in-first-out: a write of the same key that
                // already fired runs first, this newer value lands after it.
                storeQueue.sync(execute: entry.write)
            } else {
                storeQueue.async(execute: entry.write)
            }
        }
    }
}

public extension TamioStore {
    enum UserDefaultKey: String, Sendable {
        case identityGroupEncrypted
        case machineGroupEncrypted
        case snippetGroupEncrypted
        case recentRecordEncrypted
        case portForwardEncrypted
        case machineRedacted
        case licenseAgreed
        case openInterfaceAutomatically
        case syncPassphrase
        case syncState
    }

    /// Nil means one of two things: nothing was ever stored, or what was
    /// stored cannot be read. The second case keeps the original bytes
    /// under a ".corrupt" key once, so a later write does not destroy the
    /// only copy.
    func readEncryptedDefault<T: Codable>(from key: UserDefaultKey, _: T) -> T? {
        guard let encryptedData = UserDefaults
            .standard
            .value(forKey: key.rawValue) as? Data
        else {
            return nil
        }
        guard let decrypted = crypto.decrypt(data: encryptedData) else {
            backupCorrupt(encryptedData, for: key, reason: "decryption failed")
            return nil
        }
        let decoder = PropertyListDecoder()
        guard let objects = try? decoder.decode(T.self, from: decrypted) else {
            backupCorrupt(encryptedData, for: key, reason: "decoding failed")
            return nil
        }
        return objects
    }

    private func backupCorrupt(_ blob: Data, for key: UserDefaultKey, reason: String) {
        let backupKey = key.rawValue + ".corrupt"
        debugPrint("TamioStore: \(key.rawValue) is unreadable (\(reason)); the original bytes are kept under \(backupKey)")
        guard UserDefaults.standard.object(forKey: backupKey) == nil else { return }
        UserDefaults.standard.set(blob, forKey: backupKey)
    }

    func storeDefault(to key: UserDefaultKey, with data: Any) {
        storeWritePrecondition()
        UserDefaults
            .standard
            .set(data, forKey: key.rawValue)
    }

    /// Whether changes are being saved. False when the master key could not be
    /// read: the data on disk is left as it is until the key is available again.
    static var savesChanges: Bool { !crypto.isEphemeral }

    /// Writes of what the store keeps land on the main thread: the debounce
    /// table is main-thread state, and CloudSync's generation counting and
    /// Combine's synchronous delivery assume a change is published there.
    /// DEBUG builds crash on a violation instead of hiding it behind the
    /// main-queue hop.
    private func storeWritePrecondition() {
        #if DEBUG
            dispatchPrecondition(condition: .onQueue(.main))
        #endif
    }

    func storeEncryptedDefault(to key: UserDefaultKey, with data: some Codable & Sendable) {
        guard !crypto.isEphemeral else { return }
        storeWritePrecondition()
        onMainThread {
            DeferredStoreWrites.shared.schedule(key) {
                guard let encoded = try? storeBinaryEncoder.encode(data),
                      let encrypt = crypto.encrypt(data: encoded)
                else {
                    debugPrint("TamioStore: failed to encode or encrypt \(key.rawValue); the change is not stored")
                    return
                }
                UserDefaults
                    .standard
                    .set(encrypt, forKey: key.rawValue)
            }
        }
    }

    /// Stores everything the debounce is still holding. Pass `wait: false` when
    /// resigning active to avoid blocking the UI thread, or `wait: true` on
    /// termination.
    func flushPendingWrites(wait: Bool = true) {
        storeWritePrecondition()
        onMainThread {
            DeferredStoreWrites.shared.flush(wait: wait)
        }
    }

    /// Removes a stored value, after any write of it that is still queued.
    func removeDefault(_ key: UserDefaultKey) {
        storeWritePrecondition()
        onMainThread {
            DeferredStoreWrites.shared.cancel(key)
            storeQueue.async {
                UserDefaults.standard.removeObject(forKey: key.rawValue)
            }
        }
    }

    func findSimilarMachine(
        withAddr: String,
        withPort: String,
        withUsername: String?
    ) -> RDMachine.ID? {
        guard withAddr.count > 0, withPort.count > 0 else {
            return nil
        }
        for machine in machineGroup.machines {
            if machine.remoteAddress == withAddr,
               machine.remotePort == withPort
            {
                if let withUsername {
                    let identity = machine.associatedIdentity
                        .flatMap(UUID.init(uuidString:))
                        .map { identityGroup[$0] }
                    if machine.loginUsername(with: identity) == withUsername {
                        return machine.id
                    } else {
                        continue
                    }
                } else {
                    return machine.id
                }
            }
        }
        return nil
    }
}

public extension TamioStore {
    /// False when the data or the key could not be read; nothing was
    /// changed then.
    @discardableResult
    static func overrideImport(from data: Data, key: String) -> Bool {
        guard let plist = try? PropertyListSerialization.propertyList(
            from: data,
            format: nil
        ) else {
            debugPrint("TamioStore: unable to serialize property list")
            return false
        }
        guard let dic = plist as? [String: Any] else {
            debugPrint("TamioStore: unexpected format")
            return false
        }
        guard let aes = AES(key: key, iv: key) else {
            debugPrint("TamioStore: failed to load crypto engine")
            return false
        }

        let decoder = PropertyListDecoder()
        func readEncrypted<T: Codable>(from data: Data, _: T) -> T? {
            if let decrypted = aes.decrypt(data: data),
               let objects = try? decoder.decode(T.self, from: decrypted)
            {
                return objects
            }
            return nil
        }
        guard let identityGroupEncrypted = dic[UserDefaultKey.identityGroupEncrypted.rawValue] as? Data,
              let machineGroupEncrypted = dic[UserDefaultKey.machineGroupEncrypted.rawValue] as? Data,
              let snippetGroupEncrypted = dic[UserDefaultKey.snippetGroupEncrypted.rawValue] as? Data,
              let portForwardEncrypted = dic[UserDefaultKey.portForwardEncrypted.rawValue] as? Data,
              let ig = readEncrypted(from: identityGroupEncrypted, TamioStore.shared.identityGroup.self),
              let mg = readEncrypted(from: machineGroupEncrypted, TamioStore.shared.machineGroup.self),
              let sg = readEncrypted(from: snippetGroupEncrypted, TamioStore.shared.snippetGroup.self),
              let pg = readEncrypted(from: portForwardEncrypted, TamioStore.shared.portForwardGroup.self)
        else {
            debugPrint("TamioStore: broken payload")
            return false
        }
        onMainThread {
            // Assigning fires each didSet, which stores the value; the
            // extra writes this used to do stored the same bytes twice.
            TamioStore.shared.identityGroup = ig
            TamioStore.shared.machineGroup = mg
            TamioStore.shared.snippetGroup = sg
            TamioStore.shared.portForwardGroup = pg
        }
        return true
    }
}
