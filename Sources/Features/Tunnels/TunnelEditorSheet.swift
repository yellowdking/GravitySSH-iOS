import SwiftUI

struct TunnelEditorSheet: View {
    @EnvironmentObject private var tunnelsStore: TunnelsStore
    @EnvironmentObject private var hosts: HostsStore
    @Environment(\.dismiss) private var dismiss

    let initial: TunnelRule
    let isNew: Bool

    @State private var draft: TunnelRule
    @State private var listenPortText: String
    @State private var targetPortText: String
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(initial: TunnelRule, isNew: Bool) {
        self.initial = initial
        self.isNew = isNew
        _draft = State(initialValue: initial)
        _listenPortText = State(initialValue: initial.listenPort >= 0 ? String(initial.listenPort) : "8080")
        _targetPortText = State(initialValue: initial.targetPort > 0 ? String(initial.targetPort) : "80")
    }

    private var selectedMode: TunnelMode {
        TunnelMode(rawValue: draft.mode.lowercased()) ?? .local
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AgTextField(
                        label: "名称",
                        placeholder: "选填",
                        text: $draft.name
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        Text("主机")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(AgPalette.textSecondary)

                        if hosts.servers.isEmpty {
                            Text("暂无主机")
                                .font(.system(size: 13))
                                .foregroundColor(AgPalette.textMuted)
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(hosts.servers) { srv in
                                        AgChip(
                                            title: srv.name.isEmpty ? srv.host : srv.name,
                                            selected: draft.serverId == srv.id
                                        ) {
                                            draft.serverId = srv.id
                                            errorMessage = nil
                                        }
                                    }
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("类型")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(AgPalette.textSecondary)

                        AgSegmentedPicker(
                            selection: Binding(
                                get: { selectedMode },
                                set: { mode in
                                    draft.mode = mode.rawValue
                                    if mode == .remote && listenPortText.trimmingCharacters(in: .whitespaces) == "0" {
                                        listenPortText = "8080"
                                    }
                                    errorMessage = nil
                                }
                            ),
                            options: [(.local, "本地"), (.remote, "远程"), (.dynamic, "动态")]
                        )
                    }

                    HStack(alignment: .bottom, spacing: 10) {
                        AgTextField(
                            label: "绑定地址",
                            placeholder: "127.0.0.1",
                            text: $draft.bindHost,
                            monospaced: true,
                            keyboard: .URL
                        )

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text("监听端口")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(AgPalette.textSecondary)
                                if selectedMode != .remote {
                                    Button("随机") {
                                        listenPortText = "0"
                                        errorMessage = nil
                                    }
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(listenPortText == "0" ? AgPalette.green : AgPalette.cyan)
                                }
                            }

                            AgTextField(
                                label: "",
                                placeholder: selectedMode == .remote ? "8080" : "0",
                                text: Binding(
                                    get: { listenPortText },
                                    set: { raw in
                                        listenPortText = String(raw.filter(\.isNumber).prefix(5))
                                        errorMessage = nil
                                    }
                                ),
                                monospaced: true,
                                keyboard: .numberPad
                            )
                        }
                        .frame(width: 112)
                    }

                    if selectedMode != .dynamic {
                        HStack(spacing: 10) {
                            AgTextField(
                                label: "目标地址",
                                placeholder: "127.0.0.1",
                                text: $draft.targetHost,
                                monospaced: true,
                                keyboard: .URL
                            )

                            AgTextField(
                                label: "目标端口",
                                placeholder: "80",
                                text: Binding(
                                    get: { targetPortText },
                                    set: { raw in
                                        targetPortText = String(raw.filter(\.isNumber).prefix(5))
                                        errorMessage = nil
                                    }
                                ),
                                monospaced: true,
                                keyboard: .numberPad
                            )
                            .frame(width: 104)
                        }
                    }

                    AgCard(padding: 12) {
                        AgSwitchRow(title: "自动开启", isOn: $draft.autoStart)
                    }

                    if let errorMessage, !errorMessage.isEmpty {
                        AgBanner(text: errorMessage, color: AgPalette.red)
                    }

                    AgPrimaryButton(title: "保存", icon: "checkmark", isLoading: isSaving) {
                        submit()
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(isNew ? "新建隧道" : "编辑隧道")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundColor(AgPalette.textSecondary)
                        .disabled(isSaving)
                }
            }
            .onAppear {
                if draft.serverId.isEmpty, let first = hosts.servers.first {
                    draft.serverId = first.id
                }
            }
        }
    }

    private func submit() {
        guard !isSaving else { return }
        AgKeyboard.dismiss()
        let srvId = draft.serverId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !srvId.isEmpty else {
            errorMessage = "请选择主机"
            return
        }
        let minListenPort = (selectedMode == .remote) ? 1 : 0
        guard let lPort = Int(listenPortText.trimmingCharacters(in: .whitespaces)), (minListenPort...65535).contains(lPort) else {
            errorMessage = selectedMode == .remote ? "监听端口范围 1-65535" : "监听端口范围 0-65535"
            return
        }

        var out = draft
        out.serverId = srvId
        out.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let bind = draft.bindHost.trimmingCharacters(in: .whitespacesAndNewlines)
        out.bindHost = bind.isEmpty ? "127.0.0.1" : bind
        out.listenPort = lPort

        if selectedMode == .dynamic {
            out.targetHost = ""
            out.targetPort = 0
        } else {
            let target = draft.targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else {
                errorMessage = "请输入目标地址"
                return
            }
            guard let tPort = Int(targetPortText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(tPort) else {
                errorMessage = "目标端口范围 1-65535"
                return
            }
            out.targetHost = target
            out.targetPort = tPort
        }

        isSaving = true
        errorMessage = nil
        Task {
            let ok = await tunnelsStore.saveTunnel(out)
            isSaving = false
            if ok { dismiss() }
        }
    }
}
