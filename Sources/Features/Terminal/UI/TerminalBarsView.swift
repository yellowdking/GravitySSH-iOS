import SwiftUI

struct SessionTabsStripView: View {
    let sessions: [SessionInfo]
    let activeSessionId: String?
    let onSelect: (String) -> Void
    let onClose: (String) -> Void
    let onAddHost: () -> Void

    var body: some View {
        let isGlass = AgPalette.currentSkin.isGlass
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(sessions) { session in
                    let isSelected = session.sessionId == activeSessionId
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor(for: session.status))
                            .frame(width: 7, height: 7)

                        Text(session.serverName.isEmpty ? session.host : session.serverName)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            .foregroundColor(isSelected ? AgPalette.textPrimary : AgPalette.textSecondary)
                            .lineLimit(1)

                        Button {
                            AgHaptics.lightTap()
                            onClose(session.sessionId)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(AgPalette.textMuted)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.leading, 9)
                    .padding(.trailing, 4)
                    .frame(height: 32)
                    .background {
                        if isGlass {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(.ultraThinMaterial)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(isSelected ? Color.white.opacity(0.68) : Color.white.opacity(0.30))
                                )
                        } else {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? AgPalette.cardElevated : AgPalette.card)
                        }
                    }
                    .overlay {
                        if isGlass && !isSelected {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(AgLiquidGlassStyle.controlMeniscusRim, lineWidth: 1)
                        } else {
                            RoundedRectangle(cornerRadius: isGlass ? 9 : 8, style: .continuous)
                                .strokeBorder(isSelected ? AgPalette.indigo : AgPalette.border, lineWidth: isSelected ? 1.2 : 1)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: isGlass ? 9 : 8, style: .continuous))
                    .onTapGesture {
                        AgHaptics.selectionTick()
                        onSelect(session.sessionId)
                    }
                }

                Button {
                    AgHaptics.lightTap()
                    onAddHost()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(AgPalette.textSecondary)
                        .frame(width: 30, height: 32)
                        .background {
                            if isGlass {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(.ultraThinMaterial)
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.32)))
                            } else {
                                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AgPalette.card)
                            }
                        }
                        .overlay {
                            if isGlass {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(AgLiquidGlassStyle.controlMeniscusRim, lineWidth: 1)
                            } else {
                                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(AgPalette.border, lineWidth: 1)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
        .background {
            if isGlass {
                Rectangle().fill(.ultraThinMaterial).overlay(Color.white.opacity(0.26))
            } else {
                AgPalette.surface
            }
        }
    }

    private func statusColor(for status: String) -> Color {
        switch status.lowercased() {
        case "connected": return AgPalette.green
        case "connecting", "reconnecting": return AgPalette.amber
        case "error": return AgPalette.red
        default: return AgPalette.textMuted
        }
    }
}

struct TerminalToolbarView: View {
    let showSearch: Bool
    let showMonitor: Bool
    let monitorAvailable: Bool
    let keyboardVisible: Bool
    let touchMode: TouchCursorMode
    let touchSensitivity: TouchSensitivity
    let isAltScreen: Bool
    let showMoreKeys: Bool
    let ctrlActive: Bool
    let altActive: Bool
    let canBroadcast: Bool
    let broadcastEnabled: Bool
    var runningTunnelCount: Int = 0
    var sessionProxyEnabled: Bool = false
    var sessionProxyListenPort: Int = 0
    var sessionProxyToggling: Bool = false
    var onToggleSessionProxy: () -> Void = {}
    let onOpenSftp: () -> Void
    let onOpenOps: () -> Void
    let onOpenTunnels: () -> Void
    let onOpenQuickDrawer: (Int) -> Void
    let onPaste: () -> Void
    let onToggleSearch: () -> Void
    let onToggleMonitor: () -> Void
    let onToggleBroadcast: () -> Void
    let onReconnect: () -> Void
    let onDisconnect: () -> Void
    let onToggleKeyboard: () -> Void
    let onCycleTouchMode: () -> Void
    let onCycleTouchSensitivity: () -> Void
    let onToggleMoreKeys: () -> Void
    let onToggleCtrl: () -> Void
    let onToggleAlt: () -> Void
    let onSendKey: (TerminalSpecialKey) -> Void
    let onSendRawSequence: (String) -> Void
    let onSendText: (String) -> Void

    private var cursorModeEffective: Bool {
        touchMode == .cursor || (touchMode == .auto && isAltScreen)
    }

    private var touchModeLabel: String {
        switch touchMode {
        case .auto: return isAltScreen ? "触控: 光标" : "触控: 滚屏"
        case .cursor: return "触控: 光标"
        case .scroll: return "触控: 滚屏"
        }
    }

