import Combine
import Foundation

struct ConnectPayload: Codable, Sendable { let serverId: String; let cols: Int; let rows: Int }
private struct ResizePayload: Codable, Sendable { let sessionId: String; let cols: Int; let rows: Int }
private struct SuggestPayload: Codable, Sendable { let input: String; let serverId: String; let sessionId: String }
struct TerminalBroadcastPayload: Codable, Sendable { let sessionIds: [String]; let data: String }
private struct ComposeRunUpdatePayload: Codable, Sendable {
    let sessionId: String
    let dir: String
    let mode: String
    let images: [String]
}
private struct SetipPushListsPayload: Codable, Sendable {
    let sessionId: String
    let serverId: String
}

final class BroadcastRoutingBox: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var connectedIds: [String] = []
    private var _lastBroadcast: TerminalBroadcastPayload?

    var lastBroadcast: TerminalBroadcastPayload? {
        lock.lock(); defer { lock.unlock() }; return _lastBroadcast
    }

    func update(enabled: Bool, connectedIds: [String]) {
        lock.lock()
        self.enabled = enabled
        self.connectedIds = connectedIds
        lock.unlock()
    }

    func reset() {
        lock.lock()
        enabled = false
        connectedIds.removeAll()
        _lastBroadcast = nil
        lock.unlock()
    }

    func dispatch(fromSessionId: String, data: Data, core: GravityCoreBridge) {
        guard !data.isEmpty else { return }
        lock.lock()
        let isBcast = enabled && connectedIds.count >= 2 && connectedIds.contains(fromSessionId)
        let targets = connectedIds
        if isBcast {
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            _lastBroadcast = TerminalBroadcastPayload(sessionIds: targets, data: text)
        }
        lock.unlock()

        if isBcast {
            core.writeBroadcastInput(sessionIds: targets, data: data)
        } else {
            core.writeInput(sessionId: fromSessionId, data: data)
        }
    }
}

@MainActor
final class TerminalStore: ObservableObject {
    @Published var sessions: [SessionInfo] = [] {
        didSet {
            if sessions.count < 2 && broadcastEnabled { broadcastEnabled = false }
            syncBroadcastBox()
            syncIdleTimerState()
            let activeIds = Set(sessions.map(\.sessionId))
            onSessionsChanged?(activeIds)
        }
    }
    @Published var activeSessionId: String? = nil { didSet { syncIdleTimerState() } }
    @Published var broadcastEnabled: Bool = false { didSet { syncBroadcastBox() } }
    @Published var terminalControllers: [String: TerminalSessionController] = [:]
    @Published var sessionMetrics: [String: HostMetrics] = [:]
    @Published var completions: [CompletionItem] = []
    @Published var sessionCwds: [String: String] = [:]
    @Published var pendingAutoOpenSftpSessionId: String? = nil
    @Published var liveFollowedCwdVersion: UInt64 = 0
    @Published var composePromptsBySession: [String: ComposeUpdatePrompt] = [:]
    @Published var dismissedComposeDirs: Set<String> = []
    @Published var composeProgressBySession: [String: ComposeUpdateProgressEvent] = [:]
    @Published var setipPromptsBySession: [String: SetipSyncPromptEvent] = [:]
    @Published var dismissedSetipSessions: Set<String> = []
    @Published var pushingSetipSessions: Set<String> = []
    @Published var remoteProxyBySession: [String: RemoteProxyStatus] = [:]
    @Published var togglingProxySessions: Set<String> = []
    @Published var systemUpdatingSessions: Set<String> = []
    @Published var proxyDownloadProgressBySession: [String: ProxyDownloadProgressEvent] = [:]
    @Published var proxyDownloadingSessions: Set<String> = []

    nonisolated let core: GravityCoreBridge
    nonisolated let controllerRegistry = ControllerRegistry()
    nonisolated let broadcastBox = BroadcastRoutingBox()
    let lock: LockStore
    let toast: ToastCenter
    let router: AppRouter
    let hosts: HostsStore
    let settingsStore: SettingsStore
    private let bgGuard: BackgroundSessionGuard
    var onSessionsChanged: ((Set<String>) -> Void)?

