import SwiftUI

struct ServerBasicTabView: View {
    @Binding var draft: ServerSaveRequest
    @Binding var portText: String
    let keys: [SSHKeyMeta]
    let hasSavedPassword: Bool
    let onFieldChanged: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            AgTextField(
                label: "主机名称",
                placeholder: "生产节点-01",
                text: field(\.name)
            )

            AgTextField(
                label: "分组",
                placeholder: "默认分组",
                text: field(\.group)
            )

            HStack(spacing: 10) {
                AgTextField(
                    label: "主机地址",
                    placeholder: "IP 或域名",
                    text: field(\.host),
                    monospaced: true,
                    keyboard: .URL
                )

                AgTextField(
                    label: "端口",
                    placeholder: "22",
                    text: digitsBinding($portText, maxDigits: 5) { p in
                        if (1...65535).contains(p) { draft.port = p }
                    },
                    monospaced: true,
                    keyboard: .numberPad
                )
                .frame(width: 96)
            }

            AgTextField(
                label: "用户名",
                placeholder: "root",
                text: field(\.username),
                monospaced: true,
                keyboard: .asciiCapable
            )

            ServerSectionLabel("颜色标识")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(AgPalette.serverColorSwatches, id: \.self) { hex in
                        let selected = draft.color.caseInsensitiveCompare(hex) == .orderedSame
                        Button {
                            AgHaptics.selectionTick()
                            draft.color = hex
                            onFieldChanged()
                        } label: {
                            Circle()
                                .fill(AgPalette.colorFromHex(hex))
                                .frame(width: 28, height: 28)
                                .overlay(Circle().strokeBorder(selected ? Color.white : Color.clear, lineWidth: 2.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            ServerSectionLabel("认证方式")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(AuthType.allCases, id: \.self) { mode in
                        AgChip(title: mode.label, selected: draft.authType == mode) {
                            draft.authType = mode
                            onFieldChanged()
                        }
                    }
                }
            }

            if draft.authType == .password || draft.authType == .both {
                AgTextField(
                    label: "密码",
                    placeholder: hasSavedPassword ? "留空保持原密码" : "输入密码",
                    text: field(\.password),
                    isSecure: true
                )
            }

            if draft.authType == .key || draft.authType == .both {
                ServerKeySelectorSection(title: "密钥", keys: keys, selectedKeyId: draft.sshKeyId) { nextId in
                    draft.sshKeyId = nextId
                    onFieldChanged()
                }
            }
        }
    }

    private func field(_ kp: WritableKeyPath<ServerSaveRequest, String>) -> Binding<String> {
        Binding(
            get: { draft[keyPath: kp] },
            set: { draft[keyPath: kp] = $0; onFieldChanged() }
        )
    }

    private func digitsBinding(_ target: Binding<String>, maxDigits: Int, onInt: @escaping (Int) -> Void) -> Binding<String> {
        Binding(
            get: { target.wrappedValue },
            set: { raw in
                let filtered = String(raw.filter(\.isNumber).prefix(maxDigits))
                target.wrappedValue = filtered
                if let val = Int(filtered) { onInt(val) }
                onFieldChanged()
            }
        )
    }
}

struct ServerProxyTabView: View {
    @Binding var draft: ServerSaveRequest
    @Binding var proxyPortText: String
    let hasSavedPassword: Bool
    let onFieldChanged: () -> Void

