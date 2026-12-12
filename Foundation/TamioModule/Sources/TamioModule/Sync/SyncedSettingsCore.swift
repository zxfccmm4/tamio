//
//  SyncedSettingsCore.swift
//  TamioModule
//
//  Shared iCloud-synced preference descriptors common to both macOS and iOS so
//  the two apps never drift on preference keys or default behavior.
//

import Foundation

@MainActor
public enum SyncedSettingsCore {
    public static let ghosttyConfigurationKey = "sb.moe.tamio.ghosttyConfiguration"
    public static let terminalFontSizeKey = "sb.moe.tamio.terminalFontSize"
    public static let openInterfaceAutomaticallyKey = "sb.moe.tamio.openInterfaceAutomatically"
    public static let disableConformationKey = "sb.moe.tamio.disableConformation"
    public static let showsHiddenFilesKey = "sb.moe.tamio.files.showsHidden"
    public static let timeoutKey = "sb.moe.tamio.timeout"
    public static let monitorIntervalKey = "sb.moe.tamio.monitorInterval"

    /// Builds the full list of synced preferences shared across macOS and iOS,
    /// delegating only platform-specific appearance, terminal config, and live-status
    /// bindings to the caller.
    public static func makeAll(
        appearance: SyncedPreference,
        ghosttyConfiguration: SyncedPreference,
        liveStatus: SyncedPreference
    ) -> [SyncedPreference] {
        let store = TamioStore.shared
        let defaults = UserDefaults.standard
        return [
            appearance,
            ghosttyConfiguration,
            .int(
                terminalFontSizeKey,
                get: { store.terminalFontSize },
                set: { if store.terminalFontSize != $0 { store.terminalFontSize = $0 } }
            ),
            .bool(
                openInterfaceAutomaticallyKey,
                get: { store.openInterfaceAutomatically },
                set: { if store.openInterfaceAutomatically != $0 { store.openInterfaceAutomatically = $0 } }
            ),
            .bool(
                disableConformationKey,
                get: { store.disableConformation },
                set: { if store.disableConformation != $0 { store.disableConformation = $0 } }
            ),
            .bool(
                showsHiddenFilesKey,
                get: { defaults.bool(forKey: showsHiddenFilesKey) },
                set: { if defaults.bool(forKey: showsHiddenFilesKey) != $0 { defaults.set($0, forKey: showsHiddenFilesKey) } }
            ),
            .int(
                timeoutKey,
                get: { store.timeout },
                set: { if store.timeout != $0 { store.timeout = $0 } }
            ),
            liveStatus,
            .int(
                monitorIntervalKey,
                get: { store.monitorInterval },
                set: { if store.monitorInterval != $0 { store.monitorInterval = $0 } }
            ),
        ]
    }
}
