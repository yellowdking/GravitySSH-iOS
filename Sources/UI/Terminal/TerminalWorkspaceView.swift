import SwiftUI
import UIKit

struct TerminalWorkspaceView: View {
    @ObservedObject var vm: AppViewModel

    @State private var showMoreKeys = false
    @State private var showSearch = false
    @State private var monitorCollapsed = false
    @State private var showSftpSheet = false
    @State private var quickDrawerTab: Int?
    @State private var keyboardFocused = false
    @State private var liveFontSize: CGFloat = 14
    @State private var dismissedInputLine: String?
    @State private var cellWidth: CGFloat = 8.4
    @State private var cellHeight: CGFloat = 18
    @State private var canvasSize: CGSize = .zero

    private var activeSession: SessionInfo? {
        if let activeId = vm.activeSessionId,
           let match = vm.sessions.first(where: { $0.sessionId == activeId }) {
            return match
        }
        return vm.sessions.first
    }

    var body: some View {
        ZStack {
            AgPalette.bg.ignoresSafeArea()

            if let session = activeSession {
                VStack(spacing: 0) {
                    SessionTabsStripView(
                        sessions: vm.sessions,
                        activeSessionId: session.sessionId,
                        onSelect: { vm.selectSession($0) },
                        onClose: { sid in Task { await vm.disconnect(sessionId: sid) } },
                        onAddHost: { vm.selectedTab = .servers }
                    )

                    if let ctrl = vm.terminalControllers[session.sessionId] {
                        ActiveTerminalSessionContainer(
                            vm: vm,
                            session: session,
                            ctrl: ctrl,
                            showMoreKeys: $showMoreKeys,
                            showSearch: $showSearch,
                            monitorCollapsed: $monitorCollapsed,
                            showSftpSheet: $showSftpSheet,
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
                            onReconnect: { Task { await vm.reconnect(sessionId: session.sessionId) } },
                            onClose: { Task { await vm.disconnect(sessionId: session.sessionId) } }
                        )
                    }
                }
                .sheet(isPresented: $showSftpSheet) {
                    let sftpStart = vm.settings.sftpFollowTerminal
                        ? vm.currentRemoteDir(for: session.sessionId)
                        : session.homeDir
                    SftpSheetView(vm: vm, session: session, initialPath: sftpStart)
                }
                    .sheet(
                        isPresented: Binding(get: { quickDrawerTab != nil }, set: { if !$0 { quickDrawerTab = nil } })
                    ) {
                        TerminalQuickDrawerSheet(
                            vm: vm,
                            sessionId: session.sessionId,
                            initialTab: quickDrawerTab ?? 0
                        ) { cmd, autoExec in
                            if autoExec {
                                vm.executeTerminalCommand(sessionId: session.sessionId, command: cmd)
                            } else {
                                vm.fillTerminalInput(sessionId: session.sessionId, text: cmd)
                            }
                        }
                    }
                    .onChange(of: session.sftpReady) { ready in
                        if ready && vm.pendingAutoOpenSftpSessionId == session.sessionId {
                            vm.pendingAutoOpenSftpSessionId = nil
                            keyboardFocused = false
                            AgKeyboard.dismiss()
                            showSftpSheet = true
                        }
                    }
                    .onAppear {
                        if session.sftpReady && vm.pendingAutoOpenSftpSessionId == session.sessionId {
                            vm.pendingAutoOpenSftpSessionId = nil
                            keyboardFocused = false
                            AgKeyboard.dismiss()
                            showSftpSheet = true
                        }
                    }
            } else {
                AgEmptyState(icon: "terminal", title: "暂无会话", actionTitle: "选择主机") {
                    vm.selectedTab = .servers
                }
            }
        }
        .onAppear { liveFontSize = CGFloat(vm.settings.terminalFontSize) }
        .onChange(of: vm.settings.terminalFontSize) { liveFontSize = CGFloat($0) }
    }
}

private struct ActiveTerminalSessionContainer: View {
    @ObservedObject var vm: AppViewModel
    let session: SessionInfo
    @ObservedObject var ctrl: TerminalSessionController

