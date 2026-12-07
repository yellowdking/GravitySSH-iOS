import Combine
import Foundation

@MainActor
final class SnapshotsStore: ObservableObject {
    @Published var snapshots: [VaultSnapshotInfo] = []
    @Published var isBusy: Bool = false

    nonisolated let core: GravityCoreBridge
    let lock: LockStore
    let toast: ToastCenter
    var onSnapshotRestored: (() async -> Void)?

    init(core: GravityCoreBridge = .shared, lock: LockStore, toast: ToastCenter) {
        self.core = core
        self.lock = lock
        self.toast = toast
    }

    func reset() {
        snapshots.removeAll()
        isBusy = false
    }

    func refresh() async {
        let epoch = lock.loadEpoch
        guard !lock.isLocked else { return }
        if let list: [VaultSnapshotInfo] = try? await core.callEmpty("listVaultSnapshots"),
           !lock.isLocked, lock.loadEpoch == epoch {
            snapshots = list
        }
    }

    @discardableResult
    func createSnapshot(reason: String = "手动快照") async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            let _: VaultSnapshotInfo = try await core.call("createVaultSnapshot", ["reason": reason])
            await refresh()
            toast.show("已创建快照")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func restoreSnapshot(_ id: String) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            let _: VaultSnapshotInfo = try await core.call("restoreVaultSnapshot", ["id": id])
            await onSnapshotRestored?()
            await refresh()
            toast.show("已恢复快照")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func deleteSnapshot(_ id: String) async -> Bool {
        guard !isBusy else { return false }
        do {
            let _: Bool = try await core.call("deleteVaultSnapshot", ["id": id])
            snapshots.removeAll { $0.id == id }
            toast.show("已删除快照")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }
}
