import SwiftUI
import UIKit

enum AgPalette {
    static let bg = Color(red: Double(0x0B) / 255.0, green: Double(0x0D) / 255.0, blue: Double(0x12) / 255.0)
    static let surface = Color(red: Double(0x10) / 255.0, green: Double(0x13) / 255.0, blue: Double(0x1A) / 255.0)
    static let card = Color(red: Double(0x15) / 255.0, green: Double(0x19) / 255.0, blue: Double(0x22) / 255.0)
    static let cardElevated = Color(red: Double(0x1B) / 255.0, green: Double(0x20) / 255.0, blue: Double(0x2C) / 255.0)
    static let border = Color.white.opacity(0.08)
    static let borderStrong = Color.white.opacity(0.16)
    static let cyan = Color(red: Double(0x38) / 255.0, green: Double(0xBD) / 255.0, blue: Double(0xF8) / 255.0)
    static let indigo = Color(red: Double(0x63) / 255.0, green: Double(0x66) / 255.0, blue: Double(0xF1) / 255.0)
    static let green = Color(red: Double(0x22) / 255.0, green: Double(0xC5) / 255.0, blue: Double(0x5E) / 255.0)
    static let amber = Color(red: Double(0xF5) / 255.0, green: Double(0x9E) / 255.0, blue: Double(0x0B) / 255.0)
    static let red = Color(red: Double(0xEF) / 255.0, green: Double(0x44) / 255.0, blue: Double(0x44) / 255.0)
    static let violet = Color(red: Double(0xA7) / 255.0, green: Double(0x8B) / 255.0, blue: Double(0xFA) / 255.0)
    static let indigoLight = Color(red: Double(0x81) / 255.0, green: Double(0x8C) / 255.0, blue: Double(0xF8) / 255.0)
    static let textPrimary = Color(red: Double(0xF1) / 255.0, green: Double(0xF5) / 255.0, blue: Double(0xF9) / 255.0)
    static let textSecondary = Color(red: Double(0x94) / 255.0, green: Double(0xA3) / 255.0, blue: Double(0xB8) / 255.0)
    static let textMuted = Color(red: Double(0x64) / 255.0, green: Double(0x74) / 255.0, blue: Double(0x8B) / 255.0)

    static let uiBg = UIColor(red: CGFloat(0x0B) / 255.0, green: CGFloat(0x0D) / 255.0, blue: CGFloat(0x12) / 255.0, alpha: 1.0)
    static let uiSurface = UIColor(red: CGFloat(0x10) / 255.0, green: CGFloat(0x13) / 255.0, blue: CGFloat(0x1A) / 255.0, alpha: 1.0)
    static let uiCard = UIColor(red: CGFloat(0x15) / 255.0, green: CGFloat(0x19) / 255.0, blue: CGFloat(0x22) / 255.0, alpha: 1.0)
    static let uiCardElevated = UIColor(red: CGFloat(0x1B) / 255.0, green: CGFloat(0x20) / 255.0, blue: CGFloat(0x2C) / 255.0, alpha: 1.0)
    static let uiCyan = UIColor(red: CGFloat(0x38) / 255.0, green: CGFloat(0xBD) / 255.0, blue: CGFloat(0xF8) / 255.0, alpha: 1.0)
    static let uiIndigo = UIColor(red: CGFloat(0x63) / 255.0, green: CGFloat(0x66) / 255.0, blue: CGFloat(0xF1) / 255.0, alpha: 1.0)
    static let uiIndigoLight = UIColor(red: CGFloat(0x81) / 255.0, green: CGFloat(0x8C) / 255.0, blue: CGFloat(0xF8) / 255.0, alpha: 1.0)
    static let uiAmber = UIColor(red: CGFloat(0xF5) / 255.0, green: CGFloat(0x9E) / 255.0, blue: CGFloat(0x0B) / 255.0, alpha: 1.0)

    static let serverColorSwatches: [String] = [
        "#6366F1",
        "#38BDF8",
        "#22C55E",
        "#F59E0B",
        "#EF4444",
        "#A78BFA",
        "#EC4899"
    ]

    static func colorFromHex(_ raw: String, fallback: Color = indigo) -> Color {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else {
            return fallback
        }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    static func configureGlobalAppearance() {
        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithOpaqueBackground()
        navAppearance.backgroundColor = uiSurface
        navAppearance.shadowColor = UIColor.white.withAlphaComponent(0.08)
        navAppearance.titleTextAttributes = [
            .foregroundColor: UIColor(red: CGFloat(0xF1) / 255.0, green: CGFloat(0xF5) / 255.0, blue: CGFloat(0xF9) / 255.0, alpha: 1.0)
        ]
        navAppearance.largeTitleTextAttributes = navAppearance.titleTextAttributes
        UINavigationBar.appearance().standardAppearance = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navAppearance
        UINavigationBar.appearance().compactAppearance = navAppearance
        UINavigationBar.appearance().tintColor = uiCyan

        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithOpaqueBackground()
        tabAppearance.backgroundColor = uiSurface
        tabAppearance.shadowColor = UIColor.white.withAlphaComponent(0.08)
        let layouts = [
            tabAppearance.stackedLayoutAppearance,
            tabAppearance.inlineLayoutAppearance,
            tabAppearance.compactInlineLayoutAppearance
        ]
        for item in layouts {
            item.normal.iconColor = UIColor(red: CGFloat(0x64) / 255.0, green: CGFloat(0x74) / 255.0, blue: CGFloat(0x8B) / 255.0, alpha: 1.0)
            item.normal.titleTextAttributes = [
                .foregroundColor: UIColor(red: CGFloat(0x64) / 255.0, green: CGFloat(0x74) / 255.0, blue: CGFloat(0x8B) / 255.0, alpha: 1.0)
            ]
            item.selected.iconColor = uiCyan
            item.selected.titleTextAttributes = [.foregroundColor: uiCyan]
            item.normal.badgeBackgroundColor = uiIndigo
            item.selected.badgeBackgroundColor = uiIndigo
        }
        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance
        UITextView.appearance().backgroundColor = .clear
    }
}

enum AgFont {
    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

enum AgHaptics {
    static func lightTap() {
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
    }

    static func selectionTick() {
        let gen = UISelectionFeedbackGenerator()
        gen.selectionChanged()
    }

    static func notify(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        let gen = UINotificationFeedbackGenerator()
        gen.notificationOccurred(type)
    }
}

enum AgKeyboard {
    @MainActor
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    @MainActor
    static func overlapHeight(for notification: Notification) -> CGFloat {
        guard let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
            return 0
        }
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        if let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.flatMap(\.windows).first {
            let localEnd = window.convert(endFrame, from: window.screen.coordinateSpace)
            return max(0, window.bounds.maxY - localEnd.minY)
        }
        if let screen = scenes.first?.screen {
            return max(0, screen.bounds.maxY - endFrame.minY)
        }
        return 0
    }
}
