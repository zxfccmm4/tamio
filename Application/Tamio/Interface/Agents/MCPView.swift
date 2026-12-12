//
//  MCPView.swift
//  Tamio (macOS)
//
//  Dedicated sidebar tab for Tamio's MCP server:
//  - Install: Clean equal-height capability overview, Agent Skills cards,
//    MCP Server & Connect cards, and one-click installer cards for popular
//    AI clients (Claude Code, Codex CLI, Cursor, Claude Desktop, Windsurf,
//    VS Code, Gemini CLI).
//  - Tools: Complete catalog of software, session, fleet, and SSH tools.
//  - Access: Approval policy, always-allowed clients, and per-server access.
//  - Activity: Cross-Mac audit trail of every agent action.
//

import SwiftUI
import TamioDesign
import TamioModule

struct MCPView: View {
    enum Section: String, CaseIterable {
        case install
        case tools
        case access
        case activity
    }

    @EnvironmentObject private var store: TamioStore
    @ObservedObject private var bridge = AgentBridge.shared

    @State private var section: Section = .install
    @State private var handshakeResult: (ok: Bool, summary: String)?
    @State private var isTestingHandshake = false
    @State private var installVersion = 0
    @State private var installerNotice: (isError: Bool, message: String)?
    @State private var clientStatuses: [MCPClientKind: MCPInstallStatus] = [:]
    @State private var skillInstallStates: [String: Bool] = [:]
    @State private var accessSearch = ""
    @State private var redactSecrets = SecretRedactor.isEnabled

    private var toolCount: Int {
        AgentServer.toolDefinitions.count
    }

    var body: some View {
        PageScaffold(
            primary: ToolbarAction(
                isTestingHandshake ? "Testing…" : "Test Connection",
                systemImage: "bolt.horizontal.circle",
                primary: true
            ) {
                runHandshakeTest()
            }
        ) {
            AlignedWithContent(margin: RX.Space.s6) {
                RXTabs([
                    .init(Section.install, Text("Install")),
                    .init(Section.tools, Text("Tools")),
                    .init(Section.access, Text("Access")),
                    .init(Section.activity, Text("Activity")),
                ], selection: section) { section = $0 }
            }
        } trailing: {} header: {
            PageTitle("MCP")
        } content: {
            VStack(alignment: .leading, spacing: RX.Space.s5) {
                if let handshakeResult {
                    statusBanner(
                        isError: !handshakeResult.ok,
                        title: handshakeResult.ok ? String(localized: "MCP Ready") : String(localized: "Connection Check Failed"),
                        message: handshakeResult.summary
                    ) {
                        self.handshakeResult = nil
                    }
                }

                if let installerNotice {
                    statusBanner(
                        isError: installerNotice.isError,
                        title: installerNotice.isError ? String(localized: "Install Issue") : String(localized: "Updated"),
                        message: installerNotice.message
                    ) {
                        self.installerNotice = nil
                    }
                }

                switch section {
                case .install:
                    installSection
                case .tools:
                    toolsSection
                case .access:
                    accessSection
                case .activity:
                    activitySection
                }
            }
        }
        .task(id: installVersion) {
            await refreshInstallStatuses()
        }
    }

    private func refreshInstallStatuses() async {
        let helperPath = AgentBridge.helperPath
        let result = await Task.detached(priority: .userInitiated) {
            var statuses: [MCPClientKind: MCPInstallStatus] = [:]
            for client in MCPClientKind.allCases {
                statuses[client] = MCPClientInstaller.statusOffMain(for: client, helperPath: helperPath)
            }
            let skills: [String: Bool] = [
                "~/.claude/skills": AgentBridge.isSkillInstalled(in: "~/.claude/skills"),
                "~/.agents/skills": AgentBridge.isSkillInstalled(in: "~/.agents/skills"),
            ]
            return (statuses, skills)
        }.value
        clientStatuses = result.0
        skillInstallStates = result.1
    }

    // MARK: - Install Tab (Equal-Height Reference Layout)