    private var completionTask: Task<Void, Never>?
    private var completionReqSeq: UInt64 = 0
    var resizeTasks: [String: Task<Void, Never>] = [:]

    init(
        core: GravityCoreBridge = .shared,
        lock: LockStore, toast: ToastCenter, router: AppRouter,
        hosts: HostsStore, settings: SettingsStore,
        bgGuard: BackgroundSessionGuard = .shared
    ) {
        self.core = core
        self.lock = lock
        self.toast = toast
        self.router = router
        self.hosts = hosts
        self.settingsStore = settings
        self.bgGuard = bgGuard
        router.onTabChanged = { [weak self] in self?.syncIdleTimerState() }
    }

    var settings: AppSettings { settingsStore.settings }

    var activeSession: SessionInfo? {
        guard let activeSessionId else { return nil }
        return sessions.first { $0.sessionId == activeSessionId }
    }

    var activeController: TerminalSessionController? {
        guard let activeSessionId else { return nil }
        return terminalControllers[activeSessionId]
    }

    var hasActiveWork: Bool { sessions.contains { $0.isConnected || $0.isConnecting } }

    var connectedBroadcastTargetIds: [String] {
        let connected = sessions.filter(\.isConnected).map(\.sessionId)
        return (broadcastEnabled && connected.count >= 2) ? connected : []
    }

    func broadcastTargets(for sessionId: String) -> [String] {
        let targets = connectedBroadcastTargetIds
        if targets.count >= 2 && targets.contains(sessionId) {
            return targets
        }
        return [sessionId]
    }

    private func syncBroadcastBox() {
        let connected = sessions.filter(\.isConnected).map(\.sessionId)
        broadcastBox.update(enabled: broadcastEnabled, connectedIds: connected)
    }

    func toggleBroadcast() {
        guard sessions.count >= 2 else { broadcastEnabled = false; return }
        broadcastEnabled.toggle()
    }

    func syncIdleTimerState() {
        let active = !lock.isLocked && router.selectedTab == .terminal && (activeSession?.isConnected == true)
        bgGuard.updateIdleTimer(activeTerminalVisible: active)
    }

    func applyKeywordHighlight(_ enabled: Bool) {
        controllerRegistry.setKeywordHighlightEnabled(enabled)
    }

    /// Drops every session and controller (vault locked / reset).
    func reset() {
        resizeTasks.values.forEach { $0.cancel() }
        resizeTasks.removeAll()
        completionTask?.cancel()
        completionReqSeq &+= 1
        controllerRegistry.removeAll()
        terminalControllers.removeAll()
        sessions.removeAll()
        sessionMetrics.removeAll()
        sessionCwds.removeAll()
        activeSessionId = nil
        broadcastEnabled = false
        broadcastBox.reset()
        pendingAutoOpenSftpSessionId = nil
        completions.removeAll()
        composePromptsBySession.removeAll()
        dismissedComposeDirs.removeAll()
        composeProgressBySession.removeAll()
        setipPromptsBySession.removeAll()
        dismissedSetipSessions.removeAll()
        pushingSetipSessions.removeAll()
        remoteProxyBySession.removeAll()
        togglingProxySessions.removeAll()
        systemUpdatingSessions.removeAll()
        proxyDownloadProgressBySession.removeAll()
        proxyDownloadingSessions.removeAll()
    }

    // MARK: - Core events

    func handleSessionStatus(_ session: SessionInfo) {
        var updated = session
        let sid = updated.sessionId
        if !updated.homeDir.isEmpty && (sessionCwds[sid] == nil || sessionCwds[sid] == "/") {
            sessionCwds[sid] = updated.homeDir
        }
        if let existingCwd = sessionCwds[sid], !existingCwd.isEmpty {
            updated.currentDir = existingCwd
        }
        if let idx = sessions.firstIndex(where: { $0.sessionId == sid }) {
            sessions[idx] = updated
        } else {
            sessions.append(updated)
        }
    }

