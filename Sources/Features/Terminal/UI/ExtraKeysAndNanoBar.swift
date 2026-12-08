import SwiftUI

struct ExtraKeysBarView: View {
    let onSendArrow: (CursorDir) -> Void
    let onSendKey: (TerminalSpecialKey) -> Void
    let onSendText: (String) -> Void

    private struct CompactKeyItem: Identifiable {
        let id: String
        let label: String
        let text: String
        let arrow: CursorDir?
        let specialKey: TerminalSpecialKey?
    }

    private let compactKeys: [CompactKeyItem] = [
        CompactKeyItem(id: "slash", label: "/", text: "/", arrow: nil, specialKey: nil),
        CompactKeyItem(id: "left", label: "←", text: "", arrow: .left, specialKey: nil),
        CompactKeyItem(id: "up", label: "↑", text: "", arrow: .up, specialKey: nil),
        CompactKeyItem(id: "down", label: "↓", text: "", arrow: .down, specialKey: nil),
        CompactKeyItem(id: "right", label: "→", text: "", arrow: .right, specialKey: nil),
        CompactKeyItem(id: "esc", label: "ESC", text: "", arrow: nil, specialKey: .esc)
    ]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(compactKeys) { key in
                Button {
                    AgHaptics.selectionTick()
                    if let dir = key.arrow {
                        onSendArrow(dir)
                    } else if let special = key.specialKey {
                        onSendKey(special)
                    } else {
                        onSendText(key.text)
                    }
                } label: {
                    Text(key.label)
                        .font(AgFont.mono(key.arrow != nil ? 14.5 : 12, weight: (key.arrow != nil || key.label == "/") ? .bold : .medium))
                        .foregroundColor(AgPalette.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background {
                            if AgPalette.currentSkin.isGlass {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(.ultraThinMaterial)
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.36)))
                            } else {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(AgPalette.cardElevated)
                            }
                        }
                        .overlay {
                            if AgPalette.currentSkin.isGlass {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(AgLiquidGlassStyle.controlMeniscusRim, lineWidth: 1)
                            } else {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(AgPalette.border, lineWidth: 1)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background {
            if AgPalette.currentSkin.isGlass {
                Rectangle().fill(.ultraThinMaterial).overlay(Color.white.opacity(0.28))
            } else {
                AgPalette.surface
            }
        }
    }
}

struct ExpandedFunctionKeysPanel: View {
    let ctrlActive: Bool
    let altActive: Bool
    let onToggleCtrl: () -> Void
    let onToggleAlt: () -> Void
    let onSendKey: (TerminalSpecialKey) -> Void
    let onSendRawSequence: (String) -> Void
    let onSendText: (String) -> Void

    private struct FnKeySpec: Identifiable {
        let id: String
        let label: String
        var text: String = ""
        var rawSeq: String = ""
        var specialKey: TerminalSpecialKey? = nil
        var isCtrl: Bool = false
        var isAlt: Bool = false
        var isDanger: Bool = false
    }

    private let row1: [FnKeySpec] = [
        FnKeySpec(id: "tab", label: "TAB", specialKey: .tab),
        FnKeySpec(id: "ctrl", label: "CTRL", isCtrl: true),
        FnKeySpec(id: "alt", label: "ALT", isAlt: true),
        FnKeySpec(id: "c", label: "^C", rawSeq: "\u{03}", isDanger: true),
        FnKeySpec(id: "d", label: "^D", rawSeq: "\u{04}"),
        FnKeySpec(id: "z", label: "^Z", rawSeq: "\u{1A}"),
        FnKeySpec(id: "l", label: "^L", rawSeq: "\u{0C}")
    ]

    private let row2: [FnKeySpec] = [
        FnKeySpec(id: "pipe", label: "|", text: "|"),
        FnKeySpec(id: "dash", label: "-", text: "-"),
        FnKeySpec(id: "tilde", label: "~", text: "~"),
        FnKeySpec(id: "home", label: "HOME", specialKey: .home),
        FnKeySpec(id: "end", label: "END", specialKey: .end),
        FnKeySpec(id: "pgup", label: "PGUP", specialKey: .pageUp),
        FnKeySpec(id: "pgdn", label: "PGDN", specialKey: .pageDown)
    ]

