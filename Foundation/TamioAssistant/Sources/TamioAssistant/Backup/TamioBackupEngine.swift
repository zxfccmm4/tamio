//
//  TamioBackupEngine.swift
//  TamioAssistant
//
//  Unified cross-platform AES-256-GCM encrypted or plain JSON Export & Import
//  engine shared by macOS and iOS (100% `.tamiobackup.json` wire-compatible).
//

import CommonCrypto
import CryptoKit
import Foundation
import Security
import TamioModule

public struct TamioBackupOptions: Equatable, Sendable {
    public var includeServersAndCredentials = true
    public var includeSnippetsAndForwards = true
    public var includeAIProvidersAndKeys = true
    public var includeSkillsAndPreferences = true

    public init(
        includeServersAndCredentials: Bool = true,
        includeSnippetsAndForwards: Bool = true,
        includeAIProvidersAndKeys: Bool = true,
        includeSkillsAndPreferences: Bool = true
    ) {
        self.includeServersAndCredentials = includeServersAndCredentials
        self.includeSnippetsAndForwards = includeSnippetsAndForwards
        self.includeAIProvidersAndKeys = includeAIProvidersAndKeys
        self.includeSkillsAndPreferences = includeSkillsAndPreferences
    }

    public var hasAnySelection: Bool {
        includeServersAndCredentials
            || includeSnippetsAndForwards
            || includeAIProvidersAndKeys
            || includeSkillsAndPreferences
    }

    public var includesSecrets: Bool {
        includeServersAndCredentials || includeAIProvidersAndKeys
    }
}

public enum TamioBackupImportMode: String, CaseIterable, Identifiable, Sendable {
    case merge
    case replace

    public var id: String { rawValue }
}

public nonisolated struct TamioBackupPayload: Codable, Sendable {
    public static let currentVersion = 1

    public var version: Int = currentVersion
    public var exportedAt: Date = .init()
    public var appVersion: String = ""

    public var servers: [RDMachine] = []
    public var identities: [RDIdentity] = []
    public var snippets: [RDSnippet] = []
    public var portForwards: [RDPortForward] = []
    public var knownHosts: [KnownHostEntry] = []

    public var aiProviders: [AIProviderConfig] = []
    public var aiAPIKeys: [String: String] = [:]
    public var activeAISelection: AIActiveSelection?
    public var customSkills: [ServerOpsSkill] = []
    public var disabledBuiltInSkillIDs: [String] = []
    public var aiContextTokenBudget: Int?
    public var aiCrossSessionMemoryEnabled: Bool?

    public init(
        version: Int = currentVersion,
        exportedAt: Date = .init(),
        appVersion: String = "",
        servers: [RDMachine] = [],
        identities: [RDIdentity] = [],
        snippets: [RDSnippet] = [],
        portForwards: [RDPortForward] = [],
        knownHosts: [KnownHostEntry] = [],
        aiProviders: [AIProviderConfig] = [],
        aiAPIKeys: [String: String] = [:],
        activeAISelection: AIActiveSelection? = nil,
        customSkills: [ServerOpsSkill] = [],
        disabledBuiltInSkillIDs: [String] = [],
        aiContextTokenBudget: Int? = nil,
        aiCrossSessionMemoryEnabled: Bool? = nil
    ) {
        self.version = version
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.servers = servers
        self.identities = identities
        self.snippets = snippets
        self.portForwards = portForwards
        self.knownHosts = knownHosts
        self.aiProviders = aiProviders
        self.aiAPIKeys = aiAPIKeys
        self.activeAISelection = activeAISelection
        self.customSkills = customSkills
        self.disabledBuiltInSkillIDs = disabledBuiltInSkillIDs
        self.aiContextTokenBudget = aiContextTokenBudget
        self.aiCrossSessionMemoryEnabled = aiCrossSessionMemoryEnabled
    }
}

