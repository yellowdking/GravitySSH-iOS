import Combine
import Foundation

@MainActor
final class TunnelsStore: ObservableObject {
    @Published var tunnels: [TunnelView] = []
    @Published var busyTunnelIds: Set<String> = []

    nonisolated let core: GravityCoreBridge
    let lock: LockStore
    let toast: ToastCenter

    init(core: GravityCoreBridge = .shared, lock: LockStore, toast: ToastCenter) {
        self.core = core
        self.lock = lock
        self.toast = toast
    }

    var hasRunningTunnels: Bool {
        tunnels.contains { $0.isRunning }
    }

    var runningCount: Int {
        tunnels.filter(\.isRunning).count
    }

    func refresh(serverId: String = "") async {
        let epoch = lock.loadEpoch
        guard !lock.isLocked else { return }
        if let list: [TunnelView] = try? await core.call("listTunnels", ["serverId": serverId]),
           !lock.isLocked, lock.loadEpoch == epoch {
            if serverId.isEmpty {
                tunnels = list
            } else {
                var merged = tunnels.filter { $0.serverId != serverId }
                merged.append(contentsOf: list)
                tunnels = merged
            }
        }
    }

    func reset() {
        tunnels.removeAll()
        busyTunnelIds.removeAll()
    }

    func applyTunnelEvent(_ tunnel: TunnelView) {
        guard !lock.isLocked else { return }
        if let idx = tunnels.firstIndex(where: { $0.id == tunnel.id }) {
            tunnels[idx] = tunnel
        } else {
            tunnels.append(tunnel)
        }
    }

    func saveTunnel(_ rule: TunnelRule, silentToast: Bool = false) async -> Bool {
        do {
            let saved: TunnelView = try await core.call("saveTunnel", rule)
            applyTunnelEvent(saved)
            await refresh()
            if !silentToast { toast.show("已保存隧道") }
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    func toggleAutoStart(_ tunnel: TunnelView) async {
        var rule = tunnel.toRule()
        rule.autoStart.toggle()
        _ = await saveTunnel(rule, silentToast: true)
    }

    func deleteTunnel(_ id: String) async {
        do {
            let _: Bool = try await core.call("deleteTunnel", ["id": id])
            tunnels.removeAll { $0.id == id }
            toast.show("已删除隧道")
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    @discardableResult
    func startTunnel(_ id: String) async -> Bool {
        guard !busyTunnelIds.contains(id) else { return false }
        busyTunnelIds.insert(id)
        defer { busyTunnelIds.remove(id) }
        do {
            let view: TunnelView = try await core.call("startTunnel", ["id": id])
            applyTunnelEvent(view)
            toast.show("已启动")
            return true
        } catch {
            await refresh()
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func stopTunnel(_ id: String) async -> Bool {
        guard !busyTunnelIds.contains(id) else { return false }
        busyTunnelIds.insert(id)
        defer { busyTunnelIds.remove(id) }
        do {
            let _: Bool = try await core.call("stopTunnel", ["id": id])
            if let idx = tunnels.firstIndex(where: { $0.id == id }) {
                tunnels[idx].status = "stopped"
            }
            await refresh()
            toast.show("已停止")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }
}
