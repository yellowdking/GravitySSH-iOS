import Combine
import Foundation
import SwiftUI
import UIKit

@MainActor
final class AppViewModel: ObservableObject {
    @Published var isInitializing: Bool = true
    @Published var lockState: VaultLockState = VaultLockState()
    @Published var biometricAvailable: Bool = false
    @Published var devicePasscodeAvailable: Bool = false
    @Published var biometricTitle: String = "面容 ID 解锁"
    @Published var biometricUnlockEnabled: Bool
    @Published var autoLockMinutes: Int
    @Published var showPrivacyShield: Bool = false
    @Published var selectedTab: AppTab = .servers { didSet { syncIdleTimerState() } }
    @Published var servers: [ServerView] = []
    @Published var sshKeys: [SSHKeyMeta] = []
    @Published var shortcuts: [CommandShortcut] = []
    @Published var templates: [BuiltinTemplate] = []
    @Published var history: [CommandRecord] = []
    @Published var settings: AppSettings = AppSettings() {
        didSet { controllerRegistry.setKeywordHighlightEnabled(settings.keywordHighlightEnabled) }
    }
    @Published var sshCache: SSHCacheInfo = SSHCacheInfo()
    @Published var sessions: [SessionInfo] = [] { didSet { syncIdleTimerState() } }
    @Published var activeSessionId: String? = nil { didSet { syncIdleTimerState() } }
    @Published var terminalControllers: [String: TerminalSessionController] = [:]
    @Published var sessionMetrics: [String: HostMetrics] = [:]
    @Published var activeTransfers: [String: TransferProgress] = [:]
    @Published var completions: [CompletionItem] = []
    @Published var syncOverview: SyncOverview = SyncOverview()
    @Published var syncInbox: [SyncInboxItem] = []
    @Published var syncPingInfo: SyncPingInfo? = nil
    @Published var activeSyncFlow: SyncFlowStatus? = nil
    @Published var pendingSyncPreview: SyncReceivePreview? = nil
    @Published var pendingInboxItemForPreview: SyncInboxItem? = nil
    @Published var updateResult: UpdateCheckResult? = nil
    @Published var isCheckingUpdate: Bool = false
    @Published var toast: ToastMessage? = nil
    @Published var touchMode: TouchCursorMode
    @Published var touchSensitivity: TouchSensitivity
    @Published var touchInertiaEnabled: Bool
    @Published var appVersion: String
    @Published var sessionCwds: [String: String] = [:]
    @Published var pendingAutoOpenSftpSessionId: String? = nil

    var activeSession: SessionInfo? {
        guard let activeSessionId else { return nil }
        return sessions.first { $0.sessionId == activeSessionId }
    }

    var activeController: TerminalSessionController? {
        guard let activeSessionId else { return nil }
        return terminalControllers[activeSessionId]
    }

    nonisolated let core = GravityCoreBridge.shared
    nonisolated let keychain = KeychainMasterKeyStore.shared
    nonisolated let bgGuard = BackgroundSessionGuard.shared

    private let defaults = UserDefaults.standard
    private let kBiometricEnabled = "gssh.biometricUnlockEnabled"
    private let kAutoLockMinutes = "gssh.autoLockMinutes"
    private let kTouchMode = "gssh.touchMode"
    private let kTouchSensitivity = "gssh.touchSensitivity"
    private let kTouchInertia = "gssh.touchInertiaEnabled"

    private var hasBootstrapped = false
    private var enteredBackgroundAt: Date?
    private var toastDismissTask: Task<Void, Never>?
    @Published private(set) var isSceneActive: Bool = true
    var syncInboxSeq: UInt64 = 0
    var loadEpoch: UInt64 = 0
    var completionTask: Task<Void, Never>?
    var resizeTasks: [String: Task<Void, Never>] = [:]
    private var transferCleanupTasks: [String: Task<Void, Never>] = [:]
    nonisolated let controllerRegistry = ControllerRegistry()
    private(set) var sandboxDataDir: URL = FileManager.default.temporaryDirectory
    private(set) var sandboxTempDir: URL = FileManager.default.temporaryDirectory

    var canUnlockWithBiometricsNow: Bool {
        guard biometricUnlockEnabled else { return false }
        if lockState.hasPassword {
            return biometricAvailable && keychain.hasBiometricMasterPassword()
        }
        return biometricAvailable || devicePasscodeAvailable
    }

