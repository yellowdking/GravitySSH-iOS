import SwiftUI

private struct ServerEditorContext: Identifiable {
    let id = UUID()
    let request: ServerSaveRequest
    let isNew: Bool
    let hasMainPassword: Bool
    let hasProxyPassword: Bool
    let hasJumpPassword: Bool
}

struct ServersView: View {
    @EnvironmentObject private var app: AppCoordinator
    @EnvironmentObject private var hosts: HostsStore
    @EnvironmentObject private var lock: LockStore
    @EnvironmentObject private var terminal: TerminalStore
    @EnvironmentObject private var settingsStore: SettingsStore

    @State private var searchText = ""
    @State private var editorContext: ServerEditorContext?
    @State private var deletingServer: ServerView?
    @State private var showBatchSheet = false
    @State private var tunnelServerId: String?

    private var canLockVault: Bool {
        lock.lockState.hasPassword || lock.biometricUnlockEnabled
    }

    private var filteredServers: [ServerView] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return hosts.servers }
        return hosts.servers.filter { s in
            s.name.lowercased().contains(q)
                || s.host.lowercased().contains(q)
                || s.displayGroup.lowercased().contains(q)
                || s.username.lowercased().contains(q)
        }
    }

    private var groupedServers: [(String, [ServerView])] {
        let dict = Dictionary(grouping: filteredServers, by: \.displayGroup)
        let sortedKeys = dict.keys.sorted { a, b in
            if a == "默认分组" { return true }
            if b == "默认分组" { return false }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        return sortedKeys.map { key in (key, dict[key] ?? []) }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                AgWorkspaceBackgroundView(skin: settingsStore.activeSkin)

                VStack(spacing: 0) {
                    searchBar
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                        .padding(.bottom, 6)

                    if filteredServers.isEmpty {
                        AgEmptyState(
                            icon: "server.rack",
                            title: hosts.servers.isEmpty ? "暂无主机" : "无匹配主机",
                            subtitle: nil,
                            actionTitle: hosts.servers.isEmpty ? "新建主机" : nil,
                            action: hosts.servers.isEmpty ? { openCreateEditor() } : nil
                        )
                    } else {
                        serverList
                    }
                }

                Button {
                    AgHaptics.lightTap()
                    openCreateEditor()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 52, height: 52)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(AgPalette.indigo)
                        )
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 18)
                .padding(.bottom, 18)
            }
            .navigationTitle("主机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if !hosts.servers.isEmpty {
                        Button {
                            Task { await hosts.probeLatency() }
                        } label: {
                            if hosts.isProbingLatency {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                                    .scaleEffect(0.78)
                            } else {
                                Text("测速")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(AgPalette.cyan)
                            }
                        }
                        .disabled(hosts.isProbingLatency)

                        Button {
                            showBatchSheet = true
                        } label: {
                            Text("批量")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(AgPalette.indigoLight)
                        }
                    }

                    if canLockVault {
                        Button {
                            Task { await lock.lockNow() }
                        } label: {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(AgPalette.textSecondary)
                        }
                    }

                    Button {
                        openCreateEditor()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(AgPalette.cyan)
                    }
                }
            }
            .sheet(item: $editorContext) { ctx in
                ServerEditorSheet(
                    initial: ctx.request,
                    isNew: ctx.isNew,
                    hasSavedMainPassword: ctx.hasMainPassword,
                    hasSavedProxyPassword: ctx.hasProxyPassword,
                    hasSavedJumpPassword: ctx.hasJumpPassword
                )
                .injectStores(app)
            }
            .sheet(isPresented: $showBatchSheet) {
                BatchExecSheet()
                    .injectStores(app)
            }
            .sheet(
                isPresented: Binding(
                    get: { tunnelServerId != nil },
                    set: { if !$0 { tunnelServerId = nil } }
                )
            ) {
                TunnelsView(initialServerId: tunnelServerId, presentedAsSheet: true)
                    .injectStores(app)
            }
            .alert(
                "删除主机",
                isPresented: Binding(
                    get: { deletingServer != nil },
                    set: { if !$0 { deletingServer = nil } }
                ),
                presenting: deletingServer
            ) { target in
                Button("取消", role: .cancel) { deletingServer = nil }
                Button("删除", role: .destructive) {
                    let id = target.id
                    deletingServer = nil
                    Task { await hosts.deleteServer(id) }
                }
            } message: { target in
                let label = target.name.isEmpty ? target.host : target.name
                Text("确定删除「\(label)」？")
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundColor(AgPalette.textMuted)

            TextField("搜索名称 / 地址 / 分组 / 用户名", text: $searchText)
                .font(.system(size: 14))
                .foregroundColor(AgPalette.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundColor(AgPalette.textMuted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AgPalette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AgPalette.border, lineWidth: 1)
        )
    }

    private var serverList: some View {
        List {
            ForEach(groupedServers, id: \.0) { groupName, items in
                Section {
                    ForEach(items) { server in
                        ServerCardRow(
                            server: server,
                            latency: hosts.latencies[server.id],
                            onConnect: { connectToServer(server) },
                            onEdit: { openEditEditor(server) },
                            onDuplicate: { openDuplicateEditor(server) },
                            onOpenTunnels: { tunnelServerId = server.id },
                            onProbeLatency: { Task { await hosts.probeLatency(serverIds: [server.id]) } },
                            onDelete: { deletingServer = server }
                        )
                        .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 14))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                connectToServer(server)
                            } label: {
                                Label("连接", systemImage: "bolt.fill")
                            }
                            .tint(AgPalette.indigo)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deletingServer = server
                            } label: {
                                Label("删除", systemImage: "trash")
                            }

                            Button {
                                openDuplicateEditor(server)
                            } label: {
                                Label("复制", systemImage: "doc.on.doc")
                            }
                            .tint(AgPalette.cyan)

                            Button {
                                openEditEditor(server)
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            .tint(AgPalette.indigo)
                        }
                        .contextMenu {
                            Button {
                                connectToServer(server)
                            } label: {
                                Label("连接", systemImage: "bolt.fill")
                            }
                            Button {
                                tunnelServerId = server.id
                            } label: {
                                Label("隧道", systemImage: "point.3.connected.trianglepath.dotted")
                            }
                            Button {
                                Task { await hosts.probeLatency(serverIds: [server.id]) }
                            } label: {
                                Label("测速", systemImage: "speedometer")
                            }
                            Button {
                                openEditEditor(server)
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            Button {
                                openDuplicateEditor(server)
                            } label: {
                                Label("复制", systemImage: "doc.on.doc")
                            }
                            Divider()
                            Button(role: .destructive) {
                                deletingServer = server
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text(groupName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(AgPalette.textSecondary)
                        Text("\(items.count)")
                            .font(AgFont.mono(11, weight: .semibold))
                            .foregroundColor(AgPalette.textMuted)
                        Spacer()
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)
                    .textCase(nil)
                }
            }

            Color.clear
                .frame(height: 68)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable {
            await app.refreshAll()
        }
    }

    private func connectToServer(_ server: ServerView) {
        AgHaptics.lightTap()
        Task {
            await terminal.connect(server: server)
        }
    }

    private func openCreateEditor() {
        var req = ServerSaveRequest.empty()
        req.keepAliveSeconds = settingsStore.settings.defaultKeepAliveSeconds
        editorContext = ServerEditorContext(
            request: req,
            isNew: true,
            hasMainPassword: false,
            hasProxyPassword: false,
            hasJumpPassword: false
        )
    }

    private func openEditEditor(_ server: ServerView) {
        editorContext = ServerEditorContext(
            request: server.toSaveRequest(keepPasswords: true),
            isNew: false,
            hasMainPassword: server.hasPassword,
            hasProxyPassword: server.proxy.hasPassword,
            hasJumpPassword: server.jumpHost.hasPassword
        )
    }

    private func openDuplicateEditor(_ server: ServerView) {
        var copyReq = server.toSaveRequest(keepPasswords: false)
        copyReq.id = ""
        let baseName = server.name.isEmpty ? server.host : server.name
        copyReq.name = "\(baseName) 副本"
        editorContext = ServerEditorContext(
            request: copyReq,
            isNew: true,
            hasMainPassword: false,
            hasProxyPassword: false,
            hasJumpPassword: false
        )
    }
}

