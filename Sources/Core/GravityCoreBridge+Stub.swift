import Foundation

#if !canImport(GravityCore)
final class GravityCoreStubState {
    struct SnapshotBackup {
        let info: VaultSnapshotInfo
        let servers: [ServerView]
        let keys: [SSHKeyMeta]
        let shortcuts: [CommandShortcut]
        let templates: [BuiltinTemplate]
        let tunnels: [TunnelView]
    }

    var lockState = VaultLockState(locked: false, hasPassword: false, vaultPath: "", schemaVersion: 6)
    var password: String = ""
    var settings = AppSettings()
    var servers: [ServerView] = []
    var keys: [SSHKeyMeta] = []
    var shortcuts: [CommandShortcut] = []
    var templates: [BuiltinTemplate] = []
    var tunnels: [TunnelView] = []
    var snapshots: [SnapshotBackup] = []
    var diagnostics: [DiagnosticEntry] = []
    var setipCombos: [SetipComboPreset] = []
    var setipConfigs: [String: SetipServerConfig] = [:]
    var setipCacheReady: Bool = false
    var setipCacheUpdatedAt: String = ""
    var setipScriptVersion: String = "2.1.0"
    var remoteProxies: [String: RemoteProxyStatus] = [:]

    func resetForInit(dataDir: String) {
        lockState = VaultLockState(
            locked: false,
            hasPassword: false,
            vaultPath: (dataDir as NSString).appendingPathComponent("gsshconfig/vault.gsv"),
            schemaVersion: 6
        )
        password = ""
        settings = AppSettings()
        servers.removeAll()
        keys.removeAll()
        shortcuts.removeAll()
        templates.removeAll()
        tunnels.removeAll()
        snapshots.removeAll()
        diagnostics.removeAll()
        setipCombos.removeAll()
        setipConfigs.removeAll()
        setipCacheReady = false
        setipCacheUpdatedAt = ""
        setipScriptVersion = "2.1.0"
        remoteProxies.removeAll()
    }

    @discardableResult
    func makeSnapshot(reason: String) -> VaultSnapshotInfo {
        let cleanReason = reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "自动备份" : reason
        let info = VaultSnapshotInfo(
            id: "snap-\(UUID().uuidString.lowercased())",
            createdAt: ISO8601DateFormatter().string(from: Date()),
            reason: cleanReason,
            sizeBytes: Int64(256 + servers.count * 128 + keys.count * 256),
            serverCount: servers.count,
            keyCount: keys.count,
            shortcutCount: shortcuts.count,
            templateCount: templates.count,
            tunnelCount: tunnels.count
        )
        snapshots.insert(
            SnapshotBackup(info: info, servers: servers, keys: keys, shortcuts: shortcuts, templates: templates, tunnels: tunnels),
            at: 0
        )
        if snapshots.count > 10 { snapshots = Array(snapshots.prefix(10)) }
        return info
    }
}

extension GravityCoreBridge {
    func invokeStubJSON(method: String, payloadJSON: String) throws -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        let pData = Data(payloadJSON.utf8)
        let enc = JSONEncoder()
        func ok<E: Encodable>(_ val: E) throws -> String {
            let d = try enc.encode(val)
            let s = String(data: d, encoding: .utf8) ?? "null"
            return "{\"ok\":true,\"data\":\(s)}"
        }
        func fail(_ msg: String) -> String {
            let escaped = msg.replacingOccurrences(of: "\"", with: "\\\"")
            return "{\"ok\":false,\"error\":\"\(escaped)\"}"
        }

        if stub.lockState.locked && method != "getVaultLockState" && method != "unlockVault" && method != "lockVault" && method != "resetVaultWithBackup" {
            return fail("保险库已锁定")
        }

