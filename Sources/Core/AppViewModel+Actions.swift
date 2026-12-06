import Foundation

private struct ConnectPayload: Codable, Sendable { let serverId: String; let cols: Int; let rows: Int }
private struct ResizePayload: Codable, Sendable { let sessionId: String; let cols: Int; let rows: Int }
private struct GenerateKeyPayload: Codable, Sendable { let name: String; let algorithm: String; let passphrase: String; let comment: String }
private struct ImportKeyPayload: Codable, Sendable { let name: String; let pemContent: String; let passphrase: String; let comment: String }
struct RenameKeyPayload: Codable, Sendable { let id: String; let name: String }
struct DeployKeyPayload: Codable, Sendable {
    let keyId: String
    let serverIds: [String]
    let newPort: Int
    let clearOldKeys: Bool

    init(keyId: String, serverIds: [String], newPort: Int, clearOldKeys: Bool = false) {
        self.keyId = keyId; self.serverIds = serverIds; self.newPort = newPort; self.clearOldKeys = clearOldKeys
    }
}
private struct ClearHostPayload: Codable, Sendable { let host: String; let port: Int }
private struct SuggestPayload: Codable, Sendable { let input: String; let serverId: String; let sessionId: String }
private struct HistoryListPayload: Codable, Sendable { let serverId: String; let limit: Int }
private struct RunShortcutPayload: Codable, Sendable { let sessionId: String; let shortcutId: String; let execute: Bool }

extension AppViewModel {
    func refreshAll() async {
        let epoch = loadEpoch
        async let srvTask: [ServerView]? = try? core.callEmpty("listServers")
        async let keyTask: [SSHKeyMeta]? = try? core.callEmpty("listSSHKeys")
        async let scTask: [CommandShortcut]? = try? core.callEmpty("listShortcuts")
        async let tplTask: [BuiltinTemplate]? = try? core.callEmpty("listOpsTemplates")
        async let setTask: AppSettings? = try? core.callEmpty("getSettings")
        async let cacheTask: SSHCacheInfo? = try? core.callEmpty("getSSHCacheInfo")
        async let histTask: [CommandRecord]? = try? core.call("listCommandHistory", HistoryListPayload(serverId: "", limit: 200))
        async let syncTask: SyncOverview? = try? core.callEmpty("getSyncOverview")

        let (srvs, keys, scs, tpls, cfg, cache, hist, syncOv) = await (
            srvTask, keyTask, scTask, tplTask, setTask, cacheTask, histTask, syncTask
        )
        guard !lockState.locked, loadEpoch == epoch else { return }
        if let srvs { servers = srvs }
        if let keys { sshKeys = keys }
        if let scs { shortcuts = scs }
        if let tpls { templates = tpls }
        if let cfg { settings = cfg }
        if let cache { sshCache = cache }
        if let hist { history = hist }
        if let syncOv { syncOverview = syncOv }

        let inboxSeq = syncInboxSeq
        Task { [weak self] in
            guard let self, !self.lockState.locked, self.loadEpoch == epoch else { return }
            if let inbox: [SyncInboxItem] = try? await self.core.callEmpty("listSyncInbox"),
               !self.lockState.locked, self.loadEpoch == epoch, self.syncInboxSeq == inboxSeq {
                self.syncInbox = inbox
            }
        }
    }