    static func mergeReturnedSessionInfo(
        rpcInfo: SessionInfo,
        existingLive: SessionInfo?,
        preferredInitialDir: String,
        recordedCwd: String?
    ) -> (merged: SessionInfo, resolvedCwd: String) {
        let fallbackDir = preferredInitialDir.isEmpty ? (rpcInfo.homeDir.isEmpty ? "/" : rpcInfo.homeDir) : preferredInitialDir
        let effectiveCwd: String = {
            if let recordedCwd, !recordedCwd.isEmpty, recordedCwd != "/" {
                return recordedCwd
            }
            if let live = existingLive, !live.currentDir.isEmpty, live.currentDir != "/" {
                return live.currentDir
            }
            if let recordedCwd, !recordedCwd.isEmpty {
                return fallbackDir != "/" ? fallbackDir : recordedCwd
            }
            return fallbackDir.isEmpty ? "/" : fallbackDir
        }()

        var out = rpcInfo
        if let live = existingLive {
            if live.status != "connecting" {
                out.status = live.status
            }
            if live.sftpReady {
                out.sftpReady = true
            }
            if !live.error.isEmpty {
                out.error = live.error
            }
            if !live.homeDir.isEmpty && (out.homeDir.isEmpty || out.homeDir == "/") {
                out.homeDir = live.homeDir
            }
        }
        out.currentDir = effectiveCwd
        return (out, effectiveCwd)
    }

    // MARK: - CWD

    func currentRemoteDir(for sessionId: String) -> String {
        if let cwd = sessionCwds[sessionId], !cwd.isEmpty { return cwd }
        return sessions.first(where: { $0.sessionId == sessionId })?.currentDir ?? "/"
    }

    func updateRemoteCwd(sessionId: String, path: String) {
        guard !path.isEmpty else { return }
        sessionCwds[sessionId] = path
        if let idx = sessions.firstIndex(where: { $0.sessionId == sessionId }) { sessions[idx].currentDir = path }
        if let existing = composePromptsBySession[sessionId],
           Self.normalizeRemoteDir(existing.dir) != Self.normalizeRemoteDir(path) {
            composePromptsBySession.removeValue(forKey: sessionId)
        }
    }

    static func normalizeRemoteDir(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s.isEmpty ? "/" : s
    }

    static func composeDismissKey(sessionId: String, dir: String) -> String {
        "\(sessionId)|\(normalizeRemoteDir(dir))"
    }

    func activeComposeProgress(for sessionId: String?) -> ComposeUpdateProgressEvent? {
        guard let sid = sessionId, !sid.isEmpty,
              let prog = composeProgressBySession[sid],
              !prog.done else { return nil }
        return prog
    }

    var activeComposeProgress: ComposeUpdateProgressEvent? {
        activeComposeProgress(for: activeSessionId)
    }

    func activeComposePrompt(for sessionId: String?) -> ComposeUpdatePrompt? {
        guard let sid = sessionId, !sid.isEmpty,
              let prompt = composePromptsBySession[sid],
              !prompt.images.isEmpty else { return nil }
        let curCwd = Self.normalizeRemoteDir(currentRemoteDir(for: sid))
        let promptDir = Self.normalizeRemoteDir(prompt.dir)
        guard curCwd == promptDir else { return nil }
        let key = Self.composeDismissKey(sessionId: sid, dir: promptDir)
        guard !dismissedComposeDirs.contains(key) else { return nil }
        return prompt
    }

    var activeComposePrompt: ComposeUpdatePrompt? {
        activeComposePrompt(for: activeSessionId)
    }

    func activeSetipPrompt(for sessionId: String?) -> SetipSyncPromptEvent? {
        guard let sid = sessionId, !sid.isEmpty,
              !dismissedSetipSessions.contains(sid),
              let prompt = setipPromptsBySession[sid],
              (prompt.needsListRefresh || prompt.needsScriptUpgrade == true) else { return nil }
        return prompt
    }

    var activeSetipPrompt: SetipSyncPromptEvent? {
        activeSetipPrompt(for: activeSessionId)
    }

    func handleComposeUpdateAvailable(_ prompt: ComposeUpdatePrompt) {
        let sid = prompt.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty, !prompt.images.isEmpty else { return }
        composePromptsBySession[sid] = prompt
    }

