import SwiftUI
import UIKit

private let selfHostDockerSnippet = """
docker run --rm -v synctool_data:/data bbplin/synctool:latest init --public-host <公网IP>
docker run -d --name synctool-relay --restart unless-stopped -p 54843:54843 -e SYNCTOOL_SPOOL_EPHEMERAL_WRAP=true -v synctool_data:/data bbplin/synctool:latest
"""

struct SyncRelayCardView: View {
    @EnvironmentObject private var sync: SyncStore
    @EnvironmentObject private var toast: ToastCenter


    // Volatile @State only — NEVER persist synctool://relay?...#k=... secrets to @SceneStorage
    @State private var customUriInput = ""
    @State private var isExpanded = false
    @State private var showSelfHostGuide = false
    @State private var showRelayScanner = false
    @State private var showRenameSheet = false
    @State private var isPinging = false
    @State private var isSavingRelay = false
    @State private var showUnlockDialog = false
    @State private var unlockCode = ""

    private var relay: SyncRelayStatus {
        sync.syncOverview.relay
    }

    private var isCustomRelay: Bool {
        relay.mode == "custom"
    }

    private var relayTitle: String {
        switch relay.mode {
        case "custom":
            return "自定义中继"
        case "default":
            return "官方默认中继"
        default:
            return "未配置中继"
        }
    }

    private var customHostSubtitle: String? {
        guard isCustomRelay else { return nil }
        let s = RelayDisplayFormatter.summary(for: relay)
        return s == "自定义中继" ? nil : s
    }

    private var localLabel: String {
        let trimmed = sync.syncOverview.localDeviceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "iPhone" : trimmed
    }

    private var certWarningVisible: Bool {
        relay.certRotateRecommended || (sync.syncPingInfo?.certRotateRecommended == true)
    }

    var body: some View {
        AgCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "network")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(AgPalette.cyan)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(relayTitle)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(AgPalette.textPrimary)
                            if let sub = customHostSubtitle {
                                Text(sub)
                                    .font(AgFont.mono(12))
                                    .foregroundColor(AgPalette.textMuted)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard relay.mode != "default" else {
                            sync.resetRelayUnlockTaps()
                            return
                        }
                        if sync.registerRelayUnlockTap() {
                            AgHaptics.selectionTick()
                            unlockCode = ""
                            showUnlockDialog = true
                        }
                    }

