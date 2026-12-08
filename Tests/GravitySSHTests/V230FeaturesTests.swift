import CoreGraphics
import Foundation
import SwiftUI
import XCTest
@testable import GravitySSH

final class V230FeaturesTests: XCTestCase {

    @MainActor
    private func makeCoordinator(tag: String, keyByte: String) async throws -> AppCoordinator {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("gssh-v230-\(tag)-\(UUID().uuidString)", isDirectory: true)
        let dataDir = rootDir.appendingPathComponent("data", isDirectory: true)
        let tempDir = rootDir.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        addTeardownBlock { try? fm.removeItem(at: rootDir) }
        let state = try await GravityCoreBridge.shared.initialize(
            dataDir: dataDir.path,
            tempDir: tempDir.path,
            deviceName: "XCTest-v230-\(tag)",
            appVersion: "2.5.1",
            deviceKeyHex: String(repeating: keyByte, count: 32)
        )
        let app = AppCoordinator()
        app.lock.lockState = state
        return app
    }

    @MainActor
    func testVersion230EightChipAutocompleteAndTwoCharCategoryBadges() async throws {
        let app = try await makeCoordinator(tag: "ac8", keyByte: "f1")
        XCTAssertEqual(SettingsStore.fallbackVersion, "2.5.1")
        XCTAssertEqual(SettingsStore.buildNumber, 20501)
        XCTAssertEqual(app.settings.appVersion, "2.5.1")

        let tenItems = (1...10).map { idx in
            CompletionItem(
                command: "docker-cmd-\(idx)",
                description: "命令",
                category: "命令",
                source: "builtin",
                insertText: "docker-cmd-\(idx) ",
                score: 900 - idx
            )
        }
        let popup = AutocompletePopupView(
            suggestions: tenItems,
            inputLine: "docker-cmd",
            onSelect: { _ in },
            onDismiss: {}
        )
        XCTAssertEqual(popup.topItems.count, 8)
        XCTAssertEqual(popup.topItems.first?.command, "docker-cmd-1")
        XCTAssertEqual(popup.topItems.last?.command, "docker-cmd-8")

        // Verify all 13 compact 2-char category badges
        let cases: [(CompletionItem, String)] = [
            (CompletionItem(command: "etc/", category: "目录", source: "dir", insertText: "cd etc/"), "目录"),
            (CompletionItem(command: "app.yml", category: "文件", source: "file", insertText: "cat app.yml"), "文件"),
            (CompletionItem(command: "web-1", description: "运行中", category: "容器", source: "subcmd", insertText: "docker logs web-1"), "容器"),
            (CompletionItem(command: "nginx:alpine", description: "本地镜像", category: "镜像", source: "subcmd", insertText: "docker run nginx:alpine "), "镜像"),
            (CompletionItem(command: "nginx", description: "系统服务", category: "服务", source: "subcmd", insertText: "systemctl status nginx"), "服务"),
            (CompletionItem(command: "api", description: "编排服务", category: "Compose", source: "subcmd", insertText: "docker compose logs api"), "编排"),
            (CompletionItem(command: "main", description: "Git分支", category: "分支", source: "subcmd", insertText: "git checkout main"), "分支"),
            (CompletionItem(command: "443", description: "HTTPS端口", category: "端口", source: "subcmd", insertText: "ufw allow 443"), "端口"),
            (CompletionItem(command: "gd,gx", description: "广东", category: "地区", source: "subcmd", insertText: "setip fw add 443 gd,gx"), "区域"),
            (CompletionItem(command: "--tail", description: "末尾行数", category: "参数", source: "flag", insertText: "docker logs --tail "), "参数"),
            (CompletionItem(command: "docker", description: "容器引擎", category: "命令", source: "builtin", insertText: "docker "), "命令"),
            (CompletionItem(command: "dcleanup", description: "清理", category: "快捷", source: "shortcut", insertText: "dcleanup"), "快捷"),
            (CompletionItem(command: "docker ps -a", description: "", category: "历史", source: "history_local", insertText: "docker ps -a"), "历史")
        ]
        for (item, expectedLabel) in cases {
            let badge = AutocompletePopupView.badgeInfo(for: item)
            XCTAssertEqual(badge.label, expectedLabel, "Unexpected badge label for \(item.command)")
            XCTAssertEqual(badge.label.count, 2, "Category badge must be compact 2-char Chinese label")
        }

        // Verify live/stub suggestCommands populates up to 8 completions on TerminalStore
        let ctrl = TerminalSessionController(
            sessionId: "s-ac8",
            initialCols: 80,
            initialRows: 24,
            keywordHighlightEnabled: { false }
        )
        app.terminal.sessions = [
            SessionInfo(sessionId: "s-ac8", serverId: "", host: "10.0.0.1", status: "connected")
        ]
        app.terminal.terminalControllers["s-ac8"] = ctrl
        app.terminal.activeSessionId = "s-ac8"
        ctrl.sendText("d")
        app.terminal.fetchCompletions(input: "d", sessionId: "s-ac8", immediate: true)
        for _ in 0..<25 where app.terminal.completions.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(app.terminal.completions.isEmpty)
        XCTAssertLessThanOrEqual(app.terminal.completions.count, 8)
    }

