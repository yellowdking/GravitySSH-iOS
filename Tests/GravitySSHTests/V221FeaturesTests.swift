import Foundation
import SwiftUI
import XCTest
@testable import GravitySSH

final class V221FeaturesTests: XCTestCase {

    @MainActor
    private func makeCoordinator(tag: String, keyByte: String) async throws -> AppCoordinator {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("gssh-v221-\(tag)-\(UUID().uuidString)", isDirectory: true)
        let dataDir = rootDir.appendingPathComponent("data", isDirectory: true)
        let tempDir = rootDir.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        addTeardownBlock { try? fm.removeItem(at: rootDir) }
        let state = try await GravityCoreBridge.shared.initialize(
            dataDir: dataDir.path,
            tempDir: tempDir.path,
            deviceName: "XCTest-v221-\(tag)",
            appVersion: "2.4.0",
            deviceKeyHex: String(repeating: keyByte, count: 32)
        )
        let app = AppCoordinator()
        app.lock.lockState = state
        return app
    }

    @MainActor
    func testVersionConsistency221AndBuild20201() {
        let app = AppCoordinator()
        XCTAssertEqual(SettingsStore.fallbackVersion, "2.4.0")
        XCTAssertEqual(SettingsStore.buildNumber, 20400)
        XCTAssertEqual(app.settings.appVersion, "2.4.0")
        let bundleBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        if let bundleBuild, !bundleBuild.isEmpty {
            XCTAssertEqual(bundleBuild, "20400")
        }
    }

    @MainActor
    func testTerminalStatusClobberRaceGuardPreservesConnectedAndOsc7Cwd() {
        let rpcInfo = SessionInfo(
            sessionId: "sess-race-1",
            serverId: "srv-1",
            serverName: "Edge",
            host: "10.0.0.5",
            port: 2222,
            username: "ubuntu",
            status: "connecting",
            sftpReady: false,
            homeDir: "/home/ubuntu",
            currentDir: "/home/ubuntu"
        )
        let liveFromEvent = SessionInfo(
            sessionId: "sess-race-1",
            serverId: "srv-1",
            serverName: "Edge",
            host: "10.0.0.5",
            port: 2222,
            username: "ubuntu",
            status: "connected",
            sftpReady: true,
            homeDir: "/home/ubuntu",
            currentDir: "/var/www/app",
            error: ""
        )

        let (merged, resolvedCwd) = TerminalStore.mergeReturnedSessionInfo(
            rpcInfo: rpcInfo,
            existingLive: liveFromEvent,
            preferredInitialDir: "/home/ubuntu",
            recordedCwd: "/var/www/app"
        )
        XCTAssertEqual(merged.status, "connected")
        XCTAssertTrue(merged.sftpReady)
        XCTAssertEqual(merged.currentDir, "/var/www/app")
        XCTAssertEqual(resolvedCwd, "/var/www/app")

        // When no early session:status arrived yet, rpcInfo defaults cleanly
        let (fresh, freshCwd) = TerminalStore.mergeReturnedSessionInfo(
            rpcInfo: rpcInfo,
            existingLive: nil,
            preferredInitialDir: "/srv/deploy",
            recordedCwd: nil
        )
        XCTAssertEqual(fresh.status, "connecting")
        XCTAssertFalse(fresh.sftpReady)
        XCTAssertEqual(fresh.currentDir, "/srv/deploy")
        XCTAssertEqual(freshCwd, "/srv/deploy")
    }

