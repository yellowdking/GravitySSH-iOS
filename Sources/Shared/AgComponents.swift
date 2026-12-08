import SwiftUI
import UIKit

struct AgCard<Content: View>: View {
    let borderColor: Color
    let padding: CGFloat
    let backgroundColor: Color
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
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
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
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(selected ? AgPalette.indigo.opacity(0.85) : AgPalette.cardElevated)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(selected ? AgPalette.cyan.opacity(0.75) : AgPalette.border, lineWidth: 1)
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
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(destructive ? AgPalette.red : AgPalette.indigo)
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
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(AgPalette.cardElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        tint == AgPalette.textPrimary ? AgPalette.borderStrong : tint.opacity(0.48),
                        lineWidth: 1
                    )
            )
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
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AgPalette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(AgPalette.borderStrong, lineWidth: 1)
            )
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
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? AgPalette.indigo : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(AgPalette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(AgPalette.border, lineWidth: 1)
        )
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
