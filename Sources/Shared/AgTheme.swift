import SwiftUI
import UIKit

extension Notification.Name {
    static let agSkinDidChange = Notification.Name("com.yellowdking.gravityssh.skinDidChange")
}

enum AgSkin: String, CaseIterable, Codable, Sendable {
    case dark = "dark"
    case minimalLight = "minimal_light"
    case appleGlass = "apple_glass"
    case celadonJade = "celadon_jade"

    var label: String {
        switch self {
        case .dark: return "深空暗夜"
        case .minimalLight: return "白灰极简"
        case .appleGlass: return "液态玻璃"
        case .celadonJade: return "青花翠绿"
        }
    }

    var isLight: Bool {
        switch self {
        case .dark: return false
        case .minimalLight, .appleGlass, .celadonJade: return true
        }
    }

    var isGlass: Bool {
        self == .appleGlass
    }

    var swatchColors: (bg: Color, primary: Color, accent: Color) {
        if self == .appleGlass {
            return (
                AgPalette.rgbSwatchColor(0xA4AFBE),
                AgPalette.rgbSwatchColor(0xCFD7E3),
                AgPalette.rgbSwatchColor(0x0B63CE)
            )
        }
        let p = AgPalette.tokens(for: self)
        return (p.bg, p.indigo, p.cyan)
    }

    static func from(_ raw: String?) -> AgSkin {
        guard let cleaned = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !cleaned.isEmpty else {
            return .dark
        }
        if cleaned == "liquid_glass" {
            return .appleGlass
        }
        guard let matched = AgSkin(rawValue: cleaned) else {
            return .dark
        }
        return matched
    }

    init(from decoder: Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = Self.from(raw)
    }
}

struct AgSkinTokens: Sendable {
    let bg: Color
    let surface: Color
    let card: Color
    let cardElevated: Color
    let border: Color
    let borderStrong: Color
    let cyan: Color
    let indigo: Color
    let green: Color
    let amber: Color
    let red: Color
    let violet: Color
    let indigoLight: Color
    let textPrimary: Color
    let textSecondary: Color
    let textMuted: Color

    let uiBg: UIColor
    let uiSurface: UIColor
    let uiCard: UIColor
    let uiCardElevated: UIColor
    let uiCyan: UIColor
    let uiIndigo: UIColor
    let uiIndigoLight: UIColor
    let uiAmber: UIColor
    let uiTextPrimary: UIColor
    let uiTextSecondary: UIColor
    let uiTextMuted: UIColor
    let uiBarShadow: UIColor
}

enum AgPalette {
    private static let skinLock = NSLock()
    private static var _currentSkin: AgSkin = .dark

    static var currentSkin: AgSkin {
        skinLock.lock()
        defer { skinLock.unlock() }
        return _currentSkin
    }

    static func setCurrentSkinValue(_ skin: AgSkin) {
        skinLock.lock()
        _currentSkin = skin
        skinLock.unlock()
    }

    @MainActor
    static func applySkin(_ skin: AgSkin) {
        let changed: Bool = {
            skinLock.lock()
            defer { skinLock.unlock() }
            if _currentSkin == skin { return false }
            _currentSkin = skin
            return true
        }()
        let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isRunningUnitTests {
            configureGlobalAppearance()
            refreshOpenWindowBars()
        }
        if changed {
            NotificationCenter.default.post(name: .agSkinDidChange, object: skin)
        }
    }

    fileprivate static func rgbSwatchColor(_ hex: UInt32, alpha: Double = 1.0) -> Color {
        rgbColor(hex, alpha: alpha)
    }