private struct ServerCardRow: View {
    let server: ServerView
    let latency: ServerLatencyResult?
    let onConnect: () -> Void
    let onEdit: () -> Void
    let onDuplicate: () -> Void
    let onOpenTunnels: () -> Void
    let onProbeLatency: () -> Void
    let onDelete: () -> Void

    private func latencyColor(_ ms: Int64) -> Color {
        if ms >= 250 { return AgPalette.amber }
        return AgPalette.green
    }

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(AgPalette.colorFromHex(server.color))
                .frame(width: 4, height: 44)

            VStack(alignment: .leading, spacing: 4) {
                Text(server.name.isEmpty ? server.host : server.name)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundColor(AgPalette.textPrimary)
                    .lineLimit(1)

                Text("\(server.username)@\(server.host):\(server.port)")
                    .font(AgFont.mono(12.5))
                    .foregroundColor(AgPalette.textSecondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    AgBadge(text: server.authType.label, color: AgPalette.indigoLight)
                    if server.proxy.type != .none {
                        AgBadge(text: server.proxy.type.label, color: AgPalette.cyan)
                    }
                    if server.jumpHost.mode != .none {
                        AgBadge(text: "跳板", color: AgPalette.violet)
                    }
                    if server.tmuxAutoAttach {
                        AgBadge(text: "tmux", color: AgPalette.cyan)
                    }
                    if let latency {
                        AgBadge(
                            text: latency.reachable ? "\(latency.latencyMs)ms" : "超时",
                            color: latency.reachable ? latencyColor(latency.latencyMs) : AgPalette.red
                        )
                    }
                }
                .padding(.top, 1)
            }

            Spacer(minLength: 4)

            Menu {
                Button(action: onConnect) { Label("连接", systemImage: "bolt.fill") }
                Button(action: onOpenTunnels) { Label("隧道", systemImage: "point.3.connected.trianglepath.dotted") }
                Button(action: onProbeLatency) { Label("测速", systemImage: "speedometer") }
                Button(action: onEdit) { Label("编辑", systemImage: "pencil") }
                Button(action: onDuplicate) { Label("复制", systemImage: "doc.on.doc") }
                Divider()
                Button(role: .destructive, action: onDelete) { Label("删除", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(AgPalette.textMuted)
                    .frame(width: 32, height: 36)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AgPalette.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(AgPalette.border, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture(perform: onConnect)
    }
}
