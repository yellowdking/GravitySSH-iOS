import Foundation
import SwiftUI
import XCTest
@testable import GravitySSH

final class V250ProxyAndSetipTests: XCTestCase {

    @MainActor
    private func makeCoordinator(tag: String, keyByte: String) async throws -> AppCoordinator {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("gssh-v250-\(tag)-\(UUID().uuidString)", isDirectory: true)
        let dataDir = rootDir.appendingPathComponent("data", isDirectory: true)
        let tempDir = rootDir.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        addTeardownBlock { try? fm.removeItem(at: rootDir) }
        let state = try await GravityCoreBridge.shared.initialize(
            dataDir: dataDir.path,
            tempDir: tempDir.path,
            deviceName: "XCTest-v250-\(tag)",
            appVersion: "2.5.4",
            deviceKeyHex: String(repeating: keyByte, count: 32)
        )
        let app = AppCoordinator()
        app.lock.lockState = state
        return app
    }

    @MainActor
    func testVersion250AndBuild20500Consistency() {
        let app = AppCoordinator()
        XCTAssertEqual(SettingsStore.fallbackVersion, "2.5.4")
        XCTAssertEqual(SettingsStore.buildNumber, 20504)
        XCTAssertEqual(app.settings.appVersion, "2.5.4")
    }

    func testRemoteProxyAndProxyDownloadCodableRoundTripAndDefaults() throws {
        // 1. Minimal empty JSON decoding defaults cleanly
        let emptyStatus = try JSONDecoder().decode(RemoteProxyStatus.self, from: Data("{}".utf8))
        XCTAssertEqual(emptyStatus.sessionId, "")
        XCTAssertFalse(emptyStatus.enabled)
        XCTAssertEqual(emptyStatus.listenPort, 0)
        XCTAssertEqual(emptyStatus.httpProxyUrl, "")
        XCTAssertEqual(emptyStatus.socksProxyUrl, "")
        XCTAssertFalse(emptyStatus.viaAppProxy)
        XCTAssertEqual(emptyStatus.transport, "")
        XCTAssertEqual(emptyStatus.activeConns, 0)
        XCTAssertEqual(emptyStatus.bytesTransferred, 0)

        // 2. Full RemoteProxyStatus round-trip
        let fullStatus = RemoteProxyStatus(
            sessionId: "sess-proxy-1",
            enabled: true,
            listenPort: 43210,
            httpProxyUrl: "http://127.0.0.1:43210",
            socksProxyUrl: "socks5h://127.0.0.1:43210",
            viaAppProxy: true,
            transport: "ssh-reverse",
            activeConns: 3,
            bytesTransferred: 65_536
        )
        let statusData = try JSONEncoder().encode(fullStatus)
        let decodedStatus = try JSONDecoder().decode(RemoteProxyStatus.self, from: statusData)
        XCTAssertEqual(decodedStatus, fullStatus)

        // 3. ProxyDownloadRequest, ProxyDownloadResult, ProxyDownloadProgressEvent round-trip
        let req = ProxyDownloadRequest(
            sessionId: "sess-dl-1",
            url: "https://raw.githubusercontent.com/yellowdking/setip/main/setip.sh",
            destPath: "/tmp/setip.sh",
            executeInTerminal: true,
            scriptArgs: "--status"
        )
        let reqData = try JSONEncoder().encode(req)
        let decodedReq = try JSONDecoder().decode(ProxyDownloadRequest.self, from: reqData)
        XCTAssertEqual(decodedReq, req)

        let res = ProxyDownloadResult(
            sessionId: "sess-dl-1",
            url: req.url,
            savedPath: "/tmp/setip.sh",
            bytesWritten: 18_432,
            executed: true
        )
        let resData = try JSONEncoder().encode(res)
        let decodedRes = try JSONDecoder().decode(ProxyDownloadResult.self, from: resData)
        XCTAssertEqual(decodedRes, res)

        let prog = ProxyDownloadProgressEvent(
            sessionId: "sess-dl-1",
            url: req.url,
            destPath: "/tmp/setip.sh",
            bytesRead: 9_216,
            totalBytes: 18_432,
            percent: 50,
            message: "正在拉取...",
            done: false,
            error: ""
        )
        let progData = try JSONEncoder().encode(prog)
        let decodedProg = try JSONDecoder().decode(ProxyDownloadProgressEvent.self, from: progData)
        XCTAssertEqual(decodedProg, prog)
    }