    private struct CapabilityItem: Identifiable {
        let id: String
        let symbol: String
        let tint: Color
        let title: LocalizedStringKey
        let description: LocalizedStringKey
    }

    private var capabilities: [CapabilityItem] {
        [
            CapabilityItem(
                id: "inspect",
                symbol: "eye",
                tint: .purple,
                title: "Inspect Fleet",
                description: "Live CPU, memory, disk, load, network traffic, and server inventory."
            ),
            CapabilityItem(
                id: "diagnose",
                symbol: "stethoscope",
                tint: .purple,
                title: "Diagnose Issues",
                description: "Read logs, processes, containers, and cross-Mac agent history."
            ),
            CapabilityItem(
                id: "control",
                symbol: "slider.horizontal.3",
                tint: .purple,
                title: "Control Tamio",
                description: "Open or close Terminal, Files, and Monitor tabs, navigate pages, and adjust settings."
            ),
            CapabilityItem(
                id: "run",
                symbol: "terminal",
                tint: .pink,
                title: "Run Commands",
                description: "Execute parallel shell commands and snippets with approval and secret redaction."
            ),
            CapabilityItem(
                id: "manage",
                symbol: "key",
                tint: .pink,
                title: "Manage Fleet",
                description: "Add or edit servers, generate write-only Ed25519 keys, and manage snippets."
            ),
            CapabilityItem(
                id: "forward",
                symbol: "arrow.left.arrow.right",
                tint: .pink,
                title: "Port Forwards",
                description: "Create, start, and stop local, remote, and SOCKS5 tunnels on demand."
            ),
        ]
    }

