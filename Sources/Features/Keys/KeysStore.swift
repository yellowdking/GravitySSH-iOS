import Combine
import Foundation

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

@MainActor
final class KeysStore: ObservableObject {
    @Published var sshKeys: [SSHKeyMeta] = []

    nonisolated let core: GravityCoreBridge
    let lock: LockStore
    let toast: ToastCenter
    private let hosts: HostsStore
    private let settings: SettingsStore

    init(core: GravityCoreBridge = .shared, lock: LockStore, toast: ToastCenter, hosts: HostsStore, settings: SettingsStore) {
        self.core = core
        self.lock = lock
        self.toast = toast
        self.hosts = hosts
        self.settings = settings
    }

    func refresh() async {
        let epoch = lock.loadEpoch
        guard !lock.isLocked else { return }
        if let list: [SSHKeyMeta] = try? await core.callEmpty("listSSHKeys"),
           !lock.isLocked, lock.loadEpoch == epoch {
            sshKeys = list
        }
    }

    func reset() { sshKeys.removeAll() }

    func generateKey(name: String, algorithm: String, passphrase: String, comment: String) async -> Bool {
        do {
            let _: SSHKeyMeta = try await core.call(
                "generateSSHKey",
                GenerateKeyPayload(name: name, algorithm: algorithm, passphrase: passphrase, comment: comment)
            )
            await refresh()
            toast.show("密钥已生成")
            return true
        } catch { toast.show(error.localizedDescription, isError: true); return false }
    }

    func importKey(name: String, pem: String, passphrase: String, comment: String) async -> Bool {
        do {
            let _: SSHKeyMeta = try await core.call(
                "importSSHKey",
                ImportKeyPayload(name: name, pemContent: pem, passphrase: passphrase, comment: comment)
            )
            await refresh()
            toast.show("密钥已导入")
            return true
        } catch { toast.show(error.localizedDescription, isError: true); return false }
    }

    func renameKey(id: String, name: String) async -> Bool {
        do {
            let updated: SSHKeyMeta = try await core.call("renameSSHKey", RenameKeyPayload(id: id, name: name))
            if let idx = sshKeys.firstIndex(where: { $0.id == updated.id }) { sshKeys[idx] = updated }
            await refresh()
            toast.show("已重命名")
            return true
        } catch { toast.show(error.localizedDescription, isError: true); return false }
    }

    func deleteKey(_ id: String) async {
        do {
            let _: Bool = try await core.call("deleteSSHKey", ["id": id])
            sshKeys.removeAll { $0.id == id }
            await hosts.refresh()
            toast.show("密钥已删除")
        } catch { toast.show(error.localizedDescription, isError: true) }
    }

    func deployKey(keyId: String, serverIds: [String], newPort: Int = 0, clearOldKeys: Bool = false) async -> [KeyDeployResult] {
        do {
            let payload = DeployKeyPayload(keyId: keyId, serverIds: serverIds, newPort: newPort, clearOldKeys: clearOldKeys)
            let results: [KeyDeployResult] = try await core.call("deploySSHKey", payload)
            await refresh()
            await hosts.refresh()
            await settings.refreshSSHCache()
            return results
        } catch { toast.show(error.localizedDescription, isError: true); return [] }
    }
}