    func handleComposeUpdateCleared(sessionId: String, dir: String) {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return }
        if dir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            composePromptsBySession.removeValue(forKey: sid)
        } else if let cur = composePromptsBySession[sid],
                  Self.normalizeRemoteDir(cur.dir) == Self.normalizeRemoteDir(dir) {
            composePromptsBySession.removeValue(forKey: sid)
        }
    }

    func handleComposeUpdateProgress(_ prog: ComposeUpdateProgressEvent) {
        let sid = prog.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return }
        if prog.done {
            composeProgressBySession.removeValue(forKey: sid)
            if !prog.error.isEmpty {
                toast.show(prog.error, isError: true)
            } else if !prog.dir.isEmpty {
                handleComposeUpdateCleared(sessionId: sid, dir: prog.dir)
                toast.show(prog.message.isEmpty ? "已更新" : prog.message)
            }
        } else {
            composeProgressBySession[sid] = prog
        }
    }

    func dismissComposePrompt(sessionId: String, dir: String) {
        let key = Self.composeDismissKey(sessionId: sessionId, dir: dir)
        dismissedComposeDirs.insert(key)
    }

    func runComposeUpdate(sessionId: String, prompt: ComposeUpdatePrompt, mode: String) async {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return }
        let targetImages = prompt.images.filter(\.hasUpdate).map(\.image)
        let images = targetImages.isEmpty ? prompt.images.map(\.image) : targetImages
        composeProgressBySession[sid] = ComposeUpdateProgressEvent(
            sessionId: sid,
            dir: prompt.dir,
            mode: mode,
            stage: "start",
            percent: 0,
            message: mode == "proxy" ? "拉取镜像..." : "更新编排...",
            done: false
        )
        do {
            let _: Bool = try await core.call(
                "composeRunUpdate",
                ComposeRunUpdatePayload(sessionId: sid, dir: prompt.dir, mode: mode, images: images)
            )
            composeProgressBySession.removeValue(forKey: sid)
            handleComposeUpdateCleared(sessionId: sid, dir: prompt.dir)
            toast.show("更新完成")
        } catch {
            composeProgressBySession.removeValue(forKey: sid)
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func handleSetipSyncPrompt(_ prompt: SetipSyncPromptEvent) {
        let sid = prompt.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return }
        if prompt.needsListRefresh || prompt.needsScriptUpgrade == true {
            setipPromptsBySession[sid] = prompt
        } else {
            setipPromptsBySession.removeValue(forKey: sid)
        }
    }

    func dismissSetipPrompt(sessionId: String) {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return }
        dismissedSetipSessions.insert(sid)
        setipPromptsBySession.removeValue(forKey: sid)
    }

    func refreshAndPushSetipLists(sessionId: String) async {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty, !pushingSetipSessions.contains(sid) else { return }
        pushingSetipSessions.insert(sid)
        defer { pushingSetipSessions.remove(sid) }
        let serverId = setipPromptsBySession[sid]?.serverId
            ?? sessions.first(where: { $0.sessionId == sid })?.serverId
            ?? ""
        do {
            let _: SetipListCacheStatus? = try? await core.callEmpty("setipRefreshLists")
            let _: SetipServerConfig = try await core.call(
                "setipPushLists",
                SetipPushListsPayload(sessionId: sid, serverId: serverId)
            )
            setipPromptsBySession.removeValue(forKey: sid)
            toast.show("已更新并推送")
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    // MARK: - v2.5.0 Session Proxy & Proxy Download

    func remoteProxyStatus(for sessionId: String) -> RemoteProxyStatus {
        remoteProxyBySession[sessionId] ?? RemoteProxyStatus(
            sessionId: sessionId,
            viaAppProxy: settings.appProxyEnabled && !settings.appProxyHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && settings.appProxyPort > 0
        )
    }

    func handleRemoteProxyStatus(_ status: RemoteProxyStatus) {
        let sid = status.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return }
        remoteProxyBySession[sid] = status
    }

    func handleProxyDownloadProgress(_ prog: ProxyDownloadProgressEvent) {
        let sid = prog.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return }
        if prog.done {
            proxyDownloadProgressBySession.removeValue(forKey: sid)
            if !prog.error.isEmpty {
                toast.show(prog.error, isError: true)
            }
        } else {
            proxyDownloadProgressBySession[sid] = prog
        }
    }

    @discardableResult
    func sessionProxyGetStatus(sessionId: String) async throws -> RemoteProxyStatus {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        let st = try await core.sessionProxyGetStatus(sessionId: sid)
        if !lock.isLocked && !sid.isEmpty {
            remoteProxyBySession[sid] = st
        }
        return st
    }

    @discardableResult
    func sessionProxySetEnabled(sessionId: String, enabled: Bool, injectEnv: Bool = true) async throws -> RemoteProxyStatus {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        togglingProxySessions.insert(sid)
        defer { togglingProxySessions.remove(sid) }
        let st = try await core.sessionProxySetEnabled(sessionId: sid, enabled: enabled, injectEnv: injectEnv)
        if !lock.isLocked && !sid.isEmpty {
            remoteProxyBySession[sid] = st
        }
        return st
    }

    @discardableResult
    func sessionProxySystemUpdate(sessionId: String, mode: String) async throws -> RemoteProxyStatus {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        systemUpdatingSessions.insert(sid)
        defer { systemUpdatingSessions.remove(sid) }
        let st = try await core.sessionProxySystemUpdate(sessionId: sid, mode: mode)
        if !lock.isLocked && !sid.isEmpty {
            remoteProxyBySession[sid] = st
        }
        return st
    }

    @discardableResult
    func sessionProxyDownload(_ req: ProxyDownloadRequest) async throws -> ProxyDownloadResult {
        let sid = req.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        proxyDownloadingSessions.insert(sid)
        defer {
            proxyDownloadingSessions.remove(sid)
            proxyDownloadProgressBySession.removeValue(forKey: sid)
        }
        return try await core.sessionProxyDownload(req)
    }

    func toggleSessionProxy(sessionId: String) async {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty, !togglingProxySessions.contains(sid) else { return }
        let nextEnabled = !(remoteProxyBySession[sid]?.enabled ?? false)
        do {
            let st = try await sessionProxySetEnabled(sessionId: sid, enabled: nextEnabled, injectEnv: true)
            toast.show(st.enabled ? "已开启会话代理" : "已关闭会话代理")
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    /// Invoked when local OSC-7 parser detects a remote CWD change: ALWAYS report to Go Core for path autocomplete,
    /// and trigger live SFTP directory follow only when `settings.sftpFollowTerminal` is enabled.
    func handleOsc7CwdDetected(sessionId: String, path: String) {
        guard !path.isEmpty else { return }
        updateRemoteCwd(sessionId: sessionId, path: path)
        Task { let _: Bool? = try? await core.call("setSessionCWD", ["sessionId": sessionId, "remotePath": path]) }
        if settings.sftpFollowTerminal {
            liveFollowedCwdVersion &+= 1
        }
    }

    /// Invoked when Go Core emits `"session:cwd"` (`cwd` or `path`): update local state WITHOUT echoing `"setSessionCWD"` back to Go.
    func handleCoreSessionCwdEvent(sessionId: String, path: String) {
        guard !path.isEmpty else { return }
        updateRemoteCwd(sessionId: sessionId, path: path)
        if settings.sftpFollowTerminal {
            liveFollowedCwdVersion &+= 1
        }
    }

    func handleRemoteCwdChange(sessionId: String, path: String) {
        handleOsc7CwdDetected(sessionId: sessionId, path: path)
    }

    // MARK: - Input

    func sendTerminalBytes(sessionId: String, data: Data) {
        broadcastBox.dispatch(fromSessionId: sessionId, data: data, core: core)
    }

    func sendTerminalData(sessionId: String, data: Data) {
        if let ctrl = terminalControllers[sessionId] { ctrl.sendRawBytes(data) }
        else { sendTerminalBytes(sessionId: sessionId, data: data) }
    }

    func sendTerminalString(sessionId: String, text: String) {
        if let ctrl = terminalControllers[sessionId] { ctrl.sendText(text) }
        else if let data = text.data(using: .utf8) { sendTerminalBytes(sessionId: sessionId, data: data) }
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
            sendTerminalBytes(sessionId: sessionId, data: data)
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

    // MARK: - Autocomplete & metrics

    func effectiveInputLine(for sessionId: String) -> String {
        terminalControllers[sessionId]?.effectiveInputLine ?? ""
    }

    static func completionDebounceNanoseconds(input: String, immediate: Bool) -> UInt64 {
        if immediate || input.unicodeScalars.count <= 1 || input.hasSuffix("/") || input.hasSuffix(" ") {
            return 0
        }
        return 35_000_000
    }

    func fetchCompletions(input: String, sessionId: String, immediate: Bool = false) {
        completionTask?.cancel()
        completionReqSeq &+= 1
        let seq = completionReqSeq
        guard settings.autocompleteEnabled, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            completions = []
            return
        }
        let serverId = sessions.first(where: { $0.sessionId == sessionId })?.serverId ?? ""
        let delayNs = Self.completionDebounceNanoseconds(input: input, immediate: immediate)
        completionTask = Task { @MainActor [weak self] in
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            guard !Task.isCancelled, let self,
                  seq == self.completionReqSeq,
                  self.activeSessionId == sessionId,
                  self.effectiveInputLine(for: sessionId) == input else { return }
            let items: [CompletionItem] = (try? await self.core.call(
                "suggestCommands", SuggestPayload(input: input, serverId: serverId, sessionId: sessionId)
            )) ?? []
            guard !Task.isCancelled,
                  seq == self.completionReqSeq,
                  self.activeSessionId == sessionId,
                  self.effectiveInputLine(for: sessionId) == input else { return }
            self.completions = Array(items.prefix(8))
        }
    }

    func refreshActiveCompletionsImmediate() {
        guard settings.autocompleteEnabled else {
            clearCompletions()
            return
        }
        guard let sid = activeSessionId else {
            clearCompletions()
            return
        }
        let line = effectiveInputLine(for: sid)
        if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            clearCompletions()
        } else {
            fetchCompletions(input: line, sessionId: sid, immediate: true)
        }
    }

    func clearCompletions() {
        completionTask?.cancel()
        completionReqSeq &+= 1
        if !completions.isEmpty { completions = [] }
    }

    func applyCompletion(_ item: CompletionItem, sessionId: String) {
        let targets = broadcastTargets(for: sessionId)
        if targets.count >= 2 {
            for targetSid in targets {
                if let targetCtrl = terminalControllers[targetSid] {
                    _ = targetCtrl.applyCompletion(item, sendDirectlyToOwnSession: true)
                } else if let wireData = item.insertText.data(using: .utf8), !wireData.isEmpty {
                    core.writeInput(sessionId: targetSid, data: wireData)
                }
            }
        } else if let ctrl = terminalControllers[sessionId] {
            _ = ctrl.applyCompletion(item, sendDirectlyToOwnSession: false)
        } else if let wireData = item.insertText.data(using: .utf8), !wireData.isEmpty {
            sendTerminalBytes(sessionId: sessionId, data: wireData)
        }
    }

    func pollMetricsIfNeeded(sessionId: String) async {
        guard router.isSceneActive, router.selectedTab == .terminal, !lock.isLocked,
              settings.monitorBarEnabled,
              sessions.first(where: { $0.sessionId == sessionId })?.isConnected == true else { return }
        if let metrics: HostMetrics = try? await core.call("getSessionMetrics", ["sessionId": sessionId]) {
            sessionMetrics[sessionId] = metrics
        }
    }

    // MARK: - Controller factory

    func makeTerminalController(sessionId: String, cols: Int, rows: Int, tmuxAutoAttach: Bool = false) -> TerminalSessionController {
        let registry = self.controllerRegistry
        let coreBridge = self.core
        let bcast = self.broadcastBox
        return TerminalSessionController(
            sessionId: sessionId, initialCols: cols, initialRows: rows,
            tmuxAutoAttach: tmuxAutoAttach,
            keywordHighlightEnabled: { registry.isKeywordHighlightEnabled() },
            onCwdDetected: { [weak self] remotePath in
                Task { @MainActor [weak self] in self?.handleOsc7CwdDetected(sessionId: sessionId, path: remotePath) }
            },
            onInputLineChanged: { [weak self] line in
                Task { @MainActor [weak self] in self?.handleInputLine(line, sessionId: sessionId) }
            },
            onSendData: { data in coreBridge.writeInput(sessionId: sessionId, data: data) },
            onUserInput: { data in bcast.dispatch(fromSessionId: sessionId, data: data, core: coreBridge) }
        )
    }

    func handleInputLine(_ line: String, sessionId: String) {
        guard activeSessionId == sessionId else { return }
        if line.isEmpty { clearCompletions() } else { fetchCompletions(input: line, sessionId: sessionId) }
    }

    // MARK: - Session lifecycle

    func selectSession(_ sessionId: String) {
        guard sessions.contains(where: { $0.sessionId == sessionId }) else { return }
        activeSessionId = sessionId
        clearCompletions()
        let line = effectiveInputLine(for: sessionId)
        if settings.autocompleteEnabled && !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fetchCompletions(input: line, sessionId: sessionId, immediate: true)
        }
        Task { _ = try? await sessionProxyGetStatus(sessionId: sessionId) }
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
        router.selectedTab = .terminal

        do {
            let info: SessionInfo = try await core.call("connectServer", ConnectPayload(serverId: server.id, cols: max(10, cols), rows: max(5, rows)))
            guard !lock.isLocked, sessions.contains(where: { $0.sessionId == placeholderId }) else {
                sessions.removeAll { $0.sessionId == placeholderId }
                let _: Bool? = try? await core.call("disconnectSession", ["sessionId": info.sessionId])
                return
            }
            sessions.removeAll { $0.sessionId == placeholderId }
            let controller = makeTerminalController(
                sessionId: info.sessionId,
                cols: cols,
                rows: rows,
                tmuxAutoAttach: server.tmuxAutoAttach
            )
            controllerRegistry.set(controller, for: info.sessionId)
            terminalControllers[info.sessionId] = controller

            let existingIdx = sessions.firstIndex(where: { $0.sessionId == info.sessionId })
            let existingLive = existingIdx.map { sessions[$0] }
            let initialDir = server.defaultRemotePath.isEmpty ? info.homeDir : server.defaultRemotePath
            let (mergedInfo, resolvedCwd) = Self.mergeReturnedSessionInfo(
                rpcInfo: info,
                existingLive: existingLive,
                preferredInitialDir: initialDir,
                recordedCwd: sessionCwds[info.sessionId]
            )
            sessionCwds[info.sessionId] = resolvedCwd
            if let idx = existingIdx {
                sessions[idx] = mergedInfo
            } else {
                sessions.append(mergedInfo)
            }
            activeSessionId = info.sessionId
            if settings.autoOpenSftp { pendingAutoOpenSftpSessionId = info.sessionId }
            Task { _ = try? await sessionProxyGetStatus(sessionId: info.sessionId) }
            await settingsStore.refreshSSHCache()
            await hosts.refresh()
        } catch {
            sessions.removeAll { $0.sessionId == placeholderId }
            if activeSessionId == placeholderId { activeSessionId = sessions.last?.sessionId }
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func disconnect(sessionId: String) async {
        resizeTasks.removeValue(forKey: sessionId)?.cancel()
        let _: Bool? = try? await core.call("disconnectSession", ["sessionId": sessionId])
        controllerRegistry.remove(for: sessionId)
        terminalControllers.removeValue(forKey: sessionId)
        sessionMetrics.removeValue(forKey: sessionId)
        sessionCwds.removeValue(forKey: sessionId)
        composePromptsBySession.removeValue(forKey: sessionId)
        composeProgressBySession.removeValue(forKey: sessionId)
        setipPromptsBySession.removeValue(forKey: sessionId)
        dismissedSetipSessions.remove(sessionId)
        pushingSetipSessions.remove(sessionId)
        remoteProxyBySession.removeValue(forKey: sessionId)
        togglingProxySessions.remove(sessionId)
        systemUpdatingSessions.remove(sessionId)
        proxyDownloadProgressBySession.removeValue(forKey: sessionId)
        proxyDownloadingSessions.remove(sessionId)
        dismissedComposeDirs = dismissedComposeDirs.filter { !$0.hasPrefix("\(sessionId)|") }
        if pendingAutoOpenSftpSessionId == sessionId { pendingAutoOpenSftpSessionId = nil }
        sessions.removeAll { $0.sessionId == sessionId }
        if activeSessionId == sessionId { activeSessionId = sessions.last?.sessionId }
        clearCompletions()
    }
}
