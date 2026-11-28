import SwiftUI
import UIKit
import UniformTypeIdentifiers

private let maxKeyFileBytes = 256 * 1024

struct KeyVaultView: View {
    @ObservedObject var vm: AppViewModel
    @State private var showGenerateSheet = false
    @State private var showImportSheet = false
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
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $showImportSheet) {
            KeyImportSheet(vm: vm)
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

private struct KeyGenerateSheet: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var algorithm = "ed25519"
    @State private var name = ""
    @State private var passphrase = ""
    @State private var comment = "gravityssh-ios"
    @State private var isGenerating = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    AgChip(title: "Ed25519", selected: algorithm == "ed25519") {
                        algorithm = "ed25519"
                    }
                    AgChip(title: "RSA-4096", selected: algorithm == "rsa") {
                        algorithm = "rsa"
                    }
                }

                AgTextField(label: "密钥名称", placeholder: "输入名称", text: $name)
                AgTextField(label: "私钥口令", placeholder: "可选", text: $passphrase, isSecure: true)
                AgTextField(label: "公钥注释", placeholder: "可选", text: $comment, monospaced: true)

                Spacer(minLength: 0)

                AgPrimaryButton(title: "生成", isLoading: isGenerating) {
                    guard !isGenerating else { return }
                    isGenerating = true
                    let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "\(algorithm.uppercased()) Key"
                        : name.trimmingCharacters(in: .whitespacesAndNewlines)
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
            }
            .padding(16)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("生成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isGenerating)
                }
            }
        }
    }
}

private struct KeyImportSheet: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var pemContent = ""
    @State private var passphrase = ""
    @State private var comment = ""
    @State private var showFilePicker = false
    @State private var isImporting = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        AgSecondaryButton(title: "选择文件", icon: "folder", tint: AgPalette.cyan) {
                            showFilePicker = true
                        }
                        AgSecondaryButton(title: "粘贴私钥", icon: "doc.on.clipboard", tint: AgPalette.textPrimary) {
                            if let clip = UIPasteboard.general.string, !clip.isEmpty {
                                if clip.utf8.count > maxKeyFileBytes {
                                    vm.showToast("私钥内容超过 256 KB 上限", isError: true)
                                } else {
                                    pemContent = clip
                                }
                            }
                        }
                    }

                    AgTextField(label: "密钥名称", placeholder: "输入名称", text: $name)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("私钥内容")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(AgPalette.textSecondary)
                        TextEditor(text: $pemContent)
                            .font(AgFont.mono(12.5))
                            .foregroundColor(AgPalette.textPrimary)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 130, maxHeight: 190)
                            .padding(8)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(AgPalette.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(AgPalette.borderStrong, lineWidth: 1)
                            )
                    }

                    AgTextField(label: "私钥口令", placeholder: "未加密可留空", text: $passphrase, isSecure: true)
                    AgTextField(label: "公钥注释", placeholder: "可选", text: $comment, monospaced: true)

                    AgPrimaryButton(title: "导入", isLoading: isImporting) {
                        submitImport()
                    }
                    .disabled(pemContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .padding(.top, 4)
                }
                .padding(16)
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isImporting)
                }
            }
            .sheet(isPresented: $showFilePicker) {
                KeyDocumentPicker { result in
                    switch result {
                    case .success(let (fileName, content)):
                        pemContent = content
                        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            name = fileName
                        }
                    case .failure(let err):
                        vm.showToast(err.localizedDescription, isError: true)
                    }
                }
            }
        }
    }

    private func submitImport() {
        let trimmedPem = pemContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPem.isEmpty, !isImporting else { return }
        if trimmedPem.utf8.count > maxKeyFileBytes {
            vm.showToast("私钥文件超过 256 KB 上限", isError: true)
            return
        }
        isImporting = true
        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Imported Key"
            : name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let ok = await vm.importKey(
                name: resolvedName,
                pem: pemContent,
                passphrase: passphrase,
                comment: comment.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            isImporting = false
            if ok {
                pemContent = ""
                passphrase = ""
                dismiss()
            }
        }
    }
}

private struct KeyDeploySheet: View {
    @ObservedObject var vm: AppViewModel
    let key: SSHKeyMeta

