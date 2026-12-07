import SwiftUI

enum SettingsRoute: Hashable {
    case sync
    case keys
    case tunnels
    case shortcuts
}

enum RelayDisplayFormatter {
    static func summary(for relay: SyncRelayStatus) -> String {
        if relay.mode == "disabled" {
            return "未配置中继"
        }
        guard relay.mode == "custom" else {
            return "官方默认中继"
        }
        let rawSource = relay.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? relay.redactedUri
            : relay.endpoint
        let withoutFragment = rawSource.split(separator: "#", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let trimmed = withoutFragment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "自定义中继"
        }
        if let comps = URLComponents(string: trimmed) {
            if comps.scheme?.lowercased() == "synctool",
               let hostParam = comps.queryItems?.first(where: { $0.name == "h" || $0.name == "host" || $0.name == "u" })?.value,
               !hostParam.isEmpty {
                let cleanParam = hostParam
                    .replacingOccurrences(of: "https://", with: "")
                    .replacingOccurrences(of: "http://", with: "")
                    .split(separator: "/").first.map(String.init) ?? ""
                return cleanParam.isEmpty ? "自定义中继" : cleanParam
            }
            if let host = comps.host, !host.isEmpty {
                let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
                if let port = comps.port {
                    return "\(formattedHost):\(port)"
                }
                return formattedHost
            }
        }
        let stripped = trimmed
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
            .split(separator: "/").first.map(String.init) ?? ""
        return stripped.isEmpty ? "自定义中继" : stripped
    }
}

struct SettingsView: View {
    @EnvironmentObject private var app: AppCoordinator
    @EnvironmentObject private var sync: SyncStore
    @EnvironmentObject private var tools: ToolsStore
    @EnvironmentObject private var tunnelsStore: TunnelsStore
    @EnvironmentObject private var snapshots: SnapshotsStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @Environment(\.openURL) private var openURL
    @State private var fontSizeDraft: Double = 14
    @State private var isDraggingFontSlider = false
    @State private var showBatchSheet = false

    private var syncSubtitle: String {
        switch sync.syncOverview.relay.mode {
        case "custom":
            return "自定义中继"
        case "default":
            return "官方默认中继"
        default:
            return "未配置中继"
        }
    }

    private var shortcutSubtitle: String {
        "\(tools.shortcuts.count) 快捷命令 · \(tools.templates.count) 预设模板 · \(tools.history.count) 历史记录"
    }