    init() {
        self.biometricUnlockEnabled = defaults.bool(forKey: kBiometricEnabled)
        let savedMinutes = defaults.object(forKey: kAutoLockMinutes) as? Int ?? 5
        self.autoLockMinutes = [0, 1, 5, 15, 30].contains(savedMinutes) ? savedMinutes : 5
        self.touchMode = TouchCursorMode(rawValue: defaults.string(forKey: kTouchMode) ?? "auto") ?? .auto
        self.touchSensitivity = TouchSensitivity(rawValue: defaults.string(forKey: kTouchSensitivity) ?? "standard") ?? .standard
        self.touchInertiaEnabled = (defaults.object(forKey: kTouchInertia) as? Bool) ?? true
        let bundleVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        self.appVersion = (bundleVer?.isEmpty == false) ? bundleVer! : "2.0.3"
        refreshBiometricCapability()
    }

    func bootstrap() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        Task { await performBootstrap() }
    }

    private func performBootstrap() async {
        refreshBiometricCapability()
        do {
            let (dataDir, tempDir) = try prepareSandboxDirectories()
            self.sandboxDataDir = dataDir
            self.sandboxTempDir = tempDir
            let deviceKeyHex = try keychain.loadOrCreateDeviceKeyHex()
            let devName = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
            wireCoreCallbacks()

            var initLockState = try await core.initialize(
                dataDir: dataDir.path, tempDir: tempDir.path,
                deviceName: devName.isEmpty ? "iPhone" : devName, appVersion: appVersion, deviceKeyHex: deviceKeyHex
            )
            if !initLockState.locked && !initLockState.hasPassword && biometricUnlockEnabled && (biometricAvailable || devicePasscodeAvailable) {
                let _: Bool = (try? await core.callEmpty("lockVault")) ?? true
                initLockState.locked = true
            }
            self.lockState = initLockState
            self.isInitializing = false
            bgGuard.startMonitoringNetwork()

            if !initLockState.locked {
                await refreshAll()
                let _: Bool? = try? await core.callEmpty("startWatchSyncInbox")
                if settings.checkUpdatesOnStartup { Task { await checkUpdatesQuietly() } }
            }
        } catch {
            self.isInitializing = false
            showToast(error.localizedDescription, isError: true)
        }
    }

    private func prepareSandboxDirectories() throws -> (URL, URL) {
        let fm = FileManager.default
        let appSupport = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var dataDir = appSupport.appendingPathComponent("GravitySSH", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? dataDir.setResourceValues(resourceValues)

        let tempDir = fm.temporaryDirectory.appendingPathComponent("GravitySSH-Temp", isDirectory: true)
        if fm.fileExists(atPath: tempDir.path) { try? fm.removeItem(at: tempDir) }
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        return (dataDir, tempDir)
    }

    private func wireCoreCallbacks() {
        let registry = self.controllerRegistry
        core.onTerminalData = { sessionId, bytes in registry.feedOrBuffer(sessionId: sessionId, data: bytes) }
        core.onEvent = { [weak self] envelope in Task { @MainActor [weak self] in self?.handleCoreEvent(envelope) } }
        bgGuard.onNetworkHandoff = { [weak self] in Task { @MainActor [weak self] in await self?.handleNetworkHandoff() } }
    }

    func handleNetworkHandoff() async {
        guard isSceneActive, !lockState.locked else { return }
        let _: Bool? = try? await core.callEmpty("restartWatchSyncInbox")
        await refreshSyncInboxQuietly()
    }

    func handleCoreEvent(_ env: CoreEventEnvelope) {
        switch env.type {
        case "session:status":
            guard var updated = env.session else { return }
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
        case "session:cwd":
            if let sid = env.sessionId, let path = env.path, !sid.isEmpty, !path.isEmpty {
                handleRemoteCwdChange(sessionId: sid, path: path)
            }
        case "sftp:progress":
            guard !lockState.locked, let prog = env.progress else { return }
            let tid = prog.transferId
            transferCleanupTasks.removeValue(forKey: tid)?.cancel()
            activeTransfers[tid] = prog
            if prog.status == "completed" || prog.status == "cancelled" || prog.status == "error" {
                transferCleanupTasks[tid] = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard !Task.isCancelled, let self else { return }
                    self.transferCleanupTasks.removeValue(forKey: tid)
                    if let cur = self.activeTransfers[tid],
                       cur.status == "completed" || cur.status == "cancelled" || cur.status == "error" {
                        self.activeTransfers.removeValue(forKey: tid)
                    }
                }
            }
        case "sync:inbox":
            if !lockState.locked, let items = env.items {
                syncInboxSeq &+= 1
                syncInbox = items
            }
        case "sync:flow":
            guard let status = env.status else { return }
            activeSyncFlow = status
            if let preview = status.preview { pendingSyncPreview = preview }
            if status.state == "completed" { Task { await refreshSync() } }
        case "history:updated":
            if !lockState.locked { Task { await refreshHistory(serverId: env.serverId ?? "") } }
        case "vault:locked":
            applyLockedUICleanup()
        default:
            break
        }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        let lockProtectionActive = lockState.hasPassword || (biometricUnlockEnabled && (biometricAvailable || devicePasscodeAvailable))
        switch phase {
        case .inactive:
            isSceneActive = false
            if lockProtectionActive || lockState.locked { showPrivacyShield = true }
            bgGuard.updateIdleTimer(activeTerminalVisible: false)
        case .background:
            isSceneActive = false
            if enteredBackgroundAt == nil { enteredBackgroundAt = Date() }
            if lockProtectionActive || lockState.locked { showPrivacyShield = true }
            let hasWork = sessions.contains { $0.isConnected || $0.isConnecting } || !activeTransfers.isEmpty || activeSyncFlow?.isActiveFlow == true
            bgGuard.handleDidEnterBackground(hasActiveWork: hasWork)
        case .active:
            isSceneActive = true
            refreshBiometricCapability()
            var willLock = false
            if let bgTime = enteredBackgroundAt, lockProtectionActive, !lockState.locked,
               autoLockMinutes > 0, Date().timeIntervalSince(bgTime) >= Double(autoLockMinutes * 60) {
                willLock = true
                enteredBackgroundAt = nil
                applyLockedUICleanup()
                showPrivacyShield = false
                Task { await lockNow() }
            } else {
                enteredBackgroundAt = nil
                showPrivacyShield = false
            }
            let activeTerm = !lockState.locked && selectedTab == .terminal && (activeSession?.isConnected == true)
            bgGuard.handleWillEnterForeground(activeTerminalVisible: activeTerm)
            if !willLock && !lockState.locked {
                Task { @MainActor [weak self] in
                    await self?.refreshSyncInboxQuietly()
                }
            }
        @unknown default:
            break
        }
    }

    func unlockWithPassword(_ password: String) async -> Bool {
        do {
            let ok: Bool = try await core.call("unlockVault", ["password": password])
            guard ok else { return false }
            if biometricUnlockEnabled && biometricAvailable && !password.isEmpty {
                keychain.saveBiometricMasterPassword(password)
            }
            lockState = (try? await core.callEmpty("getVaultLockState")) ?? VaultLockState(locked: false, hasPassword: !password.isEmpty)
            await refreshAll()
            let _: Bool? = try? await core.callEmpty("startWatchSyncInbox")
            return true
        } catch {
            return false
        }
    }

    func unlockWithBiometrics() async {
        refreshBiometricCapability()
        if lockState.hasPassword {
            guard biometricAvailable else {
                showToast("请使用主密码解锁", isError: true)
                return
            }
            guard let savedPassword = await keychain.loadBiometricMasterPassword(reason: "解锁保险库") else {
                showToast("请使用主密码解锁", isError: true)
                return
            }
            if !(await unlockWithPassword(savedPassword)) {
                keychain.clearBiometricMasterPassword()
                showToast("请使用主密码解锁", isError: true)
            }
            return
        }
        guard biometricAvailable || devicePasscodeAvailable else {
            showToast("设备未开启生物识别", isError: true)
            return
        }
        do {
            guard try await keychain.evaluateBiometrics(reason: "解锁保险库", allowPasscodeFallback: true) else { return }
            let ok: Bool = try await core.call("unlockVault", ["password": ""])
            guard ok else {
                showToast("解锁失败", isError: true)
                return
            }
            var nextState: VaultLockState = (try? await core.callEmpty("getVaultLockState")) ?? lockState
            nextState.locked = false
            lockState = nextState
            await refreshAll()
            let _: Bool? = try? await core.callEmpty("startWatchSyncInbox")
        } catch let bioErr as BiometricAuthError {
            if let msg = bioErr.errorDescription { showToast(msg, isError: true) }
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func lockNow() async {
        let _: Bool? = try? await core.callEmpty("stopWatchSyncInbox")
        let _: Bool? = try? await core.callEmpty("lockVault")
        applyLockedUICleanup()
    }

    private func applyLockedUICleanup() {
        loadEpoch &+= 1
        resizeTasks.values.forEach { $0.cancel() }
        resizeTasks.removeAll()
        transferCleanupTasks.values.forEach { $0.cancel() }
        transferCleanupTasks.removeAll()
        completionTask?.cancel()
        controllerRegistry.removeAll()
        terminalControllers.removeAll()
        sessions.removeAll()
        sessionMetrics.removeAll()
        sessionCwds.removeAll()
        activeSessionId = nil
        pendingAutoOpenSftpSessionId = nil
        activeTransfers.removeAll()
        completions.removeAll()
        activeSyncFlow = nil
        pendingSyncPreview = nil
        pendingInboxItemForPreview = nil
        syncInboxSeq &+= 1
        syncInbox.removeAll(); syncOverview = SyncOverview(); syncPingInfo = nil
        servers.removeAll(); sshKeys.removeAll(); shortcuts.removeAll(); templates.removeAll(); history.removeAll()
        lockState.locked = true
        syncIdleTimerState()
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
            showToast(newPassword.isEmpty ? "已移除主密码" : "已更新主密码")
            return true
        } catch {
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    func setBiometricUnlock(_ enabled: Bool) {
        if enabled {
            refreshBiometricCapability()
            guard biometricAvailable else {
                showToast("设备未开启生物识别", isError: true)
                return
            }
            Task {
                do {
                    if try await keychain.evaluateBiometrics(reason: "开启\(biometricTitle)") {
                        biometricUnlockEnabled = true
                        defaults.set(true, forKey: kBiometricEnabled)
                        showToast("已开启\(biometricTitle)")
                    }
                } catch let bioErr as BiometricAuthError {
                    if let msg = bioErr.errorDescription { showToast(msg, isError: true) }
                } catch {
                    showToast(error.localizedDescription, isError: true)
                }
            }
        } else {
            biometricUnlockEnabled = false
            defaults.set(false, forKey: kBiometricEnabled)
            keychain.clearBiometricMasterPassword()
            showToast("已关闭\(biometricTitle)")
        }
    }

    func setAutoLockMinutes(_ minutes: Int) {
        let clamped = [0, 1, 5, 15, 30].contains(minutes) ? minutes : 0
        autoLockMinutes = clamped
        defaults.set(clamped, forKey: kAutoLockMinutes)
    }

    func resetVault() async {
        do {
            let _: Bool? = try? await core.callEmpty("stopWatchSyncInbox")
            let _: String = try await core.callEmpty("resetVaultWithBackup")
            applyLockedUICleanup()
            keychain.clearBiometricMasterPassword()
            biometricUnlockEnabled = false
            defaults.set(false, forKey: kBiometricEnabled)
            var state: VaultLockState = (try? await core.callEmpty("getVaultLockState")) ?? VaultLockState(locked: false, hasPassword: false)
            state.locked = false
            lockState = state
            await refreshAll()
            let _: Bool? = try? await core.callEmpty("startWatchSyncInbox")
            showToast("已备份并重置保险库")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func showToast(_ text: String, isError: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        toastDismissTask?.cancel()
        let msg = ToastMessage(text: trimmed, isError: isError)
        toast = msg
        let msgId = msg.id
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if !Task.isCancelled, self?.toast?.id == msgId { self?.toast = nil }
        }
    }

    func currentRemoteDir(for sessionId: String) -> String {
        if let cwd = sessionCwds[sessionId], !cwd.isEmpty { return cwd }
        return sessions.first(where: { $0.sessionId == sessionId })?.currentDir ?? "/"
    }

    func updateRemoteCwd(sessionId: String, path: String) {
        guard !path.isEmpty else { return }
        sessionCwds[sessionId] = path
        if let idx = sessions.firstIndex(where: { $0.sessionId == sessionId }) { sessions[idx].currentDir = path }
    }

    func persistTouchPreferences() {
        defaults.set(touchMode.rawValue, forKey: kTouchMode)
        defaults.set(touchSensitivity.rawValue, forKey: kTouchSensitivity)
        defaults.set(touchInertiaEnabled, forKey: kTouchInertia)
    }

    private func refreshBiometricCapability() {
        let cap = keychain.detectBiometrics()
        biometricAvailable = cap.available; biometricTitle = cap.title
        devicePasscodeAvailable = keychain.canEvaluateDeviceOwnerAuth()
    }

    private func syncIdleTimerState() {
        let active = !lockState.locked && selectedTab == .terminal && (activeSession?.isConnected == true)
        bgGuard.updateIdleTimer(activeTerminalVisible: active)
    }
}
