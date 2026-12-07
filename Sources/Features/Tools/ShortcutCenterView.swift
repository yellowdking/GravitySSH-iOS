import SwiftUI

private enum ShortcutCenterTab: Int, Hashable {
    case shortcuts = 0, templates = 1, history = 2
}

struct PendingRunRequest: Identifiable {
    let id = UUID()
    let title: String
    let command: String
    let safetyNote: String
    let requiresSSHPort: Bool
}

struct ShortcutCenterView: View {
    @EnvironmentObject private var app: AppCoordinator
    @EnvironmentObject private var tools: ToolsStore
    @EnvironmentObject private var terminal: TerminalStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toast: ToastCenter
    @State private var selectedTab: ShortcutCenterTab = .shortcuts
    @State private var searchText = ""
    @State private var showTunnelsSheet = false
    @State private var showBatchSheet = false

    @State private var editingShortcut: CommandShortcut?
    @State private var showShortcutEditor = false
    @State private var editingTemplate: BuiltinTemplate?
    @State private var showTemplateEditor = false

    @State private var deletingShortcut: CommandShortcut?
    @State private var deletingTemplate: BuiltinTemplate?
    @State private var confirmClearHistory = false
    @State private var pendingRun: PendingRunRequest?

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredShortcuts: [CommandShortcut] {
        tools.shortcuts
            .filter { query.isEmpty || $0.name.lowercased().contains(query) || $0.command.lowercased().contains(query) || $0.category.lowercased().contains(query) }
            .sorted { $0.pinned != $1.pinned ? ($0.pinned && !$1.pinned) : ($0.name < $1.name) }
    }

    private var filteredTemplates: [BuiltinTemplate] {
        tools.templates.filter {
            query.isEmpty || $0.name.lowercased().contains(query) || $0.command.lowercased().contains(query)
                || $0.category.lowercased().contains(query) || $0.description.lowercased().contains(query)
        }
    }