    func testSetipV250BackwardCompatibleCodableExtensions() throws {
        // 1. Legacy v2.3.0 JSON without scriptVersion / needsScriptUpgrade fields decodes cleanly with nil optionals
        let legacyCfgJSON = #"{"serverId":"srv-1","mode":"local","rules":[{"ports":"443","regions":"china","enabled":true}]}"#
        let legacyCfg = try JSONDecoder().decode(SetipServerConfig.self, from: Data(legacyCfgJSON.utf8))
        XCTAssertEqual(legacyCfg.serverId, "srv-1")
        XCTAssertNil(legacyCfg.lastPushedScriptVersion)

        let legacyCacheJSON = #"{"ready":true,"updatedAt":"2026-12-08T00:00:00Z","fileCount":38,"comboCount":1,"totalBytes":4096,"combos":[]}"#
        let legacyCache = try JSONDecoder().decode(SetipListCacheStatus.self, from: Data(legacyCacheJSON.utf8))
        XCTAssertTrue(legacyCache.ready)
        XCTAssertNil(legacyCache.scriptVersion)
        XCTAssertNil(legacyCache.scriptSha256)
        XCTAssertEqual(legacyCache.provinces.count, 34)

        let legacyInspectJSON = #"{"serverId":"srv-1","installed":true,"version":"2.0.4","mode":"local","needsListPush":false}"#
        let legacyInspect = try JSONDecoder().decode(SetipInspectResult.self, from: Data(legacyInspectJSON.utf8))
        XCTAssertEqual(legacyInspect.version, "2.0.4")
        XCTAssertNil(legacyInspect.localScriptVersion)
        XCTAssertNil(legacyInspect.needsScriptUpgrade)

        let legacyPromptJSON = #"{"sessionId":"s-1","serverId":"srv-1","serverName":"HK","needsListRefresh":true}"#
        let legacyPrompt = try JSONDecoder().decode(SetipSyncPromptEvent.self, from: Data(legacyPromptJSON.utf8))
        XCTAssertTrue(legacyPrompt.needsListRefresh)
        XCTAssertNil(legacyPrompt.serverScriptVersion)
        XCTAssertNil(legacyPrompt.localScriptVersion)
        XCTAssertNil(legacyPrompt.needsScriptUpgrade)

        // 2. Full v2.5.0 JSON with scriptVersion / needsScriptUpgrade fields decodes and encodes accurately
        let v250CfgJSON = """
        {
          "serverId": "srv-v250",
          "mode": "local",
          "rules": [{"ports": "80,443", "regions": "gd,gx", "enabled": true}],
          "lastPushedListAt": "2026-12-08T02:00:00Z",
          "lastPushedScriptVersion": "2.1.0"
        }
        """
        let v250Cfg = try JSONDecoder().decode(SetipServerConfig.self, from: Data(v250CfgJSON.utf8))
        XCTAssertEqual(v250Cfg.lastPushedScriptVersion, "2.1.0")
        let encodedCfg = try JSONEncoder().encode(v250Cfg)
        let roundTripCfg = try JSONDecoder().decode(SetipServerConfig.self, from: encodedCfg)
        XCTAssertEqual(roundTripCfg.lastPushedScriptVersion, "2.1.0")

        let v250CacheJSON = """
        {
          "ready": true,
          "updatedAt": "2026-12-08T02:00:00Z",
          "scriptVersion": "2.1.0",
          "scriptSha256": "abc123def456",
          "fileCount": 38,
          "comboCount": 0,
          "totalBytes": 102400,
          "combos": []
        }
        """
        let v250Cache = try JSONDecoder().decode(SetipListCacheStatus.self, from: Data(v250CacheJSON.utf8))
        XCTAssertEqual(v250Cache.scriptVersion, "2.1.0")
        XCTAssertEqual(v250Cache.scriptSha256, "abc123def456")

        let v250InspectJSON = """
        {
          "serverId": "srv-v250",
          "installed": true,
          "version": "2.0.4",
          "localScriptVersion": "2.1.0",
          "needsScriptUpgrade": true,
          "mode": "local",
          "needsListPush": true
        }
        """
        let v250Inspect = try JSONDecoder().decode(SetipInspectResult.self, from: Data(v250InspectJSON.utf8))
        XCTAssertEqual(v250Inspect.version, "2.0.4")
        XCTAssertEqual(v250Inspect.localScriptVersion, "2.1.0")
        XCTAssertEqual(v250Inspect.needsScriptUpgrade, true)
        XCTAssertTrue(v250Inspect.needsListPush)
    }

