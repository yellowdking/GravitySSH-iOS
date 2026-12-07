import SwiftUI
import UIKit
import UniformTypeIdentifiers

private let maxKeyFileBytes = 256 * 1024

func suggestedKeyNameFromFilename(_ rawFileName: String) -> String {
    let trimmed = rawFileName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    let lower = trimmed.lowercased()
    for ext in [".pem", ".key"] where lower.hasSuffix(ext) && trimmed.count > ext.count {
        return String(trimmed.dropLast(ext.count))
    }
    return trimmed
}

struct KeyImportSheet: View {
    @EnvironmentObject private var keys: KeysStore
    @EnvironmentObject private var toast: ToastCenter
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
                                    toast.show("私钥内容超过 256 KB 上限", isError: true)
                                } else {
                                    pemContent = clip
                                }
                            }
                        }
                    }

                    AgTextField(label: "密钥名称", placeholder: "留空自动命名", text: $name)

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
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AgPalette.surface))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AgPalette.borderStrong, lineWidth: 1))
                    }

                    AgTextField(label: "私钥口令", placeholder: "未加密可留空", text: $passphrase, isSecure: true)
                    AgTextField(label: "公钥注释", placeholder: "可选", text: $comment, monospaced: true)

                    AgPrimaryButton(title: "导入", isLoading: isImporting) { submitImport() }
                        .disabled(pemContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .padding(.top, 4)
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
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
                            name = suggestedKeyNameFromFilename(fileName)
                        }
                    case .failure(let err):
                        toast.show(err.localizedDescription, isError: true)
                    }
                }
            }
        }
    }

    private func submitImport() {
        let trimmedPem = pemContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPem.isEmpty, !isImporting else { return }
        if trimmedPem.utf8.count > maxKeyFileBytes {
            toast.show("私钥文件超过 256 KB 上限", isError: true)
            return
        }
        AgKeyboard.dismiss()
        isImporting = true
        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let ok = await keys.importKey(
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

struct KeyDeploySheet: View {
    @EnvironmentObject private var keys: KeysStore
    @EnvironmentObject private var hosts: HostsStore
    let key: SSHKeyMeta

    @Environment(\.dismiss) private var dismiss
    @State private var selectedIds: Set<String> = []
    @State private var clearOldKeys = false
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

                    if hosts.servers.isEmpty {
                        AgEmptyState(icon: "server.rack", title: "暂无主机")
                    } else {
                        VStack(spacing: 8) {
                            ForEach(hosts.servers) { srv in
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

                        AgSwitchRow(title: "清除原有密钥", isOn: $clearOldKeys, disabled: isDeploying)
                        AgSwitchRow(title: "修改 SSH 端口", isOn: $changePort, disabled: isDeploying)

                        if changePort {
                            AgTextField(
                                label: "",
                                placeholder: "1-65535",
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
                            AgKeyboard.dismiss()
                            let targetPort = changePort ? (parsedPort ?? 0) : 0
                            isDeploying = true
                            Task {
                                results = await keys.deployKey(
                                    keyId: key.id,
                                    serverIds: Array(selectedIds),
                                    newPort: targetPort,
                                    clearOldKeys: clearOldKeys
                                )
                                isDeploying = false
                            }
                        }
                        .disabled(!canDeploy)
                        .opacity(!canDeploy && !isDeploying ? 0.45 : 1.0)
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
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
                onComplete(.success((suggestedKeyNameFromFilename(url.lastPathComponent), content)))
            } catch {
                onComplete(.failure(error))
            }
        }
    }
}