    private var sensitivityColor: Color {
        switch touchSensitivity {
        case .fine: return AgPalette.cyan
        case .standard: return AgPalette.indigoLight
        case .fast: return AgPalette.amber
        }
    }

    private var fnPillTitle: String {
        let mod = "\(ctrlActive ? "C" : "")\(altActive ? "A" : "")"
        let arrow = showMoreKeys ? "▴" : "▾"
        return mod.isEmpty ? "功能键 \(arrow)" : "功能键·\(mod) \(arrow)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                iconButton("folder", tint: AgPalette.cyan, action: onOpenSftp)
                iconButton("bolt.fill", tint: AgPalette.indigoLight) { onOpenQuickDrawer(0) }
                iconButton("clock.arrow.circlepath", tint: AgPalette.textSecondary) { onOpenQuickDrawer(2) }
                iconButton("doc.on.clipboard", tint: AgPalette.textPrimary, action: onPaste)
                iconButton("magnifyingglass", tint: showSearch ? AgPalette.cyan : AgPalette.textSecondary, action: onToggleSearch)
                if monitorAvailable {
                    iconButton("waveform.path.ecg", tint: showMonitor ? AgPalette.green : AgPalette.textMuted, action: onToggleMonitor)
                }

                Spacer(minLength: 4)

                iconButton("arrow.clockwise", tint: AgPalette.textSecondary, action: onReconnect)
                iconButton("power", tint: AgPalette.red.opacity(0.85), action: onDisconnect)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    pillButton(
                        icon: "keyboard", dotColor: nil, text: "键盘",
                        active: keyboardVisible, activeColor: AgPalette.cyan, action: onToggleKeyboard
                    )

                    if canBroadcast {
                        pillButton(
                            icon: "dot.radiowaves.left.and.right", dotColor: nil, text: "广播",
                            active: broadcastEnabled, activeColor: AgPalette.amber, action: onToggleBroadcast
                        )
                    }

                    pillButton(
                        icon: "gauge.with.needle", dotColor: nil, text: "运维",
                        active: false, activeColor: AgPalette.cyan, action: onOpenOps
                    )

                    pillButton(
                        icon: "network",
                        dotColor: nil,
                        text: sessionProxyEnabled && sessionProxyListenPort > 0
                            ? "代理 :\(sessionProxyListenPort)"
                            : "会话代理",
                        active: sessionProxyEnabled,
                        activeColor: AgPalette.cyan,
                        action: onToggleSessionProxy
                    )
                    .opacity(sessionProxyToggling ? 0.65 : 1.0)
                    .disabled(sessionProxyToggling)

                    pillButton(
                        icon: "point.3.connected.trianglepath.dotted", dotColor: nil,
                        text: runningTunnelCount > 0 ? "隧道 \(runningTunnelCount)" : "隧道",
                        active: runningTunnelCount > 0, activeColor: AgPalette.green,
                        action: onOpenTunnels
                    )

                    pillButton(
                        icon: nil, dotColor: cursorModeEffective ? AgPalette.cyan : AgPalette.textMuted,
                        text: touchModeLabel, active: cursorModeEffective, activeColor: AgPalette.indigo,
                        action: onCycleTouchMode
                    )

                    pillButton(
                        icon: nil, dotColor: sensitivityColor, text: "速度: \(touchSensitivity.label)",
                        active: false, activeColor: sensitivityColor, action: onCycleTouchSensitivity
                    )

                    pillButton(
                        icon: nil,
                        dotColor: (ctrlActive || altActive) ? AgPalette.cyan : (showMoreKeys ? AgPalette.indigoLight : AgPalette.textMuted),
                        text: fnPillTitle, active: showMoreKeys || ctrlActive || altActive,
                        activeColor: AgPalette.indigo, action: onToggleMoreKeys
                    )
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
            }

