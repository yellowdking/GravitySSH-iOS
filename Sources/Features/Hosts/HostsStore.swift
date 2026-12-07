import Combine
import Foundation

@MainActor
final class HostsStore: ObservableObject {
    @Published var servers: [ServerView] = []
    @Published var latencies: [String: ServerLatencyResult] = [:]
    @Published var isProbingLatency: Bool = false

    nonisolated let core: GravityCoreBridge
    let lock: LockStore
    let toast: ToastCenter
    var onServerDeleted: (() async -> Void)?

    init(core: GravityCoreBridge = .shared, lock: LockStore, toast: ToastCenter) {
        self.core = core
        self.lock = lock
        self.toast = toast
    }

    func refresh() async {
        let epoch = lock.loadEpoch
        guard !lock.isLocked else { return }
        if let list: [ServerView] = try? await core.callEmpty("listServers"),
           !lock.isLocked, lock.loadEpoch == epoch {
            servers = list
        }
    }

    func reset() {
        servers.removeAll()
        latencies.removeAll()
        isProbingLatency = false
    }

    func saveServer(_ req: ServerSaveRequest) async -> Bool {
        let prev = servers.first(where: { $0.id == req.id })
        do {
            let saved: ServerView = try await core.call("saveServer", req)
            if let prev, (prev.host != saved.host || prev.port != saved.port) {
                latencies.removeValue(forKey: saved.id)
            }
            if let idx = servers.firstIndex(where: { $0.id == saved.id }) { servers[idx] = saved }
            else { servers.append(saved) }
            await refresh()
            toast.show("已保存主机")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    func deleteServer(_ id: String) async {
        do {
            let _: Bool = try await core.call("deleteServer", ["id": id])
            servers.removeAll { $0.id == id }
            latencies.removeValue(forKey: id)
            await onServerDeleted?()
            toast.show("已删除主机")
        } catch { toast.show(error.localizedDescription, isError: true) }
    }

    func testConnection(_ req: ServerSaveRequest) async -> (Bool, String) {
        do {
            let msg: String = try await core.call("testServerConnection", req)
            return (true, msg.isEmpty ? "连接成功" : msg)
        } catch { return (false, error.localizedDescription) }
    }

    func probeLatency(serverIds: [String] = []) async {
        guard !isProbingLatency, !lock.isLocked else { return }
        isProbingLatency = true
        defer { isProbingLatency = false }
        let epoch = lock.loadEpoch
        do {
            let results: [ServerLatencyResult] = try await core.call("probeServersLatency", ["serverIds": serverIds])
            guard !lock.isLocked, lock.loadEpoch == epoch else { return }
            var next = latencies
            for item in results {
                next[item.serverId] = item
            }
            latencies = next
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }
}