    @Environment(\.dismiss) private var dismiss
    @State private var selectedIds: Set<String> = []
    @State private var changePort = false
    @State private var portText = ""
    @State private var isDeploying = false
    @State private var results: [KeyDeployResult] = []

    private var parsedPort: Int? {
        guard let p = Int(portText), (1...65535).contains(p) else { return nil }
        return p
    }

    private var canDeploy: Bool {
        !selectedIds.isEmpty && (!changePort || parsedPort != nil)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !results.isEmpty {
                        VStack(spacing: 6) {
                            ForEach(results) { res in
                                let label = res.serverName.isEmpty ? res.serverId : res.serverName
                                let msg = res.message.isEmpty ? (res.ok ? "已部署" : "部署失败") : res.message
                                AgBanner(text: "\(label): \(msg)", color: res.ok ? AgPalette.green : AgPalette.red)
                            }
                        }
                    }

                    if vm.servers.isEmpty {
                        AgEmptyState(icon: "server.rack", title: "暂无主机")
                    } else {
                        VStack(spacing: 8) {
                            ForEach(vm.servers) { srv in
                                let checked = selectedIds.contains(srv.id)
                                Button {
                                    guard !isDeploying else { return }
                                    if checked { selectedIds.remove(srv.id) } else { selectedIds.insert(srv.id) }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 18))
                                            .foregroundColor(checked ? AgPalette.cyan : AgPalette.textMuted)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(srv.name.isEmpty ? srv.host : srv.name)
                                                .font(.system(size: 14.5, weight: .medium))
                                                .foregroundColor(AgPalette.textPrimary)
                                            Text("\(srv.username)@\(srv.host):\(srv.port)")
                                                .font(AgFont.mono(11.5))
                                                .foregroundColor(AgPalette.textMuted)
                                        }
                                        Spacer()
                                    }
                                    .padding(11)
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AgPalette.card))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(checked ? AgPalette.cyan.opacity(0.6) : AgPalette.border, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        AgSwitchRow(title: "修改 SSH 端口", isOn: $changePort, disabled: isDeploying)

                        if changePort {
                            AgTextField(
                                label: "",
                                placeholder: "端口 (1-65535)",
                                text: Binding(
                                    get: { portText },
                                    set: { raw in
                                        guard !isDeploying else { return }
                                        portText = String(raw.filter(\.isNumber).prefix(5))
                                    }
                                ),
                                monospaced: true,
                                keyboard: .numberPad
                            )
                        }

                        AgPrimaryButton(title: "部署", isLoading: isDeploying) {
                            guard canDeploy, !isDeploying else { return }
                            let targetPort = changePort ? (parsedPort ?? 0) : 0
                            isDeploying = true
                            Task {
                                results = await vm.deployKey(keyId: key.id, serverIds: Array(selectedIds), newPort: targetPort)
                                isDeploying = false
                            }
                        }
                        .disabled(!canDeploy)
                        .opacity(!canDeploy && !isDeploying ? 0.45 : 1.0)
                    }
                }
                .padding(16)
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("部署密钥")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.disabled(isDeploying)
                }
            }
        }
    }
}

private struct KeyDocumentPicker: UIViewControllerRepresentable {
    let onComplete: (Result<(String, String), Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onComplete: onComplete) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .data, .plainText], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onComplete: (Result<(String, String), Error>) -> Void
        init(onComplete: @escaping (Result<(String, String), Error>) -> Void) { self.onComplete = onComplete }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                if let size = attrs[.size] as? NSNumber, size.intValue > maxKeyFileBytes {
                    throw NSError(domain: "KeyImport", code: 1, userInfo: [NSLocalizedDescriptionKey: "私钥文件超过 256 KB 上限"])
                }
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                if data.count > maxKeyFileBytes {
                    throw NSError(domain: "KeyImport", code: 1, userInfo: [NSLocalizedDescriptionKey: "私钥文件超过 256 KB 上限"])
                }
                guard let content = String(data: data, encoding: .utf8) else {
                    throw NSError(domain: "KeyImport", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法以 UTF-8 读取私钥文件"])
                }
                onComplete(.success((url.lastPathComponent, content)))
            } catch {
                onComplete(.failure(error))
            }
        }
    }
}
