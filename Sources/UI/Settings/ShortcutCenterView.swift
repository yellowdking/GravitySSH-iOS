import SwiftUI

private enum ShortcutCenterTab: Int, Hashable {
    case shortcuts = 0, templates = 1, history = 2
}

private struct PendingRunRequest: Identifiable {
    let id = UUID()
    let title: String
    let command: String
    let safetyNote: String
    let requiresSSHPort: Bool
}

struct ShortcutCenterView: View {
    @ObservedObject var vm: AppViewModel
    @State private var selectedTab: ShortcutCenterTab = .shortcuts
    @State private var searchText = ""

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
        vm.shortcuts
            .filter { query.isEmpty || $0.name.lowercased().contains(query) || $0.command.lowercased().contains(query) || $0.category.lowercased().contains(query) }
            .sorted { $0.pinned != $1.pinned ? ($0.pinned && !$1.pinned) : ($0.name < $1.name) }
    }

    private var filteredTemplates: [BuiltinTemplate] {
        vm.templates.filter {
            query.isEmpty || $0.name.lowercased().contains(query) || $0.command.lowercased().contains(query)
                || $0.category.lowercased().contains(query) || $0.description.lowercased().contains(query)
        }
    }

    private var filteredHistory: [CommandRecord] {
        Array(vm.history.filter { query.isEmpty || $0.command.lowercased().contains(query) || $0.serverName.lowercased().contains(query) }.prefix(200))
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
        .navigationTitle("快捷中心")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                switch selectedTab {
                case .shortcuts:
                    Button("新建") {
                        editingShortcut = CommandShortcut()
                        showShortcutEditor = true
                    }
                    .foregroundColor(AgPalette.cyan)
                case .templates:
                    Button("加载预设") { Task { await vm.loadPresets() } }
                        .foregroundColor(AgPalette.cyan)
                    Button("新建") {
                        editingTemplate = BuiltinTemplate()
                        showTemplateEditor = true
                    }
                    .fontWeight(.semibold)
                    .foregroundColor(AgPalette.cyan)
                case .history:
                    if !vm.history.isEmpty {
                        Button("清空") { confirmClearHistory = true }
                            .foregroundColor(AgPalette.red)
                    }
                }
            }
        }
        .task { await vm.refreshHistory() }
        .sheet(isPresented: $showShortcutEditor) {
            ShortcutEditorSheet(initial: editingShortcut ?? CommandShortcut()) { await vm.saveShortcut($0) }
        }
        .sheet(isPresented: $showTemplateEditor) {
            TemplateEditorSheet(initial: editingTemplate ?? BuiltinTemplate()) { await vm.saveTemplate($0) }
        }
        .sheet(item: $pendingRun) { req in
            CommandRunConfirmSheet(request: req) { runRawCommand($0) }
                .presentationDetents([.medium])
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
                Task { await vm.deleteShortcut(scId) }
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
                Task { await vm.deleteTemplate(tplId) }
            }
        } message: { target in
            Text("确定删除「\(target.name)」？")
        }
        .alert("清空历史记录", isPresented: $confirmClearHistory) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { Task { await vm.clearHistory() } }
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
                    title: vm.shortcuts.isEmpty ? "暂无快捷命令" : "无匹配项",
                    actionTitle: vm.shortcuts.isEmpty ? "新建" : nil,
                    action: vm.shortcuts.isEmpty ? { editingShortcut = CommandShortcut(); showShortcutEditor = true } : nil
                )
            } else {
                listScroll(items: filteredShortcuts, row: shortcutRow)
            }
        case .templates:
            if filteredTemplates.isEmpty {
                AgEmptyState(
                    icon: "terminal",
                    title: vm.templates.isEmpty ? "暂无预设模板" : "无匹配项",
                    actionTitle: vm.templates.isEmpty ? "加载预设" : nil,
                    action: vm.templates.isEmpty ? { Task { await vm.loadPresets() } } : nil
                )
            } else {
                listScroll(items: filteredTemplates, row: templateRow)
            }
        case .history:
            if filteredHistory.isEmpty {
                AgEmptyState(icon: "clock.arrow.circlepath", title: vm.history.isEmpty ? "暂无历史记录" : "无匹配项")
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
                        Task { _ = await vm.saveShortcut(updated) }
                    }
                    iconAction("play.fill", tint: AgPalette.green) {
                        guard let sid = vm.activeSessionId else {
                            vm.showToast("请先连接主机", isError: true)
                            return
                        }
                        Task {
                            await vm.runShortcut(sc, sessionId: sid, execute: sc.autoExecute)
                            vm.selectedTab = .terminal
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
                        guard vm.activeSessionId != nil else {
                            vm.showToast("请先连接主机", isError: true)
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
                    guard vm.activeSessionId != nil else {
                        vm.showToast("请先连接主机", isError: true)
                        return
                    }
                    pendingRun = PendingRunRequest(title: "执行命令", command: rec.command, safetyNote: "", requiresSSHPort: false)
                }
                iconAction("trash", tint: AgPalette.red) {
                    Task { await vm.deleteHistory(rec.id) }
                }
            }
        }
    }

    private func runRawCommand(_ command: String) {
        guard let sid = vm.activeSessionId else {
            vm.showToast("请先连接主机", isError: true)
            return
        }
        vm.sendTerminalString(sessionId: sid, text: command.hasSuffix("\n") ? command : command + "\n")
        vm.selectedTab = .terminal
    }
}

