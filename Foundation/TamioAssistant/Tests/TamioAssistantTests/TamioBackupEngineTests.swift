//
//  TamioBackupEngineTests.swift
//  TamioAssistantTests
//

import CryptoKit
import Foundation
@testable import TamioAssistant
import TamioModule
import Testing

struct TamioBackupEngineTests {
    @Test func pbkdf2MatchesReferenceHMACSHA256Derivation() {
        let passphrase = "tamio-backup-test-pass"
        let salt = Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16])
        let rounds = 2000

        // Reference pure-CryptoKit RFC 2898 PBKDF2-HMAC-SHA256 (previous implementation)
        let prfKey = SymmetricKey(data: Data(passphrase.utf8))
        var blockInput = salt
        blockInput.append(contentsOf: [0, 0, 0, 1])
        var u = Data(HMAC<SHA256>.authenticationCode(for: blockInput, using: prfKey))
        var expected = [UInt8](u)
        for _ in 1 ..< rounds {
            u = Data(HMAC<SHA256>.authenticationCode(for: u, using: prfKey))
            for i in 0 ..< expected.count { expected[i] ^= u[i] }
        }

        let actual = TamioBackupEngine.deriveKey(passphrase: passphrase, salt: salt, rounds: rounds)
        #expect(actual == SymmetricKey(data: Data(expected)))
    }

    @Test func encryptedAndPlainBackupRoundTrip() throws {
        let machine = RDMachine(remoteAddress: "10.0.0.42", remotePort: "22", name: "prod-web")
        let payload = TamioBackupPayload(appVersion: "0.9.0", servers: [machine])

        let encrypted = try TamioBackupEngine.encodePayload(payload, passphrase: "hunter2")
        let inspected = try TamioBackupEngine.inspect(data: encrypted)
        guard case let .needsPassphrase(envelope) = inspected else {
            Issue.record("Expected encrypted backup to require passphrase")
            return
        }
        let preview = try TamioBackupEngine.decrypt(envelope: envelope, passphrase: "hunter2")
        #expect(preview.wasEncrypted)
        #expect(preview.serverCount == 1)
        #expect(preview.payload.servers.first?.remoteAddress == "10.0.0.42")

        let plain = try TamioBackupEngine.encodePayload(payload, passphrase: nil)
        guard case let .ready(plainPreview) = try TamioBackupEngine.inspect(data: plain) else {
            Issue.record("Expected plain backup to inspect as ready")
            return
        }
        #expect(!plainPreview.wasEncrypted)
        #expect(plainPreview.serverCount == 1)
    }
}