    @Binding var showMoreKeys: Bool
    @Binding var showSearch: Bool
    @Binding var monitorCollapsed: Bool
    @Binding var showSftpSheet: Bool
    @Binding var quickDrawerTab: Int?
    @Binding var keyboardFocused: Bool
    @Binding var liveFontSize: CGFloat
    @Binding var dismissedInputLine: String?
    @Binding var cellWidth: CGFloat
    @Binding var cellHeight: CGFloat
    @Binding var canvasSize: CGSize

    private var shouldShowAutocomplete: Bool {
        vm.settings.autocompleteEnabled
            && !ctrl.alternateScreen
            && ctrl.scrollOffset == 0
            && ctrl.selection == nil
            && !ctrl.currentInputLine.isEmpty
            && dismissedInputLine != ctrl.currentInputLine
            && !vm.completions.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            TerminalToolbarView(
                showSearch: showSearch,
                showMonitor: vm.settings.monitorBarEnabled && !monitorCollapsed,
                monitorAvailable: vm.settings.monitorBarEnabled,
                keyboardVisible: keyboardFocused,
                touchMode: vm.touchMode,
                touchSensitivity: vm.touchSensitivity,
                isAltScreen: ctrl.alternateScreen,
                showMoreKeys: showMoreKeys,
                ctrlActive: ctrl.ctrlActive,
                altActive: ctrl.altActive,
                onOpenSftp: {
                    if session.isConnected {
                        keyboardFocused = false
                        AgKeyboard.dismiss()
                        showSftpSheet = true
                    } else {
                        vm.showToast("会话未连接", isError: true)
                    }
                },
                onOpenQuickDrawer: {
                    keyboardFocused = false
                    AgKeyboard.dismiss()
                    quickDrawerTab = $0
                },
                onPaste: performClipboardPaste,
                onToggleSearch: {
                    showSearch.toggle()
                    if !showSearch { ctrl.updateSearchQuery("") }
                },
                onToggleMonitor: {
                    withAnimation(.easeInOut(duration: 0.16)) { monitorCollapsed.toggle() }
                },
                onReconnect: { Task { await vm.reconnect(sessionId: session.sessionId) } },
                onDisconnect: { Task { await vm.disconnect(sessionId: session.sessionId) } },
                onToggleKeyboard: { keyboardFocused.toggle() },
                onCycleTouchMode: { vm.setTouchMode(vm.touchMode.next()) },
                onCycleTouchSensitivity: { vm.setTouchSensitivity(vm.touchSensitivity.next()) },
                onToggleMoreKeys: {
                    withAnimation(.easeInOut(duration: 0.16)) { showMoreKeys.toggle() }
                },
                onToggleCtrl: { ctrl.toggleCtrl() },
                onToggleAlt: { ctrl.toggleAlt() },
                onSendKey: { key in
                    ctrl.selection = nil
                    ctrl.sendKey(key)
                },
                onSendRawSequence: { seq in
                    ctrl.selection = nil
                    ctrl.sendRawString(seq)
                },
                onSendText: { text in
                    ctrl.selection = nil
                    ctrl.sendText(text)
                }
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

            if vm.settings.monitorBarEnabled, !monitorCollapsed, let metrics = vm.sessionMetrics[session.sessionId] {
                Divider().overlay(AgPalette.border)
                MonitorBarView(metrics: metrics)
            }

            Divider().overlay(AgPalette.border)

            ZStack(alignment: .topLeading) {
                TerminalRenderRepresentable(
                    controller: ctrl,
                    fontSize: liveFontSize,
                    autoSwitchEnglishIme: vm.settings.autoSwitchEnglishIme,
                    pasteGuardEnabled: vm.settings.pasteGuardEnabled,
                    touchMode: vm.touchMode,
                    touchSensitivity: vm.touchSensitivity,
                    touchInertiaEnabled: vm.touchInertiaEnabled,
                    keyboardFocused: $keyboardFocused,
                    onResize: { cols, rows in vm.resizeTerminal(sessionId: session.sessionId, cols: cols, rows: rows) },
                    onFontSizeChanged: { liveFontSize = $0 },
                    onFontSizeCommitted: { finalInt in
                        if finalInt != vm.settings.terminalFontSize {
                            var updated = vm.settings
                            updated.terminalFontSize = finalInt
                            Task { await vm.updateSettings(updated) }
                        }
                    },
                    onCanvasMetrics: { cw, ch, sz in cellWidth = cw; cellHeight = ch; canvasSize = sz },
                    onCopySelection: copyActiveSelection,
                    onRequestPaste: performClipboardPaste,
                    onToggleSearch: {
                        showSearch.toggle()
                        if !showSearch { ctrl.updateSearchQuery("") }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let sample = ctrl.velocityBadge {
                    TouchVelocityBadgeView(zoneLabel: sample.zoneLabel, gain: sample.gain)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .topTrailing)
                        .allowsHitTesting(false)
                }

                if shouldShowAutocomplete {
                    AutocompletePopupView(
                        suggestions: vm.completions,
                        inputLine: ctrl.currentInputLine,
                        cursorRow: ctrl.snapshot.cursorRow,
                        cursorCol: ctrl.snapshot.cursorCol,
                        cellWidth: cellWidth,
                        cellHeight: cellHeight,
                        canvasSize: canvasSize,
                        padX: TerminalCanvasUIView.padX,
                        padY: TerminalCanvasUIView.padY,
                        onSelect: { item in
                            dismissedInputLine = (item.insertText.hasSuffix("/") || item.insertText.hasSuffix(" ")) ? nil : item.insertText
                            ctrl.applyCompletion(item)
                            vm.clearCompletions()
                        },
                        onDismiss: { dismissedInputLine = ctrl.currentInputLine }
                    )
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
                        AgHaptics.lightTap()
                        ctrl.scrollToBottom()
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
                        Task { await vm.reconnect(sessionId: session.sessionId) }
                    }
                }
            }

            Divider().overlay(AgPalette.border)

            if ctrl.nanoDetected && ctrl.alternateScreen {
                NanoQuickActionBar(
                    onSendCtrl: { ctrl.sendCtrl($0) },
                    onSendRaw: { ctrl.sendRawString($0) }
                )
                Divider().overlay(AgPalette.border)
            }

            ExtraKeysBarView(
                onSendArrow: { sendExtraArrow($0) },
                onSendKey: { key in ctrl.selection = nil; ctrl.sendKey(key) },
                onSendText: { text in ctrl.selection = nil; ctrl.sendText(text) }
            )
        }
        .task(id: session.sessionId) {
            while !Task.isCancelled {
                if vm.settings.monitorBarEnabled && !monitorCollapsed {
                    await vm.pollMetricsIfNeeded(sessionId: session.sessionId)
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { quickDrawerTab == nil && !showSftpSheet && ctrl.pendingPasteText != nil && ctrl.pendingPasteInspection != nil },
                set: { if !$0 { ctrl.cancelPendingPaste() } }
            )
        ) {
            if let raw = ctrl.pendingPasteText, let insp = ctrl.pendingPasteInspection {
                PasteGuardSheet(
                    rawText: raw,
                    inspection: insp,
                    bracketedPaste: ctrl.bracketedPaste,
                    onConfirmText: { approvedText in
                        ctrl.confirmPendingPaste(approvedText: approvedText)
                    },
                    onCancel: { ctrl.cancelPendingPaste() }
                )
            }
        }
    }

    private func sendExtraArrow(_ dir: CursorDir) {
        ctrl.selection = nil
        ctrl.scrollToBottom()
        if ctrl.ctrlActive || ctrl.altActive {
            let mod = 1 + (ctrl.altActive ? 2 : 0) + (ctrl.ctrlActive ? 4 : 0)
            if ctrl.ctrlActive { ctrl.toggleCtrl() }
            if ctrl.altActive { ctrl.toggleAlt() }
            let code: String
            switch dir {
            case .up: code = "A"
            case .down: code = "B"
            case .right: code = "C"
            case .left: code = "D"
            }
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
        vm.showToast("已复制")
    }

    private func performClipboardPaste() {
        guard let raw = UIPasteboard.general.string, !raw.isEmpty else {
            vm.showToast("剪贴板为空", isError: true)
            return
        }
        ctrl.selection = nil
        ctrl.scrollToBottom()
        ctrl.handlePaste(raw, pasteGuardEnabled: vm.settings.pasteGuardEnabled)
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
