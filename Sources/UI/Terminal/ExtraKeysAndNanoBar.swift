import SwiftUI

struct ExtraKeysBarView: View {
    let onSendArrow: (CursorDir) -> Void
    let onSendSequence: (String) -> Void

    private struct CompactKeyItem: Identifiable {
        let id: String
        let label: String
        let seq: String
        let arrow: CursorDir?
    }

    private let compactKeys: [CompactKeyItem] = [
        CompactKeyItem(id: "slash", label: "/", seq: "/", arrow: nil),
        CompactKeyItem(id: "left", label: "←", seq: "", arrow: .left),
        CompactKeyItem(id: "up", label: "↑", seq: "", arrow: .up),
        CompactKeyItem(id: "down", label: "↓", seq: "", arrow: .down),
        CompactKeyItem(id: "right", label: "→", seq: "", arrow: .right),
        CompactKeyItem(id: "esc", label: "ESC", seq: "\u{1B}", arrow: nil)
    ]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(compactKeys) { key in
                Button {
                    AgHaptics.selectionTick()
                    if let dir = key.arrow {
                        onSendArrow(dir)
                    } else {
                        onSendSequence(key.seq)
                    }
                } label: {
                    Text(key.label)
                        .font(AgFont.mono(key.arrow != nil ? 14.5 : 12, weight: (key.arrow != nil || key.label == "/") ? .bold : .medium))
                        .foregroundColor(AgPalette.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(AgPalette.cardElevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(AgPalette.border, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(AgPalette.surface)
    }
}

struct ExpandedFunctionKeysPanel: View {
    let ctrlActive: Bool
    let altActive: Bool
    let onToggleCtrl: () -> Void
    let onToggleAlt: () -> Void
    let onSendSequence: (String) -> Void

    private struct FnKeySpec: Identifiable {
        let id: String
        let label: String
        var seq: String = ""
        var isCtrl: Bool = false
        var isAlt: Bool = false
        var isDanger: Bool = false
    }

    private let row1: [FnKeySpec] = [
        FnKeySpec(id: "tab", label: "TAB", seq: "\t"),
        FnKeySpec(id: "ctrl", label: "CTRL", isCtrl: true),
        FnKeySpec(id: "alt", label: "ALT", isAlt: true),
        FnKeySpec(id: "c", label: "^C", seq: "\u{03}", isDanger: true),
        FnKeySpec(id: "d", label: "^D", seq: "\u{04}"),
        FnKeySpec(id: "z", label: "^Z", seq: "\u{1A}"),
        FnKeySpec(id: "l", label: "^L", seq: "\u{0C}")
    ]

    private let row2: [FnKeySpec] = [
        FnKeySpec(id: "pipe", label: "|", seq: "|"),
        FnKeySpec(id: "dash", label: "-", seq: "-"),
        FnKeySpec(id: "tilde", label: "~", seq: "~"),
        FnKeySpec(id: "home", label: "HOME", seq: "\u{1B}[H"),
        FnKeySpec(id: "end", label: "END", seq: "\u{1B}[F"),
        FnKeySpec(id: "pgup", label: "PGUP", seq: "\u{1B}[5~"),
        FnKeySpec(id: "pgdn", label: "PGDN", seq: "\u{1B}[6~")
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
                    } else {
                        onSendSequence(key.seq)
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
