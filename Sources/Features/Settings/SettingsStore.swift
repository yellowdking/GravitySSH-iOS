import Combine
import Foundation

@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: AppSettings = AppSettings() {
        didSet {
            if !suppressSettingsCallback {
                onSettingsChanged?(settings)
            }
        }
    }
    @Published var sshCache: SSHCacheInfo = SSHCacheInfo()
    @Published var updateResult: UpdateCheckResult? = nil
    @Published var isCheckingUpdate: Bool = false
    @Published var touchMode: TouchCursorMode
    @Published var touchSensitivity: TouchSensitivity
    @Published var touchInertiaEnabled: Bool
    @Published var appVersion: String

    nonisolated let core: GravityCoreBridge
    let lock: LockStore
    let toast: ToastCenter
    var onSettingsChanged: ((AppSettings) -> Void)?

    private let defaults: UserDefaults
    private let kTouchMode = "gssh.touchMode"
    private let kTouchSensitivity = "gssh.touchSensitivity"
    private let kTouchInertia = "gssh.touchInertiaEnabled"
    private var suppressSettingsCallback = false
    static let fallbackVersion = "2.2.2"
    static let buildNumber = 20202

    init(core: GravityCoreBridge = .shared, lock: LockStore, toast: ToastCenter, defaults: UserDefaults = .standard) {
        self.core = core
        self.lock = lock
        self.toast = toast
        self.defaults = defaults
        self.touchMode = TouchCursorMode(rawValue: defaults.string(forKey: kTouchMode) ?? "auto") ?? .auto
        self.touchSensitivity = TouchSensitivity(rawValue: defaults.string(forKey: kTouchSensitivity) ?? "standard") ?? .standard
        self.touchInertiaEnabled = (defaults.object(forKey: kTouchInertia) as? Bool) ?? true
        let bundleVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        self.appVersion = (bundleVer?.isEmpty == false) ? bundleVer! : Self.fallbackVersion
    }

    func refresh() async {
        let epoch = lock.loadEpoch
        guard !lock.isLocked else { return }
        async let cfgTask: AppSettings? = try? core.callEmpty("getSettings")
        async let cacheTask: SSHCacheInfo? = try? core.callEmpty("getSSHCacheInfo")
        let (cfg, cache) = await (cfgTask, cacheTask)
        guard !lock.isLocked, lock.loadEpoch == epoch else { return }
        if let cfg { settings = cfg }
        if let cache { sshCache = cache }
    }

    func reset() {
        settings = AppSettings()
        updateResult = nil
        sshCache = SSHCacheInfo()
    }

    func updateSettings(_ next: AppSettings) async {
        var clamped = next
        clamped.terminalFontSize = max(10, min(22, clamped.terminalFontSize))
        suppressSettingsCallback = true
        settings = clamped
        suppressSettingsCallback = false
        do {
            let saved: AppSettings = try await core.call("saveSettings", clamped)
            suppressSettingsCallback = true
            settings = saved
            suppressSettingsCallback = false
            onSettingsChanged?(settings)
        } catch {
            onSettingsChanged?(settings)
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func refreshSSHCache() async {
        let epoch = lock.loadEpoch
        if let info: SSHCacheInfo = try? await core.callEmpty("getSSHCacheInfo"), !lock.isLocked, lock.loadEpoch == epoch {
            sshCache = info
        }
    }

    func deleteTrustedHost(host: String, port: Int) async {
        struct Payload: Codable, Sendable { let host: String; let port: Int }
        do {
            let _: SSHCacheClearResult = try await core.call("clearSSHHostCache", Payload(host: host, port: port))
            await refreshSSHCache()
            toast.show("已清除主机指纹")
        } catch { toast.show(error.localizedDescription, isError: true) }
    }

    func clearAllTrustedHosts() async {
        do {
            let _: SSHCacheClearResult = try await core.callEmpty("clearAllSSHCache")
            await refreshSSHCache()
            toast.show("已清空全部主机指纹")
        } catch { toast.show(error.localizedDescription, isError: true) }
    }

    func setTouchMode(_ mode: TouchCursorMode) { touchMode = mode; persistTouchPreferences() }
    func setTouchSensitivity(_ sens: TouchSensitivity) { touchSensitivity = sens; persistTouchPreferences() }
    func setTouchInertia(_ enabled: Bool) { touchInertiaEnabled = enabled; persistTouchPreferences() }

    func persistTouchPreferences() {
        defaults.set(touchMode.rawValue, forKey: kTouchMode)
        defaults.set(touchSensitivity.rawValue, forKey: kTouchSensitivity)
        defaults.set(touchInertiaEnabled, forKey: kTouchInertia)
    }

    func checkUpdates() async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }
        do {
            let res: UpdateCheckResult = try await core.callEmpty("checkForUpdates")
            updateResult = res
            toast.show(res.hasUpdate ? "发现新版本 v\(res.latestVersion)" : "已是最新版本")
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func checkUpdatesQuietly() async {
        if let res: UpdateCheckResult = try? await core.callEmpty("checkForUpdates") { updateResult = res }
    }
}
