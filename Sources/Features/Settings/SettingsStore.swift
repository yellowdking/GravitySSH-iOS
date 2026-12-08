import Combine
import Foundation

@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: AppSettings = AppSettings() {
        didSet {
            syncActiveSkin(from: settings.theme)
            if !suppressSettingsCallback {
                onSettingsChanged?(settings)
            }
        }
    }
    @Published var activeSkin: AgSkin = AgPalette.currentSkin
    @Published var sshCache: SSHCacheInfo = SSHCacheInfo()
    @Published var updateResult: UpdateCheckResult? = nil
    @Published var isCheckingUpdate: Bool = false
    @Published var proxyTestResult: ProxyTestResult? = nil
    @Published var isTestingProxy: Bool = false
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
    private let kCachedSkin = "gssh.cachedSkin"
    private var suppressSettingsCallback = false
    static let fallbackVersion = "2.5.0"
    static let buildNumber = 20500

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
        let initialSkin = AgSkin.from(defaults.string(forKey: kCachedSkin))
        self.activeSkin = initialSkin
        AgPalette.applySkin(initialSkin)
    }

    private func syncActiveSkin(from rawTheme: String) {
        let resolved = AgSkin.from(rawTheme)
        if activeSkin != resolved {
            activeSkin = resolved
        }
        defaults.set(resolved.rawValue, forKey: kCachedSkin)
        AgPalette.applySkin(resolved)
    }

    func selectSkin(_ skin: AgSkin) {
        var next = settings
        next.theme = skin.rawValue
        syncActiveSkin(from: skin.rawValue)
        Task { await updateSettings(next) }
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
        proxyTestResult = nil
        isTestingProxy = false
        sshCache = SSHCacheInfo()
    }

    func updateSettings(_ next: AppSettings) async {
        var clamped = next
        clamped.theme = AgSkin.from(clamped.theme).rawValue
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

    @discardableResult
    func testAppProxy(_ payload: AppProxyTestPayload? = nil) async -> ProxyTestResult {
        guard !isTestingProxy else {
            return proxyTestResult ?? ProxyTestResult(ok: false, latencyMs: 0, message: "测试中")
        }
        isTestingProxy = true
        defer { isTestingProxy = false }
        let req = payload ?? AppProxyTestPayload(
            type: settings.appProxyType,
            host: settings.appProxyHost,
            port: settings.appProxyPort,
            username: settings.appProxyUsername,
            password: settings.appProxyPassword
        )
        do {
            let res: ProxyTestResult = try await core.call("testAppProxy", req)
            proxyTestResult = res
            return res
        } catch {
            let fallback = ProxyTestResult(ok: false, latencyMs: 0, message: error.localizedDescription)
            proxyTestResult = fallback
            return fallback
        }
    }
}
