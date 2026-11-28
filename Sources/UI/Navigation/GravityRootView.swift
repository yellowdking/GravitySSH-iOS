import Combine
import SwiftUI
import UIKit

struct GravityRootView: View {
    @ObservedObject var vm: AppViewModel
    @State private var keyboardVisible = false

    private var activeSessionBadgeCount: Int {
        vm.sessions.filter { session in
            let s = session.status.lowercased()
            return s == "connected" || s == "connecting"
        }.count
    }

    var body: some View {
        ZStack(alignment: .top) {
            AgPalette.bg
                .ignoresSafeArea()

            Group {
                if vm.isInitializing {
                    SplashLoadingView()
                } else if vm.lockState.locked {
                    VaultLockView(vm: vm)
                } else {
                    mainTabScaffold
                }
            }

            if let toast = vm.toast {
                FloatingToastBanner(toast: toast) {
                    withAnimation(.easeOut(duration: 0.18)) {
                        if vm.toast?.id == toast.id {
                            vm.toast = nil
                        }
                    }
                }
                .padding(.top, 8)
                .padding(.horizontal, 16)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(100)
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: vm.toast)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let endFrame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let screenHeight = UIScreen.main.bounds.height
            let overlap = max(0, screenHeight - endFrame.minY)
            let nextVisible = overlap > 60
            if keyboardVisible != nextVisible {
                keyboardVisible = nextVisible
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            if keyboardVisible {
                keyboardVisible = false
            }
        }
    }

    private var mainTabScaffold: some View {
        TabView(selection: $vm.selectedTab) {
            ServersView(vm: vm)
                .toolbar(keyboardVisible ? .hidden : .visible, for: .tabBar)
                .tabItem {
                    Label("主机", systemImage: "server.rack")
                }
                .tag(AppTab.servers)

            TerminalWorkspaceView(vm: vm)
                .toolbar(keyboardVisible ? .hidden : .visible, for: .tabBar)
                .tabItem {
                    Label("终端", systemImage: "terminal")
                }
                .badge(activeSessionBadgeCount > 0 ? activeSessionBadgeCount : 0)
                .tag(AppTab.terminal)

            SettingsView(vm: vm)
                .toolbar(keyboardVisible ? .hidden : .visible, for: .tabBar)
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
                .tag(AppTab.settings)
        }
        .tint(AgPalette.cyan)
    }
}

private struct SplashLoadingView: View {
    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                .scaleEffect(1.15)
            Text("GravitySSH")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(AgPalette.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AgPalette.bg.ignoresSafeArea())
    }
}

private struct FloatingToastBanner: View {
    let toast: ToastMessage
    let onDismiss: () -> Void

    var body: some View {
        Button(action: onDismiss) {
            HStack(spacing: 9) {
                Image(systemName: toast.isError ? "xmark.octagon.fill" : "checkmark.circle.fill")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(toast.isError ? AgPalette.red : AgPalette.cyan)

                Text(toast.text)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(AgPalette.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AgPalette.cardElevated.opacity(0.96))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        toast.isError ? AgPalette.red.opacity(0.55) : AgPalette.cyan.opacity(0.45),
                        lineWidth: 1
                    )
            )
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
    }
}
