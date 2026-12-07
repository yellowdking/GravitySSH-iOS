import SwiftUI

struct SyncSASInputSheet: View {
    let attemptsRemaining: Int
    let errorMessage: String
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var digits = ""
    @State private var submitted = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(AgPalette.cyan)
                            Text("输入 6 位安全码")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundColor(AgPalette.textPrimary)
                        }
                        Spacer()
                        AgBadge(
                            text: "剩余 \(attemptsRemaining) 次",
                            color: attemptsRemaining <= 1 ? AgPalette.red : AgPalette.amber
                        )
                    }

                    if !errorMessage.isEmpty {
                        AgBanner(text: errorMessage, color: AgPalette.red)
                    }

                    AgTextField(
                        label: "",
                        placeholder: "000000",
                        text: Binding(
                            get: { digits },
                            set: { raw in
                                let filtered = String(raw.filter(\.isNumber).prefix(6))
                                digits = filtered
                            }
                        ),
                        monospaced: true,
                        keyboard: .numberPad
                    )
                }
                .padding(18)
            }
            .scrollDismissesKeyboard(.interactively)

            HStack(spacing: 10) {
                AgSecondaryButton(title: "取消", tint: AgPalette.red) {
                    AgKeyboard.dismiss()
                    onCancel()
                }
                AgPrimaryButton(title: "确认", isLoading: submitted) {
                    guard digits.count == 6, !submitted else { return }
                    AgKeyboard.dismiss()
                    submitted = true
                    onSubmit(digits)
                }
                .disabled(digits.count != 6 || submitted)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
            .padding(.top, 8)
        }
        .background(AgPalette.bg.ignoresSafeArea())
        .onChange(of: attemptsRemaining) { _ in
            digits = ""
            submitted = false
        }
        .onChange(of: errorMessage) { _ in
            submitted = false
        }
    }
}

struct SyncSASConfirmSheet: View {
    let sasCode: String
    let onApprove: () -> Void
    let onReject: () -> Void

    @State private var responded = false

    private var formattedSAS: String {
        let clean = sasCode.filter(\.isNumber)
        guard clean.count == 6 else {
            return sasCode.isEmpty ? "--- ---" : sasCode
        }
        let mid = clean.index(clean.startIndex, offsetBy: 3)
        return "\(clean[..<mid])-\(clean[mid...])"
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundColor(AgPalette.amber)
                        Text("核对安全码")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(AgPalette.textPrimary)
                    }

                    Text(formattedSAS)
                        .font(AgFont.mono(32, weight: .bold))
                        .foregroundColor(AgPalette.cyan)
                        .tracking(3)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(AgPalette.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(AgPalette.cyan.opacity(0.65), lineWidth: 1.5)
                        )

                    Text("请确认两端显示的 6 位安全码一致")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(AgPalette.textPrimary)
                }
                .padding(18)
            }

            HStack(spacing: 10) {
                AgSecondaryButton(title: "拒绝", tint: AgPalette.red) {
                    guard !responded else { return }
                    responded = true
                    onReject()
                }
                .disabled(responded)

                Button {
                    guard !responded else { return }
                    responded = true
                    AgHaptics.lightTap()
                    onApprove()
                } label: {
                    Text("允许")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(AgPalette.green)
                        )
                }
                .buttonStyle(.plain)
                .disabled(responded)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
            .padding(.top, 8)
        }
        .background(AgPalette.bg.ignoresSafeArea())
    }
}

struct SyncPreviewSheet: View {
    @EnvironmentObject private var sync: SyncStore

    @Environment(\.dismiss) private var dismiss
    @State private var confirmOverwrite = false
    @State private var isApplying = false

    private var sourceDevice: String {
        if let p = sync.pendingSyncPreview {
            return p.sourceDevice.isEmpty ? (p.sourcePlatform.isEmpty ? "远端设备" : p.sourcePlatform) : p.sourceDevice
        }
        if let item = sync.pendingInboxItemForPreview {
            return item.senderLabel.isEmpty ? String(item.senderDeviceId.prefix(8)) : item.senderLabel
        }
        return "远端设备"
    }

    private var sourcePlatform: String {
        if let p = sync.pendingSyncPreview { return p.sourcePlatform }
        if let item = sync.pendingInboxItemForPreview { return item.senderPlatform }
        return ""
    }

    private var countsSummary: String {
        if let p = sync.pendingSyncPreview {
            return "\(p.serverCount) 主机 · \(p.keyCount) 密钥 · \(p.shortcutCount) 快捷命令 · \(p.templateCount) 模板"
        }
        if let item = sync.pendingInboxItemForPreview {
            return "\(item.serverCount) 主机 · \(item.keyCount) 密钥 · \(item.shortcutCount) 快捷命令 · \(item.templateCount) 模板"
        }
        return ""
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            Text("来源：\(sourceDevice)")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(AgPalette.textPrimary)
                            if !sourcePlatform.isEmpty {
                                AgBadge(text: sourcePlatform, color: AgPalette.cyan)
                            }
                        }

                        Text(countsSummary)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(AgPalette.cyan)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(AgPalette.surface)
                            )
                    }
                    .padding(18)
                }

                VStack(spacing: 10) {
                    AgPrimaryButton(title: "合并导入", isLoading: isApplying) {
                        applyImport(mode: "merge")
                    }

                    HStack(spacing: 10) {
                        AgSecondaryButton(title: "覆盖导入", tint: AgPalette.red) {
                            confirmOverwrite = true
                        }
                        .disabled(isApplying)

                        AgSecondaryButton(title: "放弃", tint: AgPalette.textSecondary) {
                            discard()
                        }
                        .disabled(isApplying)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
                .padding(.top, 8)
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("待导入配置")
            .navigationBarTitleDisplayMode(.inline)
            .alert("确认覆盖导入", isPresented: $confirmOverwrite) {
                Button("取消", role: .cancel) {}
                Button("覆盖导入", role: .destructive) {
                    applyImport(mode: "overwrite")
                }
            } message: {
                Text("覆盖导入将替换本机现有的主机、密钥、快捷命令和预设模板，确定继续？")
            }
        }
        .interactiveDismissDisabled(isApplying)
    }

    private func applyImport(mode: String) {
        guard !isApplying else { return }
        isApplying = true
        Task {
            var succeeded = false
            if let preview = sync.pendingSyncPreview {
                succeeded = await sync.applyPreview(previewId: preview.previewId, mode: mode)
            } else if let inboxItem = sync.pendingInboxItemForPreview {
                succeeded = await sync.applyInboxItem(itemId: inboxItem.itemId, mode: mode)
                if succeeded {
                    sync.pendingInboxItemForPreview = nil
                }
            }
            isApplying = false
            if succeeded {
                dismiss()
            }
        }
    }

    private func discard() {
        if sync.pendingSyncPreview != nil {
            sync.discardPreview()
        }
        if sync.pendingInboxItemForPreview != nil {
            sync.pendingInboxItemForPreview = nil
        }
        dismiss()
    }
}
