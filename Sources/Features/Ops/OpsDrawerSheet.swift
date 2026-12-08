import SwiftUI
import UIKit

private enum OpsTab: Int, Hashable {
    case ports = 0
    case processes = 1
    case containers = 2
    case setip = 3
    case proxy = 4
}

private struct ContainerLogsItem: Identifiable {
    let id = UUID()
    let title: String
    let text: String
}

struct OpsDrawerSheet: View {
    @EnvironmentObject private var app: AppCoordinator
    @EnvironmentObject private var ops: OpsStore
    @EnvironmentObject private var toast: ToastCenter
    @Environment(\.dismiss) private var dismiss

    let session: SessionInfo

    @State private var selectedTab: OpsTab = .ports
    @State private var searchText: String = ""
    @State private var proxyPullImageDraft: String = ""
    @State private var killingProcess: ProcessItem?
    @State private var logsItem: ContainerLogsItem?
    @State private var loadingLogsId: String?

    private var snap: OpsSnapshot {
        ops.snapshot(for: session.sessionId)
    }

    private var isLoading: Bool {
        ops.isLoading(session.sessionId) || (selectedTab == .setip && ops.setipLoadingSessions.contains(session.sessionId))
    }

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredPorts: [ListeningPortItem] {
        guard !query.isEmpty else { return snap.ports }
        return snap.ports.filter { p in
            p.proto.lowercased().contains(query)
                || p.localAddr.lowercased().contains(query)
                || String(p.port).contains(query)
                || String(p.pid).contains(query)
                || p.process.lowercased().contains(query)
        }
    }

    private var filteredProcesses: [ProcessItem] {
        guard !query.isEmpty else { return snap.processes }
        return snap.processes.filter { p in
            String(p.pid).contains(query)
                || p.user.lowercased().contains(query)
                || p.command.lowercased().contains(query)
        }
    }

    private var filteredContainers: [DockerContainerItem] {
        guard !query.isEmpty else { return snap.containers }
        return snap.containers.filter { c in
            c.name.lowercased().contains(query)
                || c.image.lowercased().contains(query)
                || c.ports.lowercased().contains(query)
                || c.id.lowercased().contains(query)
        }
    }