/// Top-level file wrapper written to `.tamiobackup.json`.
public nonisolated struct TamioBackupEnvelope: Codable, Sendable {
    public static let magic = "sb.moe.tamio.backup"
    public static let currentFormatVersion = 1

    public var format: String = magic
    public var version: Int = currentFormatVersion
    public var encrypted: Bool
    public var exportedAt: Date = .init()

    /// Present when `encrypted == true` (PBKDF2-HMAC-SHA256 + AES-256-GCM).
    public var salt: Data?
    public var rounds: Int?
    public var ciphertext: Data?

    /// Present when `encrypted == false`.
    public var payload: TamioBackupPayload?

    public init(
        format: String = magic,
        version: Int = currentFormatVersion,
        encrypted: Bool,
        exportedAt: Date = .init(),
        salt: Data? = nil,
        rounds: Int? = nil,
        ciphertext: Data? = nil,
        payload: TamioBackupPayload? = nil
    ) {
        self.format = format
        self.version = version
        self.encrypted = encrypted
        self.exportedAt = exportedAt
        self.salt = salt
        self.rounds = rounds
        self.ciphertext = ciphertext
        self.payload = payload
    }
}

public struct TamioBackupPreview: Sendable {
    public let exportedAt: Date
    public let appVersion: String
    public let wasEncrypted: Bool
    public let payload: TamioBackupPayload

    public init(exportedAt: Date, appVersion: String, wasEncrypted: Bool, payload: TamioBackupPayload) {
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.wasEncrypted = wasEncrypted
        self.payload = payload
    }

    public var serverCount: Int { payload.servers.count }
    public var sharedIdentityCount: Int { payload.identities.filter { !$0.isPrivate }.count }
    public var snippetCount: Int { payload.snippets.count }
    public var portForwardCount: Int { payload.portForwards.count }
    public var aiProviderCount: Int { payload.aiProviders.count }
    public var aiKeyCount: Int { payload.aiAPIKeys.count }
    public var customSkillCount: Int { payload.customSkills.count }
}

public enum TamioBackupInspectResult: Sendable {
    case ready(TamioBackupPreview)
    case needsPassphrase(TamioBackupEnvelope)
}

public enum TamioBackupError: LocalizedError, Sendable {
    case emptySelection
    case passphraseTooShort
    case invalidFile
    case wrongPassphrase
    case encryptionFailed

    public var errorDescription: String? {
        switch self {
        case .emptySelection:
            String(localized: "Select at least one category to export.")
        case .passphraseTooShort:
            String(localized: "Passphrase must be at least 4 characters.")
        case .invalidFile:
            String(localized: "This file is not a valid Tamio backup.")
        case .wrongPassphrase:
            String(localized: "Incorrect passphrase. Unable to decrypt this backup.")
        case .encryptionFailed:
            String(localized: "Failed to encrypt backup data.")
        }
    }
}

@MainActor
public enum TamioBackupEngine {
    private nonisolated static let pbkdf2Rounds = 100_000