    private var displayVersion: String {
        let trimmed = settingsStore.appVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "v2.2.1" }
        return trimmed.lowercased().hasPrefix("v") ? trimmed : "v\(trimmed)"
    }

    private var tunnelBadgeText: String? {
        tunnelsStore.runningCount > 0 ? "\(tunnelsStore.runningCount)" : nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    navigationCardsSection
                    SettingsSecurityCard()
                    SnapshotsSectionView()
                    touchCursorCard
                    terminalDisplayCard
                    updateCheckCard
                    DiagnosticsSectionView()
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .sync:
                    SyncScreenView()
                        .toolbar(.hidden, for: .tabBar)
                case .keys:
                    KeyVaultView()
                        .toolbar(.hidden, for: .tabBar)
                case .tunnels:
                    TunnelsView()
                        .toolbar(.hidden, for: .tabBar)
                case .shortcuts:
                    ShortcutCenterView()
                        .toolbar(.hidden, for: .tabBar)
                }
            }
        }
        .sheet(isPresented: $showBatchSheet) {
            BatchExecSheet()
                .injectStores(app)
        }
        .onAppear {
            fontSizeDraft = Double(settingsStore.settings.terminalFontSize)
            Task {
                await tunnelsStore.refresh()
                await snapshots.refresh()
                await sync.refreshOverview()
            }
        }
        .onChange(of: settingsStore.settings.terminalFontSize) { newValue in
            if !isDraggingFontSlider {
                fontSizeDraft = Double(newValue)
            }
        }
    }

    private var navigationCardsSection: some View {
        VStack(spacing: 10) {
            NavigationLink(value: SettingsRoute.sync) {
                SettingsNavCardRow(
                    icon: "arrow.triangle.2.circlepath.circle.fill",
                    tint: AgPalette.cyan,
                    borderColor: AgPalette.cyan.opacity(0.5),
                    title: "多端同步",
                    subtitle: syncSubtitle,
                    badgeText: sync.syncInbox.isEmpty ? nil : "\(sync.syncInbox.count)"
                )
            }
            .buttonStyle(.plain)

            NavigationLink(value: SettingsRoute.keys) {
                SettingsNavCardRow(
                    icon: "key.fill",
                    tint: AgPalette.indigo,
                    borderColor: AgPalette.border,
                    title: "密钥",
                    subtitle: nil,
                    badgeText: nil
                )
            }
            .buttonStyle(.plain)

            NavigationLink(value: SettingsRoute.tunnels) {
                SettingsNavCardRow(
                    icon: "point.3.connected.trianglepath.dotted",
                    tint: AgPalette.cyan,
                    borderColor: AgPalette.border,
                    title: "隧道",
                    subtitle: tunnelsStore.tunnels.isEmpty ? nil : "\(tunnelsStore.tunnels.count) 条规则",
                    badgeText: tunnelBadgeText
                )
            }
            .buttonStyle(.plain)

            Button {
                showBatchSheet = true
            } label: {
                SettingsNavCardRow(
                    icon: "square.stack.3d.up.fill",
                    tint: AgPalette.indigoLight,
                    borderColor: AgPalette.border,
                    title: "批量执行",
                    subtitle: nil,
                    badgeText: nil
                )
            }
            .buttonStyle(.plain)

            NavigationLink(value: SettingsRoute.shortcuts) {
                SettingsNavCardRow(
                    icon: "bolt.fill",
                    tint: AgPalette.cyan,
                    borderColor: AgPalette.border,
                    title: "快捷",
                    subtitle: shortcutSubtitle,
                    badgeText: nil
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var touchCursorCard: some View {
        AgCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("触控光标")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundColor(AgPalette.textPrimary)

                VStack(alignment: .leading, spacing: 6) {
                    Text("触控模式")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(AgPalette.textSecondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(TouchCursorMode.allCases, id: \.self) { mode in
                                AgChip(title: mode.label, selected: settingsStore.touchMode == mode) {
                                    settingsStore.setTouchMode(mode)
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("灵敏度")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(AgPalette.textSecondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(TouchSensitivity.allCases, id: \.self) { sens in
                                AgChip(title: sens.label, selected: settingsStore.touchSensitivity == sens) {
                                    settingsStore.setTouchSensitivity(sens)
                                }
                            }
                        }
                    }
                }

                AgSwitchRow(
                    title: "惯性滑行",
                    isOn: Binding(
                        get: { settingsStore.touchInertiaEnabled },
                        set: { settingsStore.setTouchInertia($0) }
                    )
                )
            }
        }
    }

    private var terminalDisplayCard: some View {
        AgCard {
            VStack(alignment: .leading, spacing: 11) {
                Text("终端")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundColor(AgPalette.textPrimary)

                AgSwitchRow(title: "命令自动补全", isOn: settingBinding(\.autocompleteEnabled))
                if settingsStore.settings.autocompleteEnabled {
                    AgSwitchRow(title: "历史命令补全", isOn: settingBinding(\.autocompleteFromHistory))
                }
                AgSwitchRow(title: "默认英文键盘", isOn: settingBinding(\.autoSwitchEnglishIme))
                AgSwitchRow(title: "主机状态栏", isOn: settingBinding(\.monitorBarEnabled))
                AgSwitchRow(title: "目录跟随终端", isOn: settingBinding(\.sftpFollowTerminal))
                AgSwitchRow(title: "连接后打开文件", isOn: settingBinding(\.autoOpenSftp))
                AgSwitchRow(title: "防误触粘贴拦截", isOn: settingBinding(\.pasteGuardEnabled))
                AgSwitchRow(title: "关键字高亮", isOn: settingBinding(\.keywordHighlightEnabled))
                AgSwitchRow(title: "记录命令历史", isOn: settingBinding(\.recordCommands))
                AgSwitchRow(title: "启动自动检查更新", isOn: settingBinding(\.checkUpdatesOnStartup))

                Divider()
                    .overlay(AgPalette.border)

                VStack(alignment: .leading, spacing: 6) {
                    Text("终端字号：\(Int(fontSizeDraft.rounded())) pt")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(AgPalette.textPrimary)

                    Slider(
                        value: $fontSizeDraft,
                        in: 10...22,
                        step: 1
                    ) { editing in
                        isDraggingFontSlider = editing
                        if !editing {
                            let target = min(22, max(10, Int(fontSizeDraft.rounded())))
                            if target != settingsStore.settings.terminalFontSize {
                                var next = settingsStore.settings
                                next.terminalFontSize = target
                                Task { await settingsStore.updateSettings(next) }
                            }
                        }
                    }
                    .tint(AgPalette.indigo)
                }
            }
        }
    }

    private var updateCheckCard: some View {
        AgCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("检查更新")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundColor(AgPalette.textPrimary)
                        Text(displayVersion)
                            .font(AgFont.mono(12.5))
                            .foregroundColor(AgPalette.textMuted)
                    }
                    Spacer()
                    AgSecondaryButton(
                        title: "检查更新",
                        icon: "arrow.clockwise",
                        tint: AgPalette.cyan,
                        isLoading: settingsStore.isCheckingUpdate
                    ) {
                        Task { await settingsStore.checkUpdates() }
                    }
                    .frame(width: 118)
                }

                if let result = settingsStore.updateResult {
                    if result.hasUpdate {
                        let latestClean = result.latestVersion.lowercased().hasPrefix("v")
                            ? result.latestVersion
                            : "v\(result.latestVersion)"
                        HStack(spacing: 10) {
                            Text("发现新版本 \(latestClean)")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(AgPalette.cyan)
                            Spacer()
                            Button {
                                let rawURL = result.releaseUrl.isEmpty ? result.downloadUrl : result.releaseUrl
                                if let url = URL(string: rawURL), url.scheme?.lowercased() == "https" {
                                    openURL(url)
                                }
                            } label: {
                                Text("前往更新")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(AgPalette.indigo)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(AgPalette.cyan.opacity(0.12))
                        )
                    } else {
                        AgBanner(text: "已是最新版本", color: AgPalette.green)
                    }
                }
            }
        }
    }

    private func settingBinding(_ keyPath: WritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { settingsStore.settings[keyPath: keyPath] },
            set: { newValue in
                guard settingsStore.settings[keyPath: keyPath] != newValue else { return }
                var next = settingsStore.settings
                next[keyPath: keyPath] = newValue
                Task { await settingsStore.updateSettings(next) }
            }
        )
    }
}

private struct SettingsNavCardRow: View {
    let icon: String
    let tint: Color
    let borderColor: Color
    let title: String
    let subtitle: String?
    let badgeText: String?

    var body: some View {
        AgCard(borderColor: borderColor) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(tint)
                    .frame(width: 30)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundColor(AgPalette.textPrimary)
                        if let badgeText, !badgeText.isEmpty {
                            AgBadge(text: badgeText, color: AgPalette.cyan)
                        }
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12.5))
                            .foregroundColor(AgPalette.textMuted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(AgPalette.textMuted)
            }
        }
    }
}
