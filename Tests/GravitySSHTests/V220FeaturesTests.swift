import Foundation
import XCTest
@testable import GravitySSH

final class V220FeaturesTests: XCTestCase {

    @MainActor
    private func makeCoordinator(tag: String, keyByte: String) async throws -> AppCoordinator {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("gssh-v220-\(tag)-\(UUID().uuidString)", isDirectory: true)
        let dataDir = rootDir.appendingPathComponent("data", isDirectory: true)
        let tempDir = rootDir.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        addTeardownBlock { try? fm.removeItem(at: rootDir) }
        let state = try await GravityCoreBridge.shared.initialize(
            dataDir: dataDir.path,
            tempDir: tempDir.path,
            deviceName: "XCTest-v220-\(tag)",
            appVersion: "2.5.1",
            deviceKeyHex: String(repeating: keyByte, count: 32)
        )
        let app = AppCoordinator()
        app.lock.lockState = state
        return app
    }

    func testLegacyAndV220ModelDecodingAndDTOContract() throws {
        // Legacy v2.1.0 ServerView & ServerSaveRequest JSON without tmux fields must default safely
        let legacyServerJSON = """
        {"id":"srv-1","name":"Legacy","host":"10.0.0.1","port":22,"username":"root","authType":"password","hasPassword":true}
        """
        let legacyView = try JSONDecoder().decode(ServerView.self, from: Data(legacyServerJSON.utf8))
        XCTAssertFalse(legacyView.tmuxAutoAttach)
        XCTAssertEqual(legacyView.tmuxSessionName, "")

        let legacyReqJSON = """
        {"id":"srv-1","name":"Legacy","host":"10.0.0.1","port":22,"username":"root","authType":"password"}
        """
        let legacyReq = try JSONDecoder().decode(ServerSaveRequest.self, from: Data(legacyReqJSON.utf8))
        XCTAssertFalse(legacyReq.tmuxAutoAttach)
        XCTAssertEqual(legacyReq.tmuxSessionName, "")

        // v2.2.0 tmux fields round-trip
        var v220View = legacyView
        v220View.tmuxAutoAttach = true
        v220View.tmuxSessionName = "ops_main"
        let convertedReq = v220View.toSaveRequest()
        XCTAssertTrue(convertedReq.tmuxAutoAttach)
        XCTAssertEqual(convertedReq.tmuxSessionName, "ops_main")

        // OpsSnapshot, PeerTransfer, BatchExecResult, VaultSnapshotInfo JSON decoding
        let opsJSON = """
        {
          "ports":[{"proto":"tcp","localAddr":"0.0.0.0","port":443,"pid":99,"process":"nginx"}],
          "processes":[{"pid":99,"user":"www-data","cpuPercent":12.5,"memPercent":3.2,"command":"nginx: worker"}],
          "containers":[{"id":"a1b2c3d4e5f6","name":"web","image":"nginx:alpine","state":"running","status":"Up 2h","ports":"80/tcp"}],
          "dockerAvailable":true,
          "collectedAt":"2026-12-07T06:00:00Z"
        }
        """
        let opsSnap = try JSONDecoder().decode(OpsSnapshot.self, from: Data(opsJSON.utf8))
        XCTAssertTrue(opsSnap.dockerAvailable)
        XCTAssertEqual(opsSnap.ports.first?.port, 443)
        XCTAssertEqual(opsSnap.processes.first?.pid, 99)
        XCTAssertEqual(opsSnap.containers.first?.isRunning, true)

        let peerReq = SFTPPeerTransferRequest(srcSessionId: "s1", srcPaths: ["/etc/hosts"], dstServerId: "srv2", dstDir: "/tmp")
        let peerData = try JSONEncoder().encode(peerReq)
        let decodedPeerReq = try JSONDecoder().decode(SFTPPeerTransferRequest.self, from: peerData)
        XCTAssertEqual(decodedPeerReq, peerReq)

        let peerRes = try JSONDecoder().decode(
            SFTPPeerTransferResult.self,
            from: Data(#"{"filesTransferred":3,"bytesTransferred":4096,"dstDir":"/tmp"}"#.utf8)
        )
        XCTAssertEqual(peerRes.filesTransferred, 3)
        XCTAssertEqual(peerRes.bytesTransferred, 4096)
    }

    @MainActor
    func testTunnelsStoreCRUDAndCoreEventRouting() async throws {
        let app = try await makeCoordinator(tag: "tunnels", keyByte: "b1")
        let srvOK = await app.hosts.saveServer(
            ServerSaveRequest(
                name: "TunnelHost", group: "HK", host: "127.0.0.1", port: 1,
                username: "root", authType: .password, password: "pw",
                tmuxAutoAttach: true, tmuxSessionName: "prod_1"
            )
        )
        XCTAssertTrue(srvOK)
        let srv = try XCTUnwrap(app.hosts.servers.first)
        XCTAssertTrue(srv.tmuxAutoAttach)
        XCTAssertEqual(srv.tmuxSessionName, "prod_1")

        let rule = TunnelRule(
            serverId: srv.id,
            name: "LocalWeb",
            mode: "local",
            bindHost: "127.0.0.1",
            listenPort: 18080,
            targetHost: "127.0.0.1",
            targetPort: 80,
            autoStart: false
        )
        let saveOK = await app.tunnels.saveTunnel(rule)
        XCTAssertTrue(saveOK)
        let savedTunnel = try XCTUnwrap(app.tunnels.tunnels.first(where: { $0.name == "LocalWeb" }))
        XCTAssertEqual(savedTunnel.modeLabel, "本地")
        XCTAssertEqual(savedTunnel.statusLabel, "已停止")
        XCTAssertFalse(savedTunnel.autoStart)

        await app.tunnels.toggleAutoStart(savedTunnel)
        let toggled = try XCTUnwrap(app.tunnels.tunnels.first(where: { $0.id == savedTunnel.id }))
        XCTAssertTrue(toggled.autoStart)

        // Route tunnel:status event envelope through AppCoordinator
        let eventJSON = """
        {"type":"tunnel:status","tunnel":{"id":"\(savedTunnel.id)","serverId":"\(srv.id)","name":"LocalWeb","mode":"local","bindHost":"127.0.0.1","listenPort":18080,"targetHost":"127.0.0.1","targetPort":80,"autoStart":true,"status":"running","listenAddr":"127.0.0.1:18080","targetAddr":"127.0.0.1:80"}}
        """
        let env = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(eventJSON.utf8))
        app.handleCoreEvent(env)
        XCTAssertEqual(app.tunnels.runningCount, 1)
        XCTAssertTrue(app.tunnels.hasRunningTunnels)

        await app.tunnels.deleteTunnel(savedTunnel.id)
        XCTAssertTrue(app.tunnels.tunnels.isEmpty)
    }

