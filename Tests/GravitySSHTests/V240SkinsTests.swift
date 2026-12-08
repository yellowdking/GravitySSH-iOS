import CoreGraphics
import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import GravitySSH

final class V240SkinsTests: XCTestCase {

    @MainActor
    private func makeCoordinator(tag: String, keyByte: String) async throws -> AppCoordinator {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("gssh-v240-\(tag)-\(UUID().uuidString)", isDirectory: true)
        let dataDir = rootDir.appendingPathComponent("data", isDirectory: true)
        let tempDir = rootDir.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let suiteName = "gssh.xctest.v240.\(tag).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        addTeardownBlock {
            AgPalette.setCurrentSkinValue(.dark)
            defaults.removePersistentDomain(forName: suiteName)
            try? fm.removeItem(at: rootDir)
        }
        let state = try await GravityCoreBridge.shared.initialize(
            dataDir: dataDir.path,
            tempDir: tempDir.path,
            deviceName: "XCTest-v240-\(tag)",
            appVersion: "2.5.2",
            deviceKeyHex: String(repeating: keyByte, count: 32)
        )
        let app = AppCoordinator(defaults: defaults)
        app.lock.lockState = state
        return app
    }

    private func relativeLuminance(_ argb: UInt32) -> Double {
        let c = TerminalColors.components(argb)
        func linearize(_ v: CGFloat) -> Double {
            let x = Double(v)
            return x <= 0.03928 ? (x / 12.92) : pow((x + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(c.r) + 0.7152 * linearize(c.g) + 0.0722 * linearize(c.b)
    }

    private func contrastRatio(_ a: UInt32, _ b: UInt32) -> Double {
        let l1 = relativeLuminance(a)
        let l2 = relativeLuminance(b)
        let hi = max(l1, l2)
        let lo = min(l1, l2)
        return (hi + 0.05) / (lo + 0.05)
    }

    @MainActor
    func testVersion240AndAgSkinCatalogMetadata() {
        defer { AgPalette.applySkin(.dark) }

        XCTAssertEqual(SettingsStore.fallbackVersion, "2.5.2")
        XCTAssertEqual(SettingsStore.buildNumber, 20502)

        XCTAssertEqual(AgSkin.allCases, [.dark, .minimalLight, .appleGlass, .celadonJade])
        XCTAssertEqual(AgSkin.allCases.map(\.rawValue), ["dark", "minimal_light", "apple_glass", "celadon_jade"])
        XCTAssertEqual(AgSkin.allCases.map(\.label), ["深空暗夜", "白灰极简", "液态玻璃", "青花翠绿"])

        XCTAssertFalse(AgSkin.dark.isLight)
        XCTAssertFalse(AgSkin.dark.isGlass)
        XCTAssertTrue(AgSkin.minimalLight.isLight)
        XCTAssertFalse(AgSkin.minimalLight.isGlass)
        XCTAssertTrue(AgSkin.appleGlass.isLight)
        XCTAssertTrue(AgSkin.appleGlass.isGlass)
        XCTAssertTrue(AgSkin.celadonJade.isLight)
        XCTAssertFalse(AgSkin.celadonJade.isGlass)

        let glassSwatches = AgSkin.appleGlass.swatchColors
        XCTAssertNotEqual(glassSwatches.bg, glassSwatches.primary)
        XCTAssertNotEqual(glassSwatches.primary, glassSwatches.accent)

        // Normalization, "liquid_glass" alias, and fallback to .dark
        XCTAssertEqual(AgSkin.from(nil), .dark)
        XCTAssertEqual(AgSkin.from(""), .dark)
        XCTAssertEqual(AgSkin.from("   "), .dark)
        XCTAssertEqual(AgSkin.from("unknown_skin"), .dark)
        XCTAssertEqual(AgSkin.from("  MINIMAL_LIGHT  "), .minimalLight)
        XCTAssertEqual(AgSkin.from("Apple_Glass"), .appleGlass)
        XCTAssertEqual(AgSkin.from("liquid_glass"), .appleGlass)
        XCTAssertEqual(AgSkin.from("  LIQUID_GLASS  "), .appleGlass)
        XCTAssertEqual(AgSkin.from("CELADON_JADE"), .celadonJade)

        let liquidAliasJSON = #"{"theme":"liquid_glass","terminalFontSize":14}"#
        let liquidDecoded = try? JSONDecoder().decode(AppSettings.self, from: Data(liquidAliasJSON.utf8))
        XCTAssertEqual(liquidDecoded?.theme, "apple_glass")
    }

    @MainActor
    func testAgPaletteDynamicTokensAndFrostedGlassBarAppearance() {
        defer { AgPalette.applySkin(.dark) }

        var notificationSkins: [AgSkin] = []
        let obs = NotificationCenter.default.addObserver(
            forName: .agSkinDidChange,
            object: nil,
            queue: nil
        ) { note in
            if let skin = note.object as? AgSkin {
                notificationSkins.append(skin)
            }
        }
        defer { NotificationCenter.default.removeObserver(obs) }

        AgPalette.applySkin(.minimalLight)
        XCTAssertEqual(AgPalette.currentSkin, .minimalLight)
        XCTAssertEqual(AgPalette.uiBg, UIColor(red: 0xCD / 255.0, green: 0xD2 / 255.0, blue: 0xDA / 255.0, alpha: 1.0))
        XCTAssertEqual(AgPalette.uiIndigo, UIColor(red: 0x1E / 255.0, green: 0x24 / 255.0, blue: 0x2D / 255.0, alpha: 1.0))
        XCTAssertEqual(AgPalette.uiTextPrimary, UIColor(red: 0x14 / 255.0, green: 0x1B / 255.0, blue: 0x24 / 255.0, alpha: 1.0))

        AgPalette.applySkin(.appleGlass)
        XCTAssertEqual(AgPalette.currentSkin, .appleGlass)
        XCTAssertEqual(AgPalette.uiBg, UIColor(red: 0xA4 / 255.0, green: 0xAF / 255.0, blue: 0xBE / 255.0, alpha: 1.0))
        XCTAssertEqual(AgPalette.uiIndigo, UIColor(red: 0x0B / 255.0, green: 0x63 / 255.0, blue: 0xCE / 255.0, alpha: 1.0))
        XCTAssertEqual(AgPalette.uiCyan, UIColor(red: 0x0E / 255.0, green: 0x69 / 255.0, blue: 0x94 / 255.0, alpha: 1.0))
        XCTAssertEqual(AgPalette.uiTextPrimary, UIColor(red: 0x10 / 255.0, green: 0x1A / 255.0, blue: 0x29 / 255.0, alpha: 1.0))
        let (glassNav, glassTab) = AgPalette.buildBarAppearances(for: .appleGlass)
        XCTAssertNotNil(glassNav.backgroundEffect)
        XCTAssertNotNil(glassTab.backgroundEffect)
        let expectedLightBlur = UIBlurEffect(style: .systemUltraThinMaterialLight)
        XCTAssertEqual(glassNav.backgroundEffect, expectedLightBlur)
        XCTAssertEqual(glassTab.backgroundEffect, expectedLightBlur)
        let expectedSmokedBarColor = UIColor(red: 0xB8 / 255.0, green: 0xC3 / 255.0, blue: 0xD1 / 255.0, alpha: 0.42)
        XCTAssertEqual(glassNav.backgroundColor, expectedSmokedBarColor)
        XCTAssertEqual(glassTab.backgroundColor, expectedSmokedBarColor)
        XCTAssertEqual(glassTab.stackedLayoutAppearance.selected.iconColor, AgPalette.uiIndigo)

        AgPalette.applySkin(.celadonJade)
        XCTAssertEqual(AgPalette.currentSkin, .celadonJade)
        XCTAssertEqual(AgPalette.uiBg, UIColor(red: 0xC3 / 255.0, green: 0xD1 / 255.0, blue: 0xCB / 255.0, alpha: 1.0))
        XCTAssertEqual(AgPalette.uiIndigo, UIColor(red: 0x0D / 255.0, green: 0x94 / 255.0, blue: 0x88 / 255.0, alpha: 1.0))
        XCTAssertEqual(AgPalette.uiCyan, UIColor(red: 0x1E / 255.0, green: 0x40 / 255.0, blue: 0xAF / 255.0, alpha: 1.0))
        let (celadonNav, celadonTab) = AgPalette.buildBarAppearances(for: .celadonJade)
        XCTAssertNil(celadonNav.backgroundEffect)
        XCTAssertNil(celadonTab.backgroundEffect)

        XCTAssertEqual(notificationSkins, [.minimalLight, .appleGlass, .celadonJade])
    }

    @MainActor
    func testTerminalColorsPerSkinContrastAndLiveDefaultCellResolution() {
        defer { AgPalette.applySkin(.dark) }

        XCTAssertEqual(TerminalColors.defaultBG(for: .dark), 0xFF0B0D12)
        XCTAssertEqual(TerminalColors.defaultFG(for: .dark), 0xFFE6EAF5)

        XCTAssertEqual(TerminalColors.defaultBG(for: .minimalLight), 0xFFD4D9E1)
        XCTAssertEqual(TerminalColors.defaultFG(for: .minimalLight), 0xFF151D28)
        XCTAssertEqual(TerminalColors.cursorColor(for: .minimalLight), 0xFF334155)
        XCTAssertEqual(TerminalColors.ansi256(2, skin: .minimalLight), 0xFF15803D)
        XCTAssertEqual(TerminalColors.ansi256(4, skin: .minimalLight), 0xFF1D4ED8)
        XCTAssertEqual(TerminalColors.ansi256(1, skin: .minimalLight), 0xFFDC2626)

        XCTAssertEqual(TerminalColors.defaultBG(for: .appleGlass), 0xFFC2CBD7)
        XCTAssertEqual(TerminalColors.defaultFG(for: .appleGlass), 0xFF101A29)
        XCTAssertEqual(TerminalColors.cursorColor(for: .appleGlass), 0xFF0B63CE)
        XCTAssertEqual(TerminalColors.selectionTint(for: .appleGlass), 0xFF0B63CE)
        XCTAssertEqual(TerminalColors.ansi256(0, skin: .appleGlass), 0xFF0C1B33)
        XCTAssertEqual(TerminalColors.ansi256(1, skin: .appleGlass), 0xFFD70015)
        XCTAssertEqual(TerminalColors.ansi256(2, skin: .appleGlass), 0xFF007D35)
        XCTAssertEqual(TerminalColors.ansi256(4, skin: .appleGlass), 0xFF0062CC)
        XCTAssertEqual(TerminalColors.ansi256(6, skin: .appleGlass), 0xFF0071A4)
        XCTAssertEqual(TerminalColors.ansi256(12, skin: .appleGlass), 0xFF007AFF)
        XCTAssertEqual(TerminalColors.ansi256(15, skin: .appleGlass), 0xFF071224)

        XCTAssertEqual(TerminalColors.defaultBG(for: .celadonJade), 0xFFCAD7D1)
        XCTAssertEqual(TerminalColors.defaultFG(for: .celadonJade), 0xFF10241E)
        XCTAssertEqual(TerminalColors.cursorColor(for: .celadonJade), 0xFF0D9488)
        XCTAssertEqual(TerminalColors.ansi256(2, skin: .celadonJade), 0xFF047857)
        XCTAssertEqual(TerminalColors.ansi256(4, skin: .celadonJade), 0xFF1E40AF)
        XCTAssertEqual(TerminalColors.ansi256(1, skin: .celadonJade), 0xFFC81E1E)

        for skin in AgSkin.allCases {
            let bg = TerminalColors.defaultBG(for: skin)
            let fg = TerminalColors.defaultFG(for: skin)
            XCTAssertGreaterThan(
                contrastRatio(bg, fg),
                9.0,
                "Expected high default FG/BG contrast for skin \(skin.rawValue)"
            )
            // Semantic ANSI colors (1..6: red, green, yellow, blue, magenta, cyan) must remain legible on skin BG
            for ansiIdx in 1...6 {
                let ansiColor = TerminalColors.ansi256(ansiIdx, skin: skin)
                XCTAssertGreaterThan(
                    contrastRatio(bg, ansiColor),
                    3.0,
                    "Expected readable ANSI \(ansiIdx) contrast on skin \(skin.rawValue)"
                )
            }
            // Bright 256-color pastel highlights (e.g. 114, 117, 203, 221, 231) must adapt for daylight legibility on light skins
            if skin.isLight {
                for pastelIdx in [114, 117, 203, 221, 231] {
                    let adapted = TerminalColors.ansi256(pastelIdx, skin: skin)
                    XCTAssertGreaterThan(
                        contrastRatio(bg, adapted),
                        2.6,
                        "Expected daylight-adapted ANSI-256 \(pastelIdx) contrast on light skin \(skin.rawValue)"
                    )
                }
            }
        }

        // Verify existing unstyled TerminalBuffer cells dynamically switch effectiveFG/effectiveBG without resetting session!
        AgPalette.applySkin(.dark)
        let buffer = TerminalBuffer(initialCols: 20, initialRows: 4)
        let parser = AnsiParser(buffer: buffer)
        parser.feed("hello\u{1B}[7mR\u{1B}[0m")

        let darkCell = buffer.snapshot().lines[0][0]
        let darkInv = buffer.snapshot().lines[0][5]
        XCTAssertEqual(darkCell.effectiveFG, 0xFFE6EAF5)
        XCTAssertEqual(darkCell.effectiveBG, 0xFF0B0D12)
        XCTAssertEqual(darkInv.effectiveFG, 0xFF0B0D12)
        XCTAssertEqual(darkInv.effectiveBG, 0xFFE6EAF5)

        AgPalette.applySkin(.appleGlass)
        let glassCell = buffer.snapshot().lines[0][0]
        let glassInv = buffer.snapshot().lines[0][5]
        XCTAssertEqual(glassCell.effectiveFG, 0xFF101A29)
        XCTAssertEqual(glassCell.effectiveBG, 0xFFC2CBD7)
        XCTAssertEqual(glassInv.effectiveFG, 0xFFC2CBD7)
        XCTAssertEqual(glassInv.effectiveBG, 0xFF101A29)

        AgPalette.applySkin(.celadonJade)
        let jadeCell = buffer.snapshot().lines[0][0]
        let jadeInv = buffer.snapshot().lines[0][5]
        XCTAssertEqual(jadeCell.effectiveFG, 0xFF10241E)
        XCTAssertEqual(jadeCell.effectiveBG, 0xFFCAD7D1)
        XCTAssertEqual(jadeInv.effectiveFG, 0xFFCAD7D1)
        XCTAssertEqual(jadeInv.effectiveBG, 0xFF10241E)

        // Verify TerminalCanvasUIView updates translucency, background & keyboardAppearance on skin change notification
        let canvas = TerminalCanvasUIView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        XCTAssertEqual(canvas.keyboardAppearance, .light)
        XCTAssertTrue(canvas.isOpaque)

        AgPalette.applySkin(.appleGlass)
        XCTAssertEqual(canvas.keyboardAppearance, .light)
        XCTAssertFalse(canvas.isOpaque)

        AgPalette.applySkin(.dark)
        XCTAssertEqual(canvas.keyboardAppearance, .dark)
        XCTAssertTrue(canvas.isOpaque)
    }

    @MainActor
    func testAppSettingsThemePersistenceAndLegacyFallback() async throws {
        let app = try await makeCoordinator(tag: "theme", keyByte: "e4")

        // 1. Legacy v2.3.0 JSON without `theme` field defaults cleanly to "dark"
        let legacyJSON = #"{"autocompleteEnabled":true,"terminalFontSize":16}"#
        let legacyDecoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacyDecoded.theme, "dark")
        XCTAssertEqual(legacyDecoded.terminalFontSize, 16)

        // 2. Unknown / empty `theme` JSON normalizes to "dark"
        let unknownJSON = #"{"theme":"cyberpunk_neon","terminalFontSize":14}"#
        let unknownDecoded = try JSONDecoder().decode(AppSettings.self, from: Data(unknownJSON.utf8))
        XCTAssertEqual(unknownDecoded.theme, "dark")

        // 3. Persist each of the 4 built-in skins via SettingsStore -> saveSettings / getSettings
        for skin in [AgSkin.minimalLight, AgSkin.appleGlass, AgSkin.celadonJade, AgSkin.dark] {
            var next = app.settings.settings
            next.theme = skin.rawValue
            await app.settings.updateSettings(next)

            XCTAssertEqual(app.settings.settings.theme, skin.rawValue)
            XCTAssertEqual(app.settings.activeSkin, skin)
            XCTAssertEqual(AgPalette.currentSkin, skin)

            let fetched: AppSettings = try await app.core.callEmpty("getSettings")
            XCTAssertEqual(fetched.theme, skin.rawValue)
        }

        // 4. Refresh reloads persisted skin into SettingsStore.activeSkin & AgPalette.currentSkin
        var jadeCfg = app.settings.settings
        jadeCfg.theme = AgSkin.celadonJade.rawValue
        let _: AppSettings = try await app.core.call("saveSettings", jadeCfg)

        AgPalette.applySkin(.dark)
        await app.settings.refresh()
        XCTAssertEqual(app.settings.settings.theme, "celadon_jade")
        XCTAssertEqual(app.settings.activeSkin, .celadonJade)
        XCTAssertEqual(AgPalette.currentSkin, .celadonJade)
    }
}
