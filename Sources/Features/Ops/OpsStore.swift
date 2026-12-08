import Combine
import Foundation

private struct OpsInspectPayload: Codable, Sendable {
    let sessionId: String
    let section: String
}

private struct OpsKillPayload: Codable, Sendable {
    let sessionId: String
    let pid: Int
    let force: Bool
}

private struct OpsDockerActionPayload: Codable, Sendable {
    let sessionId: String
    let containerId: String
    let action: String
}

private struct OpsDockerLogsPayload: Codable, Sendable {
    let sessionId: String
    let containerId: String
    let tail: Int
}

private struct OpsDockerProxyPullPayload: Codable, Sendable {
    let sessionId: String
    let image: String
}

private struct SetipInspectPayload: Codable, Sendable {
    let sessionId: String
    let serverId: String
}

private struct SetipApplyPayload: Codable, Sendable {
    let sessionId: String
    let config: SetipServerConfig
}

private struct SetipPushPayload: Codable, Sendable {
    let sessionId: String
    let serverId: String
}

private struct SetipTogglePausePayload: Codable, Sendable {
    let sessionId: String
    let pause: Bool
}

@MainActor
final class OpsStore: ObservableObject {
    @Published var snapshotsBySession: [String: OpsSnapshot] = [:]
    @Published var loadingSessions: Set<String> = []
    @Published var busyContainerIds: Set<String> = []
    @Published var lastErrorBySession: [String: String] = [:]
    @Published var proxyPullingKeys: Set<String> = []
    @Published var proxyPullProgressBySession: [String: ComposeUpdateProgressEvent] = [:]

    @Published var setipCacheStatus: SetipListCacheStatus = SetipListCacheStatus()
    @Published var setipInspectBySession: [String: SetipInspectResult] = [:]
    @Published var setipConfigByServer: [String: SetipServerConfig] = [:]
    @Published var setipLoadingSessions: Set<String> = []
    @Published var isRefreshingSetipLists: Bool = false
    @Published var pushingSetipSessions: Set<String> = []
    @Published var applyingSetipSessions: Set<String> = []
    @Published var togglingSetipPauseSessions: Set<String> = []
    @Published var proxyDownloadProgressBySession: [String: ProxyDownloadProgressEvent] = [:]

    nonisolated let core: GravityCoreBridge
    let lock: LockStore
    let toast: ToastCenter

    init(core: GravityCoreBridge = .shared, lock: LockStore, toast: ToastCenter) {
        self.core = core
        self.lock = lock
        self.toast = toast
    }

    func snapshot(for sessionId: String) -> OpsSnapshot {
        snapshotsBySession[sessionId] ?? OpsSnapshot()
    }

    func isLoading(_ sessionId: String) -> Bool {
        loadingSessions.contains(sessionId)
    }

    func reset() {
        snapshotsBySession.removeAll()
        loadingSessions.removeAll()
        busyContainerIds.removeAll()
        lastErrorBySession.removeAll()
        proxyPullingKeys.removeAll()
        proxyPullProgressBySession.removeAll()
        setipCacheStatus = SetipListCacheStatus()
        setipInspectBySession.removeAll()
        setipConfigByServer.removeAll()
        setipLoadingSessions.removeAll()
        isRefreshingSetipLists = false
        pushingSetipSessions.removeAll()
        applyingSetipSessions.removeAll()
        togglingSetipPauseSessions.removeAll()
        proxyDownloadProgressBySession.removeAll()
    }

    func pruneClosedSessions(activeSessionIds: Set<String>) {
        snapshotsBySession = snapshotsBySession.filter { activeSessionIds.contains($0.key) }
        loadingSessions = loadingSessions.filter { activeSessionIds.contains($0.key) }
        lastErrorBySession = lastErrorBySession.filter { activeSessionIds.contains($0.key) }
        proxyPullProgressBySession = proxyPullProgressBySession.filter { activeSessionIds.contains($0.key) }
        setipInspectBySession = setipInspectBySession.filter { activeSessionIds.contains($0.key) }
        setipLoadingSessions = setipLoadingSessions.filter { activeSessionIds.contains($0.key) }
        pushingSetipSessions = pushingSetipSessions.filter { activeSessionIds.contains($0.key) }
        applyingSetipSessions = applyingSetipSessions.filter { activeSessionIds.contains($0.key) }
        togglingSetipPauseSessions = togglingSetipPauseSessions.filter { activeSessionIds.contains($0.key) }
        proxyDownloadProgressBySession = proxyDownloadProgressBySession.filter { activeSessionIds.contains($0.key) }
    }