            if showMoreKeys {
                Divider().overlay(AgPalette.border)
                ExpandedFunctionKeysPanel(
                    ctrlActive: ctrlActive,
                    altActive: altActive,
                    onToggleCtrl: onToggleCtrl,
                    onToggleAlt: onToggleAlt,
                    onSendKey: onSendKey,
                    onSendRawSequence: onSendRawSequence,
                    onSendText: onSendText
                )
            }
        }
        .background {
            if AgPalette.currentSkin.isGlass {
                Rectangle().fill(.ultraThinMaterial).overlay(Color.white.opacity(0.28))
            } else {
                AgPalette.surface
            }
        }
    }

    private func iconButton(_ systemName: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            AgHaptics.lightTap()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundColor(tint)
                .frame(width: 33, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pillButton(
        icon: String?,
        dotColor: Color?,
        text: String,
        active: Bool,
        activeColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            AgHaptics.selectionTick()
            action()
        } label: {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(active ? activeColor : AgPalette.textPrimary)
                } else if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                }
                Text(text)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(active ? AgPalette.textPrimary : AgPalette.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .frame(height: 27)
            .background {
                if AgPalette.currentSkin.isGlass && !active {
                    Capsule(style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay(Capsule(style: .continuous).fill(Color.white.opacity(0.34)))
                } else if AgPalette.currentSkin.isGlass && active {
                    Capsule(style: .continuous)
                        .fill(activeColor.opacity(0.18))
                } else {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(active ? activeColor.opacity(0.2) : AgPalette.cardElevated)
                }
            }
            .overlay {
                if AgPalette.currentSkin.isGlass && !active {
                    Capsule(style: .continuous)
                        .strokeBorder(AgLiquidGlassStyle.controlMeniscusRim, lineWidth: 1)
                } else if AgPalette.currentSkin.isGlass && active {
                    Capsule(style: .continuous)
                        .strokeBorder(activeColor.opacity(0.68), lineWidth: 1)
                } else {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(active ? activeColor.opacity(0.7) : AgPalette.border, lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct TerminalSearchBarView: View {
    @Binding var query: String
    let matchCount: Int
    let activeIndex: Int
    let onPrev: () -> Void
    let onNext: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundColor(AgPalette.cyan)

            TextField("查找内容", text: $query)
                .font(AgFont.mono(13))
                .foregroundColor(AgPalette.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)

            if !query.isEmpty {
                Text(matchCount > 0 ? "\(activeIndex + 1)/\(matchCount)" : "0")
                    .font(AgFont.mono(11.5))
                    .foregroundColor(matchCount > 0 ? AgPalette.cyan : AgPalette.textMuted)

                Button(action: onPrev) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(AgPalette.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(matchCount == 0)

                Button(action: onNext) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(AgPalette.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(matchCount == 0)
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(AgPalette.textMuted)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(AgPalette.card)
    }
}

struct MonitorBarView: View {
    let metrics: HostMetrics
    var onTap: (() -> Void)? = nil

    var body: some View {
        if metrics.supported {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    metricPill("RTT", "\(metrics.latencyMs)ms", latencyColor(metrics.latencyMs))
                    metricPill("CPU", formatPct(metrics.cpuPercent), pctColor(metrics.cpuPercent))
                    metricPill(
                        "RAM",
                        "\(formatPct(metrics.memPercent)) \(metrics.memUsedMb)/\(metrics.memTotalMb)M",
                        pctColor(metrics.memPercent)
                    )
                    metricPill("DISK", formatPct(metrics.diskPercent), pctColor(metrics.diskPercent))
                    metricPill("NET", "↓\(formatRate(metrics.netRxKbps)) ↑\(formatRate(metrics.netTxKbps))", AgPalette.cyan)
                    metricPill(
                        "LOAD",
                        String(format: "%.2f/%dc", metrics.load1, max(1, metrics.cores)),
                        metrics.load1 > Double(max(1, metrics.cores)) ? AgPalette.amber : AgPalette.textSecondary
                    )
                    if metrics.hasGpu {
                        metricPill("GPU", formatPct(metrics.gpuUtil), AgPalette.violet)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .background(AgPalette.card)
            .contentShape(Rectangle())
            .onTapGesture {
                if let onTap {
                    AgHaptics.lightTap()
                    onTap()
                }
            }
        }
    }

    private func metricPill(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(AgFont.mono(10, weight: .medium))
                .foregroundColor(AgPalette.textMuted)
            Text(value)
                .font(AgFont.mono(10, weight: .semibold))
                .foregroundColor(color)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(AgPalette.cardElevated))
    }

    private func pctColor(_ pct: Double) -> Color {
        if pct >= 85 { return AgPalette.red }
        if pct >= 65 { return AgPalette.amber }
        return AgPalette.green
    }

    private func latencyColor(_ ms: Int64) -> Color {
        if ms >= 250 { return AgPalette.red }
        if ms >= 100 { return AgPalette.amber }
        return AgPalette.green
    }

    private func formatPct(_ pct: Double) -> String {
        String(format: "%.0f%%", min(100, max(0, pct)))
    }

    private func formatRate(_ kbps: Double) -> String {
        if kbps >= 1024 {
            return String(format: "%.1fM", kbps / 1024.0)
        }
        return String(format: "%.0fK", max(0, kbps))
    }
}