    func saveServer(_ req: ServerSaveRequest) async -> Bool {
        do {
            let saved: ServerView = try await core.call("saveServer", req)
            if let idx = servers.firstIndex(where: { $0.id == saved.id }) { servers[idx] = saved }
            else { servers.append(saved) }
            servers = (try? await core.callEmpty("listServers")) ?? servers
            showToast("已保存主机")
            return true
        } catch {
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    func deleteServer(_ id: String) async {
        do {
            let _: Bool = try await core.call("deleteServer", ["id": id])
            servers.removeAll { $0.id == id }; showToast("已删除主机")
        } catch { showToast(error.localizedDescription, isError: true) }
    }

    func testConnection(_ req: ServerSaveRequest) async -> (Bool, String) {
        do {
            let msg: String = try await core.call("testServerConnection", req)
            return (true, msg.isEmpty ? "连接成功" : msg)
        } catch { return (false, error.localizedDescription) }
    }

    func generateKey(name: String, algorithm: String, passphrase: String, comment: String) async -> Bool {
        do {
            let _: SSHKeyMeta = try await core.call("generateSSHKey", GenerateKeyPayload(name: name, algorithm: algorithm, passphrase: passphrase, comment: comment))
            sshKeys = (try? await core.callEmpty("listSSHKeys")) ?? sshKeys
            showToast("密钥已生成"); return true
        } catch { showToast(error.localizedDescription, isError: true); return false }
    }

    func importKey(name: String, pem: String, passphrase: String, comment: String) async -> Bool {
        do {
            let _: SSHKeyMeta = try await core.call("importSSHKey", ImportKeyPayload(name: name, pemContent: pem, passphrase: passphrase, comment: comment))
            sshKeys = (try? await core.callEmpty("listSSHKeys")) ?? sshKeys
            showToast("密钥已导入"); return true
        } catch { showToast(error.localizedDescription, isError: true); return false }
    }

    func renameKey(id: String, name: String) async -> Bool {
        do {
            let updated: SSHKeyMeta = try await core.call("renameSSHKey", RenameKeyPayload(id: id, name: name))
            if let idx = sshKeys.firstIndex(where: { $0.id == updated.id }) { sshKeys[idx] = updated }
            sshKeys = (try? await core.callEmpty("listSSHKeys")) ?? sshKeys
            showToast("已重命名"); return true
        } catch { showToast(error.localizedDescription, isError: true); return false }
    }

    func deleteKey(_ id: String) async {
        do {
            let _: Bool = try await core.call("deleteSSHKey", ["id": id])
            sshKeys.removeAll { $0.id == id }
            servers = (try? await core.callEmpty("listServers")) ?? servers
            showToast("密钥已删除")
        } catch { showToast(error.localizedDescription, isError: true) }
    }

    func deployKey(keyId: String, serverIds: [String], newPort: Int = 0, clearOldKeys: Bool = false) async -> [KeyDeployResult] {
        do {
            let payload = DeployKeyPayload(keyId: keyId, serverIds: serverIds, newPort: newPort, clearOldKeys: clearOldKeys)
            let results: [KeyDeployResult] = try await core.call("deploySSHKey", payload)
            sshKeys = (try? await core.callEmpty("listSSHKeys")) ?? sshKeys
            servers = (try? await core.callEmpty("listServers")) ?? servers
            await refreshSSHCache()
            return results
        } catch { showToast(error.localizedDescription, isError: true); return [] }
    }

    func refreshSSHCache() async {
        let epoch = loadEpoch
        if let info: SSHCacheInfo = try? await core.callEmpty("getSSHCacheInfo"), !lockState.locked, loadEpoch == epoch { sshCache = info }
    }

    func deleteTrustedHost(host: String, port: Int) async {
        do {
            let _: SSHCacheClearResult = try await core.call("clearSSHHostCache", ClearHostPayload(host: host, port: port))
            await refreshSSHCache(); showToast("已清除主机指纹")
        } catch { showToast(error.localizedDescription, isError: true) }
    }

    func clearAllTrustedHosts() async {
        do {
            let _: SSHCacheClearResult = try await core.callEmpty("clearAllSSHCache")
            await refreshSSHCache(); showToast("已清空全部主机指纹")
        } catch { showToast(error.localizedDescription, isError: true) }
    }

    func connect(server: ServerView, cols: Int = 80, rows: Int = 24) async {
        let placeholderId = "pending-\(UUID().uuidString)"
        sessions.append(SessionInfo(
            sessionId: placeholderId, serverId: server.id, serverName: server.name,
            host: server.host, port: server.port, username: server.username,
            status: "connecting", sftpReady: false,
            homeDir: server.defaultRemotePath.isEmpty ? "/" : server.defaultRemotePath
        ))
        activeSessionId = placeholderId
        selectedTab = .terminal

        do {
            let info: SessionInfo = try await core.call("connectServer", ConnectPayload(serverId: server.id, cols: max(10, cols), rows: max(5, rows)))
            guard !lockState.locked, sessions.contains(where: { $0.sessionId == placeholderId }) else {
                sessions.removeAll { $0.sessionId == placeholderId }
                let _: Bool? = try? await core.call("disconnectSession", ["sessionId": info.sessionId])
                return
            }
            sessions.removeAll { $0.sessionId == placeholderId }
            let controller = makeTerminalController(sessionId: info.sessionId, cols: cols, rows: rows)
            controllerRegistry.set(controller, for: info.sessionId)
            terminalControllers[info.sessionId] = controller
            let initialDir = server.defaultRemotePath.isEmpty ? info.homeDir : server.defaultRemotePath
            if sessionCwds[info.sessionId] == nil {
                sessionCwds[info.sessionId] = initialDir.isEmpty ? "/" : initialDir
            }
            var finalInfo = info
            finalInfo.currentDir = sessionCwds[info.sessionId] ?? "/"
            if let idx = sessions.firstIndex(where: { $0.sessionId == info.sessionId }) { sessions[idx] = finalInfo }
            else { sessions.append(finalInfo) }
            activeSessionId = info.sessionId
            if settings.autoOpenSftp { pendingAutoOpenSftpSessionId = info.sessionId }
            await refreshSSHCache()
            servers = (try? await core.callEmpty("listServers")) ?? servers
        } catch {
            sessions.removeAll { $0.sessionId == placeholderId }
            if activeSessionId == placeholderId { activeSessionId = sessions.last?.sessionId }
            showToast(error.localizedDescription, isError: true)
        }
    }

    func reconnect(sessionId: String) async {
        guard let existingIdx = sessions.firstIndex(where: { $0.sessionId == sessionId }) else { return }
        let oldSession = sessions[existingIdx]
        let existingController = terminalControllers[sessionId]
        let (rows, cols) = existingController?.screenSize() ?? (24, 80)
        sessions[existingIdx].status = "reconnecting"
        resizeTasks.removeValue(forKey: sessionId)?.cancel()

        do {
            let _: Bool? = try? await core.call("disconnectSession", ["sessionId": sessionId])
            let info: SessionInfo = try await core.call("connectServer", ConnectPayload(serverId: oldSession.serverId, cols: max(10, cols), rows: max(5, rows)))
            guard !lockState.locked, sessions.contains(where: { $0.sessionId == sessionId }) else {
                let _: Bool? = try? await core.call("disconnectSession", ["sessionId": info.sessionId])
                return
            }
            let coreBridge = self.core
            let newSid = info.sessionId
            let ctrl = existingController ?? makeTerminalController(sessionId: newSid, cols: cols, rows: rows)
            if existingController != nil {
                ctrl.resetForReconnect(notice: "\r\n--- 已重新连接 ---\r\n")
            }
            ctrl.rebindSession(
                newSessionId: newSid,
                onSendData: { data in coreBridge.writeInput(sessionId: newSid, data: data) },
                onCwdDetected: { [weak self] path in
                    Task { @MainActor [weak self] in self?.handleRemoteCwdChange(sessionId: newSid, path: path) }
                },
                onInputLineChanged: { [weak self] line in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeSessionId == newSid else { return }
                        if line.isEmpty { self.clearCompletions() }
                        else { self.fetchCompletions(input: line, sessionId: newSid) }
                    }
                }
            )

            if newSid != sessionId {
                controllerRegistry.remove(for: sessionId)
                terminalControllers.removeValue(forKey: sessionId)
                sessionMetrics.removeValue(forKey: sessionId)
                sessionCwds.removeValue(forKey: sessionId)
                sessions.removeAll { $0.sessionId == sessionId }
            }
            controllerRegistry.set(ctrl, for: newSid)
            terminalControllers[newSid] = ctrl
            if sessionCwds[newSid] == nil {
                sessionCwds[newSid] = info.homeDir.isEmpty ? "/" : info.homeDir
            }
            var finalInfo = info
            finalInfo.currentDir = sessionCwds[newSid] ?? "/"
            if let idx = sessions.firstIndex(where: { $0.sessionId == newSid }) { sessions[idx] = finalInfo }
            else { sessions.append(finalInfo) }
            activeSessionId = newSid
            await refreshSSHCache()
            servers = (try? await core.callEmpty("listServers")) ?? servers
            showToast("已重新连接")
        } catch {
            if let idx = sessions.firstIndex(where: { $0.sessionId == sessionId }) {
                sessions[idx].status = "disconnected"
                sessions[idx].error = error.localizedDescription
            }
            showToast(error.localizedDescription, isError: true)
        }
    }

    func disconnect(sessionId: String) async {
        resizeTasks.removeValue(forKey: sessionId)?.cancel()
        let _: Bool? = try? await core.call("disconnectSession", ["sessionId": sessionId])
        controllerRegistry.remove(for: sessionId)
        terminalControllers.removeValue(forKey: sessionId)
        sessionMetrics.removeValue(forKey: sessionId)
        sessionCwds.removeValue(forKey: sessionId)
        if pendingAutoOpenSftpSessionId == sessionId { pendingAutoOpenSftpSessionId = nil }
        sessions.removeAll { $0.sessionId == sessionId }
        if activeSessionId == sessionId { activeSessionId = sessions.last?.sessionId }
        clearCompletions()
    }

    func selectSession(_ sessionId: String) {
        guard sessions.contains(where: { $0.sessionId == sessionId }) else { return }
        activeSessionId = sessionId
        clearCompletions()
    }

    func sendTerminalData(sessionId: String, data: Data) {
        if let ctrl = terminalControllers[sessionId] { ctrl.sendRawBytes(data) }
        else { core.writeInput(sessionId: sessionId, data: data) }
    }

    func sendTerminalString(sessionId: String, text: String) {
        if let ctrl = terminalControllers[sessionId] { ctrl.sendText(text) }
        else if let data = text.data(using: .utf8) { core.writeInput(sessionId: sessionId, data: data) }
    }

    func fillTerminalInput(sessionId: String, text: String) {
        guard let ctrl = terminalControllers[sessionId] else { return }
        ctrl.selection = nil
        ctrl.scrollToBottom()
        ctrl.fillInput(text, pasteGuardEnabled: settings.pasteGuardEnabled)
    }

    func executeTerminalCommand(sessionId: String, command: String) {
        var clean = command.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        while clean.last == "\n" { clean.removeLast() }
        guard !clean.isEmpty else { return }
        let payload = clean.replacingOccurrences(of: "\n", with: "\r") + "\r"
        if let ctrl = terminalControllers[sessionId] {
            ctrl.selection = nil
            ctrl.sendRawString(payload)
        } else if let data = payload.data(using: .utf8) {
            core.writeInput(sessionId: sessionId, data: data)
        }
    }

    func resizeTerminal(sessionId: String, cols: Int, rows: Int) {
        let c = max(10, min(400, cols)); let r = max(5, min(200, rows))
        terminalControllers[sessionId]?.resize(cols: c, rows: r)
        resizeTasks[sessionId]?.cancel()
        resizeTasks[sessionId] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 35_000_000)
            guard !Task.isCancelled, let self else { return }
            self.resizeTasks.removeValue(forKey: sessionId)
            let _: Bool? = try? await self.core.call("resizeTerminal", ResizePayload(sessionId: sessionId, cols: c, rows: r))
        }
    }

    func fetchCompletions(input: String, sessionId: String) {
        completionTask?.cancel()
        guard settings.autocompleteEnabled, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            completions = []
            return
        }
        let serverId = sessions.first(where: { $0.sessionId == sessionId })?.serverId ?? ""
        completionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 70_000_000)
            guard !Task.isCancelled, let self else { return }
            let items: [CompletionItem] = (try? await self.core.call("suggestCommands", SuggestPayload(input: input, serverId: serverId, sessionId: sessionId))) ?? []
            if !Task.isCancelled { self.completions = Array(items.prefix(5)) }
        }
    }

    func clearCompletions() {
        completionTask?.cancel()
        if !completions.isEmpty { completions = [] }
    }

    func pollMetricsIfNeeded(sessionId: String) async {
        guard isSceneActive, selectedTab == .terminal, !lockState.locked,
              settings.monitorBarEnabled, sessions.first(where: { $0.sessionId == sessionId })?.isConnected == true else { return }
        if let metrics: HostMetrics = try? await core.call("getSessionMetrics", ["sessionId": sessionId]) {
            sessionMetrics[sessionId] = metrics
        }
    }

    func saveShortcut(_ sc: CommandShortcut) async -> Bool {
        do {
            let _: CommandShortcut = try await core.call("saveShortcut", sc)
            shortcuts = (try? await core.callEmpty("listShortcuts")) ?? shortcuts
            showToast("已保存快捷命令")
            return true
        } catch {
            showToast(error.localizedDescription, isError: true); return false
        }
    }

    func deleteShortcut(_ id: String) async {
        do {
            let _: Bool = try await core.call("deleteShortcut", ["id": id])
            shortcuts.removeAll { $0.id == id }; showToast("已删除快捷命令")
        } catch { showToast(error.localizedDescription, isError: true) }
    }

    func runShortcut(_ sc: CommandShortcut, sessionId: String, execute: Bool) async {
        if !execute, terminalControllers[sessionId] != nil {
            fillTerminalInput(sessionId: sessionId, text: sc.command)
            return
        }
        do {
            let _: Bool = try await core.call("runShortcut", RunShortcutPayload(sessionId: sessionId, shortcutId: sc.id, execute: execute))
            shortcuts = (try? await core.callEmpty("listShortcuts")) ?? shortcuts
        } catch { showToast(error.localizedDescription, isError: true) }
    }

    func saveTemplate(_ tpl: BuiltinTemplate) async -> Bool {
        do {
            let _: BuiltinTemplate = try await core.call("saveOpsTemplate", tpl)
            templates = (try? await core.callEmpty("listOpsTemplates")) ?? templates
            showToast("已保存模板"); return true
        } catch { showToast(error.localizedDescription, isError: true); return false }
    }

    func deleteTemplate(_ id: String) async {
        do {
            let _: Bool = try await core.call("deleteOpsTemplate", ["id": id])
            templates.removeAll { $0.id == id }; showToast("已删除模板")
        } catch { showToast(error.localizedDescription, isError: true) }
    }

    func loadPresets() async {
        do {
            let res: PresetLoadResult = try await core.callEmpty("loadPresetTemplates")
            templates = res.templates.isEmpty ? ((try? await core.callEmpty("listOpsTemplates")) ?? templates) : res.templates
            showToast(res.added > 0 ? "已加载 \(res.added) 项预设模板" : "预设模板已是最新")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func refreshHistory(serverId: String = "") async {
        let epoch = loadEpoch
        if let list: [CommandRecord] = try? await core.call("listCommandHistory", HistoryListPayload(serverId: serverId, limit: 200)),
           !lockState.locked, loadEpoch == epoch {
            history = list
        }
    }

    func deleteHistory(_ id: String) async {
        do { let _: Bool = try await core.call("deleteHistoryEntry", ["id": id]); history.removeAll { $0.id == id } }
        catch { showToast(error.localizedDescription, isError: true) }
    }

    func clearHistory(serverId: String = "") async {
        do {
            let _: Bool = try await core.call("clearHistory", ["serverId": serverId])
            await refreshHistory(serverId: serverId); showToast("已清空命令历史")
        } catch { showToast(error.localizedDescription, isError: true) }
    }

    func updateSettings(_ next: AppSettings) async {
        var clamped = next
        clamped.terminalFontSize = max(10, min(22, clamped.terminalFontSize))
        settings = clamped
        do { settings = try await core.call("saveSettings", clamped) }
        catch { showToast(error.localizedDescription, isError: true) }
    }

    func setTouchMode(_ mode: TouchCursorMode) { touchMode = mode; persistTouchPreferences() }
    func setTouchSensitivity(_ sens: TouchSensitivity) { touchSensitivity = sens; persistTouchPreferences() }
    func setTouchInertia(_ enabled: Bool) { touchInertiaEnabled = enabled; persistTouchPreferences() }

    func checkUpdates() async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }
        do {
            let res: UpdateCheckResult = try await core.callEmpty("checkForUpdates")
            updateResult = res
            showToast(res.hasUpdate ? "发现新版本 v\(res.latestVersion)" : "已是最新版本")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func checkUpdatesQuietly() async {
        if let res: UpdateCheckResult = try? await core.callEmpty("checkForUpdates") { updateResult = res }
    }

    private func makeTerminalController(sessionId: String, cols: Int, rows: Int) -> TerminalSessionController {
        let registry = self.controllerRegistry
        let coreBridge = self.core
        return TerminalSessionController(
            sessionId: sessionId, initialCols: cols, initialRows: rows,
            keywordHighlightEnabled: { registry.isKeywordHighlightEnabled() },
            onCwdDetected: { [weak self] remotePath in
                Task { @MainActor [weak self] in self?.handleRemoteCwdChange(sessionId: sessionId, path: remotePath) }
            },
            onInputLineChanged: { [weak self] line in
                Task { @MainActor [weak self] in
                    guard let self, self.activeSessionId == sessionId else { return }
                    if line.isEmpty { self.clearCompletions() }
                    else { self.fetchCompletions(input: line, sessionId: sessionId) }
                }
            },
            onSendData: { data in coreBridge.writeInput(sessionId: sessionId, data: data) }
        )
    }

    func handleRemoteCwdChange(sessionId: String, path: String) {
        updateRemoteCwd(sessionId: sessionId, path: path)
        if settings.sftpFollowTerminal {
            Task { let _: Bool? = try? await core.call("setSessionCWD", ["sessionId": sessionId, "remotePath": path]) }
        }
    }
}
