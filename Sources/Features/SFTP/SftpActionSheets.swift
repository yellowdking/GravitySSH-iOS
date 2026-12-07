import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum SftpArchiveHelper {
    private static let archiveSuffixes = [
        ".tar.gz", ".tgz", ".tar.bz2", ".tbz2", ".tar.xz", ".txz", ".tar", ".zip", ".7z", ".gz"
    ]

    static func isArchive(_ fileName: String) -> Bool {
        let low = fileName.lowercased()
        return archiveSuffixes.contains { low.hasSuffix($0) }
    }

    static func parseModeOctal(_ mode: String, isDir: Bool) -> String {
        let trimmed = mode.trimmingCharacters(in: .whitespacesAndNewlines)
        if (3...4).contains(trimmed.count), trimmed.allSatisfy({ $0 >= "0" && $0 <= "7" }) {
            return trimmed.count == 3 ? "0\(trimmed)" : trimmed
        }
        if trimmed.count >= 9 {
            let perm = Array(trimmed.suffix(9))
            let prefix = trimmed.dropLast(9)
            let validChars: Set<Character> = ["r", "w", "x", "-", "s", "S", "t", "T"]
            if perm.allSatisfy({ validChars.contains($0) }) {
                let u = (perm[0] == "r" ? 4 : 0) + (perm[1] == "w" ? 2 : 0) + ((perm[2] == "x" || perm[2] == "s") ? 1 : 0)
                let g = (perm[3] == "r" ? 4 : 0) + (perm[4] == "w" ? 2 : 0) + ((perm[5] == "x" || perm[5] == "s") ? 1 : 0)
                let o = (perm[6] == "r" ? 4 : 0) + (perm[7] == "w" ? 2 : 0) + ((perm[8] == "x" || perm[8] == "t") ? 1 : 0)
                let setuid = perm[2] == "s" || perm[2] == "S" || prefix.contains("u")
                let setgid = perm[5] == "s" || perm[5] == "S" || prefix.contains("g")
                let sticky = perm[8] == "t" || perm[8] == "T" || prefix.contains("t")
                let sp = (setuid ? 4 : 0) + (setgid ? 2 : 0) + (sticky ? 1 : 0)
                return String(format: "%d%d%d%d", sp, u, g, o)
            }
        }
        return isDir ? "0755" : "0644"
    }
}

struct SftpEntryRowView: View {
    let entry: SFTPFileEntry
    let onPrimaryTap: () -> Void
    let onEdit: () -> Void
    let onDownload: () -> Void
    let onPeerTransfer: () -> Void
    let onRename: () -> Void
    let onChmod: () -> Void
    let onCompress: () -> Void
    let onExtract: () -> Void
    let onDelete: () -> Void

    private var iconName: String {
        if entry.isDir { return "folder.fill" }
        if entry.isSymlink { return "link" }
        if SftpArchiveHelper.isArchive(entry.name) { return "doc.zipper" }
        return "doc.text"
    }

