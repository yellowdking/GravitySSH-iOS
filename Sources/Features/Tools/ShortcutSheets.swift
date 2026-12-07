import SwiftUI

struct ShortcutEditorSheet: View {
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
                        AgKeyboard.dismiss()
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
            .scrollDismissesKeyboard(.interactively)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(initial.id.isEmpty ? "新建快捷命令" : "编辑快捷命令")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

struct TemplateEditorSheet: View {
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
                        AgKeyboard.dismiss()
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
            .scrollDismissesKeyboard(.interactively)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(initial.id.isEmpty ? "新建预设模板" : "编辑预设模板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

struct CommandRunConfirmSheet: View {
    @EnvironmentObject private var terminal: TerminalStore
    let request: PendingRunRequest
    let onConfirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sshPort = "22"
    @State private var didSeedPort = false

    private var validPort: Int? {
        guard let p = Int(sshPort.trimmingCharacters(in: .whitespaces)), (1...65535).contains(p) else { return nil }
        return p
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !request.safetyNote.isEmpty {
                            AgBanner(text: request.safetyNote, color: AgPalette.amber)
                        }
                        if request.requiresSSHPort {
                            AgTextField(
                                label: "SSH 端口",
                                placeholder: "22",
                                text: Binding(
                                    get: { sshPort },
                                    set: { sshPort = String($0.filter(\.isNumber).prefix(5)) }
                                ),
                                monospaced: true,
                                keyboard: .numberPad
                            )
                        }
                        Text(request.command)
                            .font(AgFont.mono(12))
                            .foregroundColor(AgPalette.textPrimary)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AgPalette.surface))
                    }
                    .padding(16)
                }
                .scrollDismissesKeyboard(.interactively)

                Divider()
                    .overlay(AgPalette.border)

                AgPrimaryButton(title: "执行") {
                    AgKeyboard.dismiss()
                    let resolved = request.requiresSSHPort
                        ? request.command.replacingOccurrences(of: "{{SSH_PORT}}", with: "\(validPort ?? 22)")
                        : request.command
                    dismiss()
                    onConfirm(resolved)
                }
                .disabled(request.requiresSSHPort && validPort == nil)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(AgPalette.surface.ignoresSafeArea(edges: .bottom))
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .onAppear {
                if !didSeedPort {
                    didSeedPort = true
                    if let activePort = terminal.activeSession?.port, activePort > 0 {
                        sshPort = String(activePort)
                    } else {
                        sshPort = "22"
                    }
                }
            }
        }
    }
}
