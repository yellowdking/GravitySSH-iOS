import SwiftUI

struct SettingsSecurityCard: View {
    @EnvironmentObject private var lock: LockStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var showMasterPasswordSheet = false
    @State private var confirmClearAllHosts = false
    @State private var manualHostInput = ""

    private let autoLockOptions: [(Int, String)] = [
        (0, "关闭"),
        (1, "1分钟"),
        (5, "5分钟"),
        (15, "15分钟"),
        (30, "30分钟")
    ]

    private var lockConfigured: Bool {
        lock.lockState.hasPassword || lock.biometricUnlockEnabled
    }

    var body: some View {
        VStack(spacing: 12) {
            AgCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("安全锁定")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)

                    AgSwitchRow(
                        title: lock.biometricTitle,
                        isOn: Binding(
                            get: { lock.biometricUnlockEnabled },
                            set: { lock.setBiometricUnlock($0) }
                        ),
                        disabled: !lock.biometricAvailable && !lock.biometricUnlockEnabled
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        Text("自动锁定")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(lockConfigured ? AgPalette.textSecondary : AgPalette.textMuted)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(autoLockOptions, id: \.0) { minutes, label in
                                    AgChip(
                                        title: label,
                                        selected: lock.autoLockMinutes == minutes
                                    ) {
                                        guard lockConfigured else { return }
                                        lock.setAutoLockMinutes(minutes)
                                    }
                                    .opacity(lockConfigured ? 1.0 : 0.45)
                                    .disabled(!lockConfigured)
                                }
                            }
                        }
                    }

                    HStack(spacing: 10) {
                        AgSecondaryButton(
                            title: lock.lockState.hasPassword ? "修改主密码" : "设置主密码",
                            icon: "lock.rotation",
                            tint: AgPalette.cyan
                        ) {
                            showMasterPasswordSheet = true
                        }

                        if lockConfigured {
                            AgSecondaryButton(
                                title: "立即锁定",
                                icon: "lock.fill",
                                tint: AgPalette.indigo
                            ) {
                                Task { await lock.lockNow() }
                            }
                        }
                    }

                    Divider()
                        .overlay(AgPalette.border)

                    knownHostsSubCard
                }
            }
        }
        .task {
            await settingsStore.refreshSSHCache()
        }
        .sheet(isPresented: $showMasterPasswordSheet) {
            MasterPasswordSheet(
                hasExistingPassword: lock.lockState.hasPassword,
                onSubmit: { current, next in
                    await lock.setMasterPassword(current: current, newPassword: next)
                }
            )
            .presentationDetents([.medium, .large])
        }
        .alert("清除全部主机指纹", isPresented: $confirmClearAllHosts) {
            Button("取消", role: .cancel) {}
            Button("全部清除", role: .destructive) {
                Task { await settingsStore.clearAllTrustedHosts() }
            }
        } message: {
            Text("确定清除所有已信任的主机指纹？")
        }
    }

    private var knownHostsSubCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("主机指纹")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                    Text("\(settingsStore.sshCache.count) 台已信任主机")
                        .font(.system(size: 12.5))
                        .foregroundColor(AgPalette.textMuted)
                }
                Spacer()
                if settingsStore.sshCache.count > 0 {
                    Button {
                        confirmClearAllHosts = true
                    } label: {
                        Text("全部清除")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(AgPalette.red)
                    }
                    .buttonStyle(.plain)
                }
            }

            if !settingsStore.sshCache.entries.isEmpty {
                VStack(spacing: 8) {
                    ForEach(settingsStore.sshCache.entries) { entry in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.hostPort)
                                    .font(AgFont.mono(13, weight: .medium))
                                    .foregroundColor(AgPalette.textPrimary)
                                    .lineLimit(1)
                                if !entry.fingerprint.isEmpty {
                                    Text(entry.fingerprint)
                                        .font(AgFont.mono(11))
                                        .foregroundColor(AgPalette.textMuted)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Button {
                                Task {
                                    await settingsStore.deleteTrustedHost(host: entry.host, port: entry.port)
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 13.5))
                                    .foregroundColor(AgPalette.red)
                                    .frame(width: 30, height: 30)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(AgPalette.cardElevated)
                        )
                    }
                }
            } else if settingsStore.sshCache.count > 0 {
                HStack(spacing: 8) {
                    AgTextField(
                        label: "",
                        placeholder: "主机地址",
                        text: $manualHostInput,
                        monospaced: true,
                        keyboard: .asciiCapable
                    )
                    AgSecondaryButton(title: "清除", tint: AgPalette.red) {
                        let raw = manualHostInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !raw.isEmpty else { return }
                        manualHostInput = ""
                        Task { await settingsStore.deleteTrustedHost(host: raw, port: 22) }
                    }
                    .frame(width: 72)
                }
            }
        }
    }
}

private struct MasterPasswordSheet: View {
    let hasExistingPassword: Bool
    let onSubmit: (String, String) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var errorText: String?
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if hasExistingPassword {
                        AgTextField(
                            label: "当前主密码",
                            placeholder: "输入当前主密码",
                            text: $currentPassword,
                            isSecure: true
                        )
                    }

                    AgTextField(
                        label: "新主密码",
                        placeholder: hasExistingPassword ? "留空则移除主密码" : "输入新主密码",
                        text: $newPassword,
                        isSecure: true
                    )

                    AgTextField(
                        label: "确认新主密码",
                        placeholder: "再次输入新主密码",
                        text: $confirmPassword,
                        isSecure: true
                    )

                    if let errorText, !errorText.isEmpty {
                        AgBanner(text: errorText, color: AgPalette.red)
                    }

                    AgPrimaryButton(title: "保存", isLoading: isSaving) {
                        submit()
                    }
                    .padding(.top, 4)
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle(hasExistingPassword ? "修改主密码" : "设置主密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
            }
        }
    }

    private func submit() {
        guard !isSaving else { return }
        if !hasExistingPassword && newPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorText = newPassword.isEmpty ? "请输入新主密码" : "主密码不能仅包含空白字符"
            return
        }
        if hasExistingPassword && !newPassword.isEmpty && newPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorText = "主密码不能仅包含空白字符"
            return
        }
        if newPassword != confirmPassword {
            errorText = "两次输入的新密码不一致"
            return
        }
        AgKeyboard.dismiss()
        errorText = nil
        isSaving = true
        Task {
            let ok = await onSubmit(currentPassword, newPassword)
            isSaving = false
            if ok {
                dismiss()
            }
        }
    }
}