    private var iconColor: Color {
        if entry.isDir { return AgPalette.cyan }
        if SftpArchiveHelper.isArchive(entry.name) { return AgPalette.amber }
        return AgPalette.textSecondary
    }

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: iconName)
                .font(.system(size: 18, weight: .medium))
                .foregroundColor(iconColor)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name)
                    .font(AgFont.mono(13.5, weight: entry.isDir ? .semibold : .regular))
                    .foregroundColor(AgPalette.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Text(entry.formattedSize)
                        .font(.system(size: 11.5))
                        .foregroundColor(AgPalette.textMuted)
                    if !entry.mode.isEmpty {
                        Text(entry.mode)
                            .font(AgFont.mono(11))
                            .foregroundColor(AgPalette.textMuted)
                    }
                }
            }

            Spacer(minLength: 4)

            Menu {
                menuItems
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(AgPalette.textMuted)
                    .frame(width: 32, height: 34)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(AgPalette.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(AgPalette.border, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onTapGesture(perform: onPrimaryTap)
        .contextMenu {
            menuItems
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        if !entry.isDir {
            Button(action: onEdit) { Label("编辑文本", systemImage: "pencil.and.outline") }
        }
        Button(action: onDownload) { Label("导出", systemImage: "square.and.arrow.down") }
        Button(action: onPeerTransfer) { Label("跨机传输", systemImage: "arrow.left.arrow.right") }
        Button(action: onRename) { Label("重命名", systemImage: "character.cursor.ibeam") }
        Button(action: onChmod) { Label("权限修改", systemImage: "lock.shield") }
        Button(action: onCompress) { Label("打包压缩", systemImage: "archivebox") }
        if !entry.isDir && SftpArchiveHelper.isArchive(entry.name) {
            Button(action: onExtract) { Label("解压", systemImage: "arrow.up.bin") }
        }
        Divider()
        Button(role: .destructive, action: onDelete) { Label("删除", systemImage: "trash") }
    }
}

struct SftpNameInputSheet: View {
    let title: String
    let label: String
    let initialValue: String
    let confirmTitle: String
    let onSubmit: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var isSaving = false
    @State private var errorText: String?

    init(
        title: String,
        label: String,
        initialValue: String,
        confirmTitle: String,
        onSubmit: @escaping (String) async throws -> Void
    ) {
        self.title = title
        self.label = label
        self.initialValue = initialValue
        self.confirmTitle = confirmTitle
        self.onSubmit = onSubmit
        _text = State(initialValue: initialValue)
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var validationError: String? {
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("/") || trimmed == "." || trimmed == ".." {
            return "名称不可包含 / 或为 . / .."
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AgTextField(
                        label: label,
                        placeholder: "输入名称",
                        text: $text,
                        monospaced: true,
                        keyboard: .asciiCapable
                    )
                    .onChange(of: text) { _ in errorText = nil }

                    if let msg = validationError ?? errorText {
                        AgBanner(text: msg, color: AgPalette.red)
                    }

                    AgPrimaryButton(title: confirmTitle, isLoading: isSaving) { submit() }
                        .disabled(trimmed.isEmpty || validationError != nil)
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundColor(AgPalette.textSecondary)
                        .disabled(isSaving)
                }
            }
        }
        .presentationDetents([.height(280), .medium])
    }

    private func submit() {
        guard !trimmed.isEmpty, validationError == nil, !isSaving else { return }
        AgKeyboard.dismiss()
        isSaving = true
        errorText = nil
        Task {
            do {
                try await onSubmit(trimmed)
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
            isSaving = false
        }
    }
}

struct SftpChmodSheet: View {
    let entry: SFTPFileEntry
    let onApplyOctal: (String) async throws -> Void
    let onAlignSibling: () async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var octalText: String
    @State private var isBusy = false
    @State private var errorText: String?

    private let presets = ["0644", "0755", "0600", "0700"]

    init(
        entry: SFTPFileEntry,
        onApplyOctal: @escaping (String) async throws -> Void,
        onAlignSibling: @escaping () async throws -> Void
    ) {
        self.entry = entry
        self.onApplyOctal = onApplyOctal
        self.onAlignSibling = onAlignSibling
        _octalText = State(initialValue: SftpArchiveHelper.parseModeOctal(entry.mode, isDir: entry.isDir))
    }

    private var isValidOctal: Bool {
        let s = octalText.trimmingCharacters(in: .whitespaces)
        guard (3...4).contains(s.count) else { return false }
        return s.allSatisfy { $0 >= "0" && $0 <= "7" }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AgTextField(
                        label: "八进制权限",
                        placeholder: "0755",
                        text: Binding(
                            get: { octalText },
                            set: { raw in
                                octalText = String(raw.filter { $0 >= "0" && $0 <= "7" }.prefix(4))
                                errorText = nil
                            }
                        ),
                        monospaced: true,
                        keyboard: .numberPad
                    )

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(presets, id: \.self) { code in
                                AgChip(title: code, selected: octalText == code) { octalText = code }
                            }
                        }
                    }

                    if let errorText {
                        AgBanner(text: errorText, color: AgPalette.red)
                    }

                    AgPrimaryButton(title: "保存权限", isLoading: isBusy) { applyOctal() }
                        .disabled(!isValidOctal)

                    AgSecondaryButton(title: "对齐同级权限", icon: "wand.and.stars", tint: AgPalette.cyan, isLoading: isBusy) {
                        alignPermissions()
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("权限 · \(entry.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundColor(AgPalette.textSecondary)
                        .disabled(isBusy)
                }
            }
        }
        .presentationDetents([.height(390), .medium, .large])
    }

    private func applyOctal() {
        guard isValidOctal, !isBusy else { return }
        AgKeyboard.dismiss()
        isBusy = true
        errorText = nil
        Task {
            do {
                try await onApplyOctal(octalText.trimmingCharacters(in: .whitespaces))
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
            isBusy = false
        }
    }

    private func alignPermissions() {
        guard !isBusy else { return }
        AgKeyboard.dismiss()
        isBusy = true
        errorText = nil
        Task {
            do {
                try await onAlignSibling()
                dismiss()
            } catch {
                errorText = error.localizedDescription
            }
            isBusy = false
        }
    }
}

struct SftpCompressSheet: View {
    let entry: SFTPFileEntry
    let onCompress: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var format = "tar.gz"
    @State private var isBusy = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AgSegmentedPicker(
                        selection: $format,
                        options: [("tar.gz", "tar.gz"), ("zip", "zip")]
                    )

                    if let errorText {
                        AgBanner(text: errorText, color: AgPalette.red)
                    }

                    AgPrimaryButton(title: "开始打包", icon: "archivebox.fill", isLoading: isBusy) {
                        isBusy = true
                        errorText = nil
                        Task {
                            do {
                                try await onCompress(format)
                                dismiss()
                            } catch {
                                errorText = error.localizedDescription
                            }
                            isBusy = false
                        }
                    }
                }
                .padding(16)
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("打包压缩 · \(entry.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundColor(AgPalette.textSecondary)
                        .disabled(isBusy)
                }
            }
        }
        .presentationDetents([.height(260), .medium])
    }
}

struct SftpUploadDocumentPicker: UIViewControllerRepresentable {
    let onPicked: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPicked: onPicked)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPicked: ([URL]) -> Void
        init(onPicked: @escaping ([URL]) -> Void) { self.onPicked = onPicked }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onPicked(urls) }
    }
}

struct SftpActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    let onComplete: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in onComplete() }
        Self.configurePopover(vc)
        return vc
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {
        if let pop = uiViewController.popoverPresentationController, pop.sourceView == nil || pop.sourceView?.window == nil {
            Self.configurePopover(uiViewController)
        }
    }

    @MainActor
    private static func configurePopover(_ vc: UIActivityViewController) {
        guard let pop = vc.popoverPresentationController else { return }
        if let hostView = resolveAnchorView() {
            pop.sourceView = hostView
            pop.sourceRect = CGRect(x: hostView.bounds.midX, y: hostView.bounds.midY, width: 1, height: 1)
        }
        pop.permittedArrowDirections = []
    }

    @MainActor
    private static func resolveAnchorView() -> UIView? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.flatMap(\.windows).first
        guard var topVC = window?.rootViewController else { return window }
        while let presented = topVC.presentedViewController, !presented.isBeingDismissed {
            topVC = presented
        }
        return topVC.view ?? window
    }
}
