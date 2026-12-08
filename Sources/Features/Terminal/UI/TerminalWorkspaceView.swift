import SwiftUI
import UIKit

struct TerminalWorkspaceView: View {
    @EnvironmentObject private var app: AppCoordinator
    @EnvironmentObject private var terminal: TerminalStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var router: AppRouter

    @State private var showMoreKeys = false
    @State private var showSearch = false
    @State private var monitorCollapsed = false
    @State private var showSftpSheet = false
    @State private var showOpsSheet = false
    @State private var showTunnelsSheet = false
    @State private var quickDrawerTab: Int?
    @State private var keyboardFocused = false
    @State private var liveFontSize: CGFloat = 14
    @State private var dismissedInputLine: String?
    @State private var cellWidth: CGFloat = 8.4
    @State private var cellHeight: CGFloat = 18
    @State private var canvasSize: CGSize = .zero

    private var activeSession: SessionInfo? {
        if let activeId = terminal.activeSessionId,
           let match = terminal.sessions.first(where: { $0.sessionId == activeId }) {
            return match
        }
        return terminal.sessions.first
    }

    var body: some View {
        ZStack {
            AgWorkspaceBackgroundView(skin: settingsStore.activeSkin)

            if let session = activeSession {
                VStack(spacing: 0) {
                    SessionTabsStripView(
                        sessions: terminal.sessions,
                        activeSessionId: session.sessionId,
                        onSelect: { terminal.selectSession($0) },
                        onClose: { sid in Task { await terminal.disconnect(sessionId: sid) } },
                        onAddHost: { router.selectedTab = .servers }
                    )

                    if let ctrl = terminal.terminalControllers[session.sessionId] {
                        ActiveTerminalSessionContainer(
                            session: session,
                            ctrl: ctrl,
                            showMoreKeys: $showMoreKeys,
                            showSearch: $showSearch,
                            monitorCollapsed: $monitorCollapsed,
                            showSftpSheet: $showSftpSheet,
                            showOpsSheet: $showOpsSheet,
                            showTunnelsSheet: $showTunnelsSheet,
                            quickDrawerTab: $quickDrawerTab,
                            keyboardFocused: $keyboardFocused,
                            liveFontSize: $liveFontSize,
                            dismissedInputLine: $dismissedInputLine,
                            cellWidth: $cellWidth,
                            cellHeight: $cellHeight,
                            canvasSize: $canvasSize
                        )
                    } else {
                        PendingSessionPlaceholderView(
                            session: session,
                            onReconnect: { Task { await terminal.reconnect(sessionId: session.sessionId) } },
                            onClose: { Task { await terminal.disconnect(sessionId: session.sessionId) } }
                        )
                    }
                }
                .sheet(isPresented: $showSftpSheet) {
                    let sftpStart = settingsStore.settings.sftpFollowTerminal
                        ? terminal.currentRemoteDir(for: session.sessionId)
                        : session.homeDir
                    SftpSheetView(session: session, initialPath: sftpStart)
                        .injectStores(app)
                }
                .sheet(isPresented: $showOpsSheet) {
                    OpsDrawerSheet(session: session)
                        .injectStores(app)
                }
                .sheet(isPresented: $showTunnelsSheet) {
                    TunnelsView(initialServerId: session.serverId, presentedAsSheet: true)
                        .injectStores(app)
                }
                .sheet(
                    isPresented: Binding(get: { quickDrawerTab != nil }, set: { if !$0 { quickDrawerTab = nil } })
                ) {
                    TerminalQuickDrawerSheet(
                        sessionId: session.sessionId,
                        initialTab: quickDrawerTab ?? 0
                    ) { cmd, autoExec in
                        if autoExec {
                            toolsRunRawCommand(sessionId: session.sessionId, command: cmd)
                        } else {
                            toolsFillRawCommand(sessionId: session.sessionId, command: cmd)
                        }
                    }
                    .injectStores(app)
                }
                .onChange(of: session.sftpReady) { _ in
                    consumePendingAutoOpenSftpIfReady(for: session)
                }
                .onChange(of: session.sessionId) { _ in
                    consumePendingAutoOpenSftpIfReady(for: session)
                }
                .onChange(of: terminal.pendingAutoOpenSftpSessionId) { _ in
                    consumePendingAutoOpenSftpIfReady(for: session)
                }
                .onAppear {
                    consumePendingAutoOpenSftpIfReady(for: session)
                }
            } else {
                AgEmptyState(icon: "terminal", title: "暂无会话", actionTitle: "选择主机") {
                    router.selectedTab = .servers
                }
            }
        }
        .onAppear { liveFontSize = CGFloat(settingsStore.settings.terminalFontSize) }
        .onChange(of: settingsStore.settings.terminalFontSize) { liveFontSize = CGFloat($0) }
    }

