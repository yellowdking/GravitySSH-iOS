import Combine
import CoreText
import SwiftUI
import UIKit

final class TerminalCanvasUIView: TerminalKeyResponderView {
    static let padX: CGFloat = 6
    static let padY: CGFloat = 4

    weak var controller: TerminalSessionController? {
        didSet {
            if controller !== oldValue {
                oldValue?.onCancelImeComposition = nil
                bindController()
            }
        }
    }
    var touchMode: TouchCursorMode = .auto
    var touchSensitivity: TouchSensitivity = .standard {
        didSet { touchEngine.sensitivity = touchSensitivity }
    }
    var touchInertiaEnabled: Bool = true
    var onGridResize: ((Int, Int) -> Void)?
    var onFontSizeChanged: ((CGFloat) -> Void)?
    var onFontSizeCommitted: ((Int) -> Void)?
    var onCanvasMetricsChanged: ((CGFloat, CGFloat, CGSize) -> Void)?

    private var fontSet = CoreTextFontSet(size: 14)
    private var lastGridCols = 0
    private var lastGridRows = 0
    private var lastReportedSize = CGSize.zero
    private var cancellables = Set<AnyCancellable>()
    private let touchEngine = TouchCursorEngine(sensitivity: .standard)
    private let selectionHaptic = UISelectionFeedbackGenerator()
    private var flingWorkItems: [DispatchWorkItem] = []
    private var tapFlashCell: (row: Int, col: Int)?
    private var tapFlashWorkItem: DispatchWorkItem?
    private var draggingHandle: SelectionHandle = .none
    private var lastPanTranslation = CGPoint.zero
    private var lastPanTimestamp: TimeInterval = 0
    private var isIndirectScroll = false
    private var scrollPixelAccum: CGFloat = 0
    private var pinchBaseFontSize: CGFloat = 14
    private let glyphCache = TerminalGlyphLookupCache()
    private var skinObserver: NSObjectProtocol?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        applyActiveSkinAppearance()
        contentMode = .redraw
        setupGestures()
        skinObserver = NotificationCenter.default.addObserver(
            forName: .agSkinDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyActiveSkinAppearance()
            self?.setNeedsDisplay()
        }
        onMarkedText = { [weak self] text, _ in
            self?.controller?.updateComposingPreview(text)
        }
        onMarkedTextChanged = { [weak self] in self?.setNeedsDisplay() }
        onPasteText = { [weak self] raw in
            guard let ctrl = self?.controller else { return }
            ctrl.selection = nil
            ctrl.scrollToBottom()
            ctrl.pasteText(raw, pasteGuardEnabled: true)
        }
    }

    deinit {
        if let skinObserver {
            NotificationCenter.default.removeObserver(skinObserver)
        }
        flingWorkItems.forEach { $0.cancel() }
        tapFlashWorkItem?.cancel()
    }

    private func applyActiveSkinAppearance() {
        let skin = AgPalette.currentSkin
        let isGlass = skin.isGlass
        isOpaque = !isGlass
        backgroundColor = isGlass
            ? TerminalColors.uiColor(TerminalColors.defaultBG(for: skin), alphaScale: 0.58)
            : TerminalColors.uiColor(TerminalColors.defaultBG(for: skin))
        let targetKbAppearance: UIKeyboardAppearance = skin.isLight ? .light : .dark
        if keyboardAppearance != targetKbAppearance {
            keyboardAppearance = targetKbAppearance
            if isFirstResponder {
                reloadInputViews()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setFontSize(_ size: CGFloat) {
        let clamped = min(22, max(10, size))
        guard abs(clamped - fontSet.fontSize) >= 0.2 else { return }
        fontSet = CoreTextFontSet(size: clamped)
        glyphCache.clear()
        recalculateGridIfNeeded(force: true)
        setNeedsDisplay()
    }

    private func bindController() {
        cancellables.removeAll()
        cancelFling()
        guard let ctrl = controller else { setNeedsDisplay(); return }
        ctrl.onCancelImeComposition = { [weak self] in
            self?.cancelMarkedTextWithoutCommit()
        }
        if !markedBuffer.isEmpty {
            ctrl.updateComposingPreview(markedBuffer)
        }
        Publishers.Merge4(
            ctrl.$frameVersion.map { _ in () }.eraseToAnyPublisher(),
            ctrl.$selection.map { _ in () }.eraseToAnyPublisher(),
            ctrl.$searchMatches.map { _ in () }.eraseToAnyPublisher(),
            ctrl.$activeSearchMatchIndex.map { _ in () }.eraseToAnyPublisher()
        )
        .sink { [weak self] _ in
            if Thread.isMainThread { self?.setNeedsDisplay() }
            else { DispatchQueue.main.async { self?.setNeedsDisplay() } }
        }
        .store(in: &cancellables)
        recalculateGridIfNeeded(force: true)
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        recalculateGridIfNeeded(force: false)
    }

    private func recalculateGridIfNeeded(force: Bool) {
        guard bounds.width > 20, bounds.height > 20 else { return }
        let cols = max(20, Int(floor(max(20, bounds.width - Self.padX * 2) / fontSet.cellWidth)))
        let rows = max(5, Int(floor(max(20, bounds.height - Self.padY * 2) / fontSet.cellHeight)))
        if force || cols != lastGridCols || rows != lastGridRows {
            lastGridCols = cols; lastGridRows = rows
            onGridResize?(cols, rows)
        }
        if force || bounds.size != lastReportedSize {
            lastReportedSize = bounds.size
            onCanvasMetricsChanged?(fontSet.cellWidth, fontSet.cellHeight, bounds.size)
        }
    }

    // MARK: - CoreText 3-Pass Renderer

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let skin = AgPalette.currentSkin
        let defaultBG = TerminalColors.defaultBG(for: skin)
        let bgComp = TerminalColors.components(defaultBG)
        ctx.clear(bounds)
        ctx.setFillColor(red: bgComp.r, green: bgComp.g, blue: bgComp.b, alpha: skin.isGlass ? 0.58 : bgComp.a)
        ctx.fill(bounds)
        guard let ctrl = controller else { return }

        let snap = ctrl.snapshot
        let cellW = fontSet.cellWidth
        let cellH = fontSet.cellHeight
        let px = Self.padX
        let py = Self.padY
        cursorScreenRect = CGRect(x: px + CGFloat(snap.cursorCol) * cellW, y: py + CGFloat(snap.cursorRow) * cellH, width: cellW, height: cellH)

        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)

        var runGlyphs: [CGGlyph] = []
        var runPositions: [CGPoint] = []
        runGlyphs.reserveCapacity(128)
        runPositions.reserveCapacity(128)

        for r in 0..<snap.lines.count {
            let rowTop = py + CGFloat(r) * cellH
            if rowTop >= bounds.height { break }
            let row = snap.lines[r]
            let rowCount = row.count
            let baselineY = rowTop + fontSet.ascent + 1.0

            // Pass 1: Coalesced Cell Backgrounds
            var bgActive = false, bgARGB: UInt32 = 0, bgStart = 0, bgEnd = 0
            for c in 0..<rowCount {
                if px + CGFloat(c) * cellW >= bounds.width { break }
                let cell = row[c]
                if cell.isContinuation { continue }
                let span = cell.isWide ? 2 : 1
                let cellBg = cell.inverse
                    ? TerminalColors.resolveFG(cell.fg, skin: skin)
                    : TerminalColors.resolveBG(cell.bg, skin: skin)
                if cellBg != defaultBG {
                    if bgActive && cellBg == bgARGB && c == bgEnd {
                        bgEnd = c + span
                    } else {
                        if bgActive { fillARGBRect(ctx, argb: bgARGB, x: px + CGFloat(bgStart) * cellW, y: rowTop, w: CGFloat(bgEnd - bgStart) * cellW + 0.5, h: cellH + 0.5) }
                        bgActive = true; bgARGB = cellBg; bgStart = c; bgEnd = c + span
                    }
                } else if bgActive {
                    fillARGBRect(ctx, argb: bgARGB, x: px + CGFloat(bgStart) * cellW, y: rowTop, w: CGFloat(bgEnd - bgStart) * cellW + 0.5, h: cellH + 0.5)
                    bgActive = false
                }
            }
            if bgActive {
                fillARGBRect(ctx, argb: bgARGB, x: px + CGFloat(bgStart) * cellW, y: rowTop, w: CGFloat(bgEnd - bgStart) * cellW + 0.5, h: cellH + 0.5)
            }

            // Pass 2: Coalesced Menlo Glyph Runs + PingFang SC / CJK Fallback
            var activeFg: UInt32 = 0, activeBold = false, activeDim = false
            func flushGlyphRun() {
                guard !runGlyphs.isEmpty else { return }
                let ctFont = activeBold ? fontSet.boldFont : fontSet.regularFont
                let c = TerminalColors.components(activeFg)
                ctx.setFillColor(red: c.r, green: c.g, blue: c.b, alpha: c.a * (activeDim ? 0.62 : 1.0))
                CTFontDrawGlyphs(ctFont, runGlyphs, runPositions, runGlyphs.count, ctx)
                runGlyphs.removeAll(keepingCapacity: true)
                runPositions.removeAll(keepingCapacity: true)
            }

            for c in 0..<rowCount {
                let x = px + CGFloat(c) * cellW
                if x >= bounds.width { break }
                let cell = row[c]
                if cell.isContinuation { continue }
                if cell.isBlank { flushGlyphRun(); continue }

                let fg = cell.inverse
                    ? TerminalColors.resolveBG(cell.bg, skin: skin)
                    : TerminalColors.resolveFG(cell.fg, skin: skin)
                var singleGlyph: CGGlyph = 0
                var canBatch = false
                if !cell.isWide && (cell.combining?.isEmpty != false) {
                    if cell.codePoint >= 0x20 && cell.codePoint <= 0x7E {
                        let idx = Int(cell.codePoint - 0x20)
                        singleGlyph = cell.bold ? fontSet.boldASCIIGlyphs[idx] : fontSet.regularASCIIGlyphs[idx]
                        canBatch = singleGlyph != 0
                    } else if cell.codePoint > 0x7E && cell.codePoint <= 0xFFFF {
                        singleGlyph = glyphCache.monoGlyph(codePoint: cell.codePoint, bold: cell.bold, fontSet: fontSet)
                        canBatch = singleGlyph != 0
                    }
                }
                if canBatch {
                    if !runGlyphs.isEmpty && (fg != activeFg || cell.bold != activeBold || cell.dim != activeDim) { flushGlyphRun() }
                    activeFg = fg; activeBold = cell.bold; activeDim = cell.dim
                    runGlyphs.append(singleGlyph)
                    runPositions.append(CGPoint(x: x, y: baselineY))
                } else {
                    flushGlyphRun()
                    glyphCache.drawFallbackCell(ctx: ctx, cell: cell, fg: fg, fontSet: fontSet, x: x, baselineY: baselineY, maxWidth: cellW * (cell.isWide ? 2.0 : 1.0))
                }
            }
            flushGlyphRun()

            // Pass 3a: Coalesced Underlines
            var ulActive = false, ulColor: UInt32 = 0, ulStart = 0, ulEnd = 0
            let ulY = rowTop + cellH - 1.5
            for c in 0..<rowCount {
                if px + CGFloat(c) * cellW >= bounds.width { break }
                let cell = row[c]
                if cell.isContinuation { continue }
                let span = cell.isWide ? 2 : 1
                if cell.underline {
                    let fg = cell.inverse
                        ? TerminalColors.resolveBG(cell.bg, skin: skin)
                        : TerminalColors.resolveFG(cell.fg, skin: skin)
                    if ulActive && fg == ulColor && c == ulEnd {
                        ulEnd = c + span
                    } else {
                        if ulActive { strokeARGBLine(ctx, argb: ulColor, x1: px + CGFloat(ulStart) * cellW, x2: px + CGFloat(ulEnd) * cellW, y: ulY) }
                        ulActive = true; ulColor = fg; ulStart = c; ulEnd = c + span
                    }
                } else if ulActive {
                    strokeARGBLine(ctx, argb: ulColor, x1: px + CGFloat(ulStart) * cellW, x2: px + CGFloat(ulEnd) * cellW, y: ulY)
                    ulActive = false
                }
            }
            if ulActive { strokeARGBLine(ctx, argb: ulColor, x1: px + CGFloat(ulStart) * cellW, x2: px + CGFloat(ulEnd) * cellW, y: ulY) }
        }

        TerminalCGOverlayPainter.drawOverlays(
            ctx: ctx, bounds: bounds, ctrl: ctrl, snap: snap, fontSet: fontSet,
            markedBuffer: markedBuffer, isFocused: isFirstResponder, tapFlashCell: tapFlashCell, px: px, py: py
        )
        ctx.restoreGState()
    }

    private func fillARGBRect(_ ctx: CGContext, argb: UInt32, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) {
        let c = TerminalColors.components(argb)
        ctx.setFillColor(red: c.r, green: c.g, blue: c.b, alpha: c.a)
        ctx.fill(CGRect(x: x, y: y, width: w, height: h))
    }

    private func strokeARGBLine(_ ctx: CGContext, argb: UInt32, x1: CGFloat, x2: CGFloat, y: CGFloat) {
        let c = TerminalColors.components(argb)
        ctx.setStrokeColor(red: c.r, green: c.g, blue: c.b, alpha: c.a)
        ctx.setLineWidth(1.4)
        ctx.move(to: CGPoint(x: x1, y: y))
        ctx.addLine(to: CGPoint(x: x2, y: y))
        ctx.strokePath()
    }

    // MARK: - Touch, Selection, Pinch, and TouchCursorEngine Gestures

    private func setupGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.38
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.allowedScrollTypesMask = .all
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        [tap, longPress, pan, pinch].forEach(addGestureRecognizer)
    }

    private func pointToCell(_ pt: CGPoint, snap: RenderSnapshot) -> CellPos {
        let c = Int(floor((pt.x - Self.padX) / fontSet.cellWidth))
        let r = Int(floor((pt.y - Self.padY) / fontSet.cellHeight))
        return CellPos(row: min(max(0, r), max(0, snap.rows - 1)), col: min(max(0, c), max(0, snap.cols - 1)))
    }

    @objc private func handleTap(_ gr: UITapGestureRecognizer) {
        guard gr.state == .ended else { return }
        cancelFling()
        _ = becomeFirstResponder()
        guard let ctrl = controller else { return }
        if ctrl.selection != nil { ctrl.selection = nil; return }

        let snap = ctrl.snapshot
        let pos = pointToCell(gr.location(in: self), snap: snap)
        let cursorModeActive = touchMode == .cursor || (touchMode == .auto && snap.altScreen)
        if snap.altScreen && ctrl.isMouseTrackingEnabled() && ctrl.isSgrMouseMode() {
            selectionHaptic.selectionChanged()
            _ = ctrl.sendSgrMouseTap(col0Based: pos.col, row0Based: pos.row)
            flashCell(row: pos.row, col: pos.col)
        } else if cursorModeActive && snap.altScreen {
            let steps = touchEngine.computeTapToCursorSteps(
                cursorRow: snap.cursorRow, cursorCol: snap.cursorCol,
                targetRow: pos.row, targetCol: pos.col,
                screenRows: snap.rows, screenCols: snap.cols
            )
            if !steps.isEmpty {
                selectionHaptic.selectionChanged()
                for step in steps { _ = ctrl.sendArrow(step.dir, repeat: step.count) }
                flashCell(row: pos.row, col: pos.col)
            }
        }
    }

    @objc private func handleLongPress(_ gr: UILongPressGestureRecognizer) {
        guard gr.state == .began, let ctrl = controller else { return }
        cancelFling()
        let snap = ctrl.snapshot
        let pos = pointToCell(gr.location(in: self), snap: snap)
        ctrl.selection = TerminalSelectionHelper.selectWordAt(snapshot: snap, row: pos.row, col: pos.col)
        selectionHaptic.selectionChanged()
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        guard let ctrl = controller else { return }
        let snap = ctrl.snapshot
        let loc = gr.location(in: self)
        let trans = gr.translation(in: self)
        let now = CACurrentMediaTime()

        switch gr.state {
        case .began:
            cancelFling()
            selectionHaptic.prepare()
            isIndirectScroll = (gr.numberOfTouches == 0)
            lastPanTranslation = trans; lastPanTimestamp = now; scrollPixelAccum = 0
            touchEngine.reset()
            draggingHandle = isIndirectScroll ? .none : (ctrl.selection.map {
                TerminalSelectionHelper.hitTestHandle(
                    x: loc.x, y: loc.y, selection: $0,
                    cellW: fontSet.cellWidth, cellH: fontSet.cellHeight,
                    padX: Self.padX, padY: Self.padY, radiusPt: 26
                )
            } ?? .none)

        case .changed:
            let dx = trans.x - lastPanTranslation.x, dy = trans.y - lastPanTranslation.y
            let dt = max(0.004, now - lastPanTimestamp)
            lastPanTranslation = trans; lastPanTimestamp = now

            if draggingHandle != .none, let sel = ctrl.selection {
                let target = pointToCell(loc, snap: snap)
                let nextSel = draggingHandle == .start
                    ? TextSelection(anchor: sel.end, focus: target)
                    : TextSelection(anchor: sel.start, focus: target)
                if nextSel != sel {
                    ctrl.selection = nextSel
                    selectionHaptic.selectionChanged()
                }
                return
            }

            if !isIndirectScroll && (touchMode == .cursor || (touchMode == .auto && snap.altScreen)) {
                if snap.scrollOffset > 0 { ctrl.scrollToBottom() }
                let drag = touchEngine.onDragDelta(
                    dxPt: dx, dyPt: dy, dtSec: dt,
                    cellWidthPt: fontSet.cellWidth, cellHeightPt: fontSet.cellHeight, axisLock: true
                )
                ctrl.updateVelocityBadge(drag.velocity)
                if !drag.steps.isEmpty {
                    selectionHaptic.selectionChanged()
                    for step in drag.steps { _ = ctrl.sendArrow(step.dir, repeat: step.count) }
                }
            } else {
                scrollPixelAccum += dy
                let linesDelta = Int(scrollPixelAccum / fontSet.cellHeight)
                if linesDelta != 0 {
                    scrollPixelAccum -= CGFloat(linesDelta) * fontSet.cellHeight
                    let cell = pointToCell(loc, snap: snap)
                    ctrl.handleViewportScroll(linesDelta: linesDelta, col0Based: cell.col, row0Based: cell.row)
                }
            }

        case .ended, .cancelled:
            if draggingHandle != .none { draggingHandle = .none; isIndirectScroll = false; return }
            let useCursor = !isIndirectScroll && (touchMode == .cursor || (touchMode == .auto && snap.altScreen))
            isIndirectScroll = false
            if useCursor && touchInertiaEnabled && gr.state == .ended {
                let vel = gr.velocity(in: self)
                scheduleFlingPulses(touchEngine.computeFlingSchedule(
                    vxPtPerSec: vel.x, vyPtPerSec: vel.y,
                    cellWidthPt: fontSet.cellWidth, cellHeightPt: fontSet.cellHeight
                ))
            }

        default: break
        }
    }

    @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
        switch gr.state {
        case .began:
            pinchBaseFontSize = fontSet.fontSize
        case .changed:
            let next = min(22, max(10, round(pinchBaseFontSize * gr.scale)))
            if next != fontSet.fontSize {
                setFontSize(next)
                onFontSizeChanged?(next)
                selectionHaptic.selectionChanged()
            }
        case .ended, .cancelled:
            onFontSizeCommitted?(Int(round(fontSet.fontSize)))
        default: break
        }
    }

    private func scheduleFlingPulses(_ pulses: [FlingPulse]) {
        cancelFling()
        var cumulativeMs = 0
        for pulse in pulses {
            cumulativeMs += Int(pulse.delayMs)
            let work = DispatchWorkItem { [weak self] in
                guard let self, let ctrl = self.controller else { return }
                self.selectionHaptic.selectionChanged()
                _ = ctrl.sendArrow(pulse.step.dir, repeat: pulse.step.count)
            }
            flingWorkItems.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(cumulativeMs), execute: work)
        }
    }

    private func cancelFling() {
        flingWorkItems.forEach { $0.cancel() }
        flingWorkItems.removeAll()
    }

    private func flashCell(row: Int, col: Int) {
        tapFlashWorkItem?.cancel()
        tapFlashCell = (row, col)
        setNeedsDisplay()
        let work = DispatchWorkItem { [weak self] in
            self?.tapFlashCell = nil
            self?.setNeedsDisplay()
        }
        tapFlashWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }
}