    @MainActor
    func testComposeUpdatePromptCwdTransitionDismissalAndProgressEvents() throws {
        let app = AppCoordinator()
        app.lock.lockState = VaultLockState(locked: false, hasPassword: false)
        app.terminal.sessions = [
            SessionInfo(
                sessionId: "s-comp",
                serverId: "srv-1",
                host: "10.0.0.10",
                status: "connected",
                homeDir: "/root",
                currentDir: "/opt/stack"
            )
        ]
        app.terminal.sessionCwds["s-comp"] = "/opt/stack"
        app.terminal.activeSessionId = "s-comp"

        // 1. Receive compose:update-available in /opt/stack -> activeComposePrompt is visible
        let availJSON = """
        {
          "type": "compose:update-available",
          "sessionId": "s-comp",
          "dir": "/opt/stack",
          "composePrompt": {
            "sessionId": "s-comp",
            "serverId": "srv-1",
            "dir": "/opt/stack",
            "composeFile": "docker-compose.yml",
            "images": [
              {
                "service": "web",
                "image": "nginx:1.27-alpine",
                "localDigest": "sha256:111",
                "remoteDigest": "sha256:222",
                "hasUpdate": true
              }
            ],
            "checkedAt": "2026-12-08T02:00:00Z"
          }
        }
        """
        let availEnv = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(availJSON.utf8))
        app.handleCoreEvent(availEnv)
        XCTAssertEqual(app.terminal.activeComposePrompt?.dir, "/opt/stack")
        XCTAssertEqual(app.terminal.activeComposePrompt?.images.first?.image, "nginx:1.27-alpine")

        // 2. Dismissing hides activeComposePrompt for (s-comp, /opt/stack/) even with trailing slash normalization
        app.terminal.dismissComposePrompt(sessionId: "s-comp", dir: "/opt/stack/")
        XCTAssertNil(app.terminal.activeComposePrompt)

        // Re-enable by clearing dismissed set, then verify CWD transition away from /opt/stack clears prompt
        app.terminal.dismissedComposeDirs.removeAll()
        XCTAssertNotNil(app.terminal.activeComposePrompt)