    private var filteredHistory: [CommandRecord] {
        Array(tools.history.filter { query.isEmpty || $0.command.lowercased().contains(query) || $0.serverName.lowercased().contains(query) }.prefix(200))
    }

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 10) {
                AgSegmentedPicker(
                    selection: $selectedTab,
                    options: [(.shortcuts, "快捷命令"), (.templates, "预设模板"), (.history, "历史记录")]
                )
                AgTextField(label: "", placeholder: "搜索名称、命令或分类", text: $searchText)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            tabContent
        }
        .background(AgPalette.bg.ignoresSafeArea())
        .navigationTitle("快捷")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button("隧道") { showTunnelsSheet = true }
                    .foregroundColor(AgPalette.cyan)
                Button("批量") { showBatchSheet = true }
                    .foregroundColor(AgPalette.indigoLight)

                switch selectedTab {
                case .shortcuts:
                    Button("新建") {
                        editingShortcut = CommandShortcut()
                        showShortcutEditor = true
                    }
                    .foregroundColor(AgPalette.cyan)
                case .templates:
                    Button("加载预设") { Task { await tools.loadPresets() } }
                        .foregroundColor(AgPalette.cyan)
                    Button("新建") {
                        editingTemplate = BuiltinTemplate()
                        showTemplateEditor = true
                    }
                    .fontWeight(.semibold)
                    .foregroundColor(AgPalette.cyan)
                case .history:
                    if !tools.history.isEmpty {
                        Button("清空") { confirmClearHistory = true }
                            .foregroundColor(AgPalette.red)
                    }
                }
            }
        }
        .task { await tools.refreshHistory() }
        .sheet(isPresented: $showTunnelsSheet) {
            TunnelsView(presentedAsSheet: true)
                .injectStores(app)
        }
        .sheet(isPresented: $showBatchSheet) {
            BatchExecSheet()
                .injectStores(app)
        }
        .sheet(isPresented: $showShortcutEditor) {
            ShortcutEditorSheet(initial: editingShortcut ?? CommandShortcut()) { await tools.saveShortcut($0) }
        }
        .sheet(isPresented: $showTemplateEditor) {
            TemplateEditorSheet(initial: editingTemplate ?? BuiltinTemplate()) { await tools.saveTemplate($0) }
        }
        .sheet(item: $pendingRun) { req in
            CommandRunConfirmSheet(request: req) { runRawCommand($0) }
                .injectStores(app)
                .presentationDetents([.medium, .large])
        }
        .alert(
            "删除快捷命令",
            isPresented: Binding(get: { deletingShortcut != nil }, set: { if !$0 { deletingShortcut = nil } }),
            presenting: deletingShortcut
        ) { target in
            Button("取消", role: .cancel) { deletingShortcut = nil }
            Button("删除", role: .destructive) {
                let scId = target.id
                deletingShortcut = nil
                Task { await tools.deleteShortcut(scId) }
            }
        } message: { target in
            Text("确定删除「\(target.name)」？")
        }
        .alert(
            "删除预设模板",
            isPresented: Binding(get: { deletingTemplate != nil }, set: { if !$0 { deletingTemplate = nil } }),
            presenting: deletingTemplate
        ) { target in
            Button("取消", role: .cancel) { deletingTemplate = nil }
            Button("删除", role: .destructive) {
                let tplId = target.id
                deletingTemplate = nil
                Task { await tools.deleteTemplate(tplId) }
            }
        } message: { target in
            Text("确定删除「\(target.name)」？")
        }
        .alert("清空历史记录", isPresented: $confirmClearHistory) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { Task { await tools.clearHistory() } }
        } message: {
            Text("确定清空全部历史记录？")
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .shortcuts:
            if filteredShortcuts.isEmpty {
                AgEmptyState(
                    icon: "bolt",
                    title: tools.shortcuts.isEmpty ? "暂无快捷命令" : "无匹配项",
                    actionTitle: tools.shortcuts.isEmpty ? "新建" : nil,
                    action: tools.shortcuts.isEmpty ? { editingShortcut = CommandShortcut(); showShortcutEditor = true } : nil
                )
            } else {
                listScroll(items: filteredShortcuts, row: shortcutRow)
            }
        case .templates:
            if filteredTemplates.isEmpty {
                AgEmptyState(
                    icon: "terminal",
                    title: tools.templates.isEmpty ? "暂无预设模板" : "无匹配项",
                    actionTitle: tools.templates.isEmpty ? "加载预设" : nil,
                    action: tools.templates.isEmpty ? { Task { await tools.loadPresets() } } : nil
                )
            } else {
                listScroll(items: filteredTemplates, row: templateRow)
            }
        case .history:
            if filteredHistory.isEmpty {
                AgEmptyState(icon: "clock.arrow.circlepath", title: tools.history.isEmpty ? "暂无历史记录" : "无匹配项")
            } else {
                listScroll(items: filteredHistory, row: historyRow)
            }
        }
    }

    private func listScroll<Item: Identifiable, RowView: View>(items: [Item], @ViewBuilder row: @escaping (Item) -> RowView) -> some View {
        ScrollView {
            LazyVStack(spacing: 9) {
                ForEach(items) { row($0) }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 24)
        }
    }

    private func iconAction(_ systemName: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13.5))
                .foregroundColor(tint)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
    }

    private func shortcutRow(_ sc: CommandShortcut) -> some View {
        AgCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(sc.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                        .lineLimit(1)
                    if !sc.category.isEmpty {
                        AgBadge(text: sc.category, color: AgPalette.cyan)
                    }
                    Spacer()
                    iconAction(sc.pinned ? "pin.fill" : "pin", tint: sc.pinned ? AgPalette.amber : AgPalette.textMuted) {
                        var updated = sc
                        updated.pinned.toggle()
                        Task { _ = await tools.saveShortcut(updated) }
                    }
                    iconAction("play.fill", tint: AgPalette.green) {
                        guard let active = terminal.activeSession, active.isConnected else {
                            toast.show("请先连接主机", isError: true)
                            return
                        }
                        Task {
                            await tools.runShortcut(sc, sessionId: active.sessionId, execute: sc.autoExecute)
                            router.selectedTab = .terminal
                        }
                    }
                    iconAction("pencil", tint: AgPalette.cyan) {
                        editingShortcut = sc
                        showShortcutEditor = true
                    }
                    iconAction("trash", tint: AgPalette.red) { deletingShortcut = sc }
                }
                Text(sc.command)
                    .font(AgFont.mono(12))
                    .foregroundColor(AgPalette.textSecondary)
                    .lineLimit(2)
            }
        }
    }

    private func templateRow(_ tpl: BuiltinTemplate) -> some View {
        AgCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(tpl.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                        .lineLimit(1)
                    if !tpl.category.isEmpty {
                        AgBadge(text: tpl.category, color: AgPalette.indigoLight)
                    }
                    Spacer()
                    iconAction("play.fill", tint: AgPalette.green) {
                        guard terminal.activeSession?.isConnected == true else {
                            toast.show("请先连接主机", isError: true)
                            return
                        }
                        pendingRun = PendingRunRequest(
                            title: tpl.name,
                            command: tpl.command,
                            safetyNote: tpl.safetyNote,
                            requiresSSHPort: tpl.command.contains("{{SSH_PORT}}")
                        )
                    }
                    iconAction("pencil", tint: AgPalette.cyan) {
                        editingTemplate = tpl
                        showTemplateEditor = true
                    }
                    iconAction("trash", tint: AgPalette.red) { deletingTemplate = tpl }
                }
                if !tpl.description.isEmpty {
                    Text(tpl.description)
                        .font(.system(size: 12.5))
                        .foregroundColor(AgPalette.textMuted)
                        .lineLimit(2)
                }
                Text(tpl.command)
                    .font(AgFont.mono(12))
                    .foregroundColor(AgPalette.textSecondary)
                    .lineLimit(2)
            }
        }
    }

    private func historyRow(_ rec: CommandRecord) -> some View {
        AgCard {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(rec.command)
                        .font(AgFont.mono(12.5, weight: .medium))
                        .foregroundColor(AgPalette.textPrimary)
                        .lineLimit(2)
                    if !rec.serverName.isEmpty {
                        Text(rec.serverName)
                            .font(.system(size: 11.5))
                            .foregroundColor(AgPalette.textMuted)
                    }
                }
                Spacer()
                iconAction("star", tint: AgPalette.amber) {
                    editingShortcut = CommandShortcut(name: String(rec.command.prefix(24)), command: rec.command, autoExecute: true)
                    showShortcutEditor = true
                }
                iconAction("play.fill", tint: AgPalette.green) {
                    guard terminal.activeSession?.isConnected == true else {
                        toast.show("请先连接主机", isError: true)
                        return
                    }
                    pendingRun = PendingRunRequest(title: "执行命令", command: rec.command, safetyNote: "", requiresSSHPort: false)
                }
                iconAction("trash", tint: AgPalette.red) {
                    Task { await tools.deleteHistory(rec.id) }
                }
            }
        }
    }

    private func runRawCommand(_ command: String) {
        guard let active = terminal.activeSession, active.isConnected else {
            toast.show("请先连接主机", isError: true)
            return
        }
        Task {
            await tools.runAdHocCommand(command, sessionId: active.sessionId, execute: true)
        }
        router.selectedTab = .terminal
    }
}
