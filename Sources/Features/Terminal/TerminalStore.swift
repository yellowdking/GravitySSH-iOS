import Combine
import Foundation

struct ConnectPayload: Codable, Sendable { let serverId: String; let cols: Int; let rows: Int }
private struct ResizePayload: Codable, Sendable { let sessionId: String; let cols: Int; let rows: Int }
private struct SuggestPayload: Codable, Sendable { let input: String; let serverId: String; let sessionId: String }

@MainActor
final class TerminalStore: ObservableObject {
    @Published var sessions: [SessionInfo] = [] { didSet { syncIdleTimerState() } }
    @Published var activeSessionId: String? = nil { didSet { syncIdleTimerState() } }
    @Published var terminalControllers: [String: TerminalSessionController] = [:]
    @Published var sessionMetrics: [String: HostMetrics] = [:]
    @Published var completions: [CompletionItem] = []
    @Published var sessionCwds: [String: String] = [:]
    @Published var pendingAutoOpenSftpSessionId: String? = nil

    nonisolated let core: GravityCoreBridge
    nonisolated let controllerRegistry = ControllerRegistry()
    let lock: LockStore
    let toast: ToastCenter
    let router: AppRouter
    let hosts: HostsStore
    let settingsStore: SettingsStore
    private let bgGuard: BackgroundSessionGuard

    private var completionTask: Task<Void, Never>?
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
        controllerRegistry.removeAll()
        terminalControllers.removeAll()
        sessions.removeAll()
        sessionMetrics.removeAll()
        sessionCwds.removeAll()
        activeSessionId = nil
        pendingAutoOpenSftpSessionId = nil
        completions.removeAll()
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

    // MARK: - CWD

    func currentRemoteDir(for sessionId: String) -> String {
        if let cwd = sessionCwds[sessionId], !cwd.isEmpty { return cwd }
        return sessions.first(where: { $0.sessionId == sessionId })?.currentDir ?? "/"
    }

    func updateRemoteCwd(sessionId: String, path: String) {
        guard !path.isEmpty else { return }
        sessionCwds[sessionId] = path
        if let idx = sessions.firstIndex(where: { $0.sessionId == sessionId }) { sessions[idx].currentDir = path }
    }

    func handleRemoteCwdChange(sessionId: String, path: String) {
        updateRemoteCwd(sessionId: sessionId, path: path)
        if settings.sftpFollowTerminal {
            Task { let _: Bool? = try? await core.call("setSessionCWD", ["sessionId": sessionId, "remotePath": path]) }
        }
    }

    // MARK: - Input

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

    // MARK: - Autocomplete & metrics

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
            let items: [CompletionItem] = (try? await self.core.call(
                "suggestCommands", SuggestPayload(input: input, serverId: serverId, sessionId: sessionId)
            )) ?? []
            if !Task.isCancelled { self.completions = Array(items.prefix(5)) }
        }
    }

    func clearCompletions() {
        completionTask?.cancel()
        if !completions.isEmpty { completions = [] }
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

    func makeTerminalController(sessionId: String, cols: Int, rows: Int) -> TerminalSessionController {
        let registry = self.controllerRegistry
        let coreBridge = self.core
        return TerminalSessionController(
            sessionId: sessionId, initialCols: cols, initialRows: rows,
            keywordHighlightEnabled: { registry.isKeywordHighlightEnabled() },
            onCwdDetected: { [weak self] remotePath in
                Task { @MainActor [weak self] in self?.handleRemoteCwdChange(sessionId: sessionId, path: remotePath) }
            },
            onInputLineChanged: { [weak self] line in
                Task { @MainActor [weak self] in self?.handleInputLine(line, sessionId: sessionId) }
            },
            onSendData: { data in coreBridge.writeInput(sessionId: sessionId, data: data) }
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
        if pendingAutoOpenSftpSessionId == sessionId { pendingAutoOpenSftpSessionId = nil }
        sessions.removeAll { $0.sessionId == sessionId }
        if activeSessionId == sessionId { activeSessionId = sessions.last?.sessionId }
        clearCompletions()
    }
}
