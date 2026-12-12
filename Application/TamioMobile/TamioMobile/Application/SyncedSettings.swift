//
//  SyncedSettings.swift
//  TamioMobile
//
//  The preferences in Settings that iCloud sync keeps the same on every
//  device, under the same keys as the Mac app, so a change on either side
//  reaches the other.
//

import MachineStatusView
import TamioModule
import TamioTerminal
import UIKit

@MainActor
enum SyncedSettings {
    /// The keys name each preference in iCloud: never change one.
    static var all: [SyncedPreference] {
        let defaults = UserDefaults.standard
        return SyncedSettingsCore.makeAll(
            appearance: .string(
                AppearancePreference.key,
                get: { defaults.string(forKey: AppearancePreference.key) ?? AppearancePreference.system.rawValue },
                set: { raw in
                    guard raw != defaults.string(forKey: AppearancePreference.key),
                          let appearance = AppearancePreference(rawValue: raw)
                    else { return }
                    defaults.set(raw, forKey: AppearancePreference.key)
                    appearance.apply()
                }
            ),
            ghosttyConfiguration: SyncedPreference(
                SyncedSettingsCore.ghosttyConfigurationKey,
                read: { TerminalConfigurationSync.value.map { .data($0) } },
                write: { if case let .data(data) = $0 { TerminalConfigurationSync.adopt(data) } }
            ),
            liveStatus: .bool(
                LiveStatusCenter.enabledKey,
                get: { LiveStatusCenter.shared.isEnabled },
                set: { if LiveStatusCenter.shared.isEnabled != $0 { LiveStatusCenter.shared.isEnabled = $0 } }
            )
        )
    }
}
