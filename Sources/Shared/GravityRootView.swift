import Combine
import SwiftUI
import UIKit

struct GravityRootView: View {
    @EnvironmentObject private var app: AppCoordinator
    @EnvironmentObject private var lock: LockStore
    @EnvironmentObject private var terminal: TerminalStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: ToastCenter
    @State private var keyboardVisible = false

    private var activeSessionBadgeCount: Int {
        terminal.sessions.filter { session in
            let s = session.status.lowercased()
            return s == "connected" || s == "connecting"
        }.count
    }

    var body: some View {
        let activeSkin = settingsStore.activeSkin
        ZStack(alignment: .top) {
            AgWorkspaceBackgroundView(skin: activeSkin)

            Group {
                if app.isInitializing {
                    SplashLoadingView(skin: activeSkin)
                } else if lock.lockState.locked {
                    VaultLockView()
                } else {
                    mainTabScaffold
                }
            }
            .id(activeSkin)

            if let toast = toastCenter.toast {
                FloatingToastBanner(toast: toast) {
                    withAnimation(.easeOut(duration: 0.18)) {
                        toastCenter.dismiss(toast.id)
                    }
                }
                .padding(.top, 8)
                .padding(.horizontal, 16)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(100)
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: toastCenter.toast)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            let nextVisible = AgKeyboard.overlapHeight(for: note) > 60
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
        TabView(selection: $router.selectedTab) {
            ServersView()
                .toolbar(keyboardVisible ? .hidden : .visible, for: .tabBar)
                .tabItem {
                    Label("主机", systemImage: "server.rack")
                }
                .tag(AppTab.servers)

            TerminalWorkspaceView()
                .toolbar(keyboardVisible ? .hidden : .visible, for: .tabBar)
                .tabItem {
                    Label("终端", systemImage: "terminal")
                }
                .badge(activeSessionBadgeCount > 0 ? activeSessionBadgeCount : 0)
                .tag(AppTab.terminal)

            SettingsView()
                .toolbar(keyboardVisible ? .hidden : .visible, for: .tabBar)
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
                .tag(AppTab.settings)
        }
        .tint(settingsStore.activeSkin.isLight ? AgPalette.indigo : AgPalette.cyan)
    }
}

private struct SplashLoadingView: View {
    let skin: AgSkin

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
        .background(AgWorkspaceBackgroundView(skin: skin))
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
            .background {
                if AgPalette.currentSkin.isGlass {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.white.opacity(0.62))
                        )
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(AgPalette.cardElevated.opacity(0.96))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: AgPalette.currentSkin.isGlass ? 14 : 12, style: .continuous)
                    .strokeBorder(
                        toast.isError ? AgPalette.red.opacity(0.55) : (AgPalette.currentSkin.isGlass ? AgPalette.indigo.opacity(0.45) : AgPalette.cyan.opacity(0.45)),
                        lineWidth: 1
                    )
            )
            .shadow(
                color: AgPalette.currentSkin.isGlass ? Color(red: 0.05, green: 0.23, blue: 0.48).opacity(0.14) : .black.opacity(0.35),
                radius: 10,
                y: 4
            )
        }
        .buttonStyle(.plain)
    }
}
