//
//  SSHConnectionPoolTests.swift
//  TamioModuleTests
//

import Foundation
@testable import TamioModule
import XCTest

final class SSHConnectionPoolTests: XCTestCase {
    func testPoolKeyChangesOnHostOrCredentialMutations() {
        let baseMachine = RDMachine(
            remoteAddress: "10.0.0.10",
            remotePort: "22",
            name: "web-1"
        )
        let baseIdentity = RDIdentity(
            username: "deploy",
            password: "secret-1",
            privateKey: "",
            publicKey: ""
        )

        let baseKey = SSHConnectionPool.PoolKey(machine: baseMachine, identity: baseIdentity, resolveJumpChain: { _ in [] })

        // Changing host port invalidates pool key.
        var differentPort = baseMachine
        differentPort.remotePort = "2222"
        XCTAssertNotEqual(
            baseKey,
            SSHConnectionPool.PoolKey(machine: differentPort, identity: baseIdentity, resolveJumpChain: { _ in [] })
        )

        // Changing password invalidates pool key without exposing plaintext in fingerprint.
        var differentPassword = baseIdentity
        differentPassword.password = "secret-2"
        let passwordKey = SSHConnectionPool.PoolKey(machine: baseMachine, identity: differentPassword, resolveJumpChain: { _ in [] })
        XCTAssertNotEqual(baseKey, passwordKey)
        XCTAssertFalse(passwordKey.fingerprint.contains("secret-2"))

        // Changing jump hop credentials invalidates pool key.
        let hopID = UUID()
        var jumped = baseMachine
        jumped.jumpHostIDs = [hopID]
        let hopA = RDMachine(id: hopID, remoteAddress: "10.0.0.1", remotePort: "22", name: "bastion")
        var hopB = hopA
        hopB.remotePort = "2200"
        let keyA = SSHConnectionPool.PoolKey(machine: jumped, identity: baseIdentity, resolveJumpChain: { _ in [(hopA, nil)] })
        let keyB = SSHConnectionPool.PoolKey(machine: jumped, identity: baseIdentity, resolveJumpChain: { _ in [(hopB, nil)] })
        XCTAssertNotEqual(keyA, keyB)
    }

    func testUTF8TailStaysWithinByteBudgetOnMultibyteText() {
        // Each CJK character is 3 UTF-8 bytes; emoji is 4 UTF-8 bytes.
        let text = "abc测试中文🚀end"
        XCTAssertEqual(AgentRunner.utf8Tail(text, maxBytes: 100), text)
        XCTAssertEqual(AgentRunner.utf8Tail(text, maxBytes: 3), "end")

        // 5 bytes from end cuts inside the 4-byte emoji (🚀 + "end" = 7 bytes),
        // so utf8Tail must advance to a clean UTF-8 boundary ("end", 3 bytes <= 5).
        let clipped5 = AgentRunner.utf8Tail(text, maxBytes: 5)
        XCTAssertEqual(clipped5, "end")
        XCTAssertLessThanOrEqual(clipped5.utf8.count, 5)

        // 7 bytes fits 🚀 + "end" exactly.
        let clipped7 = AgentRunner.utf8Tail(text, maxBytes: 7)
        XCTAssertEqual(clipped7, "🚀end")
        XCTAssertEqual(clipped7.utf8.count, 7)

        // 10 bytes fits 文 + 🚀 + "end" (3 + 4 + 3 = 10).
        let clipped10 = AgentRunner.utf8Tail(text, maxBytes: 10)
        XCTAssertEqual(clipped10, "文🚀end")
        XCTAssertEqual(clipped10.utf8.count, 10)
    }
}
