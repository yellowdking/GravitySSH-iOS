import SwiftUI

private struct PendingDrawerCommand: Identifiable {
    let id = UUID()
    let title: String
    let command: String
    let safetyNote: String
    let requiresSshPort: Bool
}

struct TerminalQuickDrawerSheet: View {
    @EnvironmentObject private var tools: ToolsStore
    @EnvironmentObject private var terminal: TerminalStore
    let sessionId: String
    let initialTab: Int
    let onSendCommand: (String, Bool) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: Int
    @State private var filterText = ""
    @State private var pendingConfirm: PendingDrawerCommand?
    @State private var sshPortInput = "22"

    init(
        sessionId: String,
        initialTab: Int = 0,
        onSendCommand: @escaping (String, Bool) -> Void
    ) {
        self.sessionId = sessionId
        self.initialTab = initialTab
        self.onSendCommand = onSendCommand
        _selectedTab = State(initialValue: min(2, max(0, initialTab)))
    }

    private let tabOptions: [(Int, String)] = [
        (0, "快捷命令"),
        (1, "预设模板"),
        (2, "历史记录")
    ]

    private var sortedShortcuts: [CommandShortcut] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = q.isEmpty ? tools.shortcuts : tools.shortcuts.filter {
            $0.name.lowercased().contains(q) || $0.command.lowercased().contains(q) || $0.category.lowercased().contains(q)
        }
        return list.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned && !b.pinned }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private var filteredTemplates: [BuiltinTemplate] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return tools.templates }
        return tools.templates.filter {
            $0.name.lowercased().contains(q) || $0.command.lowercased().contains(q) || $0.category.lowercased().contains(q)
        }
    }

    private var filteredHistory: [CommandRecord] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = q.isEmpty ? tools.history : tools.history.filter {
            $0.command.lowercased().contains(q) || $0.serverName.lowercased().contains(q)
        }
        return Array(list.prefix(80))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    AgSegmentedPicker(selection: $selectedTab, options: tabOptions)

                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13.5))
                            .foregroundColor(AgPalette.textMuted)
                        TextField("筛选关键字", text: $filterText)
                            .font(.system(size: 13.5))
                            .foregroundColor(AgPalette.textPrimary)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                        if !filterText.isEmpty {
                            Button { filterText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 13.5))
                                    .foregroundColor(AgPalette.textMuted)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 9).fill(AgPalette.bg))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(AgPalette.border, lineWidth: 1))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(AgPalette.surface)

                Divider()
                    .overlay(AgPalette.border)

                drawerList
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("快捷")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                        .foregroundColor(AgPalette.textSecondary)
                }
                if selectedTab == 1 {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("加载预设") {
                            Task { await tools.loadPresets() }
                        }
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(AgPalette.cyan)
                    }
                }
            }
            .sheet(item: $pendingConfirm) { pending in
                DrawerCommandConfirmSheet(
                    title: pending.title,
                    command: pending.command,
                    safetyNote: pending.safetyNote,
                    requiresSshPort: pending.requiresSshPort,
                    sshPortText: $sshPortInput
                ) { resolvedCmd in
                    pendingConfirm = nil
                    onSendCommand(resolvedCmd, true)
                    dismiss()
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var drawerList: some View {
        switch selectedTab {
        case 0:
            if sortedShortcuts.isEmpty {
                AgEmptyState(icon: "bolt.slash", title: "暂无快捷命令")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(sortedShortcuts) { sc in
                            DrawerItemCard(
                                title: sc.name,
                                subtitle: sc.command,
                                badge: sc.autoExecute ? "执行" : "填充",
                                pinned: sc.pinned,
                                monoTitle: false
                            ) {
                                Task {
                                    await tools.runShortcut(sc, sessionId: sessionId, execute: sc.autoExecute)
                                }
                                dismiss()
                            }
                        }
                    }
                    .padding(12)
                }
            }

        case 1:
            if filteredTemplates.isEmpty {
                AgEmptyState(
                    icon: "square.stack.3d.up",
                    title: "暂无预设模板",
                    actionTitle: tools.templates.isEmpty ? "加载预设" : nil,
                    action: tools.templates.isEmpty ? { Task { await tools.loadPresets() } } : nil
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredTemplates) { tpl in
                            DrawerItemCard(
                                title: tpl.name,
                                subtitle: tpl.description.isEmpty ? tpl.command : tpl.description,
                                badge: tpl.category.isEmpty ? "模板" : tpl.category,
                                pinned: false,
                                monoTitle: false
                            ) {
                                let needsPort = tpl.command.contains("{{SSH_PORT}}")
                                if let activePort = terminal.activeSession?.port, activePort > 0 {
                                    sshPortInput = String(activePort)
                                }
                                pendingConfirm = PendingDrawerCommand(
                                    title: tpl.name,
                                    command: tpl.command,
                                    safetyNote: tpl.safetyNote,
                                    requiresSshPort: needsPort
                                )
                            }
                        }
                    }
                    .padding(12)
                }
            }

        default:
            if filteredHistory.isEmpty {
                AgEmptyState(icon: "clock", title: "暂无历史记录")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredHistory) { rec in
                            DrawerItemCard(
                                title: rec.command,
                                subtitle: rec.serverName,
                                badge: "执行",
                                pinned: false,
                                monoTitle: true
                            ) {
                                pendingConfirm = PendingDrawerCommand(
                                    title: "执行历史命令",
                                    command: rec.command,
                                    safetyNote: "",
                                    requiresSshPort: false
                                )
                            }
                        }
                    }
                    .padding(12)
                }
            }
        }
    }
}