    private static func rgbColor(_ hex: UInt32, alpha: Double = 1.0) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }

    private static func uiRGB(_ hex: UInt32, alpha: CGFloat = 1.0) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    private static let darkTokens = AgSkinTokens(
        bg: rgbColor(0x0B0D12),
        surface: rgbColor(0x10131A),
        card: rgbColor(0x151922),
        cardElevated: rgbColor(0x1B202C),
        border: Color.white.opacity(0.08),
        borderStrong: Color.white.opacity(0.16),
        cyan: rgbColor(0x38BDF8),
        indigo: rgbColor(0x6366F1),
        green: rgbColor(0x22C55E),
        amber: rgbColor(0xF59E0B),
        red: rgbColor(0xEF4444),
        violet: rgbColor(0xA78BFA),
        indigoLight: rgbColor(0x818CF8),
        textPrimary: rgbColor(0xF1F5F9),
        textSecondary: rgbColor(0x94A3B8),
        textMuted: rgbColor(0x64748B),
        uiBg: uiRGB(0x0B0D12),
        uiSurface: uiRGB(0x10131A),
        uiCard: uiRGB(0x151922),
        uiCardElevated: uiRGB(0x1B202C),
        uiCyan: uiRGB(0x38BDF8),
        uiIndigo: uiRGB(0x6366F1),
        uiIndigoLight: uiRGB(0x818CF8),
        uiAmber: uiRGB(0xF59E0B),
        uiTextPrimary: uiRGB(0xF1F5F9),
        uiTextSecondary: uiRGB(0x94A3B8),
        uiTextMuted: uiRGB(0x64748B),
        uiBarShadow: UIColor.white.withAlphaComponent(0.08)
    )

    private static let minimalLightTokens = AgSkinTokens(
        bg: rgbColor(0xCDD2DA),
        surface: rgbColor(0xC2C8D2),
        card: rgbColor(0xD9DEE6),
        cardElevated: rgbColor(0xE1E5EC),
        border: rgbColor(0x0F172A, alpha: 0.14),
        borderStrong: rgbColor(0x0F172A, alpha: 0.22),
        cyan: rgbColor(0x0284C7),
        indigo: rgbColor(0x1E242D),
        green: rgbColor(0x16A34A),
        amber: rgbColor(0xD97706),
        red: rgbColor(0xDC2626),
        violet: rgbColor(0x7C3AED),
        indigoLight: rgbColor(0x334155),
        textPrimary: rgbColor(0x141B24),
        textSecondary: rgbColor(0x434E5E),
        textMuted: rgbColor(0x6C7789),
        uiBg: uiRGB(0xCDD2DA),
        uiSurface: uiRGB(0xC2C8D2),
        uiCard: uiRGB(0xD9DEE6),
        uiCardElevated: uiRGB(0xE1E5EC),
        uiCyan: uiRGB(0x0284C7),
        uiIndigo: uiRGB(0x1E242D),
        uiIndigoLight: uiRGB(0x334155),
        uiAmber: uiRGB(0xD97706),
        uiTextPrimary: uiRGB(0x141B24),
        uiTextSecondary: uiRGB(0x434E5E),
        uiTextMuted: uiRGB(0x6C7789),
        uiBarShadow: uiRGB(0x0F172A, alpha: 0.14)
    )

    private static let appleGlassTokens = AgSkinTokens(
        bg: rgbColor(0xA4AFBE),
        surface: rgbColor(0xC8D2DF, alpha: 0.48),
        card: rgbColor(0xD2DBE6, alpha: 0.44),
        cardElevated: rgbColor(0xDCE3ED, alpha: 0.54),
        border: Color.white.opacity(0.55),
        borderStrong: rgbColor(0x0F172A, alpha: 0.18),
        cyan: rgbColor(0x0E6994),
        indigo: rgbColor(0x0B63CE),
        green: rgbColor(0x067638),
        amber: rgbColor(0x9E5400),
        red: rgbColor(0xC4162A),
        violet: rgbColor(0x4F46E5),
        indigoLight: rgbColor(0x2578DB),
        textPrimary: rgbColor(0x101A29),
        textSecondary: rgbColor(0x37465C),
        textMuted: rgbColor(0x5C6C82),
        uiBg: uiRGB(0xA4AFBE),
        uiSurface: uiRGB(0xC8D2DF, alpha: 0.48),
        uiCard: uiRGB(0xD2DBE6, alpha: 0.44),
        uiCardElevated: uiRGB(0xDCE3ED, alpha: 0.54),
        uiCyan: uiRGB(0x0E6994),
        uiIndigo: uiRGB(0x0B63CE),
        uiIndigoLight: uiRGB(0x2578DB),
        uiAmber: uiRGB(0x9E5400),
        uiTextPrimary: uiRGB(0x101A29),
        uiTextSecondary: uiRGB(0x37465C),
        uiTextMuted: uiRGB(0x5C6C82),
        uiBarShadow: uiRGB(0x0F172A, alpha: 0.16)
    )

    private static let celadonJadeTokens = AgSkinTokens(
        bg: rgbColor(0xC3D1CB),
        surface: rgbColor(0xB7C7C0),
        card: rgbColor(0xCFDCD6),
        cardElevated: rgbColor(0xD7E3DE),
        border: rgbColor(0x9DB3AA),
        borderStrong: rgbColor(0x839D93),
        cyan: rgbColor(0x1E40AF),
        indigo: rgbColor(0x0D9488),
        green: rgbColor(0x059669),
        amber: rgbColor(0xD97706),
        red: rgbColor(0xC81E1E),
        violet: rgbColor(0x0284C7),
        indigoLight: rgbColor(0x059669),
        textPrimary: rgbColor(0x10241E),
        textSecondary: rgbColor(0x355249),
        textMuted: rgbColor(0x5D7C72),
        uiBg: uiRGB(0xC3D1CB),
        uiSurface: uiRGB(0xB7C7C0),
        uiCard: uiRGB(0xCFDCD6),
        uiCardElevated: uiRGB(0xD7E3DE),
        uiCyan: uiRGB(0x1E40AF),
        uiIndigo: uiRGB(0x0D9488),
        uiIndigoLight: uiRGB(0x059669),
        uiAmber: uiRGB(0xD97706),
        uiTextPrimary: uiRGB(0x10241E),
        uiTextSecondary: uiRGB(0x355249),
        uiTextMuted: uiRGB(0x5D7C72),
        uiBarShadow: uiRGB(0x839D93, alpha: 0.55)
    )

    static func tokens(for skin: AgSkin) -> AgSkinTokens {
        switch skin {
        case .dark: return darkTokens
        case .minimalLight: return minimalLightTokens
        case .appleGlass: return appleGlassTokens
        case .celadonJade: return celadonJadeTokens
        }
    }

    private static var activeTokens: AgSkinTokens {
        tokens(for: currentSkin)
    }

    static var bg: Color { activeTokens.bg }
    static var surface: Color { activeTokens.surface }
    static var card: Color { activeTokens.card }
    static var cardElevated: Color { activeTokens.cardElevated }
    static var border: Color { activeTokens.border }
    static var borderStrong: Color { activeTokens.borderStrong }
    static var cyan: Color { activeTokens.cyan }
    static var indigo: Color { activeTokens.indigo }
    static var green: Color { activeTokens.green }
    static var amber: Color { activeTokens.amber }
    static var red: Color { activeTokens.red }
    static var violet: Color { activeTokens.violet }
    static var indigoLight: Color { activeTokens.indigoLight }
    static var textPrimary: Color { activeTokens.textPrimary }
    static var textSecondary: Color { activeTokens.textSecondary }
    static var textMuted: Color { activeTokens.textMuted }

    static var uiBg: UIColor { activeTokens.uiBg }
    static var uiSurface: UIColor { activeTokens.uiSurface }
    static var uiCard: UIColor { activeTokens.uiCard }
    static var uiCardElevated: UIColor { activeTokens.uiCardElevated }
    static var uiCyan: UIColor { activeTokens.uiCyan }
    static var uiIndigo: UIColor { activeTokens.uiIndigo }
    static var uiIndigoLight: UIColor { activeTokens.uiIndigoLight }
    static var uiAmber: UIColor { activeTokens.uiAmber }
    static var uiTextPrimary: UIColor { activeTokens.uiTextPrimary }
    static var uiTextSecondary: UIColor { activeTokens.uiTextSecondary }
    static var uiTextMuted: UIColor { activeTokens.uiTextMuted }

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

    static func buildBarAppearances(for skin: AgSkin = currentSkin) -> (UINavigationBarAppearance, UITabBarAppearance) {
        let tok = tokens(for: skin)
        let navAppearance = UINavigationBarAppearance()
        if skin.isGlass {
            navAppearance.configureWithDefaultBackground()
            navAppearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialLight)
            navAppearance.backgroundColor = uiRGB(0xB8C3D1, alpha: 0.42)
        } else {
            navAppearance.configureWithOpaqueBackground()
            navAppearance.backgroundColor = tok.uiSurface
        }
        navAppearance.shadowColor = tok.uiBarShadow
        navAppearance.titleTextAttributes = [.foregroundColor: tok.uiTextPrimary]
        navAppearance.largeTitleTextAttributes = navAppearance.titleTextAttributes

        let tabAppearance = UITabBarAppearance()
        if skin.isGlass {
            tabAppearance.configureWithDefaultBackground()
            tabAppearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialLight)
            tabAppearance.backgroundColor = uiRGB(0xB8C3D1, alpha: 0.42)
        } else {
            tabAppearance.configureWithOpaqueBackground()
            tabAppearance.backgroundColor = tok.uiSurface
        }
        tabAppearance.shadowColor = tok.uiBarShadow
        let selectedTabColor = skin.isGlass ? tok.uiIndigo : (skin.isLight ? tok.uiIndigo : tok.uiCyan)
        let layouts = [
            tabAppearance.stackedLayoutAppearance,
            tabAppearance.inlineLayoutAppearance,
            tabAppearance.compactInlineLayoutAppearance
        ]
        for item in layouts {
            item.normal.iconColor = tok.uiTextMuted
            item.normal.titleTextAttributes = [.foregroundColor: tok.uiTextMuted]
            item.selected.iconColor = selectedTabColor
            item.selected.titleTextAttributes = [.foregroundColor: selectedTabColor]
            item.normal.badgeBackgroundColor = tok.uiIndigo
            item.selected.badgeBackgroundColor = tok.uiIndigo
        }
        return (navAppearance, tabAppearance)
    }

    static func configureGlobalAppearance() {
        let skin = currentSkin
        let tok = tokens(for: skin)
        let (navAppearance, tabAppearance) = buildBarAppearances(for: skin)
        let navTint = skin.isGlass ? tok.uiIndigo : tok.uiCyan

        UINavigationBar.appearance().standardAppearance = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navAppearance
        UINavigationBar.appearance().compactAppearance = navAppearance
        UINavigationBar.appearance().tintColor = navTint

        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance
        UITabBar.appearance().tintColor = skin.isGlass ? tok.uiIndigo : (skin.isLight ? tok.uiIndigo : tok.uiCyan)
        UITextView.appearance().backgroundColor = .clear
    }

    @MainActor
    private static func refreshOpenWindowBars() {
        let skin = currentSkin
        let tok = tokens(for: skin)
        let (navAppearance, tabAppearance) = buildBarAppearances(for: skin)
        let navTint = skin.isGlass ? tok.uiIndigo : tok.uiCyan
        let tabTint = skin.isGlass ? tok.uiIndigo : (skin.isLight ? tok.uiIndigo : tok.uiCyan)

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows {
                window.overrideUserInterfaceStyle = skin.isLight ? .light : .dark
                updateBarsRecursively(
                    in: window,
                    navAppearance: navAppearance,
                    navTint: navTint,
                    tabAppearance: tabAppearance,
                    tabTint: tabTint
                )
            }
        }
    }

    @MainActor
    private static func updateBarsRecursively(
        in view: UIView,
        navAppearance: UINavigationBarAppearance,
        navTint: UIColor,
        tabAppearance: UITabBarAppearance,
        tabTint: UIColor
    ) {
        if let navBar = view as? UINavigationBar {
            navBar.standardAppearance = navAppearance
            navBar.scrollEdgeAppearance = navAppearance
            navBar.compactAppearance = navAppearance
            navBar.tintColor = navTint
            navBar.setNeedsLayout()
        } else if let tabBar = view as? UITabBar {
            tabBar.standardAppearance = tabAppearance
            tabBar.scrollEdgeAppearance = tabAppearance
            tabBar.tintColor = tabTint
            tabBar.setNeedsLayout()
        }
        for sub in view.subviews {
            updateBarsRecursively(
                in: sub,
                navAppearance: navAppearance,
                navTint: navTint,
                tabAppearance: tabAppearance,
                tabTint: tabTint
            )
        }
    }
}