    private func consumePendingAutoOpenSftpIfReady(for session: SessionInfo) {
        if session.sftpReady && terminal.pendingAutoOpenSftpSessionId == session.sessionId {
            terminal.pendingAutoOpenSftpSessionId = nil
            keyboardFocused = false
            AgKeyboard.dismiss()
            showSftpSheet = true
        }
    }

    private func toolsRunRawCommand(sessionId: String, command: String) {
        Task { await app.tools.runAdHocCommand(command, sessionId: sessionId, execute: true) }
    }

    private func toolsFillRawCommand(sessionId: String, command: String) {
        app.tools.fillAdHocCommand(command, sessionId: sessionId)
    }
}

private struct ActiveTerminalSessionContainer: View {
    @EnvironmentObject private var terminal: TerminalStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var tunnelsStore: TunnelsStore
    @EnvironmentObject private var toast: ToastCenter
    let session: SessionInfo
    @ObservedObject var ctrl: TerminalSessionController

    @Binding var showMoreKeys: Bool
    @Binding var showSearch: Bool
    @Binding var monitorCollapsed: Bool
    @Binding var showSftpSheet: Bool
    @Binding var showOpsSheet: Bool
    @Binding var showTunnelsSheet: Bool
    @Binding var quickDrawerTab: Int?
    @Binding var keyboardFocused: Bool
    @Binding var liveFontSize: CGFloat
    @Binding var dismissedInputLine: String?
    @Binding var cellWidth: CGFloat
    @Binding var cellHeight: CGFloat
    @Binding var canvasSize: CGSize

    private var shouldShowAutocomplete: Bool {
        settingsStore.settings.autocompleteEnabled && !ctrl.isTuiSuppressed && !ctrl.awaitingSecret
            && ctrl.scrollOffset == 0 && ctrl.selection == nil && !ctrl.currentInputLine.isEmpty
            && dismissedInputLine != ctrl.currentInputLine && !terminal.completions.isEmpty
    }

    @discardableResult
    private func acceptCompletionIfVisible(_ item: CompletionItem? = nil) -> Bool {
        guard shouldShowAutocomplete, let target = item ?? terminal.completions.first else { return false }
        dismissedInputLine = (target.insertText.hasSuffix("/") || target.insertText.hasSuffix(" ")) ? nil : target.insertText
        ctrl.cancelActiveImeComposition()
        terminal.clearCompletions()
        terminal.applyCompletion(target, sessionId: session.sessionId)
        return true
    }

    private var activeTunnelCount: Int {
        tunnelsStore.runningCount
    }

    private var activeBroadcastCount: Int {
        let targets = terminal.connectedBroadcastTargetIds
        return targets.contains(session.sessionId) ? targets.count : 0
    }

    private var activeRemoteProxy: RemoteProxyStatus {
        terminal.remoteProxyStatus(for: session.sessionId)
    }

