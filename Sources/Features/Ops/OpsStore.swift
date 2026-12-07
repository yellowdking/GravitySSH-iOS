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

@MainActor
final class OpsStore: ObservableObject {
    @Published var snapshotsBySession: [String: OpsSnapshot] = [:]
    @Published var loadingSessions: Set<String> = []
    @Published var busyContainerIds: Set<String> = []
    @Published var lastErrorBySession: [String: String] = [:]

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
    }

    func pruneClosedSessions(activeSessionIds: Set<String>) {
        snapshotsBySession = snapshotsBySession.filter { activeSessionIds.contains($0.key) }
        loadingSessions = loadingSessions.filter { activeSessionIds.contains($0) }
        lastErrorBySession = lastErrorBySession.filter { activeSessionIds.contains($0.key) }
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
}
