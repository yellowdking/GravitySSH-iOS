import SwiftUI
import UIKit

private struct TunnelEditorContext: Identifiable {
    let id = UUID()
    let rule: TunnelRule
    let isNew: Bool
}

struct TunnelsView: View {
    @EnvironmentObject private var app: AppCoordinator
    @EnvironmentObject private var tunnelsStore: TunnelsStore
    @EnvironmentObject private var hosts: HostsStore
    @EnvironmentObject private var toast: ToastCenter
    @Environment(\.dismiss) private var dismiss

    var initialServerId: String? = nil
    var presentedAsSheet: Bool = false

    @State private var selectedServerId: String = ""
    @State private var editorContext: TunnelEditorContext?
    @State private var deletingTunnel: TunnelView?

    private var visibleTunnels: [TunnelView] {
        guard !selectedServerId.isEmpty else { return tunnelsStore.tunnels }
        return tunnelsStore.tunnels.filter { $0.serverId == selectedServerId }
    }

    var body: some View {
        Group {
            if presentedAsSheet {
                NavigationStack {
                    mainContent
                        .toolbar {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button("关闭") { dismiss() }
                                    .foregroundColor(AgPalette.textSecondary)
                            }
                        }
                }
            } else {
                mainContent
            }
        }
        .onAppear {
            if let initialServerId, !initialServerId.isEmpty, selectedServerId.isEmpty {
                selectedServerId = initialServerId
            }
        }
        .task {
            await tunnelsStore.refresh()
        }
        .sheet(item: $editorContext) { ctx in
            TunnelEditorSheet(initial: ctx.rule, isNew: ctx.isNew)
                .injectStores(app)
        }
        .alert(
            "删除隧道",
            isPresented: Binding(
                get: { deletingTunnel != nil },
                set: { if !$0 { deletingTunnel = nil } }
            ),
            presenting: deletingTunnel
        ) { target in
            Button("取消", role: .cancel) { deletingTunnel = nil }
            Button("删除", role: .destructive) {
                let tid = target.id
                deletingTunnel = nil
                Task { await tunnelsStore.deleteTunnel(tid) }
            }
        } message: { target in
            let title = target.name.isEmpty ? target.endpointSummary : target.name
            Text("确定删除「\(title)」？")
        }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            if hosts.servers.count > 1 {
                serverFilterBar
            }

            if visibleTunnels.isEmpty {
                AgEmptyState(
                    icon: "point.3.connected.trianglepath.dotted",
                    title: "暂无隧道",
                    actionTitle: hosts.servers.isEmpty ? nil : "新建",
                    action: hosts.servers.isEmpty ? nil : { openCreate() }
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(visibleTunnels) { item in
                            tunnelCard(item)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
                .refreshable {
                    await tunnelsStore.refresh()
                }
            }
        }
        .background(AgPalette.bg.ignoresSafeArea())
        .navigationTitle("隧道")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("新建") { openCreate() }
                    .fontWeight(.semibold)
                    .foregroundColor(AgPalette.cyan)
                    .disabled(hosts.servers.isEmpty)
            }
        }
    }

    private var serverFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                AgChip(title: "全部", selected: selectedServerId.isEmpty) {
                    selectedServerId = ""
                }
                ForEach(hosts.servers) { srv in
                    AgChip(
                        title: srv.name.isEmpty ? srv.host : srv.name,
                        selected: selectedServerId == srv.id
                    ) {
                        selectedServerId = srv.id
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(AgPalette.surface)
    }

    private func tunnelCard(_ item: TunnelView) -> some View {
        let isBusy = tunnelsStore.busyTunnelIds.contains(item.id)
        let statusColor: Color = {
            switch item.status.lowercased() {
            case "running": return AgPalette.green
            case "error": return AgPalette.red
            default: return AgPalette.textMuted
            }
        }()

        return AgCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(item.name.isEmpty ? item.endpointSummary : item.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                        .lineLimit(1)

                    AgBadge(text: item.modeLabel, color: AgPalette.indigoLight)
                    AgBadge(text: item.statusLabel, color: statusColor)

                    Spacer(minLength: 4)

                    Button {
                        if item.isRunning {
                            Task { await tunnelsStore.stopTunnel(item.id) }
                        } else {
                            Task { await tunnelsStore.startTunnel(item.id) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isBusy {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                    .scaleEffect(0.72)
                            } else {
                                Image(systemName: item.isRunning ? "stop.fill" : "play.fill")
                                    .font(.system(size: 11, weight: .bold))
                            }
                            Text(item.isRunning ? "停止" : "启动")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(item.isRunning ? AgPalette.red.opacity(0.85) : AgPalette.indigo)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }

                HStack(spacing: 8) {
                    Text(item.endpointSummary)
                        .font(AgFont.mono(12.5))
                        .foregroundColor(AgPalette.textSecondary)
                        .lineLimit(1)

                    let copyAddr = item.listenAddr.isEmpty
                        ? (item.listenPort > 0 ? "\(item.bindHost.isEmpty ? "127.0.0.1" : item.bindHost):\(item.listenPort)" : "")
                        : item.listenAddr
                    if !copyAddr.isEmpty {
                        Button {
                            UIPasteboard.general.string = copyAddr
                            toast.show("已复制")
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 12))
                                .foregroundColor(AgPalette.cyan)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !item.serverName.isEmpty {
                    Text(item.serverName)
                        .font(.system(size: 12))
                        .foregroundColor(AgPalette.textMuted)
                        .lineLimit(1)
                }

                if item.status.lowercased() == "error", !item.lastError.isEmpty {
                    Text(item.lastError)
                        .font(.system(size: 12))
                        .foregroundColor(AgPalette.red)
                        .lineLimit(2)
                }

                Divider().overlay(AgPalette.border)

                HStack(spacing: 10) {
                    Toggle(
                        isOn: Binding(
                            get: { item.autoStart },
                            set: { _ in Task { await tunnelsStore.toggleAutoStart(item) } }
                        )
                    ) {
                        Text("自动开启")
                            .font(.system(size: 13))
                            .foregroundColor(AgPalette.textSecondary)
                    }
                    .tint(AgPalette.indigo)
                    .fixedSize()

                    Spacer()

                    Button {
                        editorContext = TunnelEditorContext(rule: item.toRule(), isNew: false)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 13.5))
                            .foregroundColor(AgPalette.cyan)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)

                    Button {
                        deletingTunnel = item
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13.5))
                            .foregroundColor(AgPalette.red)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func openCreate() {
        let defaultSrv = !selectedServerId.isEmpty
            ? selectedServerId
            : (initialServerId ?? hosts.servers.first?.id ?? "")
        editorContext = TunnelEditorContext(
            rule: TunnelRule(serverId: defaultSrv, mode: "local", bindHost: "127.0.0.1", listenPort: 8080, targetHost: "127.0.0.1", targetPort: 80),
            isNew: true
        )
    }
}