    @MainActor
    func testHostsLatencyProbeAndSnapshotsTimeMachineRestore() async throws {
        let app = try await makeCoordinator(tag: "snaps", keyByte: "b2")
        let srvOK = await app.hosts.saveServer(
            ServerSaveRequest(
                name: "SnapNode", group: "SG", host: "127.0.0.1", port: 1,
                username: "ubuntu", authType: .password, password: "pw"
            )
        )
        XCTAssertTrue(srvOK)
        let srv = try XCTUnwrap(app.hosts.servers.first)

        // Probe latency on closed port 127.0.0.1:1 finishes immediately without network hang
        await app.hosts.probeLatency(serverIds: [srv.id])
        let lat = try XCTUnwrap(app.hosts.latencies[srv.id])
        XCTAssertEqual(lat.serverId, srv.id)
        XCTAssertFalse(lat.reachable)

        // Create manual snapshot with 1 server
        let createdOK = await app.snapshots.createSnapshot(reason: "升级前快照")
        XCTAssertTrue(createdOK)
        let snap = try XCTUnwrap(app.snapshots.snapshots.first(where: { $0.reason == "升级前快照" }))
        XCTAssertEqual(snap.serverCount, 1)
        XCTAssertFalse(SnapshotsSectionView.shortTime(snap.createdAt).isEmpty)

        // Delete server, verify hosts is empty, then restore snapshot and verify refreshAll brings it back
        await app.hosts.deleteServer(srv.id)
        XCTAssertTrue(app.hosts.servers.isEmpty)

        let restoredOK = await app.snapshots.restoreSnapshot(snap.id)
        XCTAssertTrue(restoredOK)
        XCTAssertEqual(app.hosts.servers.count, 1)
        XCTAssertEqual(app.hosts.servers.first?.name, "SnapNode")

        for s in app.snapshots.snapshots {
            _ = await app.snapshots.deleteSnapshot(s.id)
        }
        XCTAssertTrue(app.snapshots.snapshots.isEmpty)
    }