        switch method {
        case "getVaultLockState":
            return try ok(stub.lockState)
        case "unlockVault":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            if stub.lockState.hasPassword && dict["password"] != stub.password { return fail("主密码错误") }
            stub.lockState.locked = false
            return try ok(true)
        case "lockVault":
            stub.lockState.locked = true
            for i in stub.tunnels.indices { stub.tunnels[i].status = "stopped" }
            return try ok(true)
        case "setVaultPassword":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            if stub.lockState.hasPassword && dict["currentPassword"] != stub.password { return fail("当前主密码错误") }
            let next = dict["newPassword"] ?? ""
            stub.password = next
            stub.lockState.hasPassword = !next.isEmpty
            stub.lockState.locked = false
            return try ok(true)
        case "resetVaultWithBackup":
            stub.password = ""
            stub.lockState.hasPassword = false
            stub.lockState.locked = false
            stub.servers.removeAll()
            stub.keys.removeAll()
            stub.tunnels.removeAll()
            stub.snapshots.removeAll()
            return try ok(stub.lockState.vaultPath + ".bak")
        case "getSettings":
            return try ok(stub.settings)
        case "saveSettings":
            if var s = try? JSONDecoder().decode(AppSettings.self, from: pData) {
                s.theme = AgSkin.from(s.theme).rawValue
                stub.settings = s
            }
            return try ok(stub.settings)
        case "listServers":
            return try ok(stub.servers)
        case "saveServer":
            let req = try JSONDecoder().decode(ServerSaveRequest.self, from: pData)
            let id = req.id.isEmpty ? UUID().uuidString : req.id
            let sanitizedTmux = String(req.tmuxSessionName.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }.prefix(32))
            let tmuxName = req.tmuxAutoAttach && sanitizedTmux.isEmpty ? "gssh" : sanitizedTmux
            let view = ServerView(
                id: id, name: req.name, group: req.group, color: req.color,
                host: req.host, port: req.port, username: req.username, authType: req.authType,
                hasPassword: !req.password.isEmpty || req.keepExistingPassword, sshKeyId: req.sshKeyId,
                timeoutSeconds: req.timeoutSeconds, keepAliveSeconds: req.keepAliveSeconds,
                defaultRemotePath: req.defaultRemotePath, startupCommand: req.startupCommand,
                tmuxAutoAttach: req.tmuxAutoAttach, tmuxSessionName: tmuxName, notes: req.notes
            )
            if let idx = stub.servers.firstIndex(where: { $0.id == id }) { stub.servers[idx] = view }
            else { stub.servers.append(view) }
            return try ok(view)
        case "deleteServer":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            stub.makeSnapshot(reason: "删除主机前备份")
            stub.servers.removeAll { $0.id == dict["id"] }
            stub.tunnels.removeAll { $0.serverId == dict["id"] }
            return try ok(true)
        case "listSSHKeys":
            return try ok(stub.keys)
        case "generateSSHKey":
            return try stubGenerateKey(pData: pData, ok: ok)
        case "renameSSHKey":
            let req = try JSONDecoder().decode(RenameKeyPayload.self, from: pData)
            let cleaned = req.name.filter { $0 != "\0" && $0 != "\r" && $0 != "\n" }.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalName = String(cleaned.prefix(128)).trimmingCharacters(in: .whitespacesAndNewlines)
            if finalName.isEmpty { return fail("密钥名称不能为空") }
            guard let idx = stub.keys.firstIndex(where: { $0.id == req.id }) else { return fail("SSH 密钥不存在") }
            stub.keys[idx].name = finalName
            return try ok(stub.keys[idx])
        case "deleteSSHKey":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            stub.keys.removeAll { $0.id == dict["id"] }
            return try ok(true)
        case "deploySSHKey":
            let req = try JSONDecoder().decode(DeployKeyPayload.self, from: pData)
            if req.newPort != 0 && !(1...65535).contains(req.newPort) { return fail("端口无效 (1-65535)") }
            let ids = req.serverIds.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if ids.isEmpty { return fail("请至少选择一台目标服务器") }
            return try ok(ids.map { KeyDeployResult(serverId: $0, serverName: $0, ok: false, message: "服务器配置不存在") })
        case "listShortcuts":
            return try ok(stub.shortcuts)
        case "runShortcut":
            struct RunReq: Decodable { let sessionId: String; let shortcutId: String; let execute: Bool }
            let req = try JSONDecoder().decode(RunReq.self, from: pData)
            if !req.shortcutId.hasPrefix("raw:") && !stub.shortcuts.contains(where: { $0.id == req.shortcutId }) {
                return fail("快捷命令不存在")
            }
            return try ok(true)
        case "listOpsTemplates":
            return try ok(stub.templates)
        case "getSSHCacheInfo":
            return try ok(SSHCacheInfo())
        case "getSyncOverview":
            return try ok(SyncOverview(
                localDeviceLabel: "iPhone",
                serverCount: stub.servers.count,
                keyCount: stub.keys.count,
                shortcutCount: stub.shortcuts.count,
                templateCount: stub.templates.count,
                tunnelCount: stub.tunnels.count
            ))
        case "getDiagnostics":
            let errs = stub.diagnostics.filter { $0.isError }.count
            return try ok(DiagnosticSummary(totalRecorded: stub.diagnostics.count, errorCount: errs, entries: stub.diagnostics))
        case "exportDiagnostics":
            return try ok(stub.diagnostics.map { "\($0.timestamp) \($0.level) \($0.domain)/\($0.stage) \($0.code)" }.joined(separator: "\n"))
        case "clearDiagnostics":
            stub.diagnostics.removeAll(); return try ok(true)
        case "suggestCommands":
            if !stub.settings.autocompleteEnabled { return try ok([CompletionItem]()) }
            struct Req: Decodable { let input: String; let serverId: String?; let sessionId: String? }
            let req = (try? JSONDecoder().decode(Req.self, from: pData)) ?? Req(input: "", serverId: nil, sessionId: nil)
            let q = req.input.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { return try ok([CompletionItem]()) }
            var out: [CompletionItem] = []
            for cmd in ["docker", "docker compose", "df", "du", "dmesg", "git", "systemctl", "ls", "cd", "nginx", "setip", "ssh"] where cmd.hasPrefix(q.lowercased()) {
                out.append(CompletionItem(command: cmd, description: "命令", category: "命令", source: "builtin", insertText: cmd + " ", score: 600 - out.count * 5))
            }
            return try ok(Array(out.prefix(8)))
        case "getSchemas":
            return try ok([String]())
        default:
            return try invokeStubV220(method: method, pData: pData, fail: fail)
        }
    }

    private func stubGenerateKey(pData: Data, ok: (SSHKeyMeta) throws -> String) throws -> String {
        let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
        let algo = (dict["algorithm"] ?? "ed25519").lowercased()
        let base = algo.contains("rsa") ? "rsa" : "ed25519"
        let rawName = (dict["name"] ?? "").filter { $0 != "\0" && $0 != "\r" && $0 != "\n" }.trimmingCharacters(in: .whitespacesAndNewlines)
        var finalName = String(rawName.prefix(128)).trimmingCharacters(in: .whitespacesAndNewlines)
        if finalName.isEmpty {
            let used = Set(stub.keys.map { $0.name.lowercased() })
            if !used.contains(base) { finalName = base }
            else {
                var seq = 2
                while used.contains("\(base)-\(seq)") { seq += 1 }
                finalName = "\(base)-\(seq)"
            }
        }
        let cmt = (dict["comment"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let meta = SSHKeyMeta(
            id: UUID().uuidString, name: finalName,
            keyType: base == "rsa" ? "ssh-rsa" : "ssh-ed25519",
            fingerprint: "SHA256:stub",
            publicKey: base == "rsa" ? "ssh-rsa AAAAB3NzaStub" : "ssh-ed25519 AAAAC3NzaStub",
            hasPassphrase: !(dict["passphrase"] ?? "").isEmpty, comment: cmt
        )
        stub.keys.append(meta)
        return try ok(meta)
    }

    private func invokeStubV220(
        method: String,
        pData: Data,
        fail: (String) -> String
    ) throws -> String {
        let enc = JSONEncoder()
        func okVal<E: Encodable>(_ val: E) throws -> String {
            let s = String(data: try enc.encode(val), encoding: .utf8) ?? "null"
            return "{\"ok\":true,\"data\":\(s)}"
        }
        switch method {
        case "listTunnels":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            let sid = (dict["serverId"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let list = sid.isEmpty ? stub.tunnels : stub.tunnels.filter { $0.serverId == sid }
            return try okVal(list)
        case "saveTunnel":
            let rule = try JSONDecoder().decode(TunnelRule.self, from: pData)
            if rule.serverId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return fail("请选择主机") }
            let mode = rule.mode.lowercased()
            let minListenPort = (mode == "remote") ? 1 : 0
            if !(minListenPort...65535).contains(rule.listenPort) { return fail("监听端口无效") }
            if mode != "dynamic" && !(1...65535).contains(rule.targetPort) { return fail("目标端口无效") }
            let id = rule.id.isEmpty ? UUID().uuidString : rule.id
            let bind = rule.bindHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "127.0.0.1" : rule.bindHost
            let srvName = stub.servers.first(where: { $0.id == rule.serverId })?.name ?? ""
            let targetAddr = mode == "dynamic" ? "SOCKS5" : "\(rule.targetHost):\(rule.targetPort)"
            let view = TunnelView(
                id: id, serverId: rule.serverId, name: rule.name, mode: mode,
                bindHost: bind, listenPort: rule.listenPort, targetHost: rule.targetHost,
                targetPort: mode == "dynamic" ? 0 : rule.targetPort, autoStart: rule.autoStart,
                serverName: srvName, status: "stopped",
                listenAddr: "\(bind):\(rule.listenPort)", targetAddr: targetAddr
            )
            if let idx = stub.tunnels.firstIndex(where: { $0.id == id }) { stub.tunnels[idx] = view }
            else { stub.tunnels.append(view) }
            return try okVal(view)
        case "deleteTunnel":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            stub.makeSnapshot(reason: "删除隧道前备份")
            stub.tunnels.removeAll { $0.id == dict["id"] }
            return try okVal(true)
        case "startTunnel":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            guard let idx = stub.tunnels.firstIndex(where: { $0.id == dict["id"] }) else { return fail("隧道不存在") }
            stub.tunnels[idx].status = "running"
            return try okVal(stub.tunnels[idx])
        case "stopTunnel":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            if let idx = stub.tunnels.firstIndex(where: { $0.id == dict["id"] }) { stub.tunnels[idx].status = "stopped" }
            return try okVal(true)
        case "opsInspect":
            return try okVal(OpsSnapshot())
        case "opsKillProcess":
            struct KillReq: Decodable { let sessionId: String; let pid: Int; let force: Bool? }
            let req = try JSONDecoder().decode(KillReq.self, from: pData)
            if req.pid <= 1 { return fail("无效 PID") }
            return try okVal(true)
        case "opsDockerAction":
            return try okVal(true)
        case "opsDockerLogs":
            return try okVal("")
        case "batchExecServers":
            let req = try JSONDecoder().decode(BatchExecRequest.self, from: pData)
            if req.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return fail("命令不能为空") }
            let targets = stub.servers.filter { req.serverIds.contains($0.id) }
            let res = targets.map { s in
                BatchExecResult(serverId: s.id, serverName: s.name, host: s.host, ok: false, exitCode: -1, durationMs: 5, error: "离线测试桩")
            }
            return try okVal(res)
        case "broadcastTerminalInput":
            struct BcastReq: Decodable { let sessionIds: [String]; let data: String }
            let req = try JSONDecoder().decode(BcastReq.self, from: pData)
            return try okVal(req.data.isEmpty ? 0 : req.sessionIds.count)
        case "probeServersLatency":
            struct ProbeReq: Decodable { let serverIds: [String]? }
            let req = (try? JSONDecoder().decode(ProbeReq.self, from: pData))
            let ids = (req?.serverIds?.isEmpty == false) ? req!.serverIds! : stub.servers.map(\.id)
            let out = ids.map { ServerLatencyResult(serverId: $0, reachable: false, latencyMs: 0, checkedAt: "now", error: "timeout") }
            return try okVal(out)
        case "sftpTransferToServer":
            let req = try JSONDecoder().decode(SFTPPeerTransferRequest.self, from: pData)
            if req.srcPaths.isEmpty { return fail("请选择文件") }
            return try okVal(SFTPPeerTransferResult(filesTransferred: req.srcPaths.count, bytesTransferred: 0, dstDir: req.dstDir))
        case "sftpCancelTransfer":
            return try okVal(false)
        case "listVaultSnapshots":
            return try okVal(stub.snapshots.map(\.info))
        case "createVaultSnapshot":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            return try okVal(stub.makeSnapshot(reason: dict["reason"] ?? "手动备份"))
        case "restoreVaultSnapshot":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            guard let target = stub.snapshots.first(where: { $0.info.id == dict["id"] }) else { return fail("快照不存在") }
            _ = stub.makeSnapshot(reason: "恢复前备份")
            stub.servers = target.servers
            stub.keys = target.keys
            stub.shortcuts = target.shortcuts
            stub.templates = target.templates
            stub.tunnels = target.tunnels.map { var cp = $0; cp.status = "stopped"; return cp }
            return try okVal(target.info)
        case "deleteVaultSnapshot":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            stub.snapshots.removeAll { $0.info.id == dict["id"] }
            return try okVal(true)
        default:
            return try invokeStubV230(method: method, pData: pData, fail: fail)
        }
    }

    private func invokeStubV230(
        method: String,
        pData: Data,
        fail: (String) -> String
    ) throws -> String {
        let enc = JSONEncoder()
        func okVal<E: Encodable>(_ val: E) throws -> String {
            let s = String(data: try enc.encode(val), encoding: .utf8) ?? "null"
            return "{\"ok\":true,\"data\":\(s)}"
        }
        switch method {
        case "testAppProxy":
            let req = (try? JSONDecoder().decode(AppProxyTestPayload.self, from: pData))
            let host = (req?.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? req!.host.trimmingCharacters(in: .whitespacesAndNewlines)
                : stub.settings.appProxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
            let port = (req?.port ?? 0) > 0 ? (req?.port ?? 0) : stub.settings.appProxyPort
            if host.isEmpty || port <= 0 {
                return try okVal(ProxyTestResult(ok: false, latencyMs: 0, message: "代理未配置"))
            }
            return try okVal(ProxyTestResult(ok: false, latencyMs: 0, message: "连接失败"))
        case "setipGetCacheStatus":
            let fileCnt = stub.setipCacheReady ? 38 : 0
            return try okVal(SetipListCacheStatus(
                ready: stub.setipCacheReady,
                updatedAt: stub.setipCacheUpdatedAt,
                scriptVersion: stub.setipCacheReady ? stub.setipScriptVersion : nil,
                fileCount: fileCnt,
                comboCount: stub.setipCacheReady ? stub.setipCombos.count : 0,
                totalBytes: stub.setipCacheReady ? 102_400 : 0,
                combos: stub.setipCombos,
                provinces: SetipProvinceInfo.defaultCatalog
            ))
        case "setipRefreshLists":
            let ts = ISO8601DateFormatter().string(from: Date())
            stub.setipCacheReady = true
            stub.setipCacheUpdatedAt = ts
            return try okVal(SetipListCacheStatus(
                ready: true,
                updatedAt: ts,
                scriptVersion: stub.setipScriptVersion,
                fileCount: 38,
                comboCount: stub.setipCombos.count,
                totalBytes: 102_400,
                combos: stub.setipCombos,
                provinces: SetipProvinceInfo.defaultCatalog
            ))
        case "setipSaveCombo":
            var combo = try JSONDecoder().decode(SetipComboPreset.self, from: pData)
            let rawTokens = combo.regions.isEmpty
                ? combo.comboKey.split(whereSeparator: { $0 == "," || $0 == "_" || $0 == " " }).map(String.init)
                : combo.regions
            var normalized: [String] = []
            for raw in rawTokens {
                let tok = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if tok.isEmpty { continue }
                if tok == "china" || tok == "cn" {
                    if !normalized.contains(tok) { normalized.append(tok) }
                } else if let match = SetipProvinceInfo.defaultCatalog.first(where: {
                    $0.short == tok || $0.code == tok || $0.name == raw.trimmingCharacters(in: .whitespacesAndNewlines)
                }) {
                    if !normalized.contains(match.short) { normalized.append(match.short) }
                }
            }
            if normalized.isEmpty { return fail("地区输入不能为空") }
            combo.regions = normalized
            combo.comboKey = normalized.sorted().joined(separator: "_")
            if combo.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let existing = stub.setipCombos.first(where: { $0.comboKey == combo.comboKey }) {
                    combo.id = existing.id
                } else {
                    combo.id = UUID().uuidString.lowercased()
                }
            }
            if combo.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                combo.name = SetipProvinceInfo.displayRegions(normalized.joined(separator: ","))
            }
            combo.updatedAt = ISO8601DateFormatter().string(from: Date())
            if let idx = stub.setipCombos.firstIndex(where: { $0.id == combo.id || $0.comboKey == combo.comboKey }) {
                stub.setipCombos[idx] = combo
            } else {
                stub.setipCombos.append(combo)
            }
            return try okVal(combo)
        case "setipDeleteCombo":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            let targetId = (dict["id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            stub.setipCombos.removeAll { $0.id == targetId }
            return try okVal(true)
        case "setipGetServerConfig":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            let srvId = (dict["serverId"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let cfg = stub.setipConfigs[srvId] ?? SetipServerConfig(serverId: srvId, mode: "local", rules: [])
            return try okVal(cfg)
        case "setipSaveServerConfig":
            var cfg = try JSONDecoder().decode(SetipServerConfig.self, from: pData)
            let srvId = cfg.serverId.trimmingCharacters(in: .whitespacesAndNewlines)
            if srvId.isEmpty { return fail("主机 ID 不能为空") }
            cfg.serverId = srvId
            if cfg.mode != "server" { cfg.mode = "local" }
            stub.setipConfigs[srvId] = cfg
            return try okVal(cfg)
        case "setipInspect":
            struct Req: Decodable { let sessionId: String?; let serverId: String? }
            let req = try? JSONDecoder().decode(Req.self, from: pData)
            let srvId = (req?.serverId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let cfg = stub.setipConfigs[srvId] ?? SetipServerConfig(serverId: srvId, mode: "local", rules: [])
            let srvVer = cfg.lastPushedScriptVersion ?? ""
            let needsUp = !srvVer.isEmpty && srvVer != stub.setipScriptVersion
            return try okVal(SetipInspectResult(
                serverId: srvId,
                installed: !srvVer.isEmpty,
                version: srvVer,
                localScriptVersion: stub.setipScriptVersion,
                needsScriptUpgrade: needsUp,
                mode: cfg.mode,
                paused: false,
                enableCron: cfg.mode == "server",
                rules: cfg.rules,
                forwards: cfg.forwards,
                whitelistV4: cfg.whitelistV4,
                whitelistV6: cfg.whitelistV6,
                enableNpm: cfg.enableNpm,
                npmGroups: cfg.npmGroups,
                npmCfRealIp: cfg.npmCfRealIp,
                cacheFileCount: stub.setipCacheReady ? 38 : 0,
                serverListUpdatedAt: cfg.lastPushedListAt,
                localListUpdatedAt: stub.setipCacheUpdatedAt,
                needsListPush: cfg.mode == "local" && (cfg.lastPushedListAt.isEmpty || needsUp)
            ))
        case "setipApply":
            struct Req: Decodable { let sessionId: String?; let config: SetipServerConfig }
            let req = try JSONDecoder().decode(Req.self, from: pData)
            var updated = req.config
            let ts = ISO8601DateFormatter().string(from: Date())
            updated.lastAppliedAt = ts
            if updated.mode == "local" {
                updated.lastPushedListAt = ts
                updated.lastPushedScriptVersion = stub.setipScriptVersion
            }
            if !updated.serverId.isEmpty { stub.setipConfigs[updated.serverId] = updated }
            return try okVal(updated)
        case "setipPushLists":
            struct Req: Decodable { let sessionId: String?; let serverId: String? }
            let req = try? JSONDecoder().decode(Req.self, from: pData)
            let srvId = (req?.serverId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var cfg = stub.setipConfigs[srvId] ?? SetipServerConfig(serverId: srvId, mode: "local", rules: [])
            let ts = ISO8601DateFormatter().string(from: Date())
            cfg.lastPushedListAt = ts
            cfg.lastPushedScriptVersion = stub.setipScriptVersion
            if !srvId.isEmpty { stub.setipConfigs[srvId] = cfg }
            return try okVal(cfg)
        case "setipTogglePause":
            return try okVal(true)
        case "composeCheckDir":
            struct Req: Decodable { let sessionId: String?; let dir: String? }
            let req = try? JSONDecoder().decode(Req.self, from: pData)
            return try okVal(ComposeUpdatePrompt(
                sessionId: req?.sessionId ?? "",
                dir: req?.dir ?? "",
                images: []
            ))
        case "composeRunUpdate":
            return try okVal(true)
        case "dockerProxyPullImage":
            struct Req: Decodable { let sessionId: String?; let image: String? }
            let req = try? JSONDecoder().decode(Req.self, from: pData)
            let img = (req?.image ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if img.isEmpty { return fail("镜像名称不能为空") }
            return try okVal(true)
        case "sessionProxyGetStatus":
            struct Req: Decodable { let sessionId: String? }
            let req = try? JSONDecoder().decode(Req.self, from: pData)
            let sid = (req?.sessionId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let viaProxy = stub.settings.appProxyEnabled && !stub.settings.appProxyHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && stub.settings.appProxyPort > 0
            var st = stub.remoteProxies[sid] ?? RemoteProxyStatus(sessionId: sid)
            st.sessionId = sid
            st.viaAppProxy = viaProxy
            return try okVal(st)
        case "sessionProxySetEnabled":
            struct Req: Decodable { let sessionId: String?; let enabled: Bool?; let injectEnv: Bool? }
            let req = try? JSONDecoder().decode(Req.self, from: pData)
            let sid = (req?.sessionId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let viaProxy = stub.settings.appProxyEnabled && !stub.settings.appProxyHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && stub.settings.appProxyPort > 0
            let enabled = req?.enabled ?? false
            if !enabled {
                stub.remoteProxies.removeValue(forKey: sid)
                return try okVal(RemoteProxyStatus(sessionId: sid, enabled: false, viaAppProxy: viaProxy))
            }
            return fail("会话不存在或未连接")
        case "sessionProxySystemUpdate":
            return fail("会话不存在或未连接")
        case "sessionProxyDownload":
            let req = try JSONDecoder().decode(ProxyDownloadRequest.self, from: pData)
            let cleanUrl = req.url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !cleanUrl.hasPrefix("http://") && !cleanUrl.hasPrefix("https://") {
                return fail("URL 仅支持 http/https")
            }
            return fail("会话不存在或未连接")
        default:
            return "{\"ok\":true,\"data\":null}"
        }
    }
}
#endif