struct AgWorkspaceBackgroundView: View {
    let skin: AgSkin

    init(skin: AgSkin = AgPalette.currentSkin) {
        self.skin = skin
    }

    var body: some View {
        ZStack {
            AgPalette.tokens(for: skin).bg

            if skin.isGlass {
                LinearGradient(
                    colors: [
                        Color(red: 0x9D / 255.0, green: 0xA8 / 255.0, blue: 0xB8 / 255.0),
                        Color(red: 0xAE / 255.0, green: 0xB8 / 255.0, blue: 0xC6 / 255.0),
                        Color(red: 0xA2 / 255.0, green: 0xB0 / 255.0, blue: 0xBE / 255.0),
                        Color(red: 0xA7 / 255.0, green: 0xAF / 255.0, blue: 0xBE / 255.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                RadialGradient(
                    colors: [
                        Color(red: 0x24 / 255.0, green: 0x56 / 255.0, blue: 0x96 / 255.0).opacity(0.22),
                        Color.clear
                    ],
                    center: .topLeading,
                    startRadius: 12,
                    endRadius: 380
                )

                RadialGradient(
                    colors: [
                        Color(red: 0x34 / 255.0, green: 0x76 / 255.0, blue: 0x94 / 255.0).opacity(0.18),
                        Color.clear
                    ],
                    center: .topTrailing,
                    startRadius: 14,
                    endRadius: 360
                )

                RadialGradient(
                    colors: [
                        Color(red: 0x4C / 255.0, green: 0x54 / 255.0, blue: 0x8A / 255.0).opacity(0.17),
                        Color.clear
                    ],
                    center: .bottomTrailing,
                    startRadius: 20,
                    endRadius: 420
                )

                RadialGradient(
                    colors: [
                        Color(red: 0x38 / 255.0, green: 0x76 / 255.0, blue: 0x70 / 255.0).opacity(0.14),
                        Color.clear
                    ],
                    center: .bottomLeading,
                    startRadius: 16,
                    endRadius: 360
                )
            }
        }
        .ignoresSafeArea()
    }
}

struct AgGlassWorkspaceBackgroundModifier: ViewModifier {
    let skin: AgSkin

    func body(content: Content) -> some View {
        ZStack {
            AgWorkspaceBackgroundView(skin: skin)
            content
        }
    }
}

extension View {
    func agWorkspaceBackground(skin: AgSkin = AgPalette.currentSkin) -> some View {
        background(AgWorkspaceBackgroundView(skin: skin))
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
