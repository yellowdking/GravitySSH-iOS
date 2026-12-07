import Combine
import Foundation

@MainActor
final class LockStore: ObservableObject {
    @Published var lockState: VaultLockState = VaultLockState()
    @Published var biometricAvailable: Bool = false
    @Published var devicePasscodeAvailable: Bool = false
    @Published var biometricTitle: String = "面容 ID 解锁"
    @Published var biometricUnlockEnabled: Bool
    @Published var autoLockMinutes: Int
    @Published var showPrivacyShield: Bool = false

    nonisolated let core: GravityCoreBridge
    nonisolated let keychain: KeychainMasterKeyStore
    let toast: ToastCenter

    /// Bumped on every lock/reset so in-flight loads can discard stale results.
    private(set) var loadEpoch: UInt64 = 0
    var enteredBackgroundAt: Date?

    /// Called after the vault becomes usable (unlock / reset).
    var onUnlocked: (() async -> Void)?
    /// Called after the vault locked; slices must drop all in-memory data.
    var onLockedCleanup: (() -> Void)?

    private let defaults: UserDefaults
    static let kBiometricEnabled = "gssh.biometricUnlockEnabled"
    static let kAutoLockMinutes = "gssh.autoLockMinutes"
    static let autoLockChoices = [0, 1, 5, 15, 30]

    init(
        core: GravityCoreBridge = .shared,
        keychain: KeychainMasterKeyStore = .shared,
        toast: ToastCenter,
        defaults: UserDefaults = .standard
    ) {
        self.core = core
        self.keychain = keychain
        self.toast = toast
        self.defaults = defaults
        self.biometricUnlockEnabled = defaults.bool(forKey: Self.kBiometricEnabled)
        let saved = defaults.object(forKey: Self.kAutoLockMinutes) as? Int ?? 5
        self.autoLockMinutes = Self.autoLockChoices.contains(saved) ? saved : 5
        refreshBiometricCapability()
    }

    var isLocked: Bool { lockState.locked }

    var lockProtectionActive: Bool {
        lockState.hasPassword || (biometricUnlockEnabled && (biometricAvailable || devicePasscodeAvailable))
    }

    var canUnlockWithBiometricsNow: Bool {
        guard biometricUnlockEnabled else { return false }
        if lockState.hasPassword {
            return biometricAvailable && keychain.hasBiometricMasterPassword()
        }
        return biometricAvailable || devicePasscodeAvailable
    }

    func refreshBiometricCapability() {
        let cap = keychain.detectBiometrics()
        biometricAvailable = cap.available
        biometricTitle = cap.title
        devicePasscodeAvailable = keychain.canEvaluateDeviceOwnerAuth()
    }

    func refreshLockState() async {
        if let st: VaultLockState = try? await core.callEmpty("getVaultLockState") { lockState = st }
    }

    func unlockWithPassword(_ password: String) async -> Bool {
        do {
            let ok: Bool = try await core.call("unlockVault", ["password": password])
            guard ok else { return false }
            if biometricUnlockEnabled && biometricAvailable && !password.isEmpty {
                keychain.saveBiometricMasterPassword(password)
            }
            lockState = (try? await core.callEmpty("getVaultLockState")) ?? VaultLockState(locked: false, hasPassword: !password.isEmpty)
            await finishUnlock()
            return true
        } catch {
            return false
        }
    }

    func unlockWithBiometrics() async {
        refreshBiometricCapability()
        if lockState.hasPassword {
            guard biometricAvailable else {
                toast.show("请使用主密码解锁", isError: true)
                return
            }
            guard let saved = await keychain.loadBiometricMasterPassword(reason: "解锁保险库") else {
                toast.show("请使用主密码解锁", isError: true)
                return
            }
            if !(await unlockWithPassword(saved)) {
                keychain.clearBiometricMasterPassword()
                toast.show("请使用主密码解锁", isError: true)
            }
            return
        }
        guard biometricAvailable || devicePasscodeAvailable else {
            toast.show("设备未开启生物识别", isError: true)
            return
        }
        do {
            guard try await keychain.evaluateBiometrics(reason: "解锁保险库", allowPasscodeFallback: true) else { return }
            let ok: Bool = try await core.call("unlockVault", ["password": ""])
            guard ok else {
                toast.show("解锁失败", isError: true)
                return
            }
            var next: VaultLockState = (try? await core.callEmpty("getVaultLockState")) ?? lockState
            next.locked = false
            lockState = next
            await finishUnlock()
        } catch let bioErr as BiometricAuthError {
            if let msg = bioErr.errorDescription { toast.show(msg, isError: true) }
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func lockNow() async {
        let _: Bool? = try? await core.callEmpty("stopWatchSyncInbox")
        let _: Bool? = try? await core.callEmpty("lockVault")
        applyLockedUICleanup()
    }

    func applyLockedUICleanup() {
        loadEpoch &+= 1
        lockState.locked = true
        onLockedCleanup?()
    }

    func setMasterPassword(current: String, newPassword: String) async -> Bool {
        do {
            let ok: Bool = try await core.call("setVaultPassword", ["currentPassword": current, "newPassword": newPassword])
            guard ok else { return false }
            if !newPassword.isEmpty && biometricUnlockEnabled && biometricAvailable {
                keychain.saveBiometricMasterPassword(newPassword)
            } else {
                keychain.clearBiometricMasterPassword()
            }
            lockState = (try? await core.callEmpty("getVaultLockState")) ?? VaultLockState(locked: false, hasPassword: !newPassword.isEmpty)
            toast.show(newPassword.isEmpty ? "已移除主密码" : "已更新主密码")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    func setBiometricUnlock(_ enabled: Bool) {
        if enabled {
            refreshBiometricCapability()
            guard biometricAvailable else {
                toast.show("设备未开启生物识别", isError: true)
                return
            }
            Task {
                do {
                    if try await keychain.evaluateBiometrics(reason: "开启\(biometricTitle)") {
                        biometricUnlockEnabled = true
                        defaults.set(true, forKey: Self.kBiometricEnabled)
                        toast.show("已开启\(biometricTitle)")
                    }
                } catch let bioErr as BiometricAuthError {
                    if let msg = bioErr.errorDescription { toast.show(msg, isError: true) }
                } catch {
                    toast.show(error.localizedDescription, isError: true)
                }
            }
        } else {
            biometricUnlockEnabled = false
            defaults.set(false, forKey: Self.kBiometricEnabled)
            keychain.clearBiometricMasterPassword()
            toast.show("已关闭\(biometricTitle)")
        }
    }

    func setAutoLockMinutes(_ minutes: Int) {
        let clamped = Self.autoLockChoices.contains(minutes) ? minutes : 0
        autoLockMinutes = clamped
        defaults.set(clamped, forKey: Self.kAutoLockMinutes)
    }

    func resetVault() async {
        do {
            let _: Bool? = try? await core.callEmpty("stopWatchSyncInbox")
            let _: String = try await core.callEmpty("resetVaultWithBackup")
            applyLockedUICleanup()
            keychain.clearBiometricMasterPassword()
            biometricUnlockEnabled = false
            defaults.set(false, forKey: Self.kBiometricEnabled)
            var state: VaultLockState = (try? await core.callEmpty("getVaultLockState")) ?? VaultLockState(locked: false, hasPassword: false)
            state.locked = false
            lockState = state
            await finishUnlock()
            toast.show("已备份并重置保险库")
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    private func finishUnlock() async {
        await onUnlocked?()
        let _: Bool? = try? await core.callEmpty("startWatchSyncInbox")
    }
}
