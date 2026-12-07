import SwiftUI

struct SftpEditorSheet: View {
    let file: RemoteFileContent
    let onSave: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var text: String
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var showDiscardAlert = false

    init(file: RemoteFileContent, onSave: @escaping (String) async throws -> Void) {
        self.file = file
        self.onSave = onSave
        _text = State(initialValue: file.content)
    }

    private var fileName: String {
        let last = (file.path as NSString).lastPathComponent
        return last.isEmpty ? file.path : last
    }

    private var hasUnsavedChanges: Bool {
        text != file.content
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text(file.path)
                        .font(AgFont.mono(11.5))
                        .foregroundColor(AgPalette.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file))
                        .font(AgFont.mono(11))
                        .foregroundColor(AgPalette.textMuted)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(AgPalette.surface)

                if let errorMessage, !errorMessage.isEmpty {
                    AgBanner(text: errorMessage, color: AgPalette.red)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }

                Divider()
                    .overlay(AgPalette.border)

                TextEditor(text: $text)
                    .font(AgFont.mono(13.5))
                    .foregroundColor(AgPalette.textPrimary)
                    .scrollContentBackground(.hidden)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .padding(10)
                    .background(AgPalette.bg)
                    .disabled(isSaving)
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(hasUnsavedChanges ? "\(fileName) *" : fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") {
                        requestClose()
                    }
                    .foregroundColor(AgPalette.textSecondary)
                    .disabled(isSaving)
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        saveContent()
                    } label: {
                        if isSaving {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                        } else {
                            Text("保存")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(AgPalette.cyan)
                        }
                    }
                    .disabled(isSaving)
                }
            }
            .interactiveDismissDisabled(hasUnsavedChanges || isSaving)
            .alert("放弃更改", isPresented: $showDiscardAlert) {
                Button("继续编辑", role: .cancel) {}
                Button("放弃", role: .destructive) {
                    dismiss()
                }
            } message: {
                Text("当前文件有未保存更改，确定放弃并关闭？")
            }
        }
    }

    private func requestClose() {
        guard !isSaving else { return }
        if hasUnsavedChanges {
            showDiscardAlert = true
        } else {
            dismiss()
        }
    }

    private func saveContent() {
        guard !isSaving else { return }
        if text.utf8.count > 1_048_576 {
            errorMessage = "内容超过 1 MB 上限"
            return
        }
        AgKeyboard.dismiss()
        isSaving = true
        errorMessage = nil
        Task {
            do {
                try await onSave(text)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isSaving = false
        }
    }
}
