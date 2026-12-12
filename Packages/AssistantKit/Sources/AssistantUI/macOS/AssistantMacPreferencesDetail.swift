//
//  AssistantMacPreferencesDetail.swift
//  AssistantUI
//
//  macOS Assistant preferences, MCP server list, and config exchange detail pane.
//

import AssistantKit
import SwiftUI

#if os(macOS)

    extension AssistantMacProvidersSheet {
        // MARK: - Preferences Detail

        var preferencesDetail: some View {
            Form {
                Section(String(localized: "Display & Behavior", bundle: .module)) {
                    Toggle(isOn: $assistant.inlineActivityStepsEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Show Activity Steps Inline", bundle: .module))
                            Text(String(localized: "List reasoning steps and tool calls directly inside each reply instead of folding them.", bundle: .module))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $assistant.pasteLargeTextAsAttachment) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Paste Large Text as File", bundle: .module))
                            Text(String(localized: "Automatically convert long clipboard text into a text attachment instead of crowding the input box.", bundle: .module))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker(String(localized: "Send Shortcut", bundle: .module), selection: $assistant.composerSendBehavior) {
                        ForEach(AssistantComposerSendBehavior.allCases, id: \.self) { mode in
                            Text(mode.localizedTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle(
                        isOn: Binding(
                            get: { assistant.hapticsEnabled },
                            set: { enabled in
                                assistant.hapticsEnabled = enabled
                                if enabled {
                                    AssistantHaptics.play(.preview, strength: assistant.hapticStrength)
                                }
                            }
                        )
                    ) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Haptic Feedback", bundle: .module))
                            Text(String(localized: "Provide subtle tactile feedback when sending messages, approving tools, or switching models.", bundle: .module))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if assistant.hapticsEnabled {
                        Picker(
                            String(localized: "Haptic Strength", bundle: .module),
                            selection: Binding(
                                get: { assistant.hapticStrength },
                                set: { next in
                                    assistant.hapticStrength = next
                                    AssistantHaptics.play(.preview, strength: next)
                                }
                            )
                        ) {
                            ForEach(AssistantHapticStrength.activeCases) { level in
                                Text(level.localizedTitle).tag(level)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Section(String(localized: "Memory & Context", bundle: .module)) {
                    Toggle(isOn: $assistant.autoCompactContextEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Auto-Compact Long Context", bundle: .module))
                            Text(String(localized: "Summarize older turns in place automatically as a conversation approaches the token budget.", bundle: .module))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $assistant.crossSessionMemoryEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Cross-Session Memory", bundle: .module))
                            Text(String(localized: "Include concise summaries from recent conversations as background context.", bundle: .module))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker(String(localized: "Context Token Budget", bundle: .module), selection: $assistant.contextTokenBudget) {
                        ForEach(assistant.configuration.contextTokenBudgetPresets, id: \.self) { preset in
                            Text(AssistantMacContextUsagePopover.formatCompactTokens(preset)).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle(isOn: $assistant.includeDynamicSystemInfo) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Runtime System Prompt", bundle: .module))
                            Text(String(localized: "Include current date and active model in system instructions. Turn off to maximize provider Prompt Caching.", bundle: .module))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    TextEditor(text: $assistant.additionalSystemPrompt)
                        .font(.body)
                        .frame(minHeight: 72, maxHeight: 120)
                } header: {
                    Text(String(localized: "Additional System Prompt", bundle: .module))
                } footer: {
                    Text(String(localized: "Appended to the system prompt on every conversation (e.g. reply language or formatting preferences).", bundle: .module))
                }

                mcpServersSection

                Section {
                    HStack(spacing: 10) {
                        Button {
                            showTemplatesSheet = true
                        } label: {
                            Label(String(localized: "Manage Chat Templates…", bundle: .module), systemImage: "doc.text.magnifyingglass")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            exchangeContext = ExchangeSheetContext(mode: .export, scopedProviderID: nil)
                        } label: {
                            Label(String(localized: "Export Config…", bundle: .module), systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            exchangeContext = ExchangeSheetContext(mode: .import, scopedProviderID: nil)
                        } label: {
                            Label(String(localized: "Import Config…", bundle: .module), systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.bordered)
                    }
                } header: {
                    Text(String(localized: "Templates & Configuration Exchange", bundle: .module))
                } footer: {
                    Text(String(localized: "Export or import providers, MCP servers, and custom templates as JSON. API keys are omitted by default.", bundle: .module))
                }
            }
            .formStyle(.grouped)
        }

        private var mcpServersSection: some View {
            Section {
                if assistant.mcpService.servers.isEmpty {
                    Text(String(localized: "No MCP servers configured yet.", bundle: .module))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(assistant.mcpService.servers) { server in
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: { server.isEnabled },
                                set: { _ in assistant.mcpService.toggleEnabled(id: server.id) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(server.name)
                                        .font(.body.weight(.medium))
                                    Text(server.transport.shortBadgeText)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                    if server.requireApproval {
                                        Image(systemName: "checkmark.shield")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .help(String(localized: "Require Approval Before Tool Calls", bundle: .module))
                                    }
                                    let count = assistant.mcpService.discoveredTools[server.id]?.count ?? 0
                                    if count > 0 {
                                        Text(String(localized: "\(count) tools", bundle: .module))
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(theme.accentColor)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(theme.accentFill, in: Capsule())
                                    }
                                }
                                Text(server.endpointURL)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if let err = assistant.mcpService.lastErrors[server.id] {
                                    Text(err)
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                        .lineLimit(2)
                                }
                            }

                            Spacer()

                            Button {
                                mcpEditorContext = MCPEditorContext(server: server)
                            } label: {
                                Image(systemName: "pencil")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(String(localized: "Edit MCP Server", bundle: .module))

                            Button {
                                Task { await assistant.mcpService.refreshTools(for: server.id) }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                assistant.mcpService.delete(id: server.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("", text: $newMCPName, prompt: Text(String(localized: "Server Name", bundle: .module)))
                        .labelsHidden()
                        .frame(width: 120)
                    TextField("", text: $newMCPEndpoint, prompt: Text("https://example.com/mcp"))
                        .labelsHidden()
                    Button(String(localized: "Add", bundle: .module)) {
                        let trimmedURL = newMCPEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmedURL.isEmpty else { return }
                        let trimmedName = newMCPName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let created = assistant.mcpService.upsert(
                            AssistantMCPServerConfig(
                                name: trimmedName.isEmpty ? "MCP" : trimmedName,
                                endpointURL: trimmedURL
                            )
                        )
                        newMCPName = ""
                        newMCPEndpoint = ""
                        Task { await assistant.mcpService.refreshTools(for: created.id) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(newMCPEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button {
                        mcpEditorContext = MCPEditorContext(server: nil)
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(String(localized: "Add MCP Server", bundle: .module))
                }
            } header: {
                HStack {
                    Text(String(localized: "MCP Servers", bundle: .module))
                    Spacer()
                    if !assistant.mcpService.servers.isEmpty {
                        Button {
                            Task { await assistant.mcpService.refreshAllEnabledServers() }
                        } label: {
                            Label(String(localized: "Refresh", bundle: .module), systemImage: "arrow.clockwise")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } footer: {
                Text(String(localized: "Connect external Model Context Protocol servers over HTTP/SSE to extend Agent tools.", bundle: .module))
            }
        }

        var activeBadge: some View {
            Text(String(localized: "Active", bundle: .module))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(theme.accentColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(theme.accentFill, in: Capsule())
        }
    }
#endif
