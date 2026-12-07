import CoreText
import SwiftUI
import UIKit

struct SelectionToolbarView: View {
    let selection: TextSelection
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let canvasSize: CGSize
    let padX: CGFloat
    let padY: CGFloat
    let onCopy: () -> Void
    let onSelectLine: () -> Void
    let onSelectAll: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        if canvasSize.width > 0, canvasSize.height > 0 {
            let barWidth: CGFloat = 212
            let barHeight: CGFloat = 38
            let gap: CGFloat = 8
            let margin: CGFloat = 8
            let handleDrop: CGFloat = 28

            let startPos = selection.start
            let endPos = selection.end
            let topY = padY + CGFloat(startPos.row) * cellHeight
            let bottomY = padY + CGFloat(endPos.row + 1) * cellHeight

            let rawY = (topY >= barHeight + gap + margin)
                ? (topY - barHeight - gap)
                : (bottomY + handleDrop)
            let clampedY = min(max(margin, rawY), max(margin, canvasSize.height - barHeight - margin))

            let midX = padX + CGFloat(startPos.col + endPos.col + 1) * 0.5 * cellWidth
            let clampedX = min(max(margin, midX - barWidth * 0.5), max(margin, canvasSize.width - barWidth - margin))

            HStack(spacing: 0) {
                toolbarAction("复制", color: AgPalette.cyan, bold: true, action: onCopy)
                toolbarDivider
                toolbarAction("整行", color: AgPalette.textPrimary, bold: false, action: onSelectLine)
                toolbarDivider
                toolbarAction("全选", color: AgPalette.textPrimary, bold: false, action: onSelectAll)
                toolbarDivider
                toolbarAction("✕", color: AgPalette.textMuted, bold: false, action: onDismiss)
            }
            .frame(width: barWidth, height: barHeight)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(AgPalette.cardElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(AgPalette.cyan.opacity(0.55), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
            .position(x: clampedX + barWidth * 0.5, y: clampedY + barHeight * 0.5)
        }
    }

    private func toolbarAction(_ title: String, color: Color, bold: Bool, action: @escaping () -> Void) -> some View {
        Button {
            AgHaptics.lightTap()
            action()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: bold ? .bold : .medium))
                .foregroundColor(color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(AgPalette.borderStrong)
            .frame(width: 1, height: 18)
    }
}

enum TerminalCGOverlayPainter {
    static func drawOverlays(
        ctx: CGContext,
        bounds: CGRect,
        ctrl: TerminalSessionController,
        snap: RenderSnapshot,
        fontSet: CoreTextFontSet,
        markedBuffer: String,
        isFocused: Bool,
        tapFlashCell: (row: Int, col: Int)?,
        px: CGFloat,
        py: CGFloat
    ) {
        let cellW = fontSet.cellWidth
        let cellH = fontSet.cellHeight

        let skin = AgPalette.currentSkin
        let cursorUI = TerminalColors.uiColor(TerminalColors.cursorColor(for: skin))
        let selTintUI = TerminalColors.uiColor(TerminalColors.selectionTint(for: skin))

        for (idx, match) in ctrl.searchMatches.enumerated() {
            let top = py + CGFloat(match.row) * cellH
            if top >= bounds.height { continue }
            let spanCols = max(1, match.endCol - match.startCol + 1)
            ctx.setFillColor(AgPalette.uiAmber.withAlphaComponent(idx == ctrl.activeSearchMatchIndex ? 0.55 : 0.28).cgColor)
            ctx.fill(CGRect(x: px + CGFloat(match.startCol) * cellW, y: top, width: CGFloat(spanCols) * cellW, height: cellH))
        }

        if let flash = tapFlashCell, flash.row >= 0, flash.row < snap.rows, flash.col >= 0, flash.col < snap.cols {
            let r = CGRect(x: px + CGFloat(flash.col) * cellW - 1, y: py + CGFloat(flash.row) * cellH - 1, width: cellW + 2, height: cellH + 2)
            ctx.setFillColor(selTintUI.withAlphaComponent(0.22).cgColor)
            ctx.fill(r)
            ctx.setStrokeColor(selTintUI.cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(r)
        }

        if snap.cursorVisible && snap.scrollOffset == 0 && snap.cursorRow >= 0 && snap.cursorRow < snap.rows && snap.cursorCol >= 0 && snap.cursorCol < snap.cols {
            let cx = px + CGFloat(snap.cursorCol) * cellW
            let cy = py + CGFloat(snap.cursorRow) * cellH
            if !markedBuffer.isEmpty {
                let box = CGRect(x: cx, y: cy, width: max(cellW, min(bounds.width - cx - 4, CGFloat(max(2, markedBuffer.count * 2)) * cellW)), height: cellH)
                ctx.setFillColor(AgPalette.uiCardElevated.cgColor)
                ctx.fill(box)
                let attrs: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): fontSet.cjkRegularFont,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): selTintUI.cgColor
                ]
                ctx.textPosition = CGPoint(x: cx + 1, y: cy + fontSet.ascent + 1)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: markedBuffer, attributes: attrs) as CFAttributedString), ctx)
                ctx.setStrokeColor(selTintUI.cgColor)
                ctx.setLineWidth(1.5)
                ctx.move(to: CGPoint(x: cx, y: cy + cellH - 1))
                ctx.addLine(to: CGPoint(x: cx + box.width, y: cy + cellH - 1))
                ctx.strokePath()
            } else {
                let cursorW = isFocused ? max(2.2, cellW * 0.22) : cellW
                ctx.setFillColor(cursorUI.withAlphaComponent(isFocused ? 0.92 : 0.36).cgColor)
                ctx.fill(CGRect(x: cx, y: cy + 1, width: cursorW, height: cellH - 2))
            }
        }

        if let sel = ctrl.selection, !snap.lines.isEmpty, snap.cols > 0 {
            let s = sel.start, e = sel.end
            ctx.setFillColor(selTintUI.withAlphaComponent(skin.isLight ? 0.22 : 0.28).cgColor)
            let minR = max(0, s.row), maxR = min(snap.lines.count - 1, e.row)
            if minR <= maxR {
                for r in minR...maxR {
                    guard let colRange = sel.colRangeForRow(r, totalCols: snap.cols) else { continue }
                    ctx.fill(CGRect(x: px + CGFloat(colRange.lowerBound) * cellW, y: py + CGFloat(r) * cellH, width: CGFloat(colRange.count) * cellW, height: cellH))
                }
            }
            drawHandle(ctx: ctx, x: px + CGFloat(min(max(0, s.col), snap.cols - 1)) * cellW, topY: py + CGFloat(s.row) * cellH, cellH: cellH, isStart: true, tint: selTintUI)
            drawHandle(ctx: ctx, x: px + CGFloat(min(max(0, e.col), snap.cols - 1) + 1) * cellW, topY: py + CGFloat(e.row) * cellH, cellH: cellH, isStart: false, tint: selTintUI)
        }
    }

    private static func drawHandle(ctx: CGContext, x: CGFloat, topY: CGFloat, cellH: CGFloat, isStart: Bool, tint: UIColor) {
        let bottomY = topY + cellH, r: CGFloat = 6.5
        ctx.setStrokeColor(tint.cgColor)
        ctx.setLineWidth(2.2)
        ctx.move(to: CGPoint(x: x, y: topY))
        ctx.addLine(to: CGPoint(x: x, y: bottomY))
        ctx.strokePath()
        let cx = isStart ? (x - r * 0.5) : (x + r * 0.5)
        ctx.setFillColor(tint.cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - r, y: bottomY, width: r * 2, height: r * 2))
    }
}

