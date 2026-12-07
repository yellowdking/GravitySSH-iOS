import Combine
import SwiftUI
import UIKit

enum ServerEditorTab: Int, CaseIterable, Hashable {
    case basic = 0
    case proxy = 1
    case jump = 2
    case advanced = 3
}

struct ServerEditorSheet: View {
    @EnvironmentObject private var hosts: HostsStore
    @EnvironmentObject private var keys: KeysStore
    @EnvironmentObject private var settingsStore: SettingsStore
    let initial: ServerSaveRequest
    let isNew: Bool
    let hasSavedMainPassword: Bool
    let hasSavedProxyPassword: Bool
    let hasSavedJumpPassword: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var draft: ServerSaveRequest
    @State private var selectedTab: ServerEditorTab = .basic
    @State private var portText: String
    @State private var proxyPortText: String
    @State private var jumpPortText: String
    @State private var timeoutText: String
    @State private var keepAliveText: String

    @State private var isTesting = false
    @State private var isSaving = false
    @State private var statusBanner: (ok: Bool, text: String)?
    @State private var showDiscardConfirm = false
    @State private var keyboardVisible = false

    init(
        initial: ServerSaveRequest,
        isNew: Bool,
        hasSavedMainPassword: Bool,
        hasSavedProxyPassword: Bool,
        hasSavedJumpPassword: Bool
    ) {
        self.initial = initial
        self.isNew = isNew
        self.hasSavedMainPassword = hasSavedMainPassword
        self.hasSavedProxyPassword = hasSavedProxyPassword
        self.hasSavedJumpPassword = hasSavedJumpPassword

        _draft = State(initialValue: initial)
        _portText = State(initialValue: String(initial.port > 0 ? initial.port : 22))
        _proxyPortText = State(initialValue: initial.proxy.port > 0 ? String(initial.proxy.port) : "1080")
        _jumpPortText = State(initialValue: String(initial.jumpHost.port > 0 ? initial.jumpHost.port : 22))
        _timeoutText = State(initialValue: String(initial.timeoutSeconds > 0 ? initial.timeoutSeconds : 15))
        _keepAliveText = State(initialValue: String(max(0, initial.keepAliveSeconds)))
    }

    private var hasUnsavedChanges: Bool {
        draft != initial
            || portText != String(initial.port > 0 ? initial.port : 22)
            || proxyPortText != (initial.proxy.port > 0 ? String(initial.proxy.port) : "1080")
            || jumpPortText != String(initial.jumpHost.port > 0 ? initial.jumpHost.port : 22)
            || timeoutText != String(initial.timeoutSeconds > 0 ? initial.timeoutSeconds : 15)
            || keepAliveText != String(max(0, initial.keepAliveSeconds))
    }

