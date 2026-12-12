//
//  MCPClientInstaller.swift
//  Tamio (macOS)
//
//  Detects installed AI coding clients (Claude Code, Codex CLI, Cursor,
//  Claude Desktop, Windsurf, VS Code, Gemini CLI) and performs atomic,
//  non-destructive MCP client installation, path repair, and removal.
//

import Foundation

enum MCPClientKind: String, CaseIterable, Identifiable, Sendable {
    case claudeCode
    case codex
    case cursor
    case claudeDesktop
    case windsurf
    case vsCode
    case geminiCLI

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex CLI"
        case .cursor: "Cursor"
        case .claudeDesktop: "Claude Desktop"
        case .windsurf: "Windsurf"
        case .vsCode: "VS Code"
        case .geminiCLI: "Gemini CLI"
        }
    }

    var systemImage: String {
        switch self {
        case .claudeCode, .codex, .geminiCLI: "terminal"
        case .cursor, .windsurf, .vsCode: "chevron.left.forwardslash.chevron.right"
        case .claudeDesktop: "macwindow"
        }
    }

    var iconAssetName: String {
        switch self {
        case .claudeCode: "mcp-claude-code"
        case .codex: "mcp-codex"
        case .cursor: "mcp-cursor"
        case .claudeDesktop: "mcp-claude-desktop"
        case .windsurf: "mcp-windsurf"
        case .vsCode: "mcp-vscode"
        case .geminiCLI: "mcp-gemini"
        }
    }

    var isTemplateIcon: Bool {
        self == .cursor
    }

    var displayConfigPath: String {
        switch self {
        case .claudeCode: "~/.claude.json"
        case .codex: "~/.codex/config.toml"
        case .cursor: "~/.cursor/mcp.json"
        case .claudeDesktop: "~/Library/Application Support/Claude/claude_desktop_config.json"
        case .windsurf: "~/.codeium/windsurf/mcp_config.json"
        case .vsCode: "~/Library/Application Support/Code/User/mcp.json"
        case .geminiCLI: "~/.gemini/settings.json"
        }
    }

    var configURL: URL {
        URL(fileURLWithPath: (displayConfigPath as NSString).expandingTildeInPath)
    }

    /// Root dictionary key inside JSON config (`servers` for VS Code, `mcpServers` elsewhere).
    var jsonRootKey: String {
        self == .vsCode ? "servers" : "mcpServers"
    }

    var includesStdioTypeField: Bool {
        self == .claudeCode || self == .vsCode
    }

    var isTOML: Bool {
        self == .codex
    }

    /// Heuristic detection of whether the user has this client installed on their Mac.
    var isClientDetected: Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: configURL.path) { return true }
        let parentDir = configURL.deletingLastPathComponent().path
        switch self {
        case .claudeCode:
            return fm.fileExists(atPath: ("~/.claude" as NSString).expandingTildeInPath)
        case .codex:
            return fm.fileExists(atPath: parentDir)
        case .cursor:
            return fm.fileExists(atPath: "/Applications/Cursor.app") || fm.fileExists(atPath: parentDir)
        case .claudeDesktop:
            return fm.fileExists(atPath: "/Applications/Claude.app") || fm.fileExists(atPath: parentDir)
        case .windsurf:
            return fm.fileExists(atPath: "/Applications/Windsurf.app") || fm.fileExists(atPath: parentDir)
        case .vsCode:
            return fm.fileExists(atPath: "/Applications/Visual Studio Code.app") || fm.fileExists(atPath: parentDir)
        case .geminiCLI:
            return fm.fileExists(atPath: parentDir)
        }
    }
}

enum MCPInstallStatus: Equatable, Sendable {
    case installed
    case needsUpdate(existingCommand: String)
    case notInstalled(clientDetected: Bool)

    var isConfigured: Bool {
        switch self {
        case .installed, .needsUpdate: true
        case .notInstalled: false
        }
    }
}

@MainActor
enum MCPClientInstaller {
    static func status(for client: MCPClientKind, helperPath: String = AgentBridge.helperPath) -> MCPInstallStatus {
        statusOffMain(for: client, helperPath: helperPath)
    }

    nonisolated static func statusOffMain(for client: MCPClientKind, helperPath: String) -> MCPInstallStatus {
        let url = client.configURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .notInstalled(clientDetected: client.isClientDetected)
        }