final class TerminalGlyphLookupCache {
    private var monoBMP: [UInt32: CGGlyph] = [:]
    private var cjkBMP: [UInt32: (glyph: CGGlyph, advance: CGFloat)] = [:]

    func clear() {
        monoBMP.removeAll(keepingCapacity: true)
        cjkBMP.removeAll(keepingCapacity: true)
    }

    func monoGlyph(codePoint: UInt32, bold: Bool, fontSet: CoreTextFontSet) -> CGGlyph {
        let key = codePoint | (bold ? 0x1_0000 : 0)
        if let cached = monoBMP[key] { return cached }
        let ctFont = bold ? fontSet.boldFont : fontSet.regularFont
        var uni = UniChar(codePoint), glyph: CGGlyph = 0
        let resolved: CGGlyph = (CTFontGetGlyphsForCharacters(ctFont, &uni, &glyph, 1) && glyph != 0) ? glyph : 0
        if monoBMP.count >= 1024 { monoBMP.removeAll(keepingCapacity: true) }
        monoBMP[key] = resolved
        return resolved
    }

    func drawFallbackCell(
        ctx: CGContext,
        cell: TerminalCell,
        fg: UInt32,
        fontSet: CoreTextFontSet,
        x: CGFloat,
        baselineY: CGFloat,
        maxWidth: CGFloat
    ) {
        let baseFont = cell.bold ? fontSet.cjkBoldFont : fontSet.cjkRegularFont
        let comp = TerminalColors.components(fg)
        let alpha = comp.a * (cell.dim ? 0.6 : 1.0)

        if cell.codePoint > 0x7E && cell.codePoint <= 0xFFFF && (cell.combining?.isEmpty != false) {
            let key = cell.codePoint | (cell.bold ? 0x1_0000 : 0)
            let entry: (glyph: CGGlyph, advance: CGFloat)
            if let cached = cjkBMP[key] {
                entry = cached
            } else {
                var uni = UniChar(cell.codePoint), g: CGGlyph = 0, advSz = CGSize.zero
                let ok = CTFontGetGlyphsForCharacters(baseFont, &uni, &g, 1) && g != 0
                let adv = ok ? CGFloat(CTFontGetAdvancesForGlyphs(baseFont, .horizontal, &g, &advSz, 1)) : 0
                entry = (ok ? g : 0, adv)
                if cjkBMP.count >= 2048 { cjkBMP.removeAll(keepingCapacity: true) }
                cjkBMP[key] = entry
            }
            if entry.glyph != 0 {
                var g = entry.glyph
                ctx.setFillColor(red: comp.r, green: comp.g, blue: comp.b, alpha: alpha)
                if entry.advance > maxWidth * 1.04 && entry.advance > 1 {
                    ctx.saveGState()
                    ctx.textMatrix = CGAffineTransform(scaleX: maxWidth / entry.advance, y: -1.0)
                    var pos = CGPoint(x: x, y: baselineY)
                    CTFontDrawGlyphs(baseFont, &g, &pos, 1, ctx)
                    ctx.restoreGState()
                } else {
                    var pos = CGPoint(x: x + (cell.isWide ? max(0, (maxWidth - entry.advance) * 0.5) : 0), y: baselineY)
                    CTFontDrawGlyphs(baseFont, &g, &pos, 1, ctx)
                }
                return
            }
        }

        let str = cell.displayString()
        guard !str.isEmpty else { return }
        let cgColor = CGColor(srgbRed: comp.r, green: comp.g, blue: comp.b, alpha: alpha)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): baseFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): cgColor
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: str, attributes: attrs) as CFAttributedString)
        let adv = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        ctx.saveGState()
        if adv > maxWidth * 1.04 && adv > 1 {
            ctx.textPosition = CGPoint(x: x, y: baselineY)
            ctx.textMatrix = CGAffineTransform(scaleX: maxWidth / adv, y: -1.0)
        } else {
            ctx.textPosition = CGPoint(x: x + (cell.isWide ? max(0, (maxWidth - adv) * 0.5) : 0), y: baselineY)
            ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
        }
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