                    Spacer()

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isExpanded.toggle()
                        }
                    } label: {
                        Text(isExpanded ? "收起" : "配置")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(AgPalette.cyan)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 8) {
                    Text("本机：\(localLabel)")
                        .font(.system(size: 13.5))
                        .foregroundColor(AgPalette.textSecondary)
                        .lineLimit(1)

                    Button {
                        showRenameSheet = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 13))
                            .foregroundColor(AgPalette.textMuted)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        guard !isPinging else { return }
                        isPinging = true
                        let target = SyncInputNormalizer.normalize(customUriInput)
                        Task {
                            await sync.pingRelay(target)
                            isPinging = false
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if isPinging {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                                    .scaleEffect(0.72)
                            }
                            Text("连接测试")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(AgPalette.cyan)
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AgPalette.cardElevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(AgPalette.cyan.opacity(0.6), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isPinging)
                }

                if let ping = sync.syncPingInfo {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(AgPalette.green)
                            .frame(width: 7, height: 7)
                        Text("已连通 \(ping.rttMs)ms")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(AgPalette.green)
                        Spacer()
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(AgPalette.green.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(AgPalette.green.opacity(0.45), lineWidth: 1)
                    )
                }

                if certWarningVisible {
                    AgBanner(text: "中继证书即将到期", color: AgPalette.amber)
                }

                if isExpanded {
                    expandedConfigSection
                }
            }
        }
        .sheet(isPresented: $showRelayScanner) {
            SyncQRScannerSheet(expectedKind: .relay, title: "扫码配置") { scanned in
                showRelayScanner = false
                Task {
                    let ok = await sync.saveCustomRelay(scanned)
                    if ok {
                        customUriInput = ""
                    } else {
                        customUriInput = scanned
                        isExpanded = true
                    }
                }
            }
        }
        .sheet(isPresented: $showRenameSheet) {
            RenameDeviceSheet(initialLabel: localLabel) { nextLabel in
                await sync.saveDeviceLabel(nextLabel)
            }
            .presentationDetents([.height(250), .medium])
        }
        .alert("启用官方中继", isPresented: $showUnlockDialog) {
            SecureField("请输入口令", text: $unlockCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
            Button("取消", role: .cancel) {
                unlockCode = ""
            }
            Button("确定") {
                let submitted = unlockCode
                unlockCode = ""
                Task {
                    if await sync.unlockOfficialRelay(submitted) {
                        customUriInput = ""
                    }
                }
            }
        }
    }

    private var expandedConfigSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
                .overlay(AgPalette.border)

            AgTextField(
                label: "中继地址",
                placeholder: customHostSubtitle ?? "synctool://relay?...",
                text: $customUriInput,
                isSecure: true,
                monospaced: true,
                keyboard: .asciiCapable
            )
            .onChange(of: customUriInput) { next in
                let norm = SyncInputNormalizer.normalize(next)
                if norm.lowercased().hasPrefix("synctool://"), norm != next {
                    customUriInput = norm
                }
            }

            HStack(spacing: 10) {
                AgSecondaryButton(title: "扫码配置", icon: "qrcode.viewfinder", tint: AgPalette.cyan) {
                    showRelayScanner = true
                }

                AgPrimaryButton(title: "保存", isLoading: isSavingRelay) {
                    let raw = SyncInputNormalizer.normalize(customUriInput)
                    guard !raw.isEmpty, !isSavingRelay else { return }
                    isSavingRelay = true
                    Task {
                        let ok = await sync.saveCustomRelay(raw)
                        isSavingRelay = false
                        if ok {
                            customUriInput = ""
                        }
                    }
                }
                .disabled(SyncInputNormalizer.normalize(customUriInput).isEmpty)
            }

            if isCustomRelay || !customUriInput.isEmpty {
                Button {
                    customUriInput = ""
                    if isCustomRelay {
                        Task { await sync.resetDefaultRelay() }
                    }
                } label: {
                    Text(relay.officialUnlocked ? "恢复官方默认中继" : "清除自定义中继")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(AgPalette.amber)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }

            DisclosureGroup(isExpanded: $showSelfHostGuide) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(selfHostDockerSnippet)
                        .font(AgFont.mono(11.5))
                        .foregroundColor(AgPalette.textSecondary)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(AgPalette.surface)
                        )

                    AgSecondaryButton(title: "复制命令", icon: "doc.on.doc", tint: AgPalette.cyan) {
                        UIPasteboard.general.string = selfHostDockerSnippet
                        toast.show("已复制命令")
                    }
                }
                .padding(.top, 8)
            } label: {
                Text("自建中继")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(AgPalette.textSecondary)
            }
            .tint(AgPalette.textMuted)
        }
    }
}

private struct RenameDeviceSheet: View {
    let initialLabel: String
    let onSave: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var labelText: String
    @State private var isSaving = false

    init(initialLabel: String, onSave: @escaping (String) async -> Bool) {
        self.initialLabel = initialLabel
        self.onSave = onSave
        _labelText = State(initialValue: initialLabel)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    AgTextField(label: "本机名称", placeholder: "iPhone", text: $labelText)
                    AgPrimaryButton(title: "保存", isLoading: isSaving) {
                        let trimmed = String(labelText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
                        guard !trimmed.isEmpty, !isSaving else { return }
                        AgKeyboard.dismiss()
                        isSaving = true
                        Task {
                            let ok = await onSave(trimmed)
                            isSaving = false
                            if ok { dismiss() }
                        }
                    }
                    .disabled(labelText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("本机名称")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }
}
