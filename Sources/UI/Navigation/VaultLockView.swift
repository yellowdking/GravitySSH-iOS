import SwiftUI

struct VaultLockView: View {
    @ObservedObject var vm: AppViewModel

    @State private var password = ""
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var showResetConfirm = false
    @State private var didAutoTriggerBiometrics = false
    @FocusState private var passwordFocused: Bool

    private var canUsePasscodeFallback: Bool {
        !vm.lockState.hasPassword && vm.biometricUnlockEnabled && vm.devicePasscodeAvailable
    }

    private var canUseBiometrics: Bool {
        vm.biometricUnlockEnabled && (vm.biometricAvailable || canUsePasscodeFallback)
    }

    private var biometricButtonTitle: String {
        vm.biometricAvailable ? vm.biometricTitle : "锁屏密码解锁"
    }

    private var biometricIconName: String {
        if !vm.biometricAvailable { return "key.fill" }
        return vm.biometricTitle.contains("面容") ? "faceid" : "touchid"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Spacer(minLength: 60)

                AgCard(borderColor: AgPalette.borderStrong, padding: 20) {
                    VStack(spacing: 16) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(AgPalette.cardElevated)
                                .frame(width: 56, height: 56)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .strokeBorder(AgPalette.borderStrong, lineWidth: 1)
                                )
                            Image(systemName: "lock.fill")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundColor(AgPalette.indigo)
                        }

                        Text("保险库已锁定")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundColor(AgPalette.textPrimary)

                        if vm.lockState.hasPassword {
                            VStack(spacing: 12) {
                                AgTextField(
                                    label: "主密码",
                                    placeholder: "输入主密码",
                                    text: $password,
                                    isSecure: true
                                )
                                .focused($passwordFocused)
                                .submitLabel(.go)
                                .onSubmit {
                                    submitPassword()
                                }
                                .onChange(of: password) { _ in
                                    if errorMessage != nil {
                                        errorMessage = nil
                                    }
                                }

                                AgPrimaryButton(
                                    title: "解锁",
                                    icon: "lock.open.fill",
                                    isLoading: isBusy
                                ) {
                                    submitPassword()
                                }
                            }
                        }

                        if canUseBiometrics {
                            AgSecondaryButton(
                                title: biometricButtonTitle,
                                icon: biometricIconName,
                                tint: AgPalette.cyan,
                                isLoading: isBusy && !vm.lockState.hasPassword
                            ) {
                                triggerBiometrics()
                            }
                        }

                        if !vm.lockState.hasPassword && !canUseBiometrics {
                            AgBanner(text: "当前未启用可用解锁凭据，请重置保险库", color: AgPalette.amber)
                        }

                        if let errorMessage, !errorMessage.isEmpty {
                            AgBanner(text: errorMessage, color: AgPalette.red)
                        }

                        Button {
                            showResetConfirm = true
                        } label: {
                            Text("重置保险库")
                                .font(.system(size: 13))
                                .foregroundColor(AgPalette.textMuted)
                                .padding(.top, 4)
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)
                    }
                }
                .frame(maxWidth: 420)

                Spacer(minLength: 40)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
        }
        .background(AgPalette.bg.ignoresSafeArea())
        .task {
            guard !didAutoTriggerBiometrics else { return }
            didAutoTriggerBiometrics = true
            if canUseBiometrics {
                triggerBiometrics()
            } else if vm.lockState.hasPassword {
                passwordFocused = true
            }
        }
        .alert("重置保险库", isPresented: $showResetConfirm) {
            Button("取消", role: .cancel) {}
            Button("备份并重置", role: .destructive) {
                performReset()
            }
        } message: {
            Text("将先备份当前保险库文件，再重建空保险库。确定继续？")
        }
    }

    private func submitPassword() {
        guard !isBusy else { return }
        if password.isEmpty {
            errorMessage = "请输入主密码"
            return
        }
        isBusy = true
        errorMessage = nil
        let input = password
        Task {
            let ok = await vm.unlockWithPassword(input)
            isBusy = false
            if ok {
                password = ""
            } else {
                errorMessage = "主密码错误"
                AgHaptics.notify(.error)
            }
        }
    }

    private func triggerBiometrics() {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        Task {
            await vm.unlockWithBiometrics()
            isBusy = false
            if vm.lockState.locked && !vm.lockState.hasPassword {
                errorMessage = "验证未通过"
            }
        }
    }

    private func performReset() {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        Task {
            await vm.resetVault()
            password = ""
            isBusy = false
        }
    }
}