    @MainActor
    func testOpsStoreBatchStoreValidationAndTerminalBroadcastIsolation() async throws {
        let app = try await makeCoordinator(tag: "opsbatch", keyByte: "b3")

        // OpsStore rejects PID <= 1 via Go Core / stub validation
        let killInitOK = await app.ops.killProcess(sessionId: "no-such-session", pid: 1, force: false)
        XCTAssertFalse(killInitOK)

        // BatchStore input validation & offline fast-fail execution
        let emptyCmdOK = await app.batch.execute(serverIds: ["s1"], command: "   ")
        XCTAssertFalse(emptyCmdOK)
        let emptySrvOK = await app.batch.execute(serverIds: [], command: "whoami")
        XCTAssertFalse(emptySrvOK)

        _ = await app.hosts.saveServer(
            ServerSaveRequest(name: "BatchLocal", host: "127.0.0.1", port: 1, username: "root", authType: .password, password: "pw")
        )
        let srvId = try XCTUnwrap(app.hosts.servers.first?.id)
        let execOK = await app.batch.execute(serverIds: [srvId], command: "echo ok", timeoutSec: 3)
        XCTAssertTrue(execOK)
        XCTAssertEqual(app.batch.results.count, 1)
        XCTAssertEqual(app.batch.results.first?.ok, false)

        let written = await app.batch.broadcastInput(sessionIds: ["missing-1", "missing-2"], data: "pwd\r")
        XCTAssertGreaterThanOrEqual(written, 0)

        // TerminalStore broadcast requires >= 2 sessions and isolates DSR replies from user input
        app.terminal.sessions = [SessionInfo(sessionId: "s-1", host: "h1", status: "connected")]
        app.terminal.toggleBroadcast()
        XCTAssertFalse(app.terminal.broadcastEnabled)

        app.terminal.sessions.append(SessionInfo(sessionId: "s-2", host: "h2", status: "connected"))
        app.terminal.toggleBroadcast()
        XCTAssertTrue(app.terminal.broadcastEnabled)

        var singleSessionReplies: [String] = []
        let ctrl1 = TerminalSessionController(
            sessionId: "s-1",
            initialCols: 40,
            initialRows: 10,
            keywordHighlightEnabled: { false },
            onSendData: { data in singleSessionReplies.append(String(decoding: data, as: UTF8.self)) },
            onUserInput: { [weak app] data in
                guard let app else { return }
                app.terminal.broadcastBox.dispatch(fromSessionId: "s-1", data: data, core: app.core)
            }
        )
        app.terminal.terminalControllers["s-1"] = ctrl1

        // User typing dispatches to broadcastBox across ["s-1", "s-2"], NOT singleSessionReplies
        ctrl1.sendText("uptime\r")
        XCTAssertEqual(app.terminal.broadcastBox.lastBroadcast?.sessionIds, ["s-1", "s-2"])
        XCTAssertEqual(app.terminal.broadcastBox.lastBroadcast?.data, "uptime\r")
        XCTAssertTrue(singleSessionReplies.isEmpty)

        // Remote DSR query (\e[5n) must reply ONLY to s-1 via onSendData, never broadcast!
        ctrl1.feedRemoteData(Data("\u{1B}[5n".utf8))
        XCTAssertEqual(singleSessionReplies, ["\u{1B}[0n"])
        XCTAssertEqual(app.terminal.broadcastBox.lastBroadcast?.data, "uptime\r")

        // Dropping below 2 sessions automatically turns off broadcastEnabled
        app.terminal.sessions.removeLast()
        XCTAssertFalse(app.terminal.broadcastEnabled)
    }
}