    func handleComposeUpdateProgress(_ prog: ComposeUpdateProgressEvent) {
        let sid = prog.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return }
        if prog.done {
            proxyPullProgressBySession.removeValue(forKey: sid)
        } else {
            proxyPullProgressBySession[sid] = prog
        }
    }

    func handleProxyDownloadProgress(_ prog: ProxyDownloadProgressEvent) {
        let sid = prog.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { return }
        if prog.done {
            proxyDownloadProgressBySession.removeValue(forKey: sid)
        } else {
            proxyDownloadProgressBySession[sid] = prog
        }
    }

    func inspect(sessionId: String, section: String = "all") async {
        let epoch = lock.loadEpoch
        guard !sessionId.isEmpty, !lock.isLocked else { return }
        loadingSessions.insert(sessionId)
        defer { loadingSessions.remove(sessionId) }
        do {
            let snap: OpsSnapshot = try await core.call(
                "opsInspect",
                OpsInspectPayload(sessionId: sessionId, section: section)
            )
            guard !lock.isLocked, lock.loadEpoch == epoch else { return }
            lastErrorBySession.removeValue(forKey: sessionId)
            if section == "all" || snapshotsBySession[sessionId] == nil {
                snapshotsBySession[sessionId] = snap
            } else if var cur = snapshotsBySession[sessionId] {
                switch section {
                case "ports": cur.ports = snap.ports
                case "processes": cur.processes = snap.processes
                case "docker":
                    cur.containers = snap.containers
                    cur.dockerAvailable = snap.dockerAvailable
                default: cur = snap
                }
                cur.collectedAt = snap.collectedAt
                snapshotsBySession[sessionId] = cur
            }
        } catch {
            lastErrorBySession[sessionId] = error.localizedDescription
        }
    }

    @discardableResult
    func killProcess(sessionId: String, pid: Int, force: Bool = false) async -> Bool {
        do {
            let _: Bool = try await core.call(
                "opsKillProcess",
                OpsKillPayload(sessionId: sessionId, pid: pid, force: force)
            )
            toast.show("已结束进程")
            await inspect(sessionId: sessionId, section: "all")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func dockerAction(sessionId: String, containerId: String, action: String) async -> Bool {
        guard !busyContainerIds.contains(containerId) else { return false }
        busyContainerIds.insert(containerId)
        defer { busyContainerIds.remove(containerId) }
        do {
            let _: Bool = try await core.call(
                "opsDockerAction",
                OpsDockerActionPayload(sessionId: sessionId, containerId: containerId, action: action)
            )
            let msg: String
            switch action {
            case "start": msg = "已启动"
            case "stop": msg = "已停止"
            default: msg = "已重启"
            }
            toast.show(msg)
            await inspect(sessionId: sessionId, section: "docker")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    func fetchDockerLogs(sessionId: String, containerId: String, tail: Int = 120) async -> String? {
        do {
            let logs: String = try await core.call(
                "opsDockerLogs",
                OpsDockerLogsPayload(sessionId: sessionId, containerId: containerId, tail: tail)
            )
            return logs
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    func proxyPullImage(sessionId: String, image: String, key: String? = nil) async -> Bool {
        let cleanImage = image.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanImage.isEmpty else {
            toast.show("请输入镜像名称", isError: true)
            return false
        }
        let pullKey = key ?? "\(sessionId)|\(cleanImage)"
        guard !proxyPullingKeys.contains(pullKey) else { return false }
        proxyPullingKeys.insert(pullKey)
        defer {
            proxyPullingKeys.remove(pullKey)
            proxyPullProgressBySession.removeValue(forKey: sessionId)
        }
        do {
            let _: Bool = try await core.call(
                "dockerProxyPullImage",
                OpsDockerProxyPullPayload(sessionId: sessionId, image: cleanImage)
            )
            toast.show("镜像已导入")
            await inspect(sessionId: sessionId, section: "docker")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    // MARK: - setip Regional Access Control

    func loadSetipState(sessionId: String, serverId: String) async {
        let epoch = lock.loadEpoch
        guard !lock.isLocked else { return }
        setipLoadingSessions.insert(sessionId)
        defer { setipLoadingSessions.remove(sessionId) }

        if let cache: SetipListCacheStatus = try? await core.callEmpty("setipGetCacheStatus"),
           !lock.isLocked, lock.loadEpoch == epoch {
            setipCacheStatus = cache
        }
        if !serverId.isEmpty,
           let savedCfg: SetipServerConfig = try? await core.call("setipGetServerConfig", ["serverId": serverId]),
           !lock.isLocked, lock.loadEpoch == epoch {
            setipConfigByServer[serverId] = savedCfg
        }
        if !sessionId.isEmpty {
            do {
                let inspected: SetipInspectResult = try await core.call(
                    "setipInspect",
                    SetipInspectPayload(sessionId: sessionId, serverId: serverId)
                )
                guard !lock.isLocked, lock.loadEpoch == epoch else { return }
                setipInspectBySession[sessionId] = inspected
                if !serverId.isEmpty {
                    var merged = setipConfigByServer[serverId] ?? SetipServerConfig(serverId: serverId)
                    merged.serverId = serverId
                    merged.mode = inspected.mode
                    merged.rules = inspected.rules
                    merged.forwards = inspected.forwards
                    merged.whitelistV4 = inspected.whitelistV4
                    merged.whitelistV6 = inspected.whitelistV6
                    merged.enableNpm = inspected.enableNpm
                    merged.npmGroups = inspected.npmGroups
                    merged.npmCfRealIp = inspected.npmCfRealIp
                    setipConfigByServer[serverId] = merged
                }
            } catch {
                // Keep cached/saved config available even if SSH inspect encounters transient error
            }
        }
    }

    @discardableResult
    func refreshSetipLists() async -> Bool {
        guard !isRefreshingSetipLists else { return false }
        isRefreshingSetipLists = true
        defer { isRefreshingSetipLists = false }
        do {
            let status: SetipListCacheStatus = try await core.callEmpty("setipRefreshLists")
            setipCacheStatus = status
            toast.show("列表已更新")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func pushSetipLists(sessionId: String, serverId: String) async -> Bool {
        guard !sessionId.isEmpty, !pushingSetipSessions.contains(sessionId) else { return false }
        pushingSetipSessions.insert(sessionId)
        defer { pushingSetipSessions.remove(sessionId) }
        do {
            if let refreshed: SetipListCacheStatus = try? await core.callEmpty("setipRefreshLists") {
                setipCacheStatus = refreshed
            }
            let updated: SetipServerConfig = try await core.call(
                "setipPushLists",
                SetipPushPayload(sessionId: sessionId, serverId: serverId)
            )
            if !updated.serverId.isEmpty {
                setipConfigByServer[updated.serverId] = updated
            }
            toast.show("已更新并推送")
            await loadSetipState(sessionId: sessionId, serverId: serverId)
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func saveSetipCombo(name: String, regions: [String]) async -> SetipComboPreset? {
        guard !regions.isEmpty else {
            toast.show("请选择区域", isError: true)
            return nil
        }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let saved: SetipComboPreset = try await core.call(
                "setipSaveCombo",
                SetipComboPreset(name: cleanName, regions: regions)
            )
            if let cache: SetipListCacheStatus = try? await core.callEmpty("setipGetCacheStatus") {
                setipCacheStatus = cache
            }
            toast.show("已保存组合")
            return saved
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    func deleteSetipCombo(id: String) async -> Bool {
        guard !id.isEmpty else { return false }
        do {
            let _: Bool = try await core.call("setipDeleteCombo", ["id": id])
            if let cache: SetipListCacheStatus = try? await core.callEmpty("setipGetCacheStatus") {
                setipCacheStatus = cache
            }
            toast.show("已删除组合")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func saveSetipServerConfig(_ config: SetipServerConfig) async -> SetipServerConfig? {
        do {
            let saved: SetipServerConfig = try await core.call("setipSaveServerConfig", config)
            if !saved.serverId.isEmpty {
                setipConfigByServer[saved.serverId] = saved
            }
            return saved
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    func applySetipConfig(sessionId: String, config: SetipServerConfig) async -> Bool {
        guard !sessionId.isEmpty, !applyingSetipSessions.contains(sessionId) else { return false }
        applyingSetipSessions.insert(sessionId)
        defer { applyingSetipSessions.remove(sessionId) }
        do {
            let updated: SetipServerConfig = try await core.call(
                "setipApply",
                SetipApplyPayload(sessionId: sessionId, config: config)
            )
            if !updated.serverId.isEmpty {
                setipConfigByServer[updated.serverId] = updated
            }
            toast.show("配置已应用")
            await loadSetipState(sessionId: sessionId, serverId: updated.serverId.isEmpty ? config.serverId : updated.serverId)
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func toggleSetipPause(sessionId: String, serverId: String, pause: Bool) async -> Bool {
        guard !sessionId.isEmpty, !togglingSetipPauseSessions.contains(sessionId) else { return false }
        togglingSetipPauseSessions.insert(sessionId)
        defer { togglingSetipPauseSessions.remove(sessionId) }
        do {
            let _: Bool = try await core.call(
                "setipTogglePause",
                SetipTogglePausePayload(sessionId: sessionId, pause: pause)
            )
            toast.show(pause ? "已暂停" : "已恢复")
            await loadSetipState(sessionId: sessionId, serverId: serverId)
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }
}