    private let tabOptions: [(ServerEditorTab, String)] = [
        (.basic, "基础"),
        (.proxy, "代理"),
        (.jump, "跳板机"),
        (.advanced, "高级")
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                AgSegmentedPicker(selection: $selectedTab, options: tabOptions)
                    .padding(.horizontal, 14)
                    .padding(.vertical, verticalSizeClass == .compact && keyboardVisible ? 6 : 10)
                    .background(AgPalette.surface)

                Divider()
                    .overlay(AgPalette.border)

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch selectedTab {
                        case .basic:
                            ServerBasicTabView(
                                draft: $draft,
                                portText: $portText,
                                keys: keys.sshKeys,
                                hasSavedPassword: hasSavedMainPassword,
                                onFieldChanged: clearBanner
                            )
                        case .proxy:
                            ServerProxyTabView(
                                draft: $draft,
                                proxyPortText: $proxyPortText,
                                hasSavedPassword: hasSavedProxyPassword,
                                onFieldChanged: clearBanner
                            )
                        case .jump:
                            ServerJumpTabView(
                                draft: $draft,
                                jumpPortText: $jumpPortText,
                                allServers: hosts.servers,
                                keys: keys.sshKeys,
                                hasSavedPassword: hasSavedJumpPassword,
                                onFieldChanged: clearBanner
                            )
                        case .advanced:
                            ServerAdvancedTabView(
                                draft: $draft,
                                timeoutText: $timeoutText,
                                keepAliveText: $keepAliveText,
                                onFieldChanged: clearBanner,
                                onClearFingerprint: clearHostFingerprint
                            )
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
                    .padding(.bottom, 22)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(AgPalette.bg)

                if !(keyboardVisible && verticalSizeClass == .compact) || statusBanner != nil {
                    bottomActionSection
                }
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(isNew ? "新建主机" : "编辑主机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        requestClose()
                    }
                    .foregroundColor(AgPalette.textSecondary)
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if keyboardVisible {
                        Button("完成") {
                            AgKeyboard.dismiss()
                        }
                        .foregroundColor(AgPalette.cyan)
                    }
                }
            }
            .onChange(of: selectedTab) { _ in
                AgKeyboard.dismiss()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                let nextVisible = AgKeyboard.overlapHeight(for: note) > 60
                if keyboardVisible != nextVisible {
                    keyboardVisible = nextVisible
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                if keyboardVisible {
                    keyboardVisible = false
                }
            }
            .interactiveDismissDisabled(hasUnsavedChanges || isSaving)
            .alert("放弃更改", isPresented: $showDiscardConfirm) {
                Button("继续编辑", role: .cancel) {}
                Button("放弃", role: .destructive) {
                    dismiss()
                }
            } message: {
                Text("当前配置尚未保存，确定放弃更改？")
            }
        }
    }

    private var bottomActionSection: some View {
        VStack(spacing: 10) {
            Divider()
                .overlay(AgPalette.border)

            if let banner = statusBanner {
                AgBanner(
                    text: banner.text,
                    color: banner.ok ? AgPalette.green : AgPalette.red
                )
                .padding(.horizontal, 14)
            }

            HStack(spacing: 10) {
                AgSecondaryButton(
                    title: isTesting ? "测试中" : "测试连接",
                    icon: "antenna.radiowaves.left.and.right",
                    tint: AgPalette.cyan,
                    isLoading: isTesting
                ) {
                    runConnectionTest()
                }

                AgPrimaryButton(
                    title: "保存",
                    icon: "checkmark",
                    isLoading: isSaving
                ) {
                    saveServer()
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .background(AgPalette.surface.ignoresSafeArea(edges: .bottom))
    }

    private func clearBanner() {
        if statusBanner != nil {
            statusBanner = nil
        }
    }

    private func requestClose() {
        guard !isSaving else { return }
        if hasUnsavedChanges {
            showDiscardConfirm = true
        } else {
            dismiss()
        }
    }

    private func clearHostFingerprint() {
        let trimmedHost = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { return }
        let p = Int(portText.trimmingCharacters(in: .whitespaces)) ?? draft.port
        Task {
            await settingsStore.deleteTrustedHost(host: trimmedHost, port: (1...65535).contains(p) ? p : 22)
        }
    }

    private func runConnectionTest() {
        guard !isTesting, !isSaving else { return }
        AgKeyboard.dismiss()
        guard let validated = buildValidatedRequest() else { return }
        isTesting = true
        statusBanner = nil
        Task {
            let (ok, message) = await hosts.testConnection(validated)
            isTesting = false
            statusBanner = (ok, message.isEmpty ? (ok ? "连接成功" : "连接失败") : message)
            AgHaptics.notify(ok ? .success : .error)
        }
    }

    private func saveServer() {
        guard !isSaving else { return }
        AgKeyboard.dismiss()
        guard let validated = buildValidatedRequest() else { return }
        isSaving = true
        statusBanner = nil
        Task {
            let ok = await hosts.saveServer(validated)
            isSaving = false
            if ok {
                dismiss()
            } else {
                statusBanner = (false, "保存失败")
            }
        }
    }

    private func buildValidatedRequest() -> ServerSaveRequest? {
        let trimmedHost = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedHost.isEmpty {
            statusBanner = (false, "请输入主机地址")
            selectedTab = .basic
            return nil
        }
        guard let port = Int(portText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(port) else {
            statusBanner = (false, "端口范围 1-65535")
            selectedTab = .basic
            return nil
        }
        let trimmedKeyId = draft.sshKeyId.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.authType == .key || draft.authType == .both {
            if trimmedKeyId.isEmpty || !keys.sshKeys.contains(where: { $0.id == trimmedKeyId }) {
                statusBanner = (false, "请选择密钥")
                selectedTab = .basic
                return nil
            }
        }

        let trimmedProxyHost = draft.proxy.host.trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedProxyPort = 1080
        if draft.proxy.type != .none {
            if trimmedProxyHost.isEmpty {
                statusBanner = (false, "请输入代理地址")
                selectedTab = .proxy
                return nil
            }
            guard let pp = Int(proxyPortText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(pp) else {
                statusBanner = (false, "代理端口范围 1-65535")
                selectedTab = .proxy
                return nil
            }
            resolvedProxyPort = pp
        } else if let pp = Int(proxyPortText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(pp) {
            resolvedProxyPort = pp
        }

        let trimmedJumpServerId = draft.jumpHost.serverId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedJumpHost = draft.jumpHost.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedJumpKeyId = draft.jumpHost.sshKeyId.trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedJumpPort = 22
        switch draft.jumpHost.mode {
        case .none:
            if let jp = Int(jumpPortText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(jp) {
                resolvedJumpPort = jp
            }
        case .server:
            if trimmedJumpServerId.isEmpty || !hosts.servers.contains(where: { $0.id == trimmedJumpServerId }) {
                statusBanner = (false, "请选择跳板主机")
                selectedTab = .jump
                return nil
            }
            if Self.hasJumpCycle(selfId: draft.id, jumpServerId: trimmedJumpServerId, servers: hosts.servers) {
                statusBanner = (false, "跳板机存在循环引用")
                selectedTab = .jump
                return nil
            }
        case .custom:
            if trimmedJumpHost.isEmpty {
                statusBanner = (false, "请输入跳板地址")
                selectedTab = .jump
                return nil
            }
            guard let jp = Int(jumpPortText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(jp) else {
                statusBanner = (false, "跳板端口范围 1-65535")
                selectedTab = .jump
                return nil
            }
            resolvedJumpPort = jp
            if draft.jumpHost.authType == .key || draft.jumpHost.authType == .both {
                if trimmedJumpKeyId.isEmpty || !keys.sshKeys.contains(where: { $0.id == trimmedJumpKeyId }) {
                    statusBanner = (false, "请选择跳板密钥")
                    selectedTab = .jump
                    return nil
                }
            }
        }

        let rawTimeout = timeoutText.trimmingCharacters(in: .whitespaces)
        let resolvedTimeout: Int
        if rawTimeout.isEmpty {
            resolvedTimeout = 15
        } else if let t = Int(rawTimeout), (3...120).contains(t) {
            resolvedTimeout = t
        } else {
            statusBanner = (false, "连接超时范围 3-120")
            selectedTab = .advanced
            return nil
        }

        let rawKeepAlive = keepAliveText.trimmingCharacters(in: .whitespaces)
        let resolvedKeepAlive: Int
        if rawKeepAlive.isEmpty {
            resolvedKeepAlive = 30
        } else if let k = Int(rawKeepAlive), (0...600).contains(k) {
            resolvedKeepAlive = k
        } else {
            statusBanner = (false, "心跳间隔范围 0-600")
            selectedTab = .advanced
            return nil
        }

        var out = draft
        out.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        out.group = draft.group.trimmingCharacters(in: .whitespacesAndNewlines)
        out.host = trimmedHost
        out.port = port
        let trimmedUser = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        out.username = trimmedUser.isEmpty ? "root" : trimmedUser
        out.sshKeyId = trimmedKeyId
        out.keepExistingPassword = hasSavedMainPassword && draft.password.isEmpty

        out.proxy.host = trimmedProxyHost
        out.proxy.port = resolvedProxyPort
        out.proxy.username = draft.proxy.username.trimmingCharacters(in: .whitespacesAndNewlines)
        out.proxy.keepExistingPassword = hasSavedProxyPassword && draft.proxy.password.isEmpty

        out.jumpHost.serverId = trimmedJumpServerId
        out.jumpHost.host = trimmedJumpHost
        out.jumpHost.port = resolvedJumpPort
        let trimmedJumpUser = draft.jumpHost.username.trimmingCharacters(in: .whitespacesAndNewlines)
        out.jumpHost.username = trimmedJumpUser.isEmpty ? "root" : trimmedJumpUser
        out.jumpHost.sshKeyId = trimmedJumpKeyId
        out.jumpHost.keepExistingPassword = hasSavedJumpPassword && draft.jumpHost.password.isEmpty

        out.timeoutSeconds = resolvedTimeout
        out.keepAliveSeconds = resolvedKeepAlive
        out.defaultRemotePath = draft.defaultRemotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        out.tmuxSessionName = draft.tmuxSessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        return out
    }

    static func hasJumpCycle(selfId: String, jumpServerId: String, servers: [ServerView]) -> Bool {
        guard !selfId.isEmpty else { return false }
        if selfId == jumpServerId { return true }
        let byId = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0) })
        var visited: Set<String> = [selfId]
        var cursor = jumpServerId
        while !cursor.isEmpty {
            if !visited.insert(cursor).inserted {
                return true
            }
            guard let node = byId[cursor], node.jumpHost.mode == .server else {
                break
            }
            cursor = node.jumpHost.serverId
        }
        return false
    }
}