    private let proxyChoices: [(ProxyType, String)] = [
        (.none, "直连"),
        (.socks5, "SOCKS5"),
        (.http, "HTTP")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            ServerSectionLabel("代理类型")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(proxyChoices, id: \.0) { item in
                        AgChip(title: item.1, selected: draft.proxy.type == item.0) {
                            draft.proxy.type = item.0
                            onFieldChanged()
                        }
                    }
                }
            }

            if draft.proxy.type != .none {
                HStack(spacing: 10) {
                    AgTextField(
                        label: "代理地址",
                        placeholder: "127.0.0.1",
                        text: Binding(
                            get: { draft.proxy.host },
                            set: { draft.proxy.host = $0; onFieldChanged() }
                        ),
                        monospaced: true,
                        keyboard: .URL
                    )

                    AgTextField(
                        label: "端口",
                        placeholder: "1080",
                        text: Binding(
                            get: { proxyPortText },
                            set: { raw in
                                let filtered = String(raw.filter(\.isNumber).prefix(5))
                                proxyPortText = filtered
                                if let p = Int(filtered), (1...65535).contains(p) { draft.proxy.port = p }
                                onFieldChanged()
                            }
                        ),
                        monospaced: true,
                        keyboard: .numberPad
                    )
                    .frame(width: 96)
                }

                AgTextField(
                    label: "代理用户名",
                    placeholder: "选填",
                    text: Binding(
                        get: { draft.proxy.username },
                        set: { draft.proxy.username = $0; onFieldChanged() }
                    ),
                    monospaced: true,
                    keyboard: .asciiCapable
                )

                AgTextField(
                    label: "代理密码",
                    placeholder: hasSavedPassword ? "留空保持原密码" : "选填",
                    text: Binding(
                        get: { draft.proxy.password },
                        set: { draft.proxy.password = $0; onFieldChanged() }
                    ),
                    isSecure: true
                )
            }
        }
    }
}

struct ServerJumpTabView: View {
    @Binding var draft: ServerSaveRequest
    @Binding var jumpPortText: String
    let allServers: [ServerView]
    let keys: [SSHKeyMeta]
    let hasSavedPassword: Bool
    let onFieldChanged: () -> Void

    private let jumpChoices: [(JumpMode, String)] = [
        (.none, "不使用"),
        (.server, "已有主机"),
        (.custom, "自定义")
    ]

    private var candidateServers: [ServerView] {
        allServers.filter { srv in
            srv.id != draft.id && !ServerEditorSheet.hasJumpCycle(selfId: draft.id, jumpServerId: srv.id, servers: allServers)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            ServerSectionLabel("跳板模式")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(jumpChoices, id: \.0) { item in
                        AgChip(title: item.1, selected: draft.jumpHost.mode == item.0) {
                            draft.jumpHost.mode = item.0
                            onFieldChanged()
                        }
                    }
                }
            }

            switch draft.jumpHost.mode {
            case .none:
                EmptyView()

            case .server:
                ServerSectionLabel("跳板主机")
                if candidateServers.isEmpty {
                    Text("暂无可选主机")
                        .font(.system(size: 13))
                        .foregroundColor(AgPalette.textMuted)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(candidateServers) { srv in
                                AgChip(title: srv.name.isEmpty ? srv.host : srv.name, selected: draft.jumpHost.serverId == srv.id) {
                                    draft.jumpHost.serverId = srv.id
                                    onFieldChanged()
                                }
                            }
                        }
                    }
                }

            case .custom:
                HStack(spacing: 10) {
                    AgTextField(
                        label: "跳板地址",
                        placeholder: "IP 或域名",
                        text: Binding(
                            get: { draft.jumpHost.host },
                            set: { draft.jumpHost.host = $0; onFieldChanged() }
                        ),
                        monospaced: true,
                        keyboard: .URL
                    )

                    AgTextField(
                        label: "端口",
                        placeholder: "22",
                        text: Binding(
                            get: { jumpPortText },
                            set: { raw in
                                let filtered = String(raw.filter(\.isNumber).prefix(5))
                                jumpPortText = filtered
                                if let p = Int(filtered), (1...65535).contains(p) { draft.jumpHost.port = p }
                                onFieldChanged()
                            }
                        ),
                        monospaced: true,
                        keyboard: .numberPad
                    )
                    .frame(width: 96)
                }

                AgTextField(
                    label: "跳板用户名",
                    placeholder: "root",
                    text: Binding(
                        get: { draft.jumpHost.username },
                        set: { draft.jumpHost.username = $0; onFieldChanged() }
                    ),
                    monospaced: true,
                    keyboard: .asciiCapable
                )

                ServerSectionLabel("认证方式")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(AuthType.allCases, id: \.self) { mode in
                            AgChip(title: mode.label, selected: draft.jumpHost.authType == mode) {
                                draft.jumpHost.authType = mode
                                onFieldChanged()
                            }
                        }
                    }
                }

                if draft.jumpHost.authType == .password || draft.jumpHost.authType == .both {
                    AgTextField(
                        label: "跳板密码",
                        placeholder: hasSavedPassword ? "留空保持原密码" : "输入密码",
                        text: Binding(
                            get: { draft.jumpHost.password },
                            set: { draft.jumpHost.password = $0; onFieldChanged() }
                        ),
                        isSecure: true
                    )
                }

                if draft.jumpHost.authType == .key || draft.jumpHost.authType == .both {
                    ServerKeySelectorSection(title: "跳板密钥", keys: keys, selectedKeyId: draft.jumpHost.sshKeyId) { nextId in
                        draft.jumpHost.sshKeyId = nextId
                        onFieldChanged()
                    }
                }

                AgCard(padding: 12) {
                    AgSwitchRow(
                        title: "跳板机复用主代理",
                        isOn: Binding(
                            get: { draft.jumpHost.useMainProxy },
                            set: { draft.jumpHost.useMainProxy = $0; onFieldChanged() }
                        )
                    )
                }
            }
        }
    }
}