private struct ShortcutEditorSheet: View {
    let initial: CommandShortcut
    let onSave: (CommandShortcut) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var category: String
    @State private var command: String
    @State private var description: String
    @State private var autoExecute: Bool
    @State private var isSaving = false

    init(initial: CommandShortcut, onSave: @escaping (CommandShortcut) async -> Bool) {
        self.initial = initial
        self.onSave = onSave
        _name = State(initialValue: initial.name)
        _category = State(initialValue: initial.category)
        _command = State(initialValue: initial.command)
        _description = State(initialValue: initial.description)
        _autoExecute = State(initialValue: initial.autoExecute)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    AgTextField(label: "名称", placeholder: "输入名称", text: $name)
                    AgTextField(label: "分类", placeholder: "可选", text: $category)
                    AgTextField(label: "命令", placeholder: "输入命令", text: $command, monospaced: true)
                    AgTextField(label: "备注", placeholder: "可选", text: $description)
                    AgSwitchRow(title: "自动回车执行", isOn: $autoExecute)
                    AgPrimaryButton(title: "保存", isLoading: isSaving) {
                        isSaving = true
                        var draft = initial
                        draft.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.category = category.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.command = command
                        draft.description = description.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.autoExecute = autoExecute
                        Task {
                            let ok = await onSave(draft)
                            isSaving = false
                            if ok { dismiss() }
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(16)
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(initial.id.isEmpty ? "新建快捷命令" : "编辑快捷命令")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

private struct TemplateEditorSheet: View {
    let initial: BuiltinTemplate
    let onSave: (BuiltinTemplate) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var category: String
    @State private var description: String
    @State private var safetyNote: String
    @State private var command: String
    @State private var isSaving = false

    init(initial: BuiltinTemplate, onSave: @escaping (BuiltinTemplate) async -> Bool) {
        self.initial = initial
        self.onSave = onSave
        _name = State(initialValue: initial.name)
        _category = State(initialValue: initial.category)
        _description = State(initialValue: initial.description)
        _safetyNote = State(initialValue: initial.safetyNote)
        _command = State(initialValue: initial.command)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    AgTextField(label: "名称", placeholder: "输入名称", text: $name)
                    AgTextField(label: "分类", placeholder: "可选", text: $category)
                    AgTextField(label: "说明", placeholder: "可选", text: $description)
                    AgTextField(label: "风险提示", placeholder: "可选", text: $safetyNote)
                    AgTextField(label: "命令", placeholder: "输入脚本命令", text: $command, monospaced: true)
                    AgPrimaryButton(title: "保存", isLoading: isSaving) {
                        isSaving = true
                        var draft = initial
                        draft.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.category = category.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.description = description.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.safetyNote = safetyNote.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.command = command
                        Task {
                            let ok = await onSave(draft)
                            isSaving = false
                            if ok { dismiss() }
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(16)
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(initial.id.isEmpty ? "新建预设模板" : "编辑预设模板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

private struct CommandRunConfirmSheet: View {
    let request: PendingRunRequest
    let onConfirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sshPort = "22"

    private var validPort: Int? {
        guard let p = Int(sshPort.trimmingCharacters(in: .whitespaces)), (1...65535).contains(p) else { return nil }
        return p
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if !request.safetyNote.isEmpty {
                    AgBanner(text: request.safetyNote, color: AgPalette.amber)
                }
                if request.requiresSSHPort {
                    AgTextField(label: "SSH 端口", placeholder: "22", text: $sshPort, monospaced: true, keyboard: .numberPad)
                }
                Text(request.command)
                    .font(AgFont.mono(12))
                    .foregroundColor(AgPalette.textPrimary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AgPalette.surface))
                Spacer(minLength: 0)
                AgPrimaryButton(title: "执行") {
                    let resolved = request.requiresSSHPort
                        ? request.command.replacingOccurrences(of: "{{SSH_PORT}}", with: "\(validPort ?? 22)")
                        : request.command
                    dismiss()
                    onConfirm(resolved)
                }
                .disabled(request.requiresSSHPort && validPort == nil)
            }
            .padding(16)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}