    @MainActor
    func testCoreEventEnvelopeProxyEventsAndSetipScriptUpgradeRouting() throws {
        let app = AppCoordinator()
        app.lock.lockState = VaultLockState(locked: false, hasPassword: false)
        app.terminal.sessions = [
            SessionInfo(sessionId: "s-v250", serverId: "srv-1", serverName: "SG", host: "203.0.113.10", status: "connected")
        ]
        app.terminal.activeSessionId = "s-v250"

        // 1. "proxy:session-status" event updates terminal.remoteProxyBySession[sid]
        let proxyStatusJSON = """
        {
          "type": "proxy:session-status",
          "sessionId": "s-v250",
          "remoteProxy": {
            "sessionId": "s-v250",
            "enabled": true,
            "listenPort": 39123,
            "httpProxyUrl": "http://127.0.0.1:39123",
            "socksProxyUrl": "socks5h://127.0.0.1:39123",
            "viaAppProxy": true,
            "transport": "ssh-reverse",
            "activeConns": 2,
            "bytesTransferred": 4096
          }
        }
        """
        let proxyEnv = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(proxyStatusJSON.utf8))
        app.handleCoreEvent(proxyEnv)

        let trackedProxy = try XCTUnwrap(app.terminal.remoteProxyBySession["s-v250"])
        XCTAssertTrue(trackedProxy.enabled)
        XCTAssertEqual(trackedProxy.listenPort, 39123)
        XCTAssertTrue(trackedProxy.viaAppProxy)
        XCTAssertEqual(trackedProxy.transport, "ssh-reverse")