    private static let filenameFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return formatter
    }()

    public static func suggestedFilename(now: Date = Date()) -> String {
        "Tamio-Backup-\(filenameFormatter.string(from: now)).tamiobackup.json"
    }

    /// Reads a user-picked or AirDropped backup file safely across security scopes
    /// and iCloud Drive file coordination.
    public static func readBackupData(from url: URL) throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        var coordinatorError: NSError?
        var readResult: Result<Data, Error>?

        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                readResult = try .success(Data(contentsOf: coordinatedURL))
            } catch {
                readResult = .failure(error)
            }
        }

        if let coordinatorError {
            throw coordinatorError
        }
        switch readResult {
        case let .success(data):
            return data
        case let .failure(error):
            throw error
        case nil:
            return try Data(contentsOf: url)
        }
    }

    public static func makeExportData(
        options: TamioBackupOptions,
        passphrase: String?
    ) throws -> Data {
        guard options.hasAnySelection else { throw TamioBackupError.emptySelection }

        let store = TamioStore.shared
        let providerStore = AIProviderStore.shared
        let skillStore = ServerOpsSkillStore.shared
        let assistant = ServerAssistant.shared

        var payload = TamioBackupPayload(
            exportedAt: Date(),
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.5.0"
        )

        if options.includeServersAndCredentials {
            payload.servers = store.machineGroup.machines
            payload.identities = store.identityGroup.identities
            payload.knownHosts = KnownHosts.shared.syncEntries()
        }
        if options.includeSnippetsAndForwards {
            payload.snippets = store.snippetGroup.snippets
            payload.portForwards = store.portForwardGroup.forwards
        }
        if options.includeAIProvidersAndKeys {
            payload.aiProviders = providerStore.providers
            payload.activeAISelection = providerStore.activeSelection
            var keys: [String: String] = [:]
            for provider in providerStore.providers {
                if let key = providerStore.apiKey(for: provider.id), !key.isEmpty {
                    keys[provider.id] = key
                }
            }
            payload.aiAPIKeys = keys
        }
        if options.includeSkillsAndPreferences {
            payload.customSkills = skillStore.skills.filter { !$0.isBuiltIn }
            payload.disabledBuiltInSkillIDs = skillStore.skills.filter { $0.isBuiltIn && !$0.isEnabled }.map(\.id)
            payload.aiContextTokenBudget = assistant.contextTokenBudget
            payload.aiCrossSessionMemoryEnabled = assistant.crossSessionMemoryEnabled
        }

        return try encodePayload(payload, passphrase: passphrase)
    }

    public nonisolated static func encodePayload(_ payload: TamioBackupPayload, passphrase: String?) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        let envelope: TamioBackupEnvelope
        if let passphrase {
            let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 4 else { throw TamioBackupError.passphraseTooShort }

            let plain = try encoder.encode(payload)
            let salt = randomSalt(count: 16)
            guard let key = deriveKey(passphrase: trimmed, salt: salt, rounds: pbkdf2Rounds),
                  let sealed = try? CryptoKit.AES.GCM.seal(plain, using: key).combined
            else {
                throw TamioBackupError.encryptionFailed
            }
            envelope = TamioBackupEnvelope(
                encrypted: true,
                exportedAt: payload.exportedAt,
                salt: salt,
                rounds: pbkdf2Rounds,
                ciphertext: sealed,
                payload: nil
            )
        } else {
            envelope = TamioBackupEnvelope(
                encrypted: false,
                exportedAt: payload.exportedAt,
                payload: payload
            )
        }

        return try encoder.encode(envelope)
    }

    public nonisolated static func inspect(data: Data) throws -> TamioBackupInspectResult {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let envelope = try? decoder.decode(TamioBackupEnvelope.self, from: data),
           envelope.format == TamioBackupEnvelope.magic
        {
            if envelope.encrypted {
                guard envelope.salt != nil, envelope.ciphertext != nil else {
                    throw TamioBackupError.invalidFile
                }
                return .needsPassphrase(envelope)
            }
            guard let payload = envelope.payload else { throw TamioBackupError.invalidFile }
            return .ready(
                TamioBackupPreview(
                    exportedAt: envelope.exportedAt,
                    appVersion: payload.appVersion,
                    wasEncrypted: false,
                    payload: payload
                )
            )
        }

        if let rawPayload = try? decoder.decode(TamioBackupPayload.self, from: data) {
            return .ready(
                TamioBackupPreview(
                    exportedAt: rawPayload.exportedAt,
                    appVersion: rawPayload.appVersion,
                    wasEncrypted: false,
                    payload: rawPayload
                )
            )
        }

        throw TamioBackupError.invalidFile
    }

    public nonisolated static func decrypt(envelope: TamioBackupEnvelope, passphrase: String) throws -> TamioBackupPreview {
        let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let salt = envelope.salt,
              let ciphertext = envelope.ciphertext
        else {
            throw TamioBackupError.invalidFile
        }
        let rounds = max(10000, min(envelope.rounds ?? pbkdf2Rounds, 500_000))
        guard let key = deriveKey(passphrase: trimmed, salt: salt, rounds: rounds),
              let box = try? CryptoKit.AES.GCM.SealedBox(combined: ciphertext),
              let plain = try? CryptoKit.AES.GCM.open(box, using: key)
        else {
            throw TamioBackupError.wrongPassphrase
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let payload = try? decoder.decode(TamioBackupPayload.self, from: plain) else {
            throw TamioBackupError.invalidFile
        }
        return TamioBackupPreview(
            exportedAt: envelope.exportedAt,
            appVersion: payload.appVersion,
            wasEncrypted: true,
            payload: payload
        )
    }

    public static func applyImport(
        _ payload: TamioBackupPayload,
        mode: TamioBackupImportMode
    ) {
        let replace = mode == .replace
        let store = TamioStore.shared

        // 1. SSH Identities (must precede servers so associatedIdentity resolves immediately)
        if replace || !payload.identities.isEmpty {
            var group = store.identityGroup
            if replace { group.items.removeAll() }
            for identity in payload.identities { group.insert(identity) }
            store.identityGroup = group
        }
        // 2. Servers
        if replace || !payload.servers.isEmpty {
            var group = store.machineGroup
            if replace { group.items.removeAll() }
            for server in payload.servers { group.insert(server) }
            store.machineGroup = group
        }
        // 3. Snippets
        if replace || !payload.snippets.isEmpty {
            var group = store.snippetGroup
            if replace { group.items.removeAll() }
            for snippet in payload.snippets { group.insert(snippet) }
            store.snippetGroup = group
        }
        // 4. Port Forwards
        if replace || !payload.portForwards.isEmpty {
            var group = store.portForwardGroup
            if replace { group.items.removeAll() }
            for forward in payload.portForwards { group.insert(forward) }
            store.portForwardGroup = group
        }
        // 5. Known Hosts
        if !payload.knownHosts.isEmpty {
            KnownHosts.shared.applySynced(put: payload.knownHosts, remove: [])
        }
        // 6. AI Providers & API Keys
        if replace || !payload.aiProviders.isEmpty || !payload.aiAPIKeys.isEmpty || payload.activeAISelection != nil {
            AIProviderStore.shared.importFromBackup(
                providers: payload.aiProviders,
                apiKeys: payload.aiAPIKeys,
                activeSelection: payload.activeAISelection,
                replaceExisting: replace
            )
        }
        // 7. Custom Ops Skills & Assistant Preferences
        if replace || !payload.customSkills.isEmpty || !payload.disabledBuiltInSkillIDs.isEmpty {
            ServerOpsSkillStore.shared.importFromBackup(
                customSkills: payload.customSkills,
                disabledBuiltInIDs: Set(payload.disabledBuiltInSkillIDs),
                replaceExisting: replace
            )
        }
        if let budget = payload.aiContextTokenBudget, budget >= 16000 {
            ServerAssistant.shared.contextTokenBudget = budget
        }
        if let memory = payload.aiCrossSessionMemoryEnabled {
            ServerAssistant.shared.crossSessionMemoryEnabled = memory
        }

        store.flushPendingWrites(wait: false)
    }

    // MARK: - Crypto Helpers

    private nonisolated static func randomSalt(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    /// RFC 2898 PBKDF2-HMAC-SHA256 via hardware-accelerated CommonCrypto
    /// (bit-for-bit compatible with existing `.tamiobackup.json` archives).
    nonisolated static func deriveKey(passphrase: String, salt: Data, rounds: Int) -> SymmetricKey? {
        let passwordData = Data(passphrase.utf8)
        guard !passwordData.isEmpty, rounds > 0 else { return nil }
        var derived = [UInt8](repeating: 0, count: 32)
        let status = passwordData.withUnsafeBytes { passRaw in
            salt.withUnsafeBytes { saltRaw in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passRaw.baseAddress?.assumingMemoryBound(to: Int8.self),
                    passwordData.count,
                    saltRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(rounds),
                    &derived,
                    derived.count
                )
            }
        }
        guard status == kCCSuccess else { return nil }
        return SymmetricKey(data: Data(derived))
    }
}
