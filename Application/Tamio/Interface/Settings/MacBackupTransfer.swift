//
//  MacBackupTransfer.swift
//  Tamio (macOS)
//
//  One-click AES-256-GCM encrypted or plain JSON Export & Import backup for
//  macOS, 100% file-format compatible with iOS TamioMobile `.tamiobackup.json`.
//

import AppKit
import Foundation
import SwiftUI
import TamioAssistant
import TamioDesign
import TamioModule
import UniformTypeIdentifiers

// Shared backup models & engine live in `TamioAssistant.TamioBackupEngine`.
typealias MacBackupOptions = TamioBackupOptions
typealias MacBackupImportMode = TamioBackupImportMode
typealias MacBackupPayload = TamioBackupPayload
typealias MacBackupEnvelope = TamioBackupEnvelope
typealias MacBackupPreview = TamioBackupPreview
typealias MacBackupInspectResult = TamioBackupInspectResult
typealias MacBackupError = TamioBackupError
typealias MacBackupManager = TamioBackupEngine

// MARK: - Settings UI (Native macOS NSSavePanel / NSOpenPanel)

struct MacBackupTransferSettings: View {
    @State private var options = MacBackupOptions()
    @State private var encryptBackup = true
    @State private var passphrase = ""
    @State private var statusMessage: String?
    @State private var pendingEnvelope: MacBackupEnvelope?
    @State private var decryptPassphrase = ""
    @State private var decryptError: String?
    @State private var importPreview: MacBackupPreview?
    @State private var importMode: MacBackupImportMode = .merge

    private var canExport: Bool {
        options.hasAnySelection
            && (!encryptBackup || passphrase.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4)
    }

    var body: some View {
        RXDividedStack {
            SwitchRow(
                "Servers & SSH credentials",
                description: "Saved hosts, SSH keys, passwords, and known_hosts entries.",
                isOn: $options.includeServersAndCredentials
            )

            SwitchRow(
                "Snippets & port forwards",
                description: "Command snippets and saved SSH port forwarding rules.",
                isOn: $options.includeSnippetsAndForwards
            )

            SwitchRow(
                "AI providers & API keys",
                description: "Configured remote AI endpoints, models, and Keychain API keys.",
                isOn: $options.includeAIProvidersAndKeys
            )

            SwitchRow(
                "Ops skills & AI preferences",
                description: "Custom SKILL.md runbooks, enabled states, memory, and context budget.",
                isOn: $options.includeSkillsAndPreferences
            )

            SwitchRow(
                "Encrypt backup with passphrase",
                description: "Exports an AES-256-GCM .tamiobackup.json compatible with Tamio on iPhone, iPad, and Mac.",
                isOn: $encryptBackup
            )

            if encryptBackup {
                RXFormRow("Passphrase", description: "Minimum 4 characters.") {
                    SecureField("Passphrase", text: $passphrase)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                }
            }

            RXFormRow("Transfer backup", description: LocalizedStringKey(statusMessage ?? String(localized: "Export or import selected categories as a .tamiobackup.json file."))) {
                HStack(spacing: RX.Space.s2) {
                    Button("Export Backup…") { exportBackup() }
                        .buttonStyle(.rxPrimary)
                        .disabled(!canExport)

                    Button("Import Backup…") { importBackup() }
                        .buttonStyle(.rx)
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { pendingEnvelope != nil },
            set: { if !$0 { pendingEnvelope = nil; decryptPassphrase = ""; decryptError = nil } }
        )) {
            SheetScaffold("Unlock Backup") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Enter the passphrase used when exporting this backup.")
                        .font(.rxBody)
                        .foregroundStyle(.rxInkSecondary)
                    SecureField("Passphrase", text: $decryptPassphrase)
                        .textFieldStyle(.roundedBorder)
                    if let decryptError {
                        Text(decryptError)
                            .font(.rxHelp)
                            .foregroundStyle(.rxDanger)
                    }
                }
                .padding()
                .frame(width: 380)
            } footer: {
                Spacer()
                Button("Cancel") { pendingEnvelope = nil }
                    .buttonStyle(.rx)
                Button("Unlock") { unlockPending() }
                    .buttonStyle(.rxPrimary)
                    .disabled(decryptPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .sheet(isPresented: Binding(
            get: { importPreview != nil },
            set: { if !$0 { importPreview = nil } }
        )) {
            if let preview = importPreview {
                SheetScaffold("Confirm Import") {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Backup exported \(preview.exportedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.rxHelp)
                            .foregroundStyle(.rxInkSecondary)

                        VStack(alignment: .leading, spacing: 6) {
                            summaryRow("Servers", count: preview.serverCount)
                            summaryRow("SSH Keys", count: preview.sharedIdentityCount)
                            summaryRow("Snippets", count: preview.snippetCount)
                            summaryRow("Port Forwards", count: preview.portForwardCount)
                            summaryRow("AI Providers", count: preview.aiProviderCount)
                            summaryRow("AI API Keys", count: preview.aiKeyCount)
                            summaryRow("Custom Ops Skills", count: preview.customSkillCount)
                        }
                        .padding(12)
                        .rxCard()

                        Picker("Import Mode", selection: $importMode) {
                            Text("Merge (Keep Existing)").tag(MacBackupImportMode.merge)
                            Text("Replace All").tag(MacBackupImportMode.replace)
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding()
                    .frame(width: 420)
                } footer: {
                    Spacer()
                    Button("Cancel") { importPreview = nil }
                        .buttonStyle(.rx)
                    Button("Import") {
                        MacBackupManager.applyImport(preview.payload, mode: importMode)
                        importPreview = nil
                        statusMessage = String(localized: "Configuration imported.")
                    }
                    .buttonStyle(.rxPrimary)
                }
            }
        }
    }

    private func summaryRow(_ title: LocalizedStringKey, count: Int) -> some View {
        HStack {
            Text(title).foregroundStyle(.rxInkSecondary)
            Spacer()
            Text("\(count)").font(.rxBodyStrong.monospacedDigit())
        }
    }

    private func exportBackup() {
        do {
            let data = try MacBackupManager.makeExportData(
                options: options,
                passphrase: encryptBackup ? passphrase : nil
            )
            let panel = NSSavePanel()
            panel.nameFieldStringValue = MacBackupManager.suggestedFilename()
            panel.allowedContentTypes = [.json]
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
            statusMessage = String(localized: "Backup exported to \(url.lastPathComponent).")
        } catch {
            Dialogs.presentError(with: error.localizedDescription)
        }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .data, .item]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            switch try MacBackupManager.inspect(data: data) {
            case let .ready(preview):
                importPreview = preview
            case let .needsPassphrase(envelope):
                decryptPassphrase = ""
                decryptError = nil
                pendingEnvelope = envelope
            }
        } catch {
            Dialogs.presentError(with: error.localizedDescription)
        }
    }

    private func unlockPending() {
        guard let envelope = pendingEnvelope else { return }
        do {
            let preview = try MacBackupManager.decrypt(envelope: envelope, passphrase: decryptPassphrase)
            pendingEnvelope = nil
            decryptPassphrase = ""
            decryptError = nil
            importPreview = preview
        } catch {
            decryptError = error.localizedDescription
        }
    }
}