        if client.isTOML {
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let command = existingTOMLCommand(in: text)
            else {
                return .notInstalled(clientDetected: client.isClientDetected)
            }
            return command == helperPath ? .installed : .needsUpdate(existingCommand: command)
        } else {
            guard let data = try? Data(contentsOf: url),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let servers = root[client.jsonRootKey] as? [String: Any],
                  let entry = servers["tamio"] as? [String: Any],
                  let command = entry["command"] as? String
            else {
                return .notInstalled(clientDetected: client.isClientDetected)
            }
            return command == helperPath ? .installed : .needsUpdate(existingCommand: command)
        }
    }

    @discardableResult
    static func install(_ client: MCPClientKind, helperPath: String = AgentBridge.helperPath) throws -> URL {
        let url = client.configURL
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        if client.isTOML {
            let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let updated = upsertCodexTOML(existing, helperPath: helperPath)
            try updated.write(to: url, atomically: true, encoding: .utf8)
        } else {
            var root: [String: Any] = [:]
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw NSError(domain: "MCPClientInstaller", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: String(localized: "Existing config file is not a valid JSON object: \(client.displayConfigPath)"),
                    ])
                }
                root = parsed
            }
            var servers = (root[client.jsonRootKey] as? [String: Any]) ?? [:]
            var entry: [String: Any] = ["command": helperPath]
            if client.includesStdioTypeField {
                entry["type"] = "stdio"
            }
            servers["tamio"] = entry
            root[client.jsonRootKey] = servers

            let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            var out = encoded
            out.append(0x0A)
            try out.write(to: url, options: .atomic)
        }
        return url
    }

    static func uninstall(_ client: MCPClientKind) throws {
        let url = client.configURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        if client.isTOML {
            let existing = try String(contentsOf: url, encoding: .utf8)
            let updated = removeCodexTOML(existing)
            try updated.write(to: url, atomically: true, encoding: .utf8)
        } else {
            let data = try Data(contentsOf: url)
            guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var servers = root[client.jsonRootKey] as? [String: Any]
            else { return }
            servers.removeValue(forKey: "tamio")
            root[client.jsonRootKey] = servers
            let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            var out = encoded
            out.append(0x0A)
            try out.write(to: url, options: .atomic)
        }
    }

    static func configSnippet(for client: MCPClientKind, helperPath: String = AgentBridge.helperPath) -> String {
        if client.isTOML {
            return """
            [mcp_servers.tamio]
            command = "\(tomlEscape(helperPath))"
            """
        }
        let typeLine = client.includesStdioTypeField ? "\n      \"type\": \"stdio\"," : ""
        return """
        {
          "\(client.jsonRootKey)": {
            "tamio": {\(typeLine)
              "command": "\(jsonEscape(helperPath))"
            }
          }
        }
        """
    }

    // MARK: - TOML Helpers (Codex CLI)

    private nonisolated static func existingTOMLCommand(in text: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
        var inTamioSection = false
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                inTamioSection = (trimmed == "[mcp_servers.tamio]")
                continue
            }
            if inTamioSection, !trimmed.hasPrefix("#"), let eq = trimmed.firstIndex(of: "=") {
                let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
                if key == "command" {
                    var value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                    if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                        value = String(value.dropFirst().dropLast())
                    }
                    return value.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
                }
            }
        }
        return nil
    }

    private static func upsertCodexTOML(_ existing: String, helperPath: String) -> String {
        let cleaned = removeCodexTOML(existing).trimmingCharacters(in: .newlines)
        let block = """
        [mcp_servers.tamio]
        command = "\(tomlEscape(helperPath))"
        """
        if cleaned.isEmpty {
            return block + "\n"
        }
        return cleaned + "\n\n" + block + "\n"
    }

    private static func removeCodexTOML(_ existing: String) -> String {
        let lines = existing.components(separatedBy: .newlines)
        var kept: [String] = []
        var skipping = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                if trimmed == "[mcp_servers.tamio]" || trimmed.hasPrefix("[mcp_servers.tamio.") {
                    skipping = true
                    continue
                } else {
                    skipping = false
                }
            }
            if !skipping {
                kept.append(line)
            }
        }
        return kept.joined(separator: "\n")
    }

    private static func tomlEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func jsonEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
