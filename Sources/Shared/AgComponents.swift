import SwiftUI
import UIKit

enum AgLiquidGlassStyle {
    static let cardSheen = LinearGradient(
        colors: [
            Color(red: 0.74, green: 0.79, blue: 0.85).opacity(0.32),
            Color(red: 0.68, green: 0.74, blue: 0.81).opacity(0.18),
            Color(red: 0.62, green: 0.70, blue: 0.79).opacity(0.28)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let cardMeniscusRim = LinearGradient(
        colors: [
            Color.white.opacity(0.66),
            Color.white.opacity(0.20),
            Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.22)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let controlMeniscusRim = LinearGradient(
        colors: [
            Color.white.opacity(0.58),
            Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.18)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let liquidBlueGel = LinearGradient(
        colors: [
            Color(red: 0x25 / 255.0, green: 0x78 / 255.0, blue: 0xDB / 255.0),
            Color(red: 0x0B / 255.0, green: 0x63 / 255.0, blue: 0xCE / 255.0),
            Color(red: 0x08 / 255.0, green: 0x52 / 255.0, blue: 0xB0 / 255.0)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    static let liquidRedGel = LinearGradient(
        colors: [
            Color(red: 0xFF / 255.0, green: 0x54 / 255.0, blue: 0x64 / 255.0),
            Color(red: 0xD7 / 255.0, green: 0x00 / 255.0, blue: 0x15 / 255.0),
            Color(red: 0xB0 / 255.0, green: 0x00 / 255.0, blue: 0x12 / 255.0)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    static let gelSpecularRim = LinearGradient(
        colors: [
            Color.white.opacity(0.62),
            Color.white.opacity(0.10)
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

struct AgCard<Content: View>: View {
    let borderColor: Color
    let padding: CGFloat
    let backgroundColor: Color
    private let hasCustomBorder: Bool
    private let content: Content

    init(
        borderColor: Color = AgPalette.border,
        padding: CGFloat = 14,
        backgroundColor: Color = AgPalette.card,
        @ViewBuilder content: () -> Content
    ) {
        self.borderColor = borderColor
        self.padding = padding
        self.backgroundColor = backgroundColor
        self.hasCustomBorder = (borderColor != AgPalette.border && borderColor != AgPalette.borderStrong)
        self.content = content()
    }

    var body: some View {
        let isGlass = AgPalette.currentSkin.isGlass
        let radius: CGFloat = isGlass ? 16 : 14
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isGlass {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(AgLiquidGlassStyle.cardSheen)
                        )
                } else {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(backgroundColor)
                }
            }
            .overlay {
                if isGlass && !hasCustomBorder {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(AgLiquidGlassStyle.cardMeniscusRim, lineWidth: 1.2)
                } else if isGlass {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1.2)
                } else {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1)
                }
            }
            .shadow(
                color: isGlass ? Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.16) : .clear,
                radius: isGlass ? 14 : 0,
                x: 0,
                y: isGlass ? 6 : 0
            )
    }
}

struct AgBadge: View {
    let text: String
    var color: Color = AgPalette.cyan

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundColor(color)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(color.opacity(0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(color.opacity(0.38), lineWidth: 1)
            )
    }
}

struct AgChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    init(title: String, selected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.selected = selected
        self.action = action
    }

    var body: some View {
        let isGlass = AgPalette.currentSkin.isGlass
        Button {
            AgHaptics.selectionTick()
            action()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .foregroundColor(selected ? .white : AgPalette.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background {
                    if isGlass {
                        if selected {
                            Capsule(style: .continuous)
                                .fill(AgLiquidGlassStyle.liquidBlueGel)
                        } else {
                            Capsule(style: .continuous)
                                .fill(.ultraThinMaterial)
                                .overlay(
                                    Capsule(style: .continuous)
                                        .fill(AgLiquidGlassStyle.cardSheen)
                                )
                        }
                    } else {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(selected ? AgPalette.indigo.opacity(0.85) : AgPalette.cardElevated)
                    }
                }
                .overlay {
                    if isGlass {
                        if selected {
                            Capsule(style: .continuous)
                                .strokeBorder(AgLiquidGlassStyle.gelSpecularRim, lineWidth: 1)
                        } else {
                            Capsule(style: .continuous)
                                .strokeBorder(AgLiquidGlassStyle.controlMeniscusRim, lineWidth: 1)
                        }
                    } else {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(selected ? AgPalette.cyan.opacity(0.75) : AgPalette.border, lineWidth: 1)
                    }
                }
                .shadow(
                    color: (isGlass && selected) ? Color(red: 0, green: 0.48, blue: 1.0).opacity(0.28) : .clear,
                    radius: (isGlass && selected) ? 7 : 0,
                    x: 0,
                    y: (isGlass && selected) ? 3 : 0
                )
        }
        .buttonStyle(.plain)
    }
}

struct AgPrimaryButton: View {
    let title: String
    var icon: String? = nil
    var isLoading: Bool = false
    var destructive: Bool = false
    let action: () -> Void

    init(
        title: String,
        icon: String? = nil,
        isLoading: Bool = false,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.isLoading = isLoading
        self.destructive = destructive
        self.action = action
    }

    var body: some View {
        let isGlass = AgPalette.currentSkin.isGlass
        Button {
            guard !isLoading else { return }
            AgHaptics.lightTap()
            action()
        } label: {
            HStack(spacing: 8) {
                if isLoading {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(0.85)
                } else if let icon, !icon.isEmpty {
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background {
                if isGlass {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(destructive ? AgLiquidGlassStyle.liquidRedGel : AgLiquidGlassStyle.liquidBlueGel)
                } else {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(destructive ? AgPalette.red : AgPalette.indigo)
                }
            }
            .overlay {
                if isGlass {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(AgLiquidGlassStyle.gelSpecularRim, lineWidth: 1)
                }
            }
            .shadow(
                color: isGlass
                    ? (destructive ? AgPalette.red.opacity(0.24) : Color(red: 0, green: 0.48, blue: 1.0).opacity(0.28))
                    : .clear,
                radius: isGlass ? 10 : 0,
                x: 0,
                y: isGlass ? 4 : 0
            )
            .opacity(isLoading ? 0.82 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
    }
}

struct AgSecondaryButton: View {
    let title: String
    var icon: String? = nil
    var tint: Color = AgPalette.textPrimary
    var isLoading: Bool = false
    let action: () -> Void

    init(
        title: String,
        icon: String? = nil,
        tint: Color = AgPalette.textPrimary,
        isLoading: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.isLoading = isLoading
        self.action = action
    }

    var body: some View {
        let isGlass = AgPalette.currentSkin.isGlass
        let radius: CGFloat = isGlass ? 12 : 11
        Button {
            guard !isLoading else { return }
            AgHaptics.lightTap()
            action()
        } label: {
            HStack(spacing: 7) {
                if isLoading {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: tint))
                        .scaleEffect(0.82)
                } else if let icon, !icon.isEmpty {
                    Image(systemName: icon)
                        .font(.system(size: 13.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(tint)
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background {
                if isGlass {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(AgLiquidGlassStyle.cardSheen)
                        )
                } else {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(AgPalette.cardElevated)
                }
            }
            .overlay {
                if isGlass && tint == AgPalette.textPrimary {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(AgLiquidGlassStyle.controlMeniscusRim, lineWidth: 1.1)
                } else if isGlass {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.62), tint.opacity(0.45)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.1
                        )
                } else {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            tint == AgPalette.textPrimary ? AgPalette.borderStrong : tint.opacity(0.48),
                            lineWidth: 1
                        )
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
    }
}

struct AgTextField: View {
    let label: String
    var placeholder: String = ""
    @Binding var text: String
    var isSecure: Bool = false
    var monospaced: Bool = false
    var keyboard: UIKeyboardType = .default

    @State private var revealSecret = false

    init(
        label: String,
        placeholder: String = "",
        text: Binding<String>,
        isSecure: Bool = false,
        monospaced: Bool = false,
        keyboard: UIKeyboardType = .default
    ) {
        self.label = label
        self.placeholder = placeholder
        self._text = text
        self.isSecure = isSecure
        self.monospaced = monospaced
        self.keyboard = keyboard
    }

    private var disableAuto: Bool {
        isSecure || monospaced || keyboard == .URL || keyboard == .emailAddress || keyboard == .asciiCapable || keyboard == .numberPad
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !label.isEmpty {
                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(AgPalette.textSecondary)
            }
            HStack(spacing: 8) {
                Group {
                    if isSecure && !revealSecret {
                        SecureField(placeholder, text: $text)
                    } else {
                        TextField(placeholder, text: $text)
                    }
                }
                .font(monospaced ? AgFont.mono(14) : .system(size: 14.5))
                .foregroundColor(AgPalette.textPrimary)
                .keyboardType(keyboard)
                .textInputAutocapitalization(disableAuto ? .never : .sentences)
                .autocorrectionDisabled(disableAuto)

                if isSecure {
                    Button {
                        revealSecret.toggle()
                    } label: {
                        Image(systemName: revealSecret ? "eye.slash" : "eye")
                            .font(.system(size: 14))
                            .foregroundColor(AgPalette.textMuted)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 42)
            .background {
                if AgPalette.currentSkin.isGlass {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(AgLiquidGlassStyle.cardSheen)
                        )
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(AgPalette.surface)
                }
            }
            .overlay {
                if AgPalette.currentSkin.isGlass {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(AgLiquidGlassStyle.controlMeniscusRim, lineWidth: 1.1)
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(AgPalette.borderStrong, lineWidth: 1)
                }
            }
        }
    }
}

struct AgSegmentedPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [(T, String)]

    init(selection: Binding<T>, options: [(T, String)]) {
        self._selection = selection
        self.options = options
    }

    var body: some View {
        let compact = options.count >= 5
        let isGlass = AgPalette.currentSkin.isGlass
        HStack(spacing: compact ? 3 : 4) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, pair in
                let isSelected = selection == pair.0
                Button {
                    guard selection != pair.0 else { return }
                    AgHaptics.selectionTick()
                    withAnimation(.easeInOut(duration: 0.16)) {
                        selection = pair.0
                    }
                } label: {
                    Text(pair.1)
                        .font(.system(size: compact ? 12.5 : 13.5, weight: isSelected ? .semibold : .medium))
                        .foregroundColor(isSelected ? .white : AgPalette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .padding(.horizontal, compact ? 3 : 4)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background {
                            if isGlass && isSelected {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(AgLiquidGlassStyle.liquidBlueGel)
                            } else {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSelected ? AgPalette.indigo : Color.clear)
                            }
                        }
                        .overlay {
                            if isGlass && isSelected {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(AgLiquidGlassStyle.gelSpecularRim, lineWidth: 1)
                            }
                        }
                        .shadow(
                            color: (isGlass && isSelected) ? Color(red: 0, green: 0.48, blue: 1.0).opacity(0.28) : .clear,
                            radius: (isGlass && isSelected) ? 6 : 0,
                            x: 0,
                            y: (isGlass && isSelected) ? 2 : 0
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background {
            if isGlass {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(AgLiquidGlassStyle.cardSheen)
                    )
            } else {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(AgPalette.surface)
            }
        }
        .overlay {
            if isGlass {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(AgLiquidGlassStyle.controlMeniscusRim, lineWidth: 1.1)
            } else {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(AgPalette.border, lineWidth: 1)
            }
        }
    }
}

struct AgBanner: View {
    let text: String
    var color: Color = AgPalette.red

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: color == AgPalette.green ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(color)
            Text(text)
                .font(.system(size: 13))
                .foregroundColor(AgPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(color.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(color.opacity(0.45), lineWidth: 1)
        )
    }
}

struct AgEmptyState: View {
    let icon: String
    let title: String
    var subtitle: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 36, weight: .light))
                .foregroundColor(AgPalette.textMuted)
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(AgPalette.textPrimary)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 13.5))
                    .foregroundColor(AgPalette.textMuted)
                    .multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                AgPrimaryButton(title: actionTitle, icon: "plus", action: action)
                    .frame(maxWidth: 180)
                    .padding(.top, 4)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AgSwitchRow: View {
    let title: String
    @Binding var isOn: Bool
    var disabled: Bool = false

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundColor(disabled ? AgPalette.textMuted : AgPalette.textPrimary)
        }
        .tint(AgPalette.indigo)
        .disabled(disabled)
    }
}