        let cwdAwayJSON = #"{"type":"session:cwd","sessionId":"s-comp","cwd":"/var/log"}"#
        let cwdAwayEnv = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(cwdAwayJSON.utf8))
        app.handleCoreEvent(cwdAwayEnv)
        XCTAssertNil(app.terminal.activeComposePrompt)
        XCTAssertNil(app.terminal.composePromptsBySession["s-comp"])

        // 3. Re-enter /opt/stack, emit prompt again, then verify compose:update-progress & compose:update-cleared
        app.terminal.handleCoreSessionCwdEvent(sessionId: "s-comp", path: "/opt/stack")
        app.handleCoreEvent(availEnv)
        XCTAssertNotNil(app.terminal.activeComposePrompt)

        let progRunJSON = """
        {
          "type": "compose:update-progress",
          "sessionId": "s-comp",
          "dir": "/opt/stack",
          "composeProgress": {
            "sessionId": "s-comp",
            "dir": "/opt/stack",
            "mode": "proxy",
            "stage": "pull",
            "percent": 48,
            "message": "拉取镜像 48%",
            "done": false
          }
        }
        """
        let progRunEnv = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(progRunJSON.utf8))
        app.handleCoreEvent(progRunEnv)
        XCTAssertEqual(app.terminal.activeComposeProgress?.percent, 48)
        XCTAssertEqual(app.terminal.activeComposeProgress?.message, "拉取镜像 48%")
        XCTAssertEqual(app.ops.proxyPullProgressBySession["s-comp"]?.percent, 48)

        let progDoneJSON = """
        {
          "type": "compose:update-progress",
          "sessionId": "s-comp",
          "dir": "/opt/stack",
          "composeProgress": {
            "sessionId": "s-comp",
            "dir": "/opt/stack",
            "mode": "proxy",
            "stage": "done",
            "percent": 100,
            "message": "已更新",
            "done": true
          }
        }
        """
        let progDoneEnv = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(progDoneJSON.utf8))
        app.handleCoreEvent(progDoneEnv)
        XCTAssertNil(app.terminal.activeComposeProgress)
        XCTAssertNil(app.ops.proxyPullProgressBySession["s-comp"])
        XCTAssertNil(app.terminal.activeComposePrompt)

        // Explicit compose:update-cleared event also clears matching prompt
        app.handleCoreEvent(availEnv)
        XCTAssertNotNil(app.terminal.activeComposePrompt)
        let clearJSON = #"{"type":"compose:update-cleared","sessionId":"s-comp","dir":"/opt/stack"}"#
        let clearEnv = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(clearJSON.utf8))
        app.handleCoreEvent(clearEnv)
        XCTAssertNil(app.terminal.activeComposePrompt)
    }

    @MainActor
    func testSetipSyncPromptEventAndDismissal() throws {
        let app = AppCoordinator()
        app.lock.lockState = VaultLockState(locked: false, hasPassword: false)
        app.terminal.sessions = [
            SessionInfo(sessionId: "s-hk", serverId: "srv-hk", serverName: "HK", host: "198.51.100.1", status: "connected")
        ]
        app.terminal.activeSessionId = "s-hk"

        let promptJSON = """
        {
          "type": "setip:sync-prompt",
          "sessionId": "s-hk",
          "setipPrompt": {
            "sessionId": "s-hk",
            "serverId": "srv-hk",
            "serverName": "HK",
            "serverListAt": "2026-12-01T00:00:00Z",
            "localListAt": "2026-12-08T00:00:00Z",
            "needsListRefresh": true
          }
        }
        """
        let env = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(promptJSON.utf8))
        app.handleCoreEvent(env)
        XCTAssertEqual(app.terminal.activeSetipPrompt?.serverId, "srv-hk")
        XCTAssertEqual(app.terminal.activeSetipPrompt?.needsListRefresh, true)

        app.terminal.dismissSetipPrompt(sessionId: "s-hk")
        XCTAssertNil(app.terminal.activeSetipPrompt)

        // Non-refresh prompt does not occupy the prompt bar
        let freshJSON = """
        {
          "type": "setip:sync-prompt",
          "sessionId": "s-hk-2",
          "setipPrompt": {
            "sessionId": "s-hk-2",
            "serverId": "srv-hk",
            "serverName": "HK",
            "needsListRefresh": false
          }
        }
        """
        let freshEnv = try JSONDecoder().decode(CoreEventEnvelope.self, from: Data(freshJSON.utf8))
        app.handleCoreEvent(freshEnv)
        XCTAssertNil(app.terminal.activeSetipPrompt(for: "s-hk-2"))
    }

    @MainActor
    func testSetipModelsEncodingDecodingAndVaultComboConfigRPCs() async throws {
        let app = try await makeCoordinator(tag: "setip", keyByte: "f2")

        // 1. JSON Codable round-trip for SetipComboPreset & SetipServerConfig
        let combo = SetipComboPreset(
            id: "c-1",
            name: "两广",
            regions: ["gd", "gx"],
            comboKey: "gd_gx",
            updatedAt: "2026-12-08T01:00:00Z"
        )
        let comboData = try JSONEncoder().encode(combo)
        let decodedCombo = try JSONDecoder().decode(SetipComboPreset.self, from: comboData)
        XCTAssertEqual(decodedCombo, combo)

        let serverCfg = SetipServerConfig(
            serverId: "srv-edge",
            mode: "local",
            rules: [
                SetipRuleSpec(ports: "80,443", regions: "gd,gx", enabled: true, label: "Web"),
                SetipRuleSpec(ports: "50000-50010", regions: "china", enabled: false, label: "")
            ],
            forwards: [
                SetipPortForwardSpec(listenPort: "8443", targetHost: "10.0.0.2", targetPort: "443", proto: "tcp", geoip: "china", label: "pf_8443", enabled: true)
            ],
            whitelistV4: "1.1.1.1 8.8.8.0/24",
            whitelistV6: "2606:4700::/32",
            enableNpm: true,
            npmGroups: ["gd_gx|gd,gx"],
            npmCfRealIp: true,
            lastPushedListAt: "2026-12-08T01:10:00Z",
            lastAppliedAt: "2026-12-08T01:10:00Z"
        )
        let cfgData = try JSONEncoder().encode(serverCfg)
        let decodedCfg = try JSONDecoder().decode(SetipServerConfig.self, from: cfgData)
        XCTAssertEqual(decodedCfg, serverCfg)
        XCTAssertEqual(SetipProvinceInfo.defaultCatalog.count, 34)
        XCTAssertEqual(SetipProvinceInfo.displayRegions("gd,gx"), "广东、广西")
        XCTAssertEqual(SetipProvinceInfo.displayRegions("china"), "全国除港澳台")
        XCTAssertEqual(SetipProvinceInfo.displayRegions("cn"), "全国")

        // 2. Live Go Core / Stub RPC persistence for setipGetCacheStatus, setipSaveCombo, setipDeleteCombo, setipSaveServerConfig
        let initialCache: SetipListCacheStatus = try await app.core.callEmpty("setipGetCacheStatus")
        XCTAssertEqual(initialCache.provinces.count, 34)

        let savedComboOpt = await app.ops.saveSetipCombo(name: "华南组合", regions: ["广西", "440000"])
        let savedCombo = try XCTUnwrap(savedComboOpt)
        XCTAssertFalse(savedCombo.id.isEmpty)
        XCTAssertEqual(savedCombo.comboKey, "gd_gx")
        XCTAssertEqual(Set(savedCombo.regions), Set(["gd", "gx"]))
        XCTAssertTrue(app.ops.setipCacheStatus.combos.contains(where: { $0.id == savedCombo.id }))

        let srvSaved = await app.hosts.saveServer(
            ServerSaveRequest(name: "SetipHost", host: "127.0.0.1", port: 22, username: "root", authType: .password, password: "pw")
        )
        XCTAssertTrue(srvSaved)
        let hostId = try XCTUnwrap(app.hosts.servers.first?.id)

        var hostSetipCfg = SetipServerConfig(
            serverId: hostId,
            mode: "local",
            rules: [SetipRuleSpec(ports: "80,443", regions: "gd,gx", enabled: true)],
            whitelistV4: "203.0.113.5",
            enableNpm: true,
            npmCfRealIp: true
        )
        let persistedCfgOpt = await app.ops.saveSetipServerConfig(hostSetipCfg)
        let persistedCfg = try XCTUnwrap(persistedCfgOpt)
        XCTAssertEqual(persistedCfg.serverId, hostId)
        XCTAssertEqual(persistedCfg.mode, "local")
        XCTAssertEqual(persistedCfg.rules.count, 1)
        XCTAssertTrue(persistedCfg.enableNpm)
        XCTAssertTrue(persistedCfg.npmCfRealIp)

        let fetchedCfg: SetipServerConfig = try await app.core.call("setipGetServerConfig", ["serverId": hostId])
        XCTAssertEqual(fetchedCfg.rules.first?.ports, "80,443")
        XCTAssertEqual(fetchedCfg.whitelistV4, "203.0.113.5")

        hostSetipCfg.mode = "server"
        let serverModeCfgOpt = await app.ops.saveSetipServerConfig(hostSetipCfg)
        let serverModeCfg = try XCTUnwrap(serverModeCfgOpt)
        XCTAssertEqual(serverModeCfg.mode, "server")

        let deletedCombo = await app.ops.deleteSetipCombo(id: savedCombo.id)
        XCTAssertTrue(deletedCombo)
        XCTAssertFalse(app.ops.setipCacheStatus.combos.contains(where: { $0.id == savedCombo.id }))
    }

    @MainActor
    func testAppSettingsProxyPersistenceLegacyCompatibilityAndTestAppProxy() async throws {
        let app = try await makeCoordinator(tag: "proxy", keyByte: "f3")

        // 1. Legacy v2.2.2 AppSettings JSON without appProxy* fields decodes with clean defaults
        let legacyJSON = #"{"autocompleteEnabled":true,"terminalFontSize":15}"#
        let legacyDecoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacyDecoded.terminalFontSize, 15)
        XCTAssertFalse(legacyDecoded.appProxyEnabled)
        XCTAssertEqual(legacyDecoded.appProxyType, "http")
        XCTAssertEqual(legacyDecoded.appProxyHost, "")
        XCTAssertEqual(legacyDecoded.appProxyPort, 0)
        XCTAssertEqual(legacyDecoded.appProxyUsername, "")
        XCTAssertEqual(legacyDecoded.appProxyPassword, "")

        // 2. Unconfigured testAppProxy returns ok == false with concise message
        let unconfRes = await app.settings.testAppProxy(AppProxyTestPayload())
        XCTAssertFalse(unconfRes.ok)
        XCTAssertFalse(unconfRes.message.isEmpty)

        // 3. Persist SOCKS5 App Proxy configuration via SettingsStore -> saveSettings / getSettings
        var cfg = app.settings.settings
        cfg.appProxyEnabled = true
        cfg.appProxyType = "socks5"
        cfg.appProxyHost = "127.0.0.1"
        cfg.appProxyPort = 10808
        cfg.appProxyUsername = "ops_user"
        cfg.appProxyPassword = "ops_secret_password"
        await app.settings.updateSettings(cfg)

        XCTAssertTrue(app.settings.settings.appProxyEnabled)
        XCTAssertEqual(app.settings.settings.appProxyType, "socks5")
        XCTAssertEqual(app.settings.settings.appProxyHost, "127.0.0.1")
        XCTAssertEqual(app.settings.settings.appProxyPort, 10808)
        XCTAssertEqual(app.settings.settings.appProxyUsername, "ops_user")
        XCTAssertEqual(app.settings.settings.appProxyPassword, "ops_secret_password")

        await app.settings.refresh()
        XCTAssertTrue(app.settings.settings.appProxyEnabled)
        XCTAssertEqual(app.settings.settings.appProxyType, "socks5")
        XCTAssertEqual(app.settings.settings.appProxyHost, "127.0.0.1")
        XCTAssertEqual(app.settings.settings.appProxyPort, 10808)
        XCTAssertEqual(app.settings.settings.appProxyUsername, "ops_user")
        XCTAssertEqual(app.settings.settings.appProxyPassword, "ops_secret_password")
    }
}
