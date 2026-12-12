//
//  TamioStore.swift
//  Tamio
//
//  Created by Lakr Aream on 2022/2/8.
//

import Combine
import Foundation
import NSRemoteShell
import os
import PropertyWrapper
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// @unchecked Sendable: what the store keeps is written on the main
/// thread only (enforced in `storeEncryptedDefault`), and what a worker
/// queue may read is mirrored into `workerState` under its lock.
public class TamioStore: ObservableObject, @unchecked Sendable {
    public init() {
        defer {
            debugPrint("TamioStore init completed")
        }

        // Before any connection: every one is checked against the saved host keys.
        KnownHosts.install()

        // bool(forKey:) also reads "YES"/"1" from the argument domain
        // (`-licenseAgreed YES`), and is false when the key is missing.
        licenseAgreed = UserDefaults.standard.bool(forKey: UserDefaultKey.licenseAgreed.rawValue)
        storeRecent = UDStoreRecent
        saveTemporarySession = UDSaveTemporarySession
        timeout = UDTimeout
        reducedViewEffects = UDReducedViewEffects
        disableConformation = UDDisableConformation
        monitorInterval = UDMonitorInterval
        terminalFontSize = UDTerminalFontSize
        showServerNotes = UDShowServerNotes
        showRenewalReminder = UDShowRenewalReminder
        if timeout <= 0 { timeout = 5 }

        if let read = readEncryptedDefault(
            from: .identityGroupEncrypted,
            identityGroup.self
        ) {
            identityGroup = read
        }
        if let read = readEncryptedDefault(
            from: .machineGroupEncrypted,
            machineGroup.self
        ) {
            machineGroup = read
        }
        if let read = readEncryptedDefault(
            from: .machineRedacted,
            machineRedacted.self
        ) {
            machineRedacted = read
        }
        if let read = readEncryptedDefault(
            from: .snippetGroupEncrypted,
            snippetGroup.self
        ) {
            snippetGroup = read
        }
        if let read = readEncryptedDefault(
            from: .recentRecordEncrypted,
            recentRecord.self
        ) {
            recentRecord = read
        }
        if let read = readEncryptedDefault(
            from: .openInterfaceAutomatically,
            openInterfaceAutomatically.self
        ) {
            openInterfaceAutomatically = read
        }
        if let read = readEncryptedDefault(
            from: .portForwardEncrypted,
            portForwardGroup.self
        ) {
            portForwardGroup = read
        }

        // Property observers do not run during init; seed the worker
        // snapshot with what was just loaded.
        workerState.withLock {
            $0.updateMachines(machineGroup.machines)
            $0.updateIdentities(identityGroup.identities)
            $0.timeout = timeout
            $0.monitorInterval = monitorInterval
            $0.terminalFontSize = terminalFontSize
        }

        // Storing is debounced; leaving the foreground flushes asynchronously
        // without blocking UI animations, while termination flushes synchronously.
        #if canImport(UIKit)
            observers.append(NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.flushPendingWrites(wait: false)
            })
            observers.append(NotificationCenter.default.addObserver(
                forName: UIApplication.willTerminateNotification, object: nil, queue: .main
            ) { [weak self] _ in
                SSHConnectionPool.shared.evictAll()
                self?.flushPendingWrites(wait: true)
            })
        #elseif canImport(AppKit)
            observers.append(NotificationCenter.default.addObserver(
                forName: NSApplication.willResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.flushPendingWrites(wait: false)
            })
            observers.append(NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { [weak self] _ in
                SSHConnectionPool.shared.evictAll()
                self?.flushPendingWrites(wait: true)
            })
        #endif
    }

    private var observers: [NSObjectProtocol] = []

    /// What worker queues read instead of the main-thread properties, kept
    /// in step by the property observers below. See TamioStore+Worker.
    let workerState = OSAllocatedUnfairLock(initialState: WorkerState())

    /// First touched on the main thread at launch.
    public static let shared = TamioStore()

    @Published public var licenseAgreed: Bool = false {
        didSet {
            storeDefault(to: .licenseAgreed, with: licenseAgreed)
        }
    }

    @Published public var globalProgressInPresent: Bool = false
    public var globalProgressCount: Int = 0 {
        didSet {
            let active = globalProgressCount != 0
            if globalProgressInPresent != active {
                globalProgressInPresent = active
            }
        }
    }

    @UserDefaultsWrapper(key: "sb.moe.tamio.timeout", defaultValue: 5)
    private var UDTimeout: Int
    @Published public var timeout: Int = 0 {
        didSet {
            UDTimeout = timeout
            workerState.withLock { $0.timeout = timeout }
        }
    }

    @UserDefaultsWrapper(key: "sb.moe.tamio.monitorInterval", defaultValue: 3)
    private var UDMonitorInterval: Int
    @Published public var monitorInterval: Int = 0 {
        didSet {
            UDMonitorInterval = monitorInterval
            workerState.withLock { $0.monitorInterval = monitorInterval }
        }
    }

    /// Main thread; worker queues read `workerTimeoutNumber`.
    public var timeoutNumber: NSNumber {
        NSNumber(value: timeout)
    }

    @Published public var openInterfaceAutomatically: Bool = true {
        didSet {
            guard openInterfaceAutomatically != oldValue else { return }
            storeEncryptedDefault(
                to: .openInterfaceAutomatically,
                with: openInterfaceAutomatically
            )
        }
    }

    @Published public var identityGroup: RDIdentityGroup = .init() {
        didSet {
            guard identityGroup != oldValue else { return }
            workerState.withLock { $0.updateIdentities(identityGroup.identities) }
            storeEncryptedDefault(
                to: .identityGroupEncrypted,
                with: identityGroup
            )
        }
    }

    /// Main thread; worker queues read `workerIdentitiesForAutoAuth`.
    public var identityGroupForAutoAuth: [RDIdentity] {
        identityGroup
            .shared
            .filter(\.authenticAutomatically)
            // make sure not to reopen too many times
            .sorted { $0.name < $1.name }
    }

    @Published public var machineRedacted: RDMachine.RedactedLevel = .none {
        didSet {
            guard machineRedacted != oldValue else { return }
            storeEncryptedDefault(
                to: .machineRedacted,
                with: machineRedacted
            )
        }
    }

    @Published public var machineGroup: RDMachineGroup = .init() {
        didSet {
            guard machineGroup != oldValue else { return }
            workerState.withLock { $0.updateMachines(machineGroup.machines) }
            if oldValue.count > machineGroup.count {
                let remaining = Set(machineGroup.machines.map(\.id))
                for removed in oldValue.machines where !remaining.contains(removed.id) {
                    SSHConnectionPool.shared.evict(for: removed.id)
                }
            }
            storeEncryptedDefault(
                to: .machineGroupEncrypted,
                with: machineGroup
            )
        }
    }

    @UserDefaultsWrapper(key: "sb.moe.tamio.saveTemporarySession", defaultValue: true)
    private var UDSaveTemporarySession: Bool

    @Published public var saveTemporarySession: Bool = false {
        didSet {
            UDSaveTemporarySession = saveTemporarySession
        }
    }

    @UserDefaultsWrapper(key: "sb.moe.tamio.storeRecent", defaultValue: true)
    private var UDStoreRecent: Bool

    @Published public var storeRecent: Bool = false {
        didSet {
            UDStoreRecent = storeRecent
            if !storeRecent {
                recentRecord = []
            }
        }
    }

    @UserDefaultsWrapper(key: "sb.moe.tamio.reducedViewEffects", defaultValue: false)
    private var UDReducedViewEffects: Bool

    @Published public var reducedViewEffects: Bool = false {
        didSet {
            UDReducedViewEffects = reducedViewEffects
        }
    }

    @UserDefaultsWrapper(key: "sb.moe.tamio.disableConformation", defaultValue: false)
    private var UDDisableConformation: Bool

    @Published public var disableConformation: Bool = false {
        didSet {
            UDDisableConformation = disableConformation
        }
    }

    @UserDefaultsWrapper(key: "sb.moe.tamio.maxRecentRecordCount", defaultValue: 8)
    public var maxRecentRecordCount: Int

    @Published public var recentRecord: [RecentConnection] = [] {
        didSet {
            guard recentRecord != oldValue else { return }
            storeEncryptedDefault(
                to: .recentRecordEncrypted,
                with: recentRecord
            )
        }
    }

    @UserDefaultsWrapper(key: "sb.moe.tamio.terminalFontSize", defaultValue: 14)
    public var UDTerminalFontSize: Int

    @Published public var terminalFontSize: Int = 14 {
        didSet {
            UDTerminalFontSize = terminalFontSize
            workerState.withLock { $0.terminalFontSize = terminalFontSize }
        }
    }

    @UserDefaultsWrapper(key: "sb.moe.tamio.ui.showServerNotes", defaultValue: true)
    private var UDShowServerNotes: Bool

    @Published public var showServerNotes: Bool = true {
        didSet {
            UDShowServerNotes = showServerNotes
        }
    }

    @UserDefaultsWrapper(key: "sb.moe.tamio.ui.showRenewalReminder", defaultValue: true)
    private var UDShowRenewalReminder: Bool

    @Published public var showRenewalReminder: Bool = true {
        didSet {
            UDShowRenewalReminder = showRenewalReminder
        }
    }

    @Published public var snippetGroup: RDSnippetGroup = .init() {
        didSet {
            guard snippetGroup != oldValue else { return }
            storeEncryptedDefault(
                to: .snippetGroupEncrypted,
                with: snippetGroup
            )
        }
    }

    @Published public var portForwardGroup: RDPortForwardGroup = .init() {
        didSet {
            guard portForwardGroup != oldValue else { return }
            storeEncryptedDefault(
                to: .portForwardEncrypted,
                with: portForwardGroup
            )
        }
    }
}