        // 2. "proxy:download-progress" running & done events update TerminalStore & OpsStore
        let dlRunJSON = """
        {
          "type": "proxy:download-progress",
          "sessionId": "s-v250",
          "path": "/tmp/install.sh",
          "proxyDownload": {
            "sessionId": "s-v250",
            "url": "https://example.com/install.sh",
            "destPath": "/tmp/install.sh",
            "bytesRead": 2048,
            "totalBytes": 4096,
            "percent": 50,
            "message": "正在传输至服务器...",
            "done": false
          }
        }
        """
        let dlRunEnv = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(dlRunJSON.utf8))
        app.handleCoreEvent(dlRunEnv)
        XCTAssertEqual(app.terminal.proxyDownloadProgressBySession["s-v250"]?.percent, 50)
        XCTAssertEqual(app.ops.proxyDownloadProgressBySession["s-v250"]?.percent, 50)

        let dlDoneJSON = """
        {
          "type": "proxy:download-progress",
          "sessionId": "s-v250",
          "path": "/tmp/install.sh",
          "proxyDownload": {
            "sessionId": "s-v250",
            "url": "https://example.com/install.sh",
            "destPath": "/tmp/install.sh",
            "bytesRead": 4096,
            "totalBytes": 4096,
            "percent": 100,
            "message": "完成",
            "done": true
          }
        }
        """
        let dlDoneEnv = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(dlDoneJSON.utf8))
        app.handleCoreEvent(dlDoneEnv)
        XCTAssertNil(app.terminal.proxyDownloadProgressBySession["s-v250"])
        XCTAssertNil(app.ops.proxyDownloadProgressBySession["s-v250"])

        // 3. "setip:sync-prompt" with needsScriptUpgrade == true activates prompt banner with concise copy
        let setipUpgradeJSON = """
        {
          "type": "setip:sync-prompt",
          "sessionId": "s-v250",
          "setipPrompt": {
            "sessionId": "s-v250",
            "serverId": "srv-1",
            "serverName": "SG",
            "serverScriptVersion": "2.0.4",
            "localScriptVersion": "2.1.0",
            "needsScriptUpgrade": true,
            "needsListRefresh": true
          }
        }
        """
        let setipEnv = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(setipUpgradeJSON.utf8))
        app.handleCoreEvent(setipEnv)

        let activePrompt = try XCTUnwrap(app.terminal.activeSetipPrompt)
        XCTAssertEqual(activePrompt.serverScriptVersion, "2.0.4")
        XCTAssertEqual(activePrompt.localScriptVersion, "2.1.0")
        XCTAssertEqual(activePrompt.needsScriptUpgrade, true)

        let bar = SetipSyncPromptBarView(prompt: activePrompt, isPushing: false, onPush: {}, onDismiss: {})
        XCTAssertEqual(bar.statusText, "区域限制可更新 v2.1.0")

        let listOnlyPrompt = SetipSyncPromptEvent(
            sessionId: "s-v250",
            serverId: "srv-1",
            serverName: "SG",
            needsScriptUpgrade: false,
            needsListRefresh: true
        )
        let listBar = SetipSyncPromptBarView(prompt: listOnlyPrompt, isPushing: false, onPush: {}, onDismiss: {})
        XCTAssertEqual(listBar.statusText, "区域列表可更新")

        // 4. Vault lock cleanup clears remoteProxyBySession and proxyDownloadProgressBySession
        app.ops.proxyDownloadProgressBySession["s-v250"] = ProxyDownloadProgressEvent(sessionId: "s-v250", percent: 20, done: false)
        app.lock.applyLockedUICleanup()
        XCTAssertTrue(app.terminal.remoteProxyBySession.isEmpty)
        XCTAssertTrue(app.terminal.proxyDownloadProgressBySession.isEmpty)
        XCTAssertTrue(app.ops.proxyDownloadProgressBySession.isEmpty)
    }

    @MainActor
    func testSessionProxyRPCWrappersAndAppProxyReflection() async throws {
        let app = try await makeCoordinator(tag: "rpcs", keyByte: "d5")

        // 1. Initial sessionProxyGetStatus reflects AppProxy disabled -> viaAppProxy == false
        let initialStatus = try await app.sessionProxyGetStatus(sessionId: "sess-rpc-1")
        XCTAssertEqual(initialStatus.sessionId, "sess-rpc-1")
        XCTAssertFalse(initialStatus.enabled)
        XCTAssertFalse(initialStatus.viaAppProxy)
        XCTAssertEqual(app.terminal.remoteProxyBySession["sess-rpc-1"], initialStatus)

        // 2. Enable global App Proxy -> sessionProxyGetStatus & sessionProxySetEnabled(false) reflect viaAppProxy == true
        var cfg = app.settings.settings
        cfg.appProxyEnabled = true
        cfg.appProxyType = "socks5"
        cfg.appProxyHost = "127.0.0.1"
        cfg.appProxyPort = 7890
        await app.settings.updateSettings(cfg)

        let statusWithAppProxy = try await app.sessionProxyGetStatus(sessionId: "sess-rpc-1")
        XCTAssertFalse(statusWithAppProxy.enabled)
        XCTAssertTrue(statusWithAppProxy.viaAppProxy)

        let disabledStatus = try await app.sessionProxySetEnabled(sessionId: "sess-rpc-1", enabled: false, injectEnv: true)
        XCTAssertFalse(disabledStatus.enabled)
        XCTAssertTrue(disabledStatus.viaAppProxy)

        // 3. Enabling proxy / system update / download on non-existent SSH session throws clean error
        do {
            _ = try await app.sessionProxySetEnabled(sessionId: "missing-session", enabled: true, injectEnv: true)
            XCTFail("Expected enabling proxy on missing session to fail")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }

        do {
            _ = try await app.sessionProxySystemUpdate(sessionId: "missing-session", mode: "upgrade")
            XCTFail("Expected system update on missing session to fail")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }

        do {
            let dlReq = ProxyDownloadRequest(
                sessionId: "missing-session",
                url: "https://example.com/script.sh",
                destPath: "/tmp/script.sh",
                executeInTerminal: true,
                scriptArgs: ""
            )
            _ = try await app.sessionProxyDownload(dlReq)
            XCTFail("Expected download on missing session to fail")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }

        // 4. Persist SetipServerConfig with v2.5.0 lastPushedScriptVersion field via Go Core / Stub RPC
        let srvSaved = await app.hosts.saveServer(
            ServerSaveRequest(name: "V250Node", host: "127.0.0.1", port: 22, username: "root", authType: .password, password: "pw")
        )
        XCTAssertTrue(srvSaved)
        let hostId = try XCTUnwrap(app.hosts.servers.first?.id)

        let setipCfg = SetipServerConfig(
            serverId: hostId,
            mode: "local",
            rules: [SetipRuleSpec(ports: "443", regions: "china", enabled: true)],
            lastPushedListAt: "2026-12-08T03:00:00Z",
            lastPushedScriptVersion: "2.1.0"
        )
        let savedCfgOpt = await app.ops.saveSetipServerConfig(setipCfg)
        let savedCfg = try XCTUnwrap(savedCfgOpt)
        XCTAssertEqual(savedCfg.lastPushedScriptVersion, "2.1.0")

        let fetchedCfg: SetipServerConfig = try await app.core.call("setipGetServerConfig", ["serverId": hostId])
        XCTAssertEqual(fetchedCfg.lastPushedScriptVersion, "2.1.0")
    }
}