private struct DrawerItemCard: View {
    let title: String
    let subtitle: String
    let badge: String
    let pinned: Bool
    let monoTitle: Bool
    let action: () -> Void

    var body: some View {
        Button {
            AgHaptics.lightTap()
            action()
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 11))
                            .foregroundColor(AgPalette.amber)
                    }
                    Text(title)
                        .font(monoTitle ? AgFont.mono(13, weight: .medium) : .system(size: 14, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    AgBadge(text: badge, color: AgPalette.cyan)
                }

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(AgFont.mono(11.5))
                        .foregroundColor(AgPalette.textMuted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(AgPalette.card))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(AgPalette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private struct DrawerCommandConfirmSheet: View {
    let title: String
    let command: String
    let safetyNote: String
    let requiresSshPort: Bool
    @Binding var sshPortText: String
    let onConfirm: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    private var resolvedCommand: String {
        guard requiresSshPort else { return command }
        let p = Int(sshPortText.trimmingCharacters(in: .whitespaces)) ?? 22
        return command.replacingOccurrences(of: "{{SSH_PORT}}", with: String(p))
    }

    private var validPort: Bool {
        guard requiresSshPort else { return true }
        guard let p = Int(sshPortText.trimmingCharacters(in: .whitespaces)) else { return false }
        return (1...65535).contains(p)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !safetyNote.isEmpty {
                            AgBanner(text: safetyNote, color: AgPalette.amber)
                        }

                        if requiresSshPort {
                            AgTextField(
                                label: "放行端口",
                                placeholder: "22",
                                text: Binding(
                                    get: { sshPortText },
                                    set: { sshPortText = String($0.filter(\.isNumber).prefix(5)) }
                                ),
                                monospaced: true,
                                keyboard: .numberPad
                            )
                        }

                        Text(resolvedCommand)
                            .font(AgFont.mono(12))
                            .foregroundColor(AgPalette.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 10).fill(AgPalette.surface))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(AgPalette.border, lineWidth: 1))
                    }
                    .padding(16)
                }
                .scrollDismissesKeyboard(.interactively)

                Divider()
                    .overlay(AgPalette.border)

                AgPrimaryButton(title: "确认执行", icon: "play.fill") {
                    AgKeyboard.dismiss()
                    onConfirm(resolvedCommand)
                }
                .disabled(!validPort)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(AgPalette.surface.ignoresSafeArea(edges: .bottom))
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundColor(AgPalette.textSecondary)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