    var body: some View {
        VStack(spacing: 0) {
            TerminalToolbarView(
                showSearch: showSearch,
                showMonitor: settingsStore.settings.monitorBarEnabled && !monitorCollapsed,
                monitorAvailable: settingsStore.settings.monitorBarEnabled,
                keyboardVisible: keyboardFocused,
                touchMode: settingsStore.touchMode,
                touchSensitivity: settingsStore.touchSensitivity,
                isAltScreen: ctrl.alternateScreen,
                showMoreKeys: showMoreKeys,
                ctrlActive: ctrl.ctrlActive,
                altActive: ctrl.altActive,
                canBroadcast: terminal.sessions.count >= 2,
                broadcastEnabled: terminal.broadcastEnabled,
                runningTunnelCount: activeTunnelCount,
                sessionProxyEnabled: activeRemoteProxy.enabled,
                sessionProxyListenPort: activeRemoteProxy.listenPort,
                sessionProxyToggling: terminal.togglingProxySessions.contains(session.sessionId),
                onToggleSessionProxy: {
                    if session.isConnected {
                        Task { await terminal.toggleSessionProxy(sessionId: session.sessionId) }
                    } else {
                        toast.show("会话未连接", isError: true)
                    }
                },
                onOpenSftp: { openConnectedSheet { showSftpSheet = true } },
                onOpenOps: { openConnectedSheet { showOpsSheet = true } },
                onOpenTunnels: { keyboardFocused = false; AgKeyboard.dismiss(); showTunnelsSheet = true },
                onOpenQuickDrawer: { keyboardFocused = false; AgKeyboard.dismiss(); quickDrawerTab = $0 },
                onPaste: performClipboardPaste,
                onToggleSearch: { showSearch.toggle(); if !showSearch { ctrl.updateSearchQuery("") } },
                onToggleMonitor: { withAnimation(.easeInOut(duration: 0.16)) { monitorCollapsed.toggle() } },
                onToggleBroadcast: { terminal.toggleBroadcast() },
                onReconnect: { Task { await terminal.reconnect(sessionId: session.sessionId) } },
                onDisconnect: { Task { await terminal.disconnect(sessionId: session.sessionId) } },
                onToggleKeyboard: { keyboardFocused.toggle() },
                onCycleTouchMode: { settingsStore.setTouchMode(settingsStore.touchMode.next()) },
                onCycleTouchSensitivity: { settingsStore.setTouchSensitivity(settingsStore.touchSensitivity.next()) },
                onToggleMoreKeys: { withAnimation(.easeInOut(duration: 0.16)) { showMoreKeys.toggle() } },
                onToggleCtrl: { ctrl.toggleCtrl() },
                onToggleAlt: { ctrl.toggleAlt() },
                onSendKey: { key in
                    ctrl.selection = nil
                    if key == .tab && acceptCompletionIfVisible() { return }
                    ctrl.sendKey(key)
                },
                onSendRawSequence: { seq in ctrl.selection = nil; ctrl.sendRawString(seq) },
                onSendText: { text in ctrl.selection = nil; ctrl.sendText(text) }
            )

            if showSearch {
                Divider().overlay(AgPalette.border)
                TerminalSearchBarView(
                    query: Binding(get: { ctrl.searchQuery }, set: { ctrl.updateSearchQuery($0) }),
                    matchCount: ctrl.searchMatches.count,
                    activeIndex: ctrl.activeSearchMatchIndex,
                    onPrev: { ctrl.previousSearchMatch() },
                    onNext: { ctrl.nextSearchMatch() },
                    onClose: { showSearch = false; ctrl.updateSearchQuery("") }
                )
            }

            if settingsStore.settings.monitorBarEnabled, !monitorCollapsed, let metrics = terminal.sessionMetrics[session.sessionId] {
                Divider().overlay(AgPalette.border)
                MonitorBarView(metrics: metrics) {
                    openConnectedSheet { showOpsSheet = true }
                }
            }

            if activeBroadcastCount >= 2 {
                Divider().overlay(AgPalette.amber.opacity(0.35))
                HStack(spacing: 6) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(AgPalette.amber)
                    Text("广播输入 · \(activeBroadcastCount) 台主机")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(AgPalette.amber)
                    Spacer()
                    Button("关闭") {
                        AgHaptics.lightTap()
                        terminal.broadcastEnabled = false
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(AgPalette.amber)
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(AgPalette.amber.opacity(0.14))
            }

            Divider().overlay(AgPalette.border)

            ZStack(alignment: .topLeading) {
                if settingsStore.activeSkin.isGlass {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .allowsHitTesting(false)
                }

                TerminalRenderRepresentable(
                    controller: ctrl,
                    fontSize: liveFontSize,
                    autoSwitchEnglishIme: settingsStore.settings.autoSwitchEnglishIme,
                    pasteGuardEnabled: settingsStore.settings.pasteGuardEnabled,
                    touchMode: settingsStore.touchMode,
                    touchSensitivity: settingsStore.touchSensitivity,
                    touchInertiaEnabled: settingsStore.touchInertiaEnabled,
                    keyboardFocused: $keyboardFocused,
                    onResize: { cols, rows in terminal.resizeTerminal(sessionId: session.sessionId, cols: cols, rows: rows) },
                    onFontSizeChanged: { liveFontSize = $0 },
                    onFontSizeCommitted: { finalInt in
                        if finalInt != settingsStore.settings.terminalFontSize {
                            var updated = settingsStore.settings
                            updated.terminalFontSize = finalInt
                            Task { await settingsStore.updateSettings(updated) }
                        }
                    },
                    onCanvasMetrics: { cw, ch, sz in cellWidth = cw; cellHeight = ch; canvasSize = sz },
                    onCopySelection: copyActiveSelection,
                    onRequestPaste: performClipboardPaste,
                    onToggleSearch: { showSearch.toggle(); if !showSearch { ctrl.updateSearchQuery("") } },
                    onAcceptTopCompletion: { acceptCompletionIfVisible() }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let sample = ctrl.velocityBadge {
                    TouchVelocityBadgeView(zoneLabel: sample.zoneLabel, gain: sample.gain)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .topTrailing)
                        .allowsHitTesting(false)
                }

                if let selection = ctrl.selection {
                    SelectionToolbarView(
                        selection: selection,
                        cellWidth: cellWidth,
                        cellHeight: cellHeight,
                        canvasSize: canvasSize,
                        padX: TerminalCanvasUIView.padX,
                        padY: TerminalCanvasUIView.padY,
                        onCopy: copyActiveSelection,
                        onSelectLine: { ctrl.selection = TerminalSelectionHelper.selectLine(snapshot: ctrl.snapshot, row: selection.start.row) },
                        onSelectAll: { ctrl.selection = TerminalSelectionHelper.selectAllVisible(snapshot: ctrl.snapshot) },
                        onDismiss: { ctrl.selection = nil }
                    )
                }

                if ctrl.scrollOffset > 0 {
                    Button {
                        AgHaptics.lightTap(); ctrl.scrollToBottom()
                    } label: {
                        Text("回到底部 ↓")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(AgPalette.cyan)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(AgPalette.cardElevated.opacity(0.95)))
                            .overlay(Capsule().strokeBorder(AgPalette.cyan.opacity(0.55), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }

                if !session.isConnected {
                    SessionDisconnectedOverlay(session: session) {
                        Task { await terminal.reconnect(sessionId: session.sessionId) }
                    }
                }
            }

            Divider().overlay(AgPalette.border)

            smartAutocompleteOrPromptBar

            if ctrl.nanoDetected && ctrl.alternateScreen {
                NanoQuickActionBar(onSendCtrl: { ctrl.sendCtrl($0) }, onSendRaw: { ctrl.sendRawString($0) })
                Divider().overlay(AgPalette.border)
            }

            ExtraKeysBarView(
                onSendArrow: { sendExtraArrow($0) },
                onSendKey: { key in
                    ctrl.selection = nil
                    if key == .tab && acceptCompletionIfVisible() { return }
                    ctrl.sendKey(key)
                },
                onSendText: { text in ctrl.selection = nil; ctrl.sendText(text) }
            )
        }
        .task(id: session.sessionId) {
            _ = try? await terminal.sessionProxyGetStatus(sessionId: session.sessionId)
            while !Task.isCancelled {
                if settingsStore.settings.monitorBarEnabled && !monitorCollapsed {
                    await terminal.pollMetricsIfNeeded(sessionId: session.sessionId)
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { quickDrawerTab == nil && !showSftpSheet && !showOpsSheet && !showTunnelsSheet && ctrl.pendingPasteText != nil && ctrl.pendingPasteInspection != nil },
                set: { if !$0 { ctrl.cancelPendingPaste() } }
            )
        ) {
            if let raw = ctrl.pendingPasteText, let insp = ctrl.pendingPasteInspection {
                PasteGuardSheet(
                    rawText: raw,
                    inspection: insp,
                    bracketedPaste: ctrl.bracketedPaste,
                    onConfirmText: { ctrl.confirmPendingPaste(approvedText: $0) },
                    onCancel: { ctrl.cancelPendingPaste() }
                )
            }
        }
    }

    @ViewBuilder
    private var smartAutocompleteOrPromptBar: some View {
        if let prog = terminal.activeComposeProgress(for: session.sessionId) {
            ComposeInlineProgressBarView(progress: prog)
            Divider().overlay(AgPalette.border)
        } else if shouldShowAutocomplete {
            AutocompletePopupView(
                suggestions: terminal.completions,
                inputLine: ctrl.currentInputLine,
                cursorRow: ctrl.snapshot.cursorRow,
                cursorCol: ctrl.snapshot.cursorCol,
                cellWidth: cellWidth,
                cellHeight: cellHeight,
                canvasSize: canvasSize,
                padX: TerminalCanvasUIView.padX,
                padY: TerminalCanvasUIView.padY,
                onSelect: { item in
                    _ = acceptCompletionIfVisible(item)
                },
                onDismiss: { dismissedInputLine = ctrl.currentInputLine }
            )
            Divider().overlay(AgPalette.border)
        } else if terminal.completions.isEmpty,
                  !ctrl.isTuiSuppressed,
                  let composePrompt = terminal.activeComposePrompt(for: session.sessionId) {
            ComposeUpdatePromptBarView(
                prompt: composePrompt,
                onDirectUpdate: {
                    Task { await terminal.runComposeUpdate(sessionId: session.sessionId, prompt: composePrompt, mode: "direct") }
                },
                onProxyUpdate: {
                    Task { await terminal.runComposeUpdate(sessionId: session.sessionId, prompt: composePrompt, mode: "proxy") }
                },
                onDismiss: {
                    terminal.dismissComposePrompt(sessionId: session.sessionId, dir: composePrompt.dir)
                }
            )
            Divider().overlay(AgPalette.border)
        } else if terminal.completions.isEmpty,
                  !ctrl.isTuiSuppressed,
                  let setipPrompt = terminal.activeSetipPrompt(for: session.sessionId) {
            SetipSyncPromptBarView(
                prompt: setipPrompt,
                isPushing: terminal.pushingSetipSessions.contains(session.sessionId),
                onPush: {
                    Task { await terminal.refreshAndPushSetipLists(sessionId: session.sessionId) }
                },
                onDismiss: {
                    terminal.dismissSetipPrompt(sessionId: session.sessionId)
                }
            )
            Divider().overlay(AgPalette.border)
        }
    }

    private func openConnectedSheet(_ open: () -> Void) {
        if session.isConnected {
            keyboardFocused = false
            AgKeyboard.dismiss()
            open()
        } else {
            toast.show("会话未连接", isError: true)
        }
    }

    private func sendExtraArrow(_ dir: CursorDir) {
        ctrl.selection = nil; ctrl.scrollToBottom()
        if ctrl.ctrlActive || ctrl.altActive {
            let mod = 1 + (ctrl.altActive ? 2 : 0) + (ctrl.ctrlActive ? 4 : 0)
            if ctrl.ctrlActive { ctrl.toggleCtrl() }
            if ctrl.altActive { ctrl.toggleAlt() }
            let code: String = (dir == .up ? "A" : (dir == .down ? "B" : (dir == .right ? "C" : "D")))
            ctrl.sendRawString("\u{1B}[1;\(mod)\(code)")
        } else {
            _ = ctrl.sendArrow(dir, repeat: 1)
        }
    }

    private func copyActiveSelection() {
        let selected = ctrl.selectedText()
        guard !selected.isEmpty else { return }
        UIPasteboard.general.string = selected
        ctrl.selection = nil
        toast.show("已复制")
    }

    private func performClipboardPaste() {
        guard let raw = UIPasteboard.general.string, !raw.isEmpty else {
            toast.show("剪贴板为空", isError: true)
            return
        }
        ctrl.selection = nil; ctrl.scrollToBottom()
        ctrl.handlePaste(raw, pasteGuardEnabled: settingsStore.settings.pasteGuardEnabled)
    }
}

private struct PendingSessionPlaceholderView: View {
    let session: SessionInfo
    let onReconnect: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            if session.isConnecting {
                ProgressView().progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                Text("正在连接 \(session.serverName.isEmpty ? session.host : session.serverName)")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundColor(AgPalette.textSecondary)
            } else {
                Text(session.error.isEmpty ? "连接已断开" : session.error)
                    .font(.system(size: 14))
                    .foregroundColor(AgPalette.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                HStack(spacing: 10) {
                    AgSecondaryButton(title: "关闭", action: onClose)
                    AgPrimaryButton(title: "重连", icon: "arrow.clockwise", action: onReconnect)
                }
                .frame(maxWidth: 240)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SessionDisconnectedOverlay: View {
    let session: SessionInfo
    let onReconnect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if session.isConnecting {
                ProgressView().progressViewStyle(CircularProgressViewStyle(tint: AgPalette.amber)).scaleEffect(0.85)
                Text("连接中").font(.system(size: 12.5, weight: .medium)).foregroundColor(AgPalette.amber)
            } else {
                Image(systemName: "bolt.slash.fill").font(.system(size: 12.5)).foregroundColor(AgPalette.red)
                Text(session.error.isEmpty ? "已断开" : session.error)
                    .font(.system(size: 12.5))
                    .foregroundColor(AgPalette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("重连", action: onReconnect)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(AgPalette.cyan)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(AgPalette.cardElevated.opacity(0.95)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(AgPalette.borderStrong, lineWidth: 1))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .top)
    }
}