struct ServerAdvancedTabView: View {
    @Binding var draft: ServerSaveRequest
    @Binding var timeoutText: String
    @Binding var keepAliveText: String
    let onFieldChanged: () -> Void
    let onClearFingerprint: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                AgTextField(
                    label: "连接超时",
                    placeholder: "15",
                    text: Binding(
                        get: { timeoutText },
                        set: { raw in
                            let filtered = String(raw.filter(\.isNumber).prefix(3))
                            timeoutText = filtered
                            if let v = Int(filtered) { draft.timeoutSeconds = v }
                            onFieldChanged()
                        }
                    ),
                    monospaced: true,
                    keyboard: .numberPad
                )

                AgTextField(
                    label: "心跳间隔",
                    placeholder: "30",
                    text: Binding(
                        get: { keepAliveText },
                        set: { raw in
                            let filtered = String(raw.filter(\.isNumber).prefix(3))
                            keepAliveText = filtered
                            if let v = Int(filtered) { draft.keepAliveSeconds = v }
                            onFieldChanged()
                        }
                    ),
                    monospaced: true,
                    keyboard: .numberPad
                )
            }

            AgTextField(
                label: "默认目录",
                placeholder: "/root",
                text: Binding(
                    get: { draft.defaultRemotePath },
                    set: { draft.defaultRemotePath = $0; onFieldChanged() }
                ),
                monospaced: true,
                keyboard: .URL
            )

            AgTextField(
                label: "启动命令",
                placeholder: "选填",
                text: Binding(
                    get: { draft.startupCommand },
                    set: { draft.startupCommand = $0; onFieldChanged() }
                ),
                monospaced: true,
                keyboard: .asciiCapable
            )

            AgTextField(
                label: "备注",
                placeholder: "选填",
                text: Binding(
                    get: { draft.notes },
                    set: { draft.notes = $0; onFieldChanged() }
                )
            )

            if !draft.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                AgSecondaryButton(
                    title: "清除此主机指纹",
                    icon: "trash",
                    tint: AgPalette.red,
                    action: onClearFingerprint
                )
                .padding(.top, 4)
            }
        }
    }
}

private struct ServerSectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundColor(AgPalette.textSecondary)
    }
}

private struct ServerKeySelectorSection: View {
    let title: String
    let keys: [SSHKeyMeta]
    let selectedKeyId: String
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ServerSectionLabel(title)
            if keys.isEmpty {
                Text("暂无密钥，请前往「设置 → 密钥」添加")
                    .font(.system(size: 13))
                    .foregroundColor(AgPalette.textMuted)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(keys) { key in
                            AgChip(title: key.name.isEmpty ? key.keyType : key.name, selected: selectedKeyId == key.id) {
                                onSelect(key.id)
                            }
                        }
                    }
                }
            }
        }
    }
}