    var body: some View {
        VStack(spacing: 4) {
            fnRow(row1)
            fnRow(row2)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(AgPalette.card)
    }

    private func fnRow(_ keys: [FnKeySpec]) -> some View {
        HStack(spacing: 4) {
            ForEach(keys) { key in
                let isActive = (key.isCtrl && ctrlActive) || (key.isAlt && altActive)
                let bgColor: Color = isActive
                    ? AgPalette.indigo
                    : (key.isDanger ? AgPalette.red.opacity(0.18) : AgPalette.cardElevated)
                let borderColor: Color = isActive
                    ? AgPalette.cyan
                    : (key.isDanger ? AgPalette.red.opacity(0.5) : AgPalette.border)
                let fgColor: Color = isActive
                    ? .white
                    : (key.isDanger ? AgPalette.red : AgPalette.textPrimary)

                Button {
                    AgHaptics.selectionTick()
                    if key.isCtrl {
                        onToggleCtrl()
                    } else if key.isAlt {
                        onToggleAlt()
                    } else if let special = key.specialKey {
                        onSendKey(special)
                    } else if !key.rawSeq.isEmpty {
                        onSendRawSequence(key.rawSeq)
                    } else {
                        onSendText(key.text)
                    }
                } label: {
                    Text(key.label)
                        .font(AgFont.mono(11, weight: isActive ? .bold : .medium))
                        .foregroundColor(fgColor)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 31)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(bgColor)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(borderColor, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct NanoQuickActionBar: View {
    let onSendCtrl: (Character) -> Void
    let onSendRaw: (String) -> Void

    private struct NanoItem: Identifiable {
        let id: String
        let key: String
        let label: String
        let ctrl: Character?
        let raw: String?
        let accent: Color?
    }

    private let items: [NanoItem] = [
        NanoItem(id: "o", key: "^O", label: "保存", ctrl: "O", raw: nil, accent: AgPalette.green),
        NanoItem(id: "x", key: "^X", label: "退出", ctrl: "X", raw: nil, accent: AgPalette.red),
        NanoItem(id: "w", key: "^W", label: "搜索", ctrl: "W", raw: nil, accent: nil),
        NanoItem(id: "k", key: "^K", label: "剪行", ctrl: "K", raw: nil, accent: nil),
        NanoItem(id: "u", key: "^U", label: "粘贴", ctrl: "U", raw: nil, accent: nil),
        NanoItem(id: "a", key: "^A", label: "行首", ctrl: "A", raw: nil, accent: nil),
        NanoItem(id: "e", key: "^E", label: "行尾", ctrl: "E", raw: nil, accent: nil),
        NanoItem(id: "line", key: "^_", label: "跳行", ctrl: nil, raw: "\u{1F}", accent: nil)
    ]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(items) { item in
                    let tint = item.accent
                    Button {
                        AgHaptics.selectionTick()
                        if let c = item.ctrl {
                            onSendCtrl(c)
                        } else if let raw = item.raw {
                            onSendRaw(raw)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(item.key)
                                .font(AgFont.mono(11, weight: .bold))
                                .foregroundColor(tint ?? AgPalette.cyan)
                            Text(item.label)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(AgPalette.textPrimary)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(tint?.opacity(0.15) ?? AgPalette.cardElevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(tint?.opacity(0.55) ?? AgPalette.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        .background(AgPalette.surface)
    }
}

struct TouchVelocityBadgeView: View {
    let zoneLabel: String
    let gain: CGFloat

    private var accentColor: Color {
        switch zoneLabel {
        case "精准": return AgPalette.cyan
        case "标准": return AgPalette.indigoLight
        case "加速": return AgPalette.amber
        default: return AgPalette.green
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(accentColor)
                .frame(width: 6, height: 6)
            Text(zoneLabel)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(AgPalette.textPrimary)
            Text(String(format: "%.1fx", Double(gain)))
                .font(AgFont.mono(11, weight: .bold))
                .foregroundColor(accentColor)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(AgPalette.card.opacity(0.92))
        )
        .overlay(
            Capsule()
                .strokeBorder(accentColor.opacity(0.65), lineWidth: 1)
        )
    }
}