    @MainActor
    func testSnapshotDateFormattingUsesLocalTimezoneFullTimestamp() {
        let utcTz = try! XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let shanghaiTz = try! XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))

        XCTAssertEqual(
            SnapshotsSectionView.formatLocalTime("2026-12-07T02:15:30Z", timeZone: utcTz),
            "2026-12-07 02:15:30"
        )
        XCTAssertEqual(
            SnapshotsSectionView.formatLocalTime("2026-12-07T02:15:30.456Z", timeZone: shanghaiTz),
            "2026-12-07 10:15:30"
        )
        XCTAssertEqual(SnapshotsSectionView.formatLocalTime("   ", timeZone: utcTz), "--")
    }

    @MainActor
    func testV221SyncSnapshotAndTunnelModelDecoding() throws {
        let overviewJSON = """
        {
          "localDeviceId":"dev-ios",
          "localDeviceLabel":"iPhone 16 Pro",
          "relay":{"mode":"default","officialUnlocked":true},
          "pairedDevices":[],
          "serverCount":4,
          "keyCount":2,
          "shortcutCount":7,
          "templateCount":5,
          "tunnelCount":3
        }
        """
        let ov = try JSONDecoder().decode(SyncOverview.self, from: Data(overviewJSON.utf8))
        XCTAssertEqual(ov.serverCount, 4)
        XCTAssertEqual(ov.keyCount, 2)
        XCTAssertEqual(ov.shortcutCount, 7)
        XCTAssertEqual(ov.templateCount, 5)
        XCTAssertEqual(ov.tunnelCount, 3)

        let previewJSON = """
        {
          "previewId":"pv-1",
          "schemaVersion":1,
          "sourcePlatform":"windows",
          "sourceDevice":"Workstation",
          "serverCount":3,
          "keyCount":1,
          "shortcutCount":6,
          "templateCount":4,
          "tunnelCount":2
        }
        """
        let pv = try JSONDecoder().decode(SyncReceivePreview.self, from: Data(previewJSON.utf8))
        XCTAssertEqual(pv.tunnelCount, 2)

        let inboxJSON = """
        {
          "itemId":"in-1",
          "msgId":"m-1",
          "senderDeviceId":"d-1",
          "serverCount":2,
          "keyCount":1,
          "shortcutCount":5,
          "templateCount":3,
          "tunnelCount":4
        }
        """
        let item = try JSONDecoder().decode(SyncInboxItem.self, from: Data(inboxJSON.utf8))
        XCTAssertEqual(item.tunnelCount, 4)

        let snapJSON = """
        {
          "id":"snap-1",
          "createdAt":"2026-12-07T08:00:00Z",
          "reason":"手动快照",
          "sizeBytes":1024,
          "serverCount":3,
          "keyCount":2,
          "shortcutCount":8,
          "templateCount":5,
          "tunnelCount":2
        }
        """
        let snap = try JSONDecoder().decode(VaultSnapshotInfo.self, from: Data(snapJSON.utf8))
        XCTAssertEqual(snap.shortcutCount, 8)
        XCTAssertEqual(snap.templateCount, 5)
        XCTAssertEqual(snap.tunnelCount, 2)

        // Random-port tunnel endpoint summary (listenPort == 0)
        let randomTunnel = TunnelView(
            id: "t-rand",
            serverId: "s-1",
            mode: "local",
            bindHost: "127.0.0.1",
            listenPort: 0,
            targetHost: "127.0.0.1",
            targetPort: 5432
        )
        XCTAssertEqual(randomTunnel.endpointSummary, "127.0.0.1:随机 → 127.0.0.1:5432")
    }

    @MainActor
    func testSettingsResetOpsSessionPruningPeerSftpDestinationAndEventRouting() async throws {
        let app = try await makeCoordinator(tag: "parity", keyByte: "c4")

        // SettingsStore.reset() restores default AppSettings
        var modified = app.settings.settings
        modified.terminalFontSize = 20
        modified.autoOpenSftp = true
        app.settings.settings = modified
        app.settings.updateResult = UpdateCheckResult(currentVersion: "2.4.0", latestVersion: "2.4.1", hasUpdate: true)
        app.settings.reset()
        XCTAssertEqual(app.settings.settings, AppSettings())
        XCTAssertNil(app.settings.updateResult)

        // OpsStore prunes closed sessions when TerminalStore.sessions changes
        app.terminal.sessions = [
            SessionInfo(sessionId: "s-keep", serverId: "srv-a", host: "10.0.0.1", status: "connected"),
            SessionInfo(sessionId: "s-drop", serverId: "srv-b", host: "10.0.0.2", status: "connected")
        ]
        app.ops.snapshotsBySession["s-keep"] = OpsSnapshot(dockerAvailable: true)
        app.ops.snapshotsBySession["s-drop"] = OpsSnapshot(dockerAvailable: false)
        app.terminal.sessions.removeAll { $0.sessionId == "s-drop" }
        XCTAssertNotNil(app.ops.snapshotsBySession["s-keep"])
        XCTAssertNil(app.ops.snapshotsBySession["s-drop"])

        // Peer SFTP default destination dir prefers connected session CWD, then defaultRemotePath, then /tmp
        let srvB = ServerView(id: "srv-b", name: "B", host: "10.0.0.2", defaultRemotePath: "/data/uploads")
        XCTAssertEqual(
            SftpPeerTransferSheet.defaultDestinationDir(
                for: srvB,
                srcSessionId: "s-keep",
                sessions: app.terminal.sessions,
                sessionCwds: app.terminal.sessionCwds
            ),
            "/data/uploads"
        )
        app.terminal.sessions.append(
            SessionInfo(sessionId: "s-b-live", serverId: "srv-b", host: "10.0.0.2", status: "connected", currentDir: "/var/opt")
        )
        app.terminal.sessionCwds["s-b-live"] = "/srv/live"
        XCTAssertEqual(
            SftpPeerTransferSheet.defaultDestinationDir(
                for: srvB,
                srcSessionId: "s-keep",
                sessions: app.terminal.sessions,
                sessionCwds: app.terminal.sessionCwds
            ),
            "/srv/live"
        )

        // CoreEventEnvelope "session:cwd" with "cwd" field & "sftp:peer-done" routing
        let cwdVerBefore = app.terminal.liveFollowedCwdVersion
        let cwdEvt = try JSONDecoder().decode(
            CoreEventEnvelope.self,
            from: Data(#"{"type":"session:cwd","sessionId":"s-keep","cwd":"/etc/systemd"}"#.utf8)
        )
        app.handleCoreEvent(cwdEvt)
        XCTAssertEqual(app.terminal.currentRemoteDir(for: "s-keep"), "/etc/systemd")
        XCTAssertEqual(app.terminal.liveFollowedCwdVersion, cwdVerBefore &+ 1)

        let peerVerBefore = app.sftp.peerDoneVersion
        let peerEvt = try JSONDecoder().decode(
            CoreEventEnvelope.self,
            from: Data(#"{"type":"sftp:peer-done","sessionId":"s-b-live","path":"/srv/live"}"#.utf8)
        )
        app.handleCoreEvent(peerEvt)
        XCTAssertEqual(app.sftp.peerDoneVersion, peerVerBefore &+ 1)
        XCTAssertEqual(app.sftp.lastPeerDoneSessionId, "s-b-live")
        XCTAssertEqual(app.sftp.lastPeerDoneDir, "/srv/live")

        // Background network handoff queues until scene returns to .active
        app.handleScenePhase(.background)
        await app.handleNetworkHandoff()
        XCTAssertTrue(app.pendingNetworkHandoff)
        app.handleScenePhase(.active)
        XCTAssertFalse(app.pendingNetworkHandoff)

        // Random port (listenPort == 0) tunnel save & latency invalidation on host/port edit
        let srvSaved = await app.hosts.saveServer(
            ServerSaveRequest(name: "Node1", host: "127.0.0.1", port: 22, username: "root", authType: .password, password: "pw")
        )
        XCTAssertTrue(srvSaved)
        let savedHost = try XCTUnwrap(app.hosts.servers.first)
        app.hosts.latencies[savedHost.id] = ServerLatencyResult(serverId: savedHost.id, reachable: true, latencyMs: 15)

        let randRule = TunnelRule(
            serverId: savedHost.id,
            name: "RandLocal",
            mode: "local",
            bindHost: "127.0.0.1",
            listenPort: 0,
            targetHost: "127.0.0.1",
            targetPort: 8080
        )
        let tunnelOK = await app.tunnels.saveTunnel(randRule)
        XCTAssertTrue(tunnelOK)
        XCTAssertEqual(app.tunnels.tunnels.first?.listenPort, 0)

        await app.sync.refreshOverview()
        XCTAssertEqual(app.sync.syncOverview.serverCount, 1)
        XCTAssertEqual(app.sync.syncOverview.tunnelCount, 1)

        var editReq = savedHost.toSaveRequest()
        editReq.port = 2222
        let editOK = await app.hosts.saveServer(editReq)
        XCTAssertTrue(editOK)
        XCTAssertNil(app.hosts.latencies[savedHost.id])

        // Deleting server refreshes tunnels and snapshots automatically
        await app.hosts.deleteServer(savedHost.id)
        XCTAssertTrue(app.tunnels.tunnels.isEmpty)
        XCTAssertFalse(app.snapshots.snapshots.isEmpty)
    }
}