    private var installSection: some View {
        let detectedUninstalled = MCPClientKind.allCases.filter {
            switch clientStatuses[$0] ?? .notInstalled(clientDetected: false) {
            case let .notInstalled(detected): detected
            case .needsUpdate: true
            case .installed: false
            }
        }

        return VStack(alignment: .leading, spacing: RX.Space.s5) {
            // 1. Capability Overview Card (3x2 equal-height grid)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: RX.Space.s4), count: 3),
                spacing: RX.Space.s4
            ) {
                ForEach(capabilities) { item in
                    HStack(alignment: .top, spacing: RX.Space.s3) {
                        Image(rx: item.symbol)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(item.tint)
                            .frame(width: 22, height: 22, alignment: .center)
                            .padding(.top, 1)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.rxBodyStrong)
                                .foregroundStyle(.rxInk)
                            Text(item.description)
                                .font(.rxHelp)
                                .foregroundStyle(.rxInkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .padding(RX.Space.s4)
            .rxCard()

            // 2. Agent Skills (2 equal-height cards)
            VStack(alignment: .leading, spacing: RX.Space.s3) {
                Text("Agent Skills")
                    .font(.rxBodyStrong)
                    .foregroundStyle(.rxAccent)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: RX.Space.s4),
                        GridItem(.flexible(), spacing: RX.Space.s4),
                    ],
                    spacing: RX.Space.s4
                ) {
                    skillCard(
                        title: "Claude Code",
                        description: "Install the built-in Tamio skill into ~/.claude/skills/tamio so Claude Code reads server history first and manages SSH through Tamio.",
                        directory: "~/.claude/skills",
                        client: .claudeCode
                    )
                    .id("skill-claude-\(installVersion)")

                    skillCard(
                        title: "Codex & Shared Agents",
                        description: "Install SKILL.md into ~/.agents/skills/tamio for Codex CLI, Antigravity, and other compatible coding agents.",
                        directory: "~/.agents/skills",
                        client: .codex
                    )
                    .id("skill-agents-\(installVersion)")
                }

                HStack(spacing: RX.Space.s2) {
                    Text("Other agents: paste the install command or prompt into your agent.")
                        .font(.rxHelp)
                        .foregroundStyle(.rxInkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Copy Command") {
                        Dialogs.sendPasteboard(str: bridge.skillInstallCommand)
                        installerNotice = (false, String(localized: "Copied skill install command."))
                    }
                    .buttonStyle(.rx(size: .small))
                    Button("Copy Prompt") {
                        Dialogs.sendPasteboard(str: bridge.agentPrompt)
                        installerNotice = (false, String(localized: "Copied agent prompt."))
                    }
                    .buttonStyle(.rx(size: .small))
                }
            }

            // 3. MCP Server & Connect an Agent (2 equal-height cards)
            VStack(alignment: .leading, spacing: RX.Space.s3) {
                Text("MCP Server")
                    .font(.rxBodyStrong)
                    .foregroundStyle(.rxAccent)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: RX.Space.s4),
                        GridItem(.flexible(), spacing: RX.Space.s4),
                    ],
                    spacing: RX.Space.s4
                ) {
                    // Left: MCP Server toggle card
                    VStack(alignment: .leading, spacing: RX.Space.s3) {
                        HStack(alignment: .center) {
                            Text("MCP Server")
                                .font(.rxSectionTitle)
                                .foregroundStyle(.rxInk)
                            Spacer()
                            Toggle("", isOn: $bridge.isEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }

                        Text("Expose Tamio's \(toolCount) tools over a private local Unix socket (`0600`) for any stdio MCP client without exposing passwords or keys.")
                            .font(.rxHelp)
                            .foregroundStyle(.rxInkSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: RX.Space.s2)

                        HStack(spacing: RX.Space.s2) {
                            Circle()
                                .fill(bridge.isRunning ? Color.rxSuccess : Color.rxInkTertiary)
                                .frame(width: 7, height: 7)
                            Text(bridge.isRunning ? String(localized: "Running · \(toolCount) tools") : String(localized: "Off"))
                                .font(.rxHelp)
                                .foregroundStyle(.rxInkSecondary)
                            Spacer()
                            Button("Copy Path") {
                                Dialogs.sendPasteboard(str: AgentBridge.helperPath)
                                installerNotice = (false, String(localized: "Copied tamio-mcp path."))
                            }
                            .buttonStyle(.rx(size: .small))
                        }
                    }
                    .padding(RX.Space.s4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .rxCard()

                    // Right: Connect an Agent card
                    VStack(alignment: .leading, spacing: RX.Space.s3) {
                        Text("Connect an Agent")
                            .font(.rxSectionTitle)
                            .foregroundStyle(.rxInk)

                        Text("Copy ready-to-use configuration for Claude Code, Codex, Cursor, or any MCP client. Actions require your approval and secrets never leave Tamio.")
                            .font(.rxHelp)
                            .foregroundStyle(.rxInkSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: RX.Space.s2)

                        HStack(spacing: RX.Space.s2) {
                            Circle()
                                .fill(bridge.isRunning ? Color.rxSuccess : Color.rxInkTertiary)
                                .frame(width: 7, height: 7)
                            Text(bridge.isRunning ? String(localized: "Ready to connect") : String(localized: "Server off"))
                                .font(.rxHelp)
                                .foregroundStyle(.rxInkSecondary)
                            Spacer()
                            Menu("Copy Config") {
                                Button("Claude Code CLI") {
                                    Dialogs.sendPasteboard(str: bridge.claudeCommand)
                                    installerNotice = (false, String(localized: "Copied Claude Code CLI command."))
                                }
                                Button("Codex TOML") {
                                    Dialogs.sendPasteboard(str: bridge.codexConfig)
                                    installerNotice = (false, String(localized: "Copied Codex CLI config snippet."))
                                }
                                Divider()
                                ForEach([MCPClientKind.cursor, .claudeDesktop, .windsurf, .vsCode, .geminiCLI]) { client in
                                    Button("\(client.displayName) JSON") {
                                        Dialogs.sendPasteboard(str: MCPClientInstaller.configSnippet(for: client))
                                        installerNotice = (false, String(localized: "Copied \(client.displayName) config snippet."))
                                    }
                                }
                                Divider()
                                Button("Unix Socket Path") {
                                    Dialogs.sendPasteboard(str: AgentSocket.path)
                                    installerNotice = (false, String(localized: "Copied socket path."))
                                }
                                Button("Agent Prompt") {
                                    Dialogs.sendPasteboard(str: bridge.agentPrompt)
                                    installerNotice = (false, String(localized: "Copied agent prompt."))
                                }
                            }
                            .fixedSize()
                        }
                    }
                    .padding(RX.Space.s4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .rxCard()
                }
            }

            // 4. One-Click Client Setup (equal-height adaptive grid)
            VStack(alignment: .leading, spacing: RX.Space.s3) {
                HStack(alignment: .center) {
                    Text("One-Click Client Setup")
                        .font(.rxBodyStrong)
                        .foregroundStyle(.rxAccent)
                    Spacer()
                    if !detectedUninstalled.isEmpty {
                        Button("Install to Detected (\(detectedUninstalled.count))") {
                            installClients(detectedUninstalled)
                        }
                        .buttonStyle(.rxPrimary)
                    }
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 290), spacing: RX.Space.s4)],
                    spacing: RX.Space.s4
                ) {
                    ForEach(MCPClientKind.allCases) { client in
                        clientCard(client)
                            .id("\(client.id)-\(installVersion)")
                    }
                }
            }
        }
    }

    private func skillCard(
        title: LocalizedStringKey,
        description: LocalizedStringKey,
        directory: String,
        client: MCPClientKind? = nil
    ) -> some View {
        let installed = skillInstallStates[directory] ?? false

        return VStack(alignment: .leading, spacing: RX.Space.s3) {
            HStack(alignment: .center, spacing: RX.Space.s2) {
                if let client {
                    clientIconBadge(for: client, size: 24)
                }
                Text(title)
                    .font(.rxSectionTitle)
                    .foregroundStyle(.rxInk)
            }

            Text(description)
                .font(.rxHelp)
                .foregroundStyle(.rxInkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: RX.Space.s2)

            HStack(spacing: RX.Space.s2) {
                Circle()
                    .fill(installed ? Color.rxSuccess : Color.rxInkTertiary)
                    .frame(width: 7, height: 7)
                Text(installed ? String(localized: "Installed") : String(localized: "Not Installed"))
                    .font(.rxHelp)
                    .foregroundStyle(.rxInkSecondary)
                Spacer()
                if installed {
                    Button("Remove") {
                        removeSkill(from: directory)
                    }
                    .buttonStyle(.rx(size: .small))
                } else {
                    Button("Install") {
                        installSkill(to: directory)
                    }
                    .buttonStyle(.rxPrimary)
                }
            }
        }
        .padding(RX.Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .rxCard()
    }

    private func clientIconBadge(for client: MCPClientKind, size: CGFloat = 28) -> some View {
        let iconDimension = size * 0.62
        let bg = client.isTemplateIcon ? Color.rxInk.opacity(0.08) : client.brandTint.opacity(0.14)
        let border = client.isTemplateIcon ? Color.rxInk.opacity(0.12) : client.brandTint.opacity(0.24)

        return Group {
            if client.isTemplateIcon {
                Image(client.iconAssetName)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.rxInk)
            } else {
                Image(client.iconAssetName)
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
            }
        }
        .frame(width: iconDimension, height: iconDimension)
        .frame(width: size, height: size)
        .background(bg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(border, lineWidth: 0.5)
        )
    }

    private func clientCard(_ client: MCPClientKind) -> some View {
        let status = clientStatuses[client] ?? .notInstalled(clientDetected: false)

        let dotColor: Color = switch status {
        case .installed: .rxSuccess
        case .needsUpdate: .rxWarning
        case let .notInstalled(detected): detected ? .rxAccent : .rxInkTertiary
        }

        let statusText: String = switch status {
        case .installed: String(localized: "Installed")
        case .needsUpdate: String(localized: "Needs Update")
        case let .notInstalled(detected):
            detected ? String(localized: "Detected") : String(localized: "Not Installed")
        }

        return VStack(alignment: .leading, spacing: RX.Space.s3) {
            HStack(alignment: .center, spacing: RX.Space.s2) {
                clientIconBadge(for: client)

                Text(client.displayName)
                    .font(.rxBodyStrong)
                    .foregroundStyle(.rxInk)

                Spacer(minLength: 4)

                Button {
                    Dialogs.sendPasteboard(str: MCPClientInstaller.configSnippet(for: client))
                    installerNotice = (false, String(localized: "Copied \(client.displayName) config snippet."))
                } label: {
                    Image(rx: "doc.on.doc")
                        .font(.system(size: 12))
                        .foregroundStyle(.rxInkSecondary)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Copy Config"))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: client.displayConfigPath)
                    .font(.rxCode)
                    .foregroundStyle(.rxInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if case let .needsUpdate(existingCommand) = status {
                    Text("Points to \(existingCommand)")
                        .font(.rxHelp)
                        .foregroundStyle(.rxWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: RX.Space.s2)

            HStack(spacing: RX.Space.s2) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(statusText)
                    .font(.rxHelp)
                    .foregroundStyle(.rxInkSecondary)

                Spacer()

                switch status {
                case .installed:
                    Button("Remove") {
                        uninstallClient(client)
                    }
                    .buttonStyle(.rx(size: .small))
                case .needsUpdate:
                    Button("Update Path") {
                        installClients([client])
                    }
                    .buttonStyle(.rxPrimary)
                    Button("Remove") {
                        uninstallClient(client)
                    }
                    .buttonStyle(.rx(size: .small))
                case .notInstalled:
                    Button("Install") {
                        installClients([client])
                    }
                    .buttonStyle(.rxPrimary)
                }
            }
        }
        .padding(RX.Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .rxCard()
    }

    private func pillLabel(_ text: String, fg: Color, bg: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(bg, in: Capsule())
    }

    // MARK: - Tools Tab (Software & Fleet Management)

    private struct ToolGroupSection: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let subtitle: LocalizedStringKey
        let names: [String]
    }

    private var toolGroups: [ToolGroupSection] {
        [
            ToolGroupSection(
                id: "app",
                title: "Tamio Software & Session Control",
                subtitle: "Let agents inspect app status, open/close Terminal, SFTP Files, or Monitor tabs, navigate pages, and adjust safe preferences.",
                names: ["get_app_status", "list_sessions", "open_terminal", "open_files", "open_monitor", "close_session", "navigate_app", "update_app_settings"]
            ),
            ToolGroupSection(
                id: "fleet",
                title: "Servers & Live Metrics",
                subtitle: "Inventory, live CPU/memory/disk/network metrics, SSH config export, and adding or editing saved servers.",
                names: ["list_hosts", "get_host", "list_groups", "get_metrics", "export_ssh_config", "add_host", "update_host", "remove_host"]
            ),
            ToolGroupSection(
                id: "exec",
                title: "Remote Commands & Snippets",
                subtitle: "Approval-gated synchronous and background shell execution across one or many servers using Tamio's saved keys.",
                names: ["run_command", "start_command", "poll_command", "stop_command", "run_snippet"]
            ),
            ToolGroupSection(
                id: "resources",
                title: "Identities, Snippets & Port Forwards",
                subtitle: "Manage SSH key identities (write-only secrets), reusable command snippets, and local/remote/SOCKS5 tunnels.",
                names: [
                    "list_identities", "add_identity", "remove_identity",
                    "list_snippets", "add_snippet", "update_snippet", "remove_snippet",
                    "list_port_forwards", "add_port_forward", "start_port_forward", "stop_port_forward", "remove_port_forward",
                ]
            ),
            ToolGroupSection(
                id: "activity",
                title: "Cross-Mac Agent History",
                subtitle: "Shared audit trail synced across your Macs so every agent sees prior changes.",
                names: ["get_activity", "log_activity"]
            ),
        ]
    }

    private var toolsSection: some View {
        let defsByName = Dictionary(uniqueKeysWithValues: AgentServer.toolDefinitions.compactMap { def -> (String, JSONValue)? in
            guard let name = def["name"]?.string else { return nil }
            return (name, def)
        })

        return VStack(alignment: .leading, spacing: RX.Space.s5) {
            ForEach(toolGroups) { group in
                VStack(alignment: .leading, spacing: RX.Space.s2) {
                    Text(group.title)
                        .font(.rxSectionTitle)
                        .foregroundStyle(.rxInk)
                    Text(group.subtitle)
                        .font(.rxHelp)
                        .foregroundStyle(.rxInkSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    RXDividedStack {
                        ForEach(group.names, id: \.self) { name in
                            if let def = defsByName[name] {
                                let readOnly = def["annotations"]?["readOnlyHint"]?.bool ?? false
                                let destructive = def["annotations"]?["destructiveHint"]?.bool ?? false
                                let desc = def["description"]?.string ?? ""
                                HStack(alignment: .top, spacing: RX.Space.s3) {
                                    Text(verbatim: name)
                                        .font(.rxCode)
                                        .foregroundStyle(.rxInk)
                                        .frame(width: 170, alignment: .leading)
                                    Text(verbatim: desc)
                                        .font(.rxHelp)
                                        .foregroundStyle(.rxInkSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: RX.Space.s2)
                                    if readOnly {
                                        pillLabel(String(localized: "Read-only"), fg: .rxSuccess, bg: Color.rxSuccess.opacity(0.12))
                                    } else if destructive {
                                        pillLabel(String(localized: "Destructive"), fg: .rxDanger, bg: Color.rxDanger.opacity(0.12))
                                    } else {
                                        pillLabel(String(localized: "Approval"), fg: .rxWarning, bg: Color.rxWarning.opacity(0.14))
                                    }
                                }
                                .padding(.vertical, RX.Space.s2)
                            }
                        }
                    }
                    .padding(RX.Space.s4)
                    .rxCard()
                }
            }
        }
    }

    // MARK: - Access & Security Tab

    private var filteredMachines: [RDMachine] {
        let q = accessSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = store.machineGroup.machines.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !q.isEmpty else { return sorted }
        return sorted.filter { $0.isQualifiedForSearch(text: q) }
    }

    private var accessSection: some View {
        VStack(alignment: .leading, spacing: RX.Space.s5) {
            VStack(alignment: .leading, spacing: RX.Space.s2) {
                Text("Safety & Approvals")
                    .font(.rxSectionTitle)
                    .foregroundStyle(.rxInk)

                RXDividedStack {
                    SwitchRow(
                        "MCP server",
                        description: "Allows installed MCP clients on this Mac to connect over the private Unix socket.",
                        isOn: $bridge.isEnabled
                    )
                    SwitchRow(
                        "Redact secrets before AI",
                        description: "Scrub private keys, tokens, URL passwords and secret assignments from terminal context and command output before sending text to an AI model.",
                        isOn: $redactSecrets
                    )
                    .onChange(of: redactSecrets) { _, newValue in
                        SecretRedactor.isEnabled = newValue
                    }
                    RXFormRow(
                        "Approval policy",
                        description: "Read-only tools run immediately. Commands, UI navigation, settings changes, and fleet mutations ask you first. Destructive commands always prompt again even during a 1-hour allowance."
                    ) {
                        EmptyView()
                    }
                    ForEach(bridge.alwaysAllowed, id: \.self) { client in
                        RXFormRow(client, description: "Always allowed: runs commands and makes changes without asking.") {
                            Button("Revoke") { bridge.revokeAlways(client) }
                                .buttonStyle(.rx(size: .small))
                        }
                    }
                }
                .padding(RX.Space.s4)
                .rxCard()
            }

            VStack(alignment: .leading, spacing: RX.Space.s2) {
                HStack {
                    Text("Per-Server AI & MCP Access")
                        .font(.rxSectionTitle)
                        .foregroundStyle(.rxInk)
                    Spacer()
                    if !store.machineGroup.machines.isEmpty {
                        TextField("Filter servers", text: $accessSearch)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 200)
                        Menu("Set All") {
                            ForEach(RDMachine.AgentAccess.allCases) { access in
                                Button(access.localizedTitle) {
                                    for machine in store.machineGroup.machines {
                                        var updated = store.machineGroup[machine.id]
                                        updated.agentAccess = access
                                        store.machineGroup.insert(updated)
                                    }
                                }
                            }
                        }
                        .fixedSize()
                    }
                }

                if store.machineGroup.machines.isEmpty {
                    EmptyStateView("No saved servers", systemImage: "server.rack")
                        .rxCard()
                } else {
                    RXDividedStack {
                        ForEach(filteredMachines) { machine in
                            RXFormRow(LocalizedStringKey(machine.name), description: LocalizedStringKey("\(machine.remoteAddress):\(machine.remotePort)")) {
                                Picker("Access", selection: Binding(
                                    get: { machine.agentAccess },
                                    set: { newAccess in
                                        var updated = store.machineGroup[machine.id]
                                        updated.agentAccess = newAccess
                                        store.machineGroup.insert(updated)
                                    }
                                )) {
                                    ForEach(RDMachine.AgentAccess.allCases) { access in
                                        Text(access.localizedTitle).tag(access)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .fixedSize()
                            }
                        }
                    }
                    .padding(RX.Space.s4)
                    .rxCard()
                }
            }
        }
    }

    // MARK: - Activity Tab

    private var activitySection: some View {
        AgentActivitySettings()
            .padding(RX.Space.s4)
            .rxCard()
    }

    // MARK: - Actions & Banners

    private func statusBanner(
        isError: Bool,
        title: String,
        message: String,
        dismiss: @escaping () -> Void
    ) -> some View {
        let tint: Color = isError ? .rxDanger : .rxSuccess
        let bg: Color = tint.opacity(0.11)
        return HStack(alignment: .center, spacing: RX.Space.s3) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.rxBodyStrong)
                    .foregroundStyle(.rxInk)
                Text(message)
                    .font(.rxHelp)
                    .foregroundStyle(.rxInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.rxInkSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(RX.Space.s3)
        .background(bg, in: RoundedRectangle(cornerRadius: RX.Radius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RX.Radius.lg, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 1)
        )
    }

    private func runHandshakeTest() {
        isTestingHandshake = true
        Task {
            let res = await bridge.testMCPHandshake()
            handshakeResult = (res.ok, res.summary)
            isTestingHandshake = false
        }
    }

    private func installClients(_ clients: [MCPClientKind]) {
        var succeeded: [String] = []
        var errors: [String] = []
        for client in clients {
            do {
                try MCPClientInstaller.install(client)
                succeeded.append(client.displayName)
            } catch {
                errors.append("\(client.displayName): \(error.localizedDescription)")
            }
        }
        installVersion &+= 1
        if errors.isEmpty {
            installerNotice = (false, String(localized: "Installed Tamio MCP for \(succeeded.joined(separator: ", ")). Restart your client to reload MCP tools."))
        } else {
            installerNotice = (true, errors.joined(separator: "\n"))
        }
    }

    private func uninstallClient(_ client: MCPClientKind) {
        do {
            try MCPClientInstaller.uninstall(client)
            installVersion &+= 1
            installerNotice = (false, String(localized: "Removed Tamio MCP from \(client.displayName)."))
        } catch {
            installerNotice = (true, error.localizedDescription)
        }
    }

    private func installSkill(to directory: String) {
        if let err = bridge.installSkill(to: directory) {
            installerNotice = (true, err)
        } else {
            installVersion &+= 1
            installerNotice = (false, String(localized: "Installed Tamio skill in \(directory)/tamio."))
        }
    }

    private func removeSkill(from directory: String) {
        if let err = bridge.uninstallSkill(from: directory) {
            installerNotice = (true, err)
        } else {
            installVersion &+= 1
            installerNotice = (false, String(localized: "Removed Tamio skill from \(directory)/tamio."))
        }
    }
}

private extension MCPClientKind {
    var brandTint: Color {
        switch self {
        case .claudeCode, .claudeDesktop: Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: Color(red: 0.45, green: 0.56, blue: 1.0)
        case .cursor: .rxInk
        case .windsurf: Color(red: 0.04, green: 0.71, blue: 0.64)
        case .vsCode: Color(red: 0.14, green: 0.66, blue: 0.95)
        case .geminiCLI: Color(red: 0.25, green: 0.52, blue: 0.96)
        }
    }
}
