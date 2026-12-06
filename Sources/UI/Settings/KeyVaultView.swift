import SwiftUI
import UIKit

struct KeyVaultView: View {
    @ObservedObject var vm: AppViewModel
    @State private var showGenerateSheet = false
    @State private var showImportSheet = false
    @State private var renamingKey: SSHKeyMeta?
    @State private var deployingKey: SSHKeyMeta?
    @State private var deletingKey: SSHKeyMeta?

    var body: some View {
        Group {
            if vm.sshKeys.isEmpty {
                AgEmptyState(
                    icon: "key",
                    title: "暂无密钥",
                    actionTitle: "生成",
                    action: { showGenerateSheet = true }
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(vm.sshKeys) { key in
                            KeyMetaCard(
                                key: key,
                                onRename: { renamingKey = key },
                                onCopyPublic: {
                                    UIPasteboard.general.string = key.publicKey
                                    vm.showToast("已复制公钥")
                                },
                                onDeploy: { deployingKey = key },
                                onDelete: { deletingKey = key }
                            )
                        }
                    }
                    .padding(14)
                }
            }
        }
        .background(AgPalette.bg.ignoresSafeArea())
        .navigationTitle("密钥")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button("导入") { showImportSheet = true }
                    .foregroundColor(AgPalette.cyan)
                Button("生成") { showGenerateSheet = true }
                    .fontWeight(.semibold)
                    .foregroundColor(AgPalette.cyan)
            }
        }
        .sheet(isPresented: $showGenerateSheet) {
            KeyGenerateSheet(vm: vm)
        }
        .sheet(isPresented: $showImportSheet) {
            KeyImportSheet(vm: vm)
        }
        .sheet(item: $renamingKey) { key in
            KeyRenameSheet(vm: vm, key: key)
        }
        .sheet(item: $deployingKey) { key in
            KeyDeploySheet(vm: vm, key: key)
        }
        .alert(
            "删除密钥",
            isPresented: Binding(
                get: { deletingKey != nil },
                set: { if !$0 { deletingKey = nil } }
            ),
            presenting: deletingKey
        ) { target in
            Button("取消", role: .cancel) { deletingKey = nil }
            Button("删除", role: .destructive) {
                let keyId = target.id
                deletingKey = nil
                Task { await vm.deleteKey(keyId) }
            }
        } message: { target in
            Text("确定删除密钥「\(target.name)」？")
        }
    }
}

private struct KeyMetaCard: View {
    let key: SSHKeyMeta
    let onRename: () -> Void
    let onCopyPublic: () -> Void
    let onDeploy: () -> Void
    let onDelete: () -> Void

    var body: some View {
        AgCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(key.name)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                        .lineLimit(1)

                    if !key.keyType.isEmpty {
                        AgBadge(text: key.keyType.uppercased(), color: AgPalette.indigo)
                    }

                    Spacer()

                    Button(action: onRename) {
                        Image(systemName: "pencil")
                            .font(.system(size: 14))
                            .foregroundColor(AgPalette.textSecondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)

                    Button(action: onCopyPublic) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 14))
                            .foregroundColor(AgPalette.cyan)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)

                    Button(action: onDeploy) {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 14))
                            .foregroundColor(AgPalette.indigoLight)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)

                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 14))
                            .foregroundColor(AgPalette.red)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                }

                if !key.fingerprint.isEmpty {
                    Text(key.fingerprint)
                        .font(AgFont.mono(11.5))
                        .foregroundColor(AgPalette.textMuted)
                        .lineLimit(1)
                }

                if !key.comment.isEmpty {
                    Text(key.comment)
                        .font(.system(size: 12))
                        .foregroundColor(AgPalette.textSecondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

struct KeyRenameSheet: View {
    @ObservedObject var vm: AppViewModel
    let key: SSHKeyMeta
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var isSaving = false

    init(vm: AppViewModel, key: SSHKeyMeta) {
        self.vm = vm
        self.key = key
        self._name = State(initialValue: key.name)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AgTextField(label: "密钥名称", placeholder: "输入名称", text: $name)
                    AgPrimaryButton(title: "保存", isLoading: isSaving) {
                        guard !trimmedName.isEmpty, !isSaving else { return }
                        AgKeyboard.dismiss()
                        isSaving = true
                        Task {
                            let ok = await vm.renameKey(id: key.id, name: trimmedName)
                            isSaving = false
                            if ok { dismiss() }
                        }
                    }
                    .disabled(trimmedName.isEmpty)
                    .opacity(trimmedName.isEmpty && !isSaving ? 0.45 : 1.0)
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("重命名密钥")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isSaving)
                }
            }
        }
        .presentationDetents([.height(250), .medium])
    }
}

struct KeyGenerateSheet: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var algorithm = "ed25519"
    @State private var name = ""
    @State private var passphrase = ""
    @State private var comment = ""
    @State private var isGenerating = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AgTextField(label: "密钥名称", placeholder: "留空自动命名", text: $name)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            AgChip(title: "Ed25519", selected: algorithm == "ed25519") { algorithm = "ed25519" }
                            AgChip(title: "RSA-4096", selected: algorithm == "rsa") { algorithm = "rsa" }
                        }
                    }
                    AgTextField(label: "私钥口令", placeholder: "可选", text: $passphrase, isSecure: true)
                    AgTextField(label: "公钥注释", placeholder: "可选", text: $comment, monospaced: true)

                    AgPrimaryButton(title: "生成", isLoading: isGenerating) {
                        guard !isGenerating else { return }
                        AgKeyboard.dismiss()
                        isGenerating = true
                        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            let ok = await vm.generateKey(
                                name: resolvedName,
                                algorithm: algorithm,
                                passphrase: passphrase,
                                comment: comment.trimmingCharacters(in: .whitespacesAndNewlines)
                            )
                            isGenerating = false
                            if ok { dismiss() }
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("生成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isGenerating)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
