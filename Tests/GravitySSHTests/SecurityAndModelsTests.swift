import CryptoKit
import Foundation
import UIKit
import XCTest
@testable import GravitySSH

final class SecurityAndModelsTests: XCTestCase {

    func testGravityCoreInitAndVaultCRUD() async throws {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("gssh-xctest-\(UUID().uuidString)", isDirectory: true)
        let dataDir = rootDir.appendingPathComponent("data", isDirectory: true)
        let tempDir = rootDir.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: rootDir)
        }

        let deviceKeyHex = String(repeating: "a5", count: 32)
        let initState = try await GravityCoreBridge.shared.initialize(
            dataDir: dataDir.path, tempDir: tempDir.path,
            deviceName: "XCTest-iPhone", appVersion: "2.5.4", deviceKeyHex: deviceKeyHex
        )
        XCTAssertFalse(initState.locked)
        XCTAssertFalse(initState.hasPassword)

        // 1. Server CRUD
        let saveReq = ServerSaveRequest(
            name: "Prod-HK", group: "香港", color: "#38BDF8", host: "10.20.30.40",
            port: 2222, username: "ubuntu", authType: .password, password: "S3cretServerPassword!"
        )
        let savedServer: ServerView = try await GravityCoreBridge.shared.call("saveServer", saveReq)
        XCTAssertFalse(savedServer.id.isEmpty)
        XCTAssertEqual(savedServer.name, "Prod-HK")
        XCTAssertEqual(savedServer.port, 2222)
        XCTAssertTrue(savedServer.hasPassword)

        let listedServers: [ServerView] = try await GravityCoreBridge.shared.callEmpty("listServers")
        XCTAssertTrue(listedServers.contains(where: { $0.id == savedServer.id && $0.host == "10.20.30.40" }))

        // 2. Settings persistence
        var customSettings = AppSettings()
        customSettings.terminalFontSize = 18
        customSettings.pasteGuardEnabled = false
        let updatedSettings: AppSettings = try await GravityCoreBridge.shared.call("saveSettings", customSettings)
        XCTAssertEqual(updatedSettings.terminalFontSize, 18)
        XCTAssertFalse(updatedSettings.pasteGuardEnabled)

        let fetchedSettings: AppSettings = try await GravityCoreBridge.shared.callEmpty("getSettings")
        XCTAssertEqual(fetchedSettings.terminalFontSize, 18)
        XCTAssertFalse(fetchedSettings.pasteGuardEnabled)

        // 3. Ed25519 Key generation & Sync Overview when linked against Go GravityCore
        XCTAssertTrue(GravityCoreBridge.isNativeCoreLinked, "GravityCore static XCFramework must be linked")
        if GravityCoreBridge.isNativeCoreLinked {
            struct GenKeyReq: Codable, Sendable {
                let name: String
                let algorithm: String
                let passphrase: String
                let comment: String
            }
            let generatedKey: SSHKeyMeta = try await GravityCoreBridge.shared.call(
                "generateSSHKey",
                GenKeyReq(name: "CI-Ed25519", algorithm: "ed25519", passphrase: "", comment: "xctest")
            )
            XCTAssertFalse(generatedKey.id.isEmpty)
            XCTAssertTrue(generatedKey.publicKey.hasPrefix("ssh-ed25519 "))
            XCTAssertTrue(generatedKey.fingerprint.hasPrefix("SHA256:"))

            let syncOv: SyncOverview = try await GravityCoreBridge.shared.callEmpty("getSyncOverview")
            XCTAssertEqual(syncOv.relay.mode, "disabled")
            XCTAssertFalse(syncOv.relay.officialUnlocked)
            XCTAssertFalse(syncOv.localDeviceId.isEmpty)

            do {
                let _: SyncRelayStatus = try await GravityCoreBridge.shared.call(
                    "unlockOfficialSyncRelay",
                    ["code": "wrong-code"]
                )
                XCTFail("Expected wrong official relay unlock code to fail")
            } catch {
                XCTAssertEqual(error.localizedDescription, "口令错误")
            }

            let unlockedRelay: SyncRelayStatus = try await GravityCoreBridge.shared.call(
                "unlockOfficialSyncRelay",
                ["code": "1001xxbox"]
            )
            XCTAssertEqual(unlockedRelay.mode, "default")
            XCTAssertTrue(unlockedRelay.officialUnlocked)

            let _: Bool = try await GravityCoreBridge.shared.call("deleteSSHKey", ["id": generatedKey.id])
        }

        // 4. Master Password set -> lock -> reject wrong password -> unlock -> remove password
        let setPwOK: Bool = try await GravityCoreBridge.shared.call(
            "setVaultPassword",
            ["currentPassword": "", "newPassword": "Master#Password2026"]
        )
        XCTAssertTrue(setPwOK)

        let afterSetState: VaultLockState = try await GravityCoreBridge.shared.callEmpty("getVaultLockState")
        XCTAssertTrue(afterSetState.hasPassword)
        XCTAssertFalse(afterSetState.locked)

        let lockOK: Bool = try await GravityCoreBridge.shared.callEmpty("lockVault")
        XCTAssertTrue(lockOK)

        let lockedState: VaultLockState = try await GravityCoreBridge.shared.callEmpty("getVaultLockState")
        XCTAssertTrue(lockedState.locked)

        do {
            let _: Bool = try await GravityCoreBridge.shared.call("unlockVault", ["password": "WrongPassword"])
            XCTFail("Expected wrong master password to fail")
        } catch {
            // Expected failure on invalid password
        }

        let unlockOK: Bool = try await GravityCoreBridge.shared.call("unlockVault", ["password": "Master#Password2026"])
        XCTAssertTrue(unlockOK)

        let serversAfterUnlock: [ServerView] = try await GravityCoreBridge.shared.callEmpty("listServers")
        XCTAssertTrue(serversAfterUnlock.contains(where: { $0.id == savedServer.id }))

        let clearPwOK: Bool = try await GravityCoreBridge.shared.call(
            "setVaultPassword",
            ["currentPassword": "Master#Password2026", "newPassword": ""]
        )
        XCTAssertTrue(clearPwOK)

        let delOK: Bool = try await GravityCoreBridge.shared.call("deleteServer", ["id": savedServer.id])
        XCTAssertTrue(delOK)
    }

    func testRelayDisplayFormatterRedactsSecretsAndDefault() {
        let disabledRelay = SyncRelayStatus()
        XCTAssertEqual(disabledRelay.mode, "disabled")
        XCTAssertFalse(disabledRelay.officialUnlocked)
        XCTAssertEqual(RelayDisplayFormatter.summary(for: disabledRelay), "未配置中继")

        let defaultRelay = SyncRelayStatus(
            mode: "default",
            officialUnlocked: true,
            endpoint: "https://198.51.100.10:54843#k=SECRET_KEY_MATERIAL",
            redactedUri: "synctool://relay?h=198.51.100.10:54843"
        )
        XCTAssertEqual(RelayDisplayFormatter.summary(for: defaultRelay), "官方默认中继")

        let customURLRelay = SyncRelayStatus(
            mode: "custom",
            endpoint: "https://relay.example.com:54843#k=SUPER_SECRET_TOKEN",
            redactedUri: ""
        )
        let summary1 = RelayDisplayFormatter.summary(for: customURLRelay)
        XCTAssertEqual(summary1, "relay.example.com:54843")
        XCTAssertFalse(summary1.contains("SUPER_SECRET"))
        XCTAssertFalse(summary1.contains("#"))

        let customSynctoolURI = SyncRelayStatus(
            mode: "custom",
            endpoint: "",
            redactedUri: "synctool://relay?h=203.0.113.42:54843&pin=abc#k=NEVER_LEAK"
        )
        let summary2 = RelayDisplayFormatter.summary(for: customSynctoolURI)
        XCTAssertEqual(summary2, "203.0.113.42:54843")
        XCTAssertFalse(summary2.contains("NEVER_LEAK"))

        let emptyCustom = SyncRelayStatus(mode: "custom", endpoint: "", redactedUri: "")
        XCTAssertEqual(RelayDisplayFormatter.summary(for: emptyCustom), "自定义中继")
    }

    func testSyncQRValidationAndAdaptiveCorrectionLevel() {
        let shortPayload = String(repeating: "A", count: 110)
        let longPayload = String(repeating: "A", count: 111)
        XCTAssertEqual(SyncQRCodeView.correctionLevel(for: shortPayload), "M")
        XCTAssertEqual(SyncQRCodeView.correctionLevel(for: longPayload), "L")
        XCTAssertNotNil(SyncQRCodeView.renderQRImage(payload: "synctool://pair?r=ABCD2345#s=xyz"))

        switch SyncQRKind.relay.validate("  synctool://relay?h=1.2.3.4:54843#k=secret  ") {
        case .success(let uri):
            XCTAssertEqual(uri, "synctool://relay?h=1.2.3.4:54843#k=secret")
        case .failure(let err):
            XCTFail("Unexpected relay QR rejection: \(err)")
        }

        if case .success = SyncQRKind.relay.validate("synctool://pair?r=ABCD2345") {
            XCTFail("Relay scanner must reject pair QR")
        }

        if case .success = SyncQRKind.pair.validate("synctool://relay?h=1.2.3.4:54843") {
            XCTFail("Pair scanner must reject relay QR")
        }

        switch SyncQRKind.pair.validate("abcd-2345") {
        case .success(let code):
            XCTAssertEqual(SyncFormatters.roomCode(code), "ABCD-2345")
        case .failure(let err):
            XCTFail("Expected 8-char room code to pass validation: \(err)")
        }

        XCTAssertEqual(
            SyncFormatters.redactFragment("中继连接失败: synctool://relay?h=1.2.3.4#k=topsecret"),
            "中继连接失败: synctool://relay?h=1.2.3.4"
        )

        // Wrapped multi-line synctool:// URIs copied from mobile terminals must strip ASCII whitespace.
        let wrappedRelay = "  SYNCTOOL://relay?v=1&\r\nu=https%3A%2F%2F1.2.3.4%3A54843\t &pin=abc\n #k=secret  "
        switch SyncQRKind.relay.validate(wrappedRelay) {
        case .success(let uri):
            XCTAssertEqual(uri, "SYNCTOOL://relay?v=1&u=https%3A%2F%2F1.2.3.4%3A54843&pin=abc#k=secret")
        case .failure(let err):
            XCTFail("Expected wrapped relay URI to normalize cleanly: \(err)")
        }

        let wrappedPair = "\n  synctool://pair?v=1&r=\r\nABCD2345\t #s=PAIRSECRET \n"
        switch SyncQRKind.pair.validate(wrappedPair) {
        case .success(let uri):
            XCTAssertEqual(uri, "synctool://pair?v=1&r=ABCD2345#s=PAIRSECRET")
        case .failure(let err):
            XCTFail("Expected wrapped pair URI to normalize cleanly: \(err)")
        }

        XCTAssertEqual(SyncInputNormalizer.normalize("  abcd-2345  "), "abcd-2345")
    }

    func testSyncFlowIsActiveFlowAndInboxSchemaErrorDecoding() throws {
        for activeState in ["waiting_peer", "awaiting_sas_input", "awaiting_sas_confirm", "transferring"] {
            XCTAssertTrue(SyncFlowStatus(state: activeState).isActiveFlow, "Expected \(activeState) to be active")
        }
        for terminalState in ["ready_preview", "completed", "error", "cancelled", ""] {
            XCTAssertFalse(SyncFlowStatus(state: terminalState).isActiveFlow, "Expected \(terminalState) to be terminal")
        }

        let rawItem = """
        {"itemId":"i-1","msgId":"m-1","senderDeviceId":"dev-1","pairingBroken":false,"errorMessage":"不支持的数据格式"}
        """
        let decoded = try JSONDecoder().decode(SyncInboxItem.self, from: Data(rawItem.utf8))
        XCTAssertFalse(decoded.pairingBroken)
        XCTAssertEqual(decoded.errorMessage, "不支持的数据格式")
    }

    func testKnownHostsFileParserAndFlexibleJSONDecoding() throws {
        let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("kh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let fakeKeyB64 = Data("ssh-ed25519-test-public-key-blob".utf8).base64EncodedString()
        let sampleKnownHosts = """
        # comment line
        192.168.1.10 ssh-ed25519 \(fakeKeyB64)
        [10.0.0.8]:2222 ecdsa-sha2-nistp256 \(fakeKeyB64)
        @revoked 10.0.0.99 ssh-ed25519 \(fakeKeyB64)
        |1|hashedsalt|hashedhost ssh-ed25519 \(fakeKeyB64)
        """
        try sampleKnownHosts.write(to: tmpFile, atomically: true, encoding: .utf8)

        let entries = SSHCacheEntry.parseKnownHostsFile(at: tmpFile.path)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].host, "192.168.1.10")
        XCTAssertEqual(entries[0].port, 22)
        XCTAssertEqual(entries[0].hostPort, "192.168.1.10")
        XCTAssertTrue(entries[0].fingerprint.hasPrefix("SHA256:"))

        XCTAssertEqual(entries[1].host, "10.0.0.8")
        XCTAssertEqual(entries[1].port, 2222)
        XCTAssertEqual(entries[1].hostPort, "10.0.0.8:2222")

        let jsonContractShape = """
        {"path":"\(tmpFile.path.replacingOccurrences(of: "\\", with: "\\\\"))","count":4,"entries":[]}
        """
        let decoded = try JSONDecoder().decode(SSHCacheInfo.self, from: Data(jsonContractShape.utf8))
        XCTAssertEqual(decoded.count, 4)
        XCTAssertEqual(decoded.entries.count, 2)
    }

    @MainActor
    func testSyncFormattersCachedDateParsingAndKeyboardOverlapFallback() {
        XCTAssertEqual(SyncFormatters.shortEpoch(0), "--")
        XCTAssertNotEqual(SyncFormatters.shortEpoch(1_735_689_600), "--")
        XCTAssertEqual(
            SyncFormatters.shortEpoch(1_735_689_600),
            SyncFormatters.shortEpoch(1_735_689_600_000)
        )
        XCTAssertNotNil(SyncFormatters.parseISODate("2026-12-06T08:00:00Z"))
        XCTAssertNotNil(SyncFormatters.parseISODate("2026-12-06T08:00:00.125Z"))
        XCTAssertNil(SyncFormatters.parseISODate(""))
        XCTAssertNil(SyncFormatters.parseISODate("not-a-date"))

        let emptyNote = Notification(name: UIResponder.keyboardWillChangeFrameNotification)
        XCTAssertEqual(AgKeyboard.overlapHeight(for: emptyNote), 0)
    }

    func testRelayUnlockTapCounterSevenTapsAndWindowReset() throws {
        var counter = RelayUnlockTapCounter()
        for i in 1...6 {
            XCTAssertFalse(counter.registerTap(now: Double(i) * 0.4), "Tap \(i) should not unlock yet")
            XCTAssertEqual(counter.count, i)
        }
        // 7th tap within 3.0s interval triggers unlock and resets counter
        XCTAssertTrue(counter.registerTap(now: 2.8))
        XCTAssertEqual(counter.count, 0)
        XCTAssertNil(counter.lastTapAt)

        // Timeout (> 3.0s) resets streak back to 1
        for i in 0..<6 {
            XCTAssertFalse(counter.registerTap(now: 10.0 + Double(i) * 0.5))
        }
        XCTAssertEqual(counter.count, 6)
        // Gap of 3.1s (> 3.0s) resets count to 1 instead of triggering 7th tap
        XCTAssertFalse(counter.registerTap(now: 15.6))
        XCTAssertEqual(counter.count, 1)
        for i in 1...5 {
            XCTAssertFalse(counter.registerTap(now: 15.6 + Double(i) * 0.3))
        }
        XCTAssertTrue(counter.registerTap(now: 17.4))

        // Backward-compatible SyncRelayStatus JSON decoding defaults
        let minimalRelay = try JSONDecoder().decode(SyncRelayStatus.self, from: Data("{}".utf8))
        XCTAssertEqual(minimalRelay.mode, "disabled")
        XCTAssertFalse(minimalRelay.officialUnlocked)
    }

    // MARK: - Slice stores

    @MainActor
    private func makeCoordinator(tag: String, keyByte: String) async throws -> AppCoordinator {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("gssh-store-\(tag)-\(UUID().uuidString)", isDirectory: true)
        let dataDir = rootDir.appendingPathComponent("data", isDirectory: true)
        let tempDir = rootDir.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        addTeardownBlock { try? fm.removeItem(at: rootDir) }
        let state = try await GravityCoreBridge.shared.initialize(
            dataDir: dataDir.path, tempDir: tempDir.path,
            deviceName: "XCTest-\(tag)", appVersion: "2.5.4",
            deviceKeyHex: String(repeating: keyByte, count: 32)
        )
        let app = AppCoordinator()
        app.lock.lockState = state
        return app
    }

    @MainActor
    func testLockStorePasswordLockUnlockCycle() async throws {
        let app = try await makeCoordinator(tag: "lock", keyByte: "a1")
        XCTAssertFalse(app.lock.isLocked)

        let setOK = await app.lock.setMasterPassword(current: "", newPassword: "master-pw-1")
        XCTAssertTrue(setOK)
        XCTAssertTrue(app.lock.lockState.hasPassword)

        await app.lock.lockNow()
        XCTAssertTrue(app.lock.isLocked)

        let wrong = await app.lock.unlockWithPassword("wrong-pw")
        XCTAssertFalse(wrong)
        XCTAssertTrue(app.lock.isLocked)

        let right = await app.lock.unlockWithPassword("master-pw-1")
        XCTAssertTrue(right)
        XCTAssertFalse(app.lock.isLocked)

        let removed = await app.lock.setMasterPassword(current: "master-pw-1", newPassword: "")
        XCTAssertTrue(removed)
        XCTAssertFalse(app.lock.lockState.hasPassword)

        app.lock.setAutoLockMinutes(7)
        XCTAssertEqual(app.lock.autoLockMinutes, 0)
        app.lock.setAutoLockMinutes(15)
        XCTAssertEqual(app.lock.autoLockMinutes, 15)
    }

    @MainActor
    func testHostsStoreSaveListDelete() async throws {
        let app = try await makeCoordinator(tag: "hosts", keyByte: "a2")
        let req = ServerSaveRequest(
            name: "Edge-1", group: "HK", color: "#38BDF8", host: "198.51.100.7",
            port: 2200, username: "ops", authType: .password, password: "pw-edge"
        )
        let ok = await app.hosts.saveServer(req)
        XCTAssertTrue(ok)
        XCTAssertEqual(app.toast.toast?.text, "已保存主机")
        let saved = try XCTUnwrap(app.hosts.servers.first(where: { $0.name == "Edge-1" }))
        XCTAssertEqual(saved.port, 2200)

        await app.hosts.deleteServer(saved.id)
        XCTAssertFalse(app.hosts.servers.contains(where: { $0.id == saved.id }))
    }

    @MainActor
    func testDiagnosticsStoreRefreshExportClear() async throws {
        let app = try await makeCoordinator(tag: "diag", keyByte: "a3")
        await app.diagnostics.refresh()
        XCTAssertGreaterThanOrEqual(app.diagnostics.summary.totalRecorded, 0)
        let text = await app.diagnostics.exportText()
        XCTAssertNotNil(text)
        await app.diagnostics.clear()
        XCTAssertEqual(app.diagnostics.summary.errorCount, 0)
        XCTAssertTrue(app.diagnostics.summary.entries.isEmpty)
    }

    @MainActor
    func testSyncStoreSevenTapUnlockCounterAndFlowEvents() throws {
        let app = AppCoordinator()
        for _ in 0..<6 { XCTAssertFalse(app.sync.registerRelayUnlockTap()) }
        XCTAssertTrue(app.sync.registerRelayUnlockTap())
        XCTAssertFalse(app.sync.registerRelayUnlockTap())
        app.sync.resetRelayUnlockTaps()

        let flowJSON = #"{"type":"sync:flow","status":{"sessionId":"f-1","state":"waiting_peer"}}"#
        let env = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(flowJSON.utf8))
        app.handleCoreEvent(env)
        XCTAssertEqual(app.sync.activeSyncFlow?.sessionId, "f-1")
    }

    @MainActor
    func testLockCleanupClearsEverySliceStore() {
        let app = AppCoordinator()
        app.terminal.sessions = [
            SessionInfo(sessionId: "s-1", host: "h1", status: "connected"),
            SessionInfo(sessionId: "s-2", host: "h2", status: "connected")
        ]
        app.terminal.activeSessionId = "s-1"
        app.terminal.broadcastEnabled = true
        app.hosts.servers = [ServerView(id: "h-1", name: "n", host: "h", username: "u")]
        app.hosts.latencies["h-1"] = ServerLatencyResult(serverId: "h-1", reachable: true, latencyMs: 18)
        app.keys.sshKeys = [SSHKeyMeta(id: "k-1", name: "k")]
        app.sftp.activeTransfers["t-1"] = TransferProgress(transferId: "t-1", sessionId: "s-1", status: "running")
        app.tunnels.tunnels = [TunnelView(id: "tn-1", serverId: "h-1", status: "running")]
        app.ops.snapshotsBySession["s-1"] = OpsSnapshot(dockerAvailable: true)
        app.batch.results = [BatchExecResult(serverId: "h-1", ok: true, durationMs: 12)]
        app.snapshots.snapshots = [VaultSnapshotInfo(id: "sn-1", serverCount: 1)]
        let before = app.lock.loadEpoch

        app.lock.applyLockedUICleanup()

        XCTAssertTrue(app.lock.isLocked)
        XCTAssertEqual(app.lock.loadEpoch, before &+ 1)
        XCTAssertTrue(app.terminal.sessions.isEmpty)
        XCTAssertNil(app.terminal.activeSessionId)
        XCTAssertFalse(app.terminal.broadcastEnabled)
        XCTAssertTrue(app.hosts.servers.isEmpty)
        XCTAssertTrue(app.hosts.latencies.isEmpty)
        XCTAssertTrue(app.keys.sshKeys.isEmpty)
        XCTAssertTrue(app.sftp.activeTransfers.isEmpty)
        XCTAssertTrue(app.tunnels.tunnels.isEmpty)
        XCTAssertTrue(app.ops.snapshotsBySession.isEmpty)
        XCTAssertTrue(app.batch.results.isEmpty)
        XCTAssertTrue(app.snapshots.snapshots.isEmpty)
    }
}