    private var customImagePullKey: String {
        "\(session.sessionId)|__custom__"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    AgSegmentedPicker(
                        selection: $selectedTab,
                        options: [
                            (.ports, "端口 \(snap.ports.count)"),
                            (.processes, "进程 \(snap.processes.count)"),
                            (.containers, "容器 \(snap.containers.count)"),
                            (.setip, "区域限制"),
                            (.proxy, "代理加速")
                        ]
                    )

                    if selectedTab != .setip && selectedTab != .proxy {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 13))
                                .foregroundColor(AgPalette.textMuted)
                            TextField("搜索", text: $searchText)
                                .font(.system(size: 13.5))
                                .foregroundColor(AgPalette.textPrimary)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                            if !searchText.isEmpty {
                                Button {
                                    searchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 13.5))
                                        .foregroundColor(AgPalette.textMuted)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(AgPalette.bg))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(AgPalette.border, lineWidth: 1))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(AgPalette.surface)

                if selectedTab != .setip && selectedTab != .proxy, let err = ops.lastErrorBySession[session.sessionId], !err.isEmpty {
                    AgBanner(text: err, color: AgPalette.red)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }

                Divider().overlay(AgPalette.border)

                tabContent
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("运维")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                        .foregroundColor(AgPalette.textSecondary)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task {
                            if selectedTab == .setip {
                                await ops.loadSetipState(sessionId: session.sessionId, serverId: session.serverId)
                            } else if selectedTab == .proxy {
                                _ = try? await app.terminal.sessionProxyGetStatus(sessionId: session.sessionId)
                            } else {
                                await ops.inspect(sessionId: session.sessionId, section: "all")
                            }
                        }
                    } label: {
                        if isLoading {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                                .scaleEffect(0.8)
                        } else {
                            Text("刷新")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundColor(AgPalette.cyan)
                        }
                    }
                    .disabled(isLoading)
                }
            }
            .task(id: session.sessionId) {
                await ops.inspect(sessionId: session.sessionId, section: "all")
            }
            .alert(
                "结束进程",
                isPresented: Binding(
                    get: { killingProcess != nil },
                    set: { if !$0 { killingProcess = nil } }
                ),
                presenting: killingProcess
            ) { proc in
                Button("取消", role: .cancel) { killingProcess = nil }
                Button("结束", role: .destructive) {
                    let pid = proc.pid
                    killingProcess = nil
                    Task { await ops.killProcess(sessionId: session.sessionId, pid: pid, force: false) }
                }
                Button("强制结束", role: .destructive) {
                    let pid = proc.pid
                    killingProcess = nil
                    Task { await ops.killProcess(sessionId: session.sessionId, pid: pid, force: true) }
                }
            } message: { proc in
                Text("确定结束 PID \(proc.pid)？")
            }
            .sheet(item: $logsItem) { item in
                DockerLogsSheet(title: item.title, text: item.text) {
                    UIPasteboard.general.string = item.text
                    toast.show("已复制")
                }
                .injectStores(app)
            }
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .ports:
            if isLoading && snap.ports.isEmpty {
                loadingPlaceholder
            } else if filteredPorts.isEmpty {
                AgEmptyState(icon: "network", title: snap.ports.isEmpty ? "暂无端口" : "无匹配项")
            } else {
                scrollCards(items: filteredPorts, row: portRow)
            }
        case .processes:
            if isLoading && snap.processes.isEmpty {
                loadingPlaceholder
            } else if filteredProcesses.isEmpty {
                AgEmptyState(icon: "cpu", title: snap.processes.isEmpty ? "暂无进程" : "无匹配项")
            } else {
                scrollCards(items: filteredProcesses, row: processRow)
            }
        case .containers:
            containersTabContent
        case .setip:
            OpsSetipTabView(session: session)
        case .proxy:
            OpsProxyTabView(session: session, onDismissSheet: { dismiss() })
        }
    }

    private var containersTabContent: some View {
        ScrollView {
            LazyVStack(spacing: 9) {
                proxyPullBarCard

                if let prog = ops.proxyPullProgressBySession[session.sessionId], !prog.done {
                    HStack(spacing: 8) {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                            .scaleEffect(0.75)
                        Text(prog.message.isEmpty ? "拉取镜像 \(prog.percent)%" : prog.message)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(AgPalette.cyan)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(AgPalette.card)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(AgPalette.cyan.opacity(0.35), lineWidth: 1)
                    )
                }

                if isLoading && snap.containers.isEmpty {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                        .padding(.top, 36)
                } else if filteredContainers.isEmpty {
                    AgEmptyState(
                        icon: "shippingbox",
                        title: snap.containers.isEmpty ? (snap.dockerAvailable ? "暂无容器" : "未检测到容器") : "无匹配项"
                    )
                } else {
                    ForEach(filteredContainers) { item in
                        containerRow(item)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .refreshable {
            await ops.inspect(sessionId: session.sessionId, section: "all")
        }
    }

    private var proxyPullBarCard: some View {
        let isPullingCustom = ops.proxyPullingKeys.contains(customImagePullKey)
        return AgCard(padding: 10) {
            HStack(spacing: 8) {
                AgTextField(
                    label: "",
                    placeholder: "镜像名称",
                    text: $proxyPullImageDraft,
                    monospaced: true,
                    keyboard: .asciiCapable
                )

                AgSecondaryButton(
                    title: "代理拉取",
                    tint: AgPalette.cyan,
                    isLoading: isPullingCustom
                ) {
                    let targetImage = proxyPullImageDraft
                    Task {
                        if await ops.proxyPullImage(sessionId: session.sessionId, image: targetImage, key: customImagePullKey) {
                            proxyPullImageDraft = ""
                        }
                    }
                }
                .frame(width: 96)
            }
        }
    }

    private var loadingPlaceholder: some View {
        VStack {
            Spacer()
            ProgressView().progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
            Spacer()
        }
    }

    private func scrollCards<Item: Identifiable, Row: View>(
        items: [Item],
        @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View {
        ScrollView {
            LazyVStack(spacing: 9) {
                ForEach(items) { row($0) }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .refreshable {
            await ops.inspect(sessionId: session.sessionId, section: "all")
        }
    }

    private func portRow(_ item: ListeningPortItem) -> some View {
        AgCard(padding: 12) {
            HStack(spacing: 10) {
                AgBadge(text: item.proto.uppercased(), color: AgPalette.cyan)
                Text("\(item.localAddr.isEmpty ? "0.0.0.0" : item.localAddr):\(item.port)")
                    .font(AgFont.mono(13.5, weight: .semibold))
                    .foregroundColor(AgPalette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !item.process.isEmpty || item.pid > 0 {
                    Text(item.process.isEmpty ? "PID \(item.pid)" : (item.pid > 0 ? "\(item.process) (\(item.pid))" : item.process))
                        .font(AgFont.mono(11.5))
                        .foregroundColor(AgPalette.textMuted)
                        .lineLimit(1)
                }
            }
        }
    }

    private func processRow(_ proc: ProcessItem) -> some View {
        AgCard(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    AgBadge(text: "PID \(proc.pid)", color: AgPalette.indigoLight)
                    if !proc.user.isEmpty {
                        Text(proc.user)
                            .font(AgFont.mono(11.5))
                            .foregroundColor(AgPalette.textSecondary)
                    }
                    AgBadge(text: String(format: "CPU %.1f%%", proc.cpuPercent), color: AgPalette.cyan)
                    AgBadge(text: String(format: "MEM %.1f%%", proc.memPercent), color: AgPalette.violet)
                    Spacer(minLength: 4)
                    if proc.pid > 1 {
                        HStack(spacing: 10) {
                            Button("结束") {
                                killingProcess = proc
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(AgPalette.amber)

                            Button("强制结束") {
                                Task { await ops.killProcess(sessionId: session.sessionId, pid: proc.pid, force: true) }
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(AgPalette.red)
                        }
                    }
                }
                Text(proc.command)
                    .font(AgFont.mono(12))
                    .foregroundColor(AgPalette.textPrimary)
                    .lineLimit(2)
            }
        }
    }

    private func containerRow(_ item: DockerContainerItem) -> some View {
        let pullKey = "\(session.sessionId)|\(item.id)"
        let proxyPulling = ops.proxyPullingKeys.contains(pullKey)
        let busy = ops.busyContainerIds.contains(item.id) || proxyPulling
        let running = item.isRunning
        return AgCard(padding: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(item.name.isEmpty ? item.id : item.name)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                        .lineLimit(1)
                    AgBadge(
                        text: running ? "运行中" : "已停止",
                        color: running ? AgPalette.green : AgPalette.textMuted
                    )
                    Spacer(minLength: 4)
                    if busy {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                            .scaleEffect(0.75)
                    }
                }

                if !item.image.isEmpty {
                    Text(item.image)
                        .font(AgFont.mono(12))
                        .foregroundColor(AgPalette.textSecondary)
                        .lineLimit(1)
                }
                if !item.ports.isEmpty {
                    Text(item.ports)
                        .font(AgFont.mono(11.5))
                        .foregroundColor(AgPalette.textMuted)
                        .lineLimit(1)
                }

                HStack(spacing: 12) {
                    Button {
                        openLogs(item)
                    } label: {
                        Text(loadingLogsId == item.id ? "加载中" : "日志")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(AgPalette.cyan)
                    }
                    .buttonStyle(.plain)
                    .disabled(loadingLogsId == item.id)

                    Button {
                        Task { await ops.dockerAction(sessionId: session.sessionId, containerId: item.id, action: "restart") }
                    } label: {
                        Text("重启")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(AgPalette.amber)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)

                    Button {
                        let act = running ? "stop" : "start"
                        Task { await ops.dockerAction(sessionId: session.sessionId, containerId: item.id, action: act) }
                    } label: {
                        Text(running ? "停止" : "启动")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(running ? AgPalette.red : AgPalette.green)
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)

                    if !item.image.isEmpty {
                        Button {
                            Task {
                                await ops.proxyPullImage(
                                    sessionId: session.sessionId,
                                    image: item.image,
                                    key: pullKey
                                )
                            }
                        } label: {
                            Text("代理更新")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(AgPalette.indigoLight)
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                    }

                    Spacer()
                }
                .padding(.top, 2)
            }
        }
    }

    private func openLogs(_ item: DockerContainerItem) {
        loadingLogsId = item.id
        Task {
            let logs = await ops.fetchDockerLogs(sessionId: session.sessionId, containerId: item.id, tail: 120)
            loadingLogsId = nil
            if let logs {
                logsItem = ContainerLogsItem(
                    title: item.name.isEmpty ? item.id : item.name,
                    text: logs.isEmpty ? "无日志" : logs
                )
            }
        }
    }
}

private struct DockerLogsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let text: String
    let onCopy: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(AgFont.mono(12))
                    .foregroundColor(AgPalette.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("日志 · \(title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                        .foregroundColor(AgPalette.textSecondary)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("复制", action: onCopy)
                        .foregroundColor(AgPalette.cyan)
                }
            }
        }
    }
}
