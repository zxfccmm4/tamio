//
//  AssistantMCPServerEditorSheet.swift
//  AssistantUI
//
//  Cross-platform macOS / iOS sheet for adding and editing Model Context
//  Protocol (MCP) servers, exposing transport mode (Streamable HTTP vs Legacy
//  SSE), approval gating, and Keychain-backed custom HTTP headers.
//

import AssistantKit
import SwiftUI

public extension AssistantMCPTransport {
    var localizedDisplayName: String {
        switch self {
        case .streamableHTTP:
            String(localized: "Streamable HTTP", bundle: .module)
        case .sse:
            String(localized: "Legacy SSE", bundle: .module)
        }
    }

    var shortBadgeText: String {
        switch self {
        case .streamableHTTP: "HTTP"
        case .sse: "SSE"
        }
    }
}

public struct AssistantMCPServerEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.assistantTheme) private var theme

    let mcpService: AssistantMCPService
    let existing: AssistantMCPServerConfig?

    @State private var name: String
    @State private var endpointURL: String
    @State private var transport: AssistantMCPTransport
    @State private var isEnabled: Bool
    @State private var requireApproval: Bool
    @State private var headerRows: [AIProviderHeaderRow]

    public init(
        mcpService: AssistantMCPService,
        existing: AssistantMCPServerConfig? = nil
    ) {
        self.mcpService = mcpService
        self.existing = existing
        _name = State(initialValue: existing?.name ?? "")
        _endpointURL = State(initialValue: existing?.endpointURL ?? "")
        _transport = State(initialValue: existing?.transport ?? .streamableHTTP)
        _isEnabled = State(initialValue: existing?.isEnabled ?? true)
        _requireApproval = State(initialValue: existing?.requireApproval ?? true)
        _headerRows = State(initialValue: AIProviderHeaderRow.from(existing?.headers ?? [:]))
    }

    private static func isEndpointValid(_ trimmed: String) -> Bool {
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else { return false }
        return true
    }

    public var body: some View {
        let trimmedEndpoint = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpointValid = Self.isEndpointValid(trimmedEndpoint)

        NavigationStack {
            Form {
                Section {
                    TextField(
                        String(localized: "Server Name", bundle: .module),
                        text: $name
                    )

                    TextField(
                        "https://example.com/mcp",
                        text: $endpointURL
                    )
                    .font(.body.monospaced())
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    #endif

                    Picker(
                        String(localized: "Transport", bundle: .module),
                        selection: $transport
                    ) {
                        Text(AssistantMCPTransport.streamableHTTP.localizedDisplayName)
                            .tag(AssistantMCPTransport.streamableHTTP)
                        Text(AssistantMCPTransport.sse.localizedDisplayName)
                            .tag(AssistantMCPTransport.sse)
                    }
                } header: {
                    Text(String(localized: "Connection", bundle: .module))
                } footer: {
                    if !trimmedEndpoint.isEmpty, !endpointValid {
                        Text(String(localized: "Enter a valid http:// or https:// endpoint URL.", bundle: .module))
                            .foregroundStyle(.red)
                    } else {
                        Text(String(localized: "Use Streamable HTTP for modern MCP endpoints, or Legacy SSE for older /sse endpoints.", bundle: .module))
                    }
                }

                Section {
                    Toggle(
                        String(localized: "Enabled", bundle: .module),
                        isOn: $isEnabled
                    )
                    Toggle(
                        String(localized: "Require Approval Before Tool Calls", bundle: .module),
                        isOn: $requireApproval
                    )
                } header: {
                    Text(String(localized: "Safety & Status", bundle: .module))
                }

                Section {
                    AIProviderCustomHeadersEditor(rows: $headerRows)
                } header: {
                    Text(String(localized: "Headers & Authentication", bundle: .module))
                } footer: {
                    Text(String(localized: "Sensitive headers such as Authorization or X-API-Key are stored automatically in Keychain.", bundle: .module))
                }

                if let existing {
                    Section {
                        Button(role: .destructive) {
                            mcpService.delete(id: existing.id)
                            dismiss()
                        } label: {
                            Label(String(localized: "Delete MCP Server", bundle: .module), systemImage: "trash")
                        }
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle(
                existing == nil
                    ? String(localized: "Add MCP Server", bundle: .module)
                    : String(localized: "Edit MCP Server", bundle: .module)
            )
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save", bundle: .module)) {
                        saveServer(trimmedEndpoint: trimmedEndpoint)
                    }
                    .fontWeight(.semibold)
                    .disabled(!endpointValid)
                }
            }
        }
        .tint(theme.accentColor)
        #if os(macOS)
            .frame(minWidth: 460, idealWidth: 500, minHeight: 420, idealHeight: 480)
        #endif
    }

    private func saveServer(trimmedEndpoint: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = URL(string: trimmedEndpoint)?.host ?? "MCP"
        let config = AssistantMCPServerConfig(
            id: existing?.id ?? UUID(),
            name: trimmedName.isEmpty ? fallbackName : trimmedName,
            endpointURL: trimmedEndpoint,
            transport: transport,
            headers: AIProviderHeaderRow.toDictionary(headerRows),
            isEnabled: isEnabled,
            requireApproval: requireApproval
        )
        let saved = mcpService.upsert(config)
        if saved.isEnabled {
            Task { await mcpService.refreshTools(for: saved.id) }
        }
        dismiss()
    }
}
