import Foundation

final class TerminalBuffer: @unchecked Sendable {
    private static let maxCombiningScalars = 16

    private let lock = NSRecursiveLock()
    private(set) var cols: Int
    private(set) var rows: Int
    let maxScrollback: Int

    private var mainGrid: [[TerminalCell]]
    private var altGrid: [[TerminalCell]]
    private var scrollback: RingScrollback

    private var _isAltScreen: Bool = false
    private var _applicationCursorKeys: Bool = false
    private var _mouseMask: Int = 0
    private var _sgrMouseMode: Bool = false
    private var _bracketedPaste: Bool = false
    private var _cursorVisible: Bool = true

    var isAltScreen: Bool { lock.lock(); defer { lock.unlock() }; return _isAltScreen }
    var applicationCursorKeys: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _applicationCursorKeys }
        set { lock.lock(); _applicationCursorKeys = newValue; lock.unlock() }
    }
    var mouseTrackingEnabled: Bool { lock.lock(); defer { lock.unlock() }; return _mouseMask != 0 }
    var sgrMouseMode: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _sgrMouseMode }
        set { lock.lock(); _sgrMouseMode = newValue; lock.unlock() }
    }
    var bracketedPaste: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _bracketedPaste }
        set { lock.lock(); _bracketedPaste = newValue; lock.unlock() }
    }
    var cursorVisible: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _cursorVisible }
        set { lock.lock(); _cursorVisible = newValue; lock.unlock() }
    }

    private(set) var cursorCol: Int = 0
    private(set) var cursorRow: Int = 0
    var style: TerminalStyle = TerminalStyle()

    private var mainSavedCol = 0, mainSavedRow = 0, mainSavedStyle = TerminalStyle()
    private var altSavedCol = 0, altSavedRow = 0, altSavedStyle = TerminalStyle()
    private var mainCol = 0, mainRow = 0, mainStyle = TerminalStyle()

    private var topMargin: Int = 0
    private var bottomMargin: Int
    private var wrapPending: Bool = false
    private(set) var version: UInt64 = 0
    private var altNanoDirty: Bool = false
    private var cachedNanoHint: Bool = false
    private var lastWriteRow: Int = -1
    private var lastWriteCol: Int = -1

    init(initialCols: Int = 80, initialRows: Int = 24, maxScrollback: Int = 3000) {
        let c = max(10, min(400, initialCols))
        let r = max(5, min(200, initialRows))
        self.cols = c
        self.rows = r
        self.maxScrollback = max(100, maxScrollback)
        self.mainGrid = TerminalBufferOps.makeGrid(rows: r, cols: c)
        self.altGrid = TerminalBufferOps.makeGrid(rows: r, cols: c)
        self.scrollback = RingScrollback(capacity: self.maxScrollback)
        self.bottomMargin = r - 1
    }

    func synchronizedBuffer<T>(_ block: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }; return block()
    }

    func touch() { version &+= 1 }

    private func withActiveGrid<T>(_ body: (inout [[TerminalCell]]) -> T) -> T {
        isAltScreen ? body(&altGrid) : body(&mainGrid)
    }

    private func clearWrapPending() { wrapPending = false; lastWriteRow = -1; lastWriteCol = -1 }

    private func markAltRowDirty(_ row: Int) {
        if isAltScreen && (row == 0 || row >= rows - 2) { altNanoDirty = true }
    }

    private func resetMargins() {
        topMargin = 0; bottomMargin = rows - 1; clearWrapPending()
    }

    private func clampCursor() {
        cursorCol = max(0, min(cols - 1, cursorCol))
        cursorRow = max(0, min(rows - 1, cursorRow))
    }

    func putChar(_ ch: Character) {
        for scalar in ch.unicodeScalars { putCodePoint(scalar.value) }
    }

    func putCodePoint(_ cp: Int) {
        if cp >= 0 && cp <= 0x10FFFF { putCodePoint(UInt32(cp)) }
    }

    func putCodePoint(_ cp: UInt32) {
        let w = codePointWidth(cp)
        if w == 0 || shouldAttachToPreviousCluster(cp) {
            attachCombiningToPrevious(cp)
            return
        }
        if wrapPending { cursorCol = 0; lineFeed(); wrapPending = false }

        if w == 2 && cols >= 2 {
            if cursorCol >= cols - 1 {
                let rowIdx = cursorRow; let colIdx = cursorCol; let curStyle = style
                withActiveGrid { grid in
                    TerminalBufferOps.clearWideAt(row: &grid[rowIdx], c: colIdx, cols: cols, style: curStyle)
                    grid[rowIdx][colIdx] = TerminalCell.blank(curStyle)
                }
                markAltRowDirty(rowIdx)
                cursorCol = 0; lineFeed()
            }
            let writtenRow = cursorRow; let writtenCol = cursorCol; let curStyle = style
            withActiveGrid { grid in
                TerminalBufferOps.writeWideCell(
                    grid: &grid, r: writtenRow, c: writtenCol, rows: rows, cols: cols, codePoint: cp, style: curStyle
                )
            }
            lastWriteRow = writtenRow; lastWriteCol = writtenCol
            markAltRowDirty(writtenRow)
            if cursorCol + 2 >= cols { cursorCol = cols - 1; wrapPending = true }
            else { cursorCol += 2 }
        } else {
            let writtenRow = cursorRow; let writtenCol = cursorCol; let curStyle = style
            withActiveGrid { grid in
                TerminalBufferOps.writeCell(
                    grid: &grid, r: writtenRow, c: writtenCol, rows: rows, cols: cols, codePoint: cp, style: curStyle
                )
            }
            lastWriteRow = writtenRow; lastWriteCol = writtenCol
            markAltRowDirty(writtenRow)
            if cursorCol >= cols - 1 { wrapPending = true } else { cursorCol += 1 }
        }
    }

    private func shouldAttachToPreviousCluster(_ cp: UInt32) -> Bool {
        guard lastWriteRow >= 0, lastWriteRow < rows, lastWriteCol >= 0, lastWriteCol < cols else { return false }
        let cell = isAltScreen ? altGrid[lastWriteRow][lastWriteCol] : mainGrid[lastWriteRow][lastWriteCol]
        if cell.isContinuation || cell.codePoint == 0 { return false }
        if cell.combining?.unicodeScalars.last?.value == 0x200D && cp >= 0x2000 { return true }
        return isEmojiSkinToneModifier(cp) && cell.codePoint >= 0x2000
    }

    private func attachCombiningToPrevious(_ cp: UInt32) {
        guard lastWriteRow >= 0, lastWriteRow < rows, lastWriteCol >= 0, lastWriteCol < cols,
              let scalar = UnicodeScalar(cp) else { return }
        let r = lastWriteRow; let c = lastWriteCol
        withActiveGrid { grid in
            var cell = grid[r][c]
            guard !cell.isContinuation, cell.codePoint != 0 else { return }
            var existing = cell.combining ?? ""
            guard existing.unicodeScalars.count < Self.maxCombiningScalars else { return }
            existing.unicodeScalars.append(scalar)
            cell.combining = existing
            grid[r][c] = cell
        }
        markAltRowDirty(r)
    }

    func carriageReturn() { cursorCol = 0; clearWrapPending() }
    func backspace() { clearWrapPending(); if cursorCol > 0 { cursorCol -= 1 } }
    func tab() { clearWrapPending(); cursorCol = min(cols - 1, ((cursorCol / 8) + 1) * 8) }

    func lineFeed() {
        clearWrapPending()
        if cursorRow == bottomMargin { scrollUp(1) }
        else if cursorRow < rows - 1 { cursorRow += 1 }
    }

    func reverseIndex() {
        clearWrapPending()
        if cursorRow == topMargin { scrollDown(1) }
        else if cursorRow > 0 { cursorRow -= 1 }
    }

    func moveCursorTo(row: Int, col: Int) {
        clearWrapPending()
        cursorRow = max(0, min(rows - 1, row))
        cursorCol = max(0, min(cols - 1, col))
    }

    func moveCursorBy(dRow: Int, dCol: Int) {
        moveCursorTo(row: cursorRow + dRow, col: cursorCol + dCol)
    }

    func saveCursor() {
        if isAltScreen { altSavedCol = cursorCol; altSavedRow = cursorRow; altSavedStyle = style }
        else { mainSavedCol = cursorCol; mainSavedRow = cursorRow; mainSavedStyle = style }
    }

    func restoreCursor() {
        if isAltScreen { cursorCol = altSavedCol; cursorRow = altSavedRow; style = altSavedStyle }
        else { cursorCol = mainSavedCol; cursorRow = mainSavedRow; style = mainSavedStyle }
        clampCursor(); clearWrapPending()
    }

    func setScrollRegion(top: Int, bottom: Int) {
        let t = max(0, min(rows - 1, top)); let b = max(0, min(rows - 1, bottom))
        topMargin = t < b ? t : 0; bottomMargin = t < b ? b : (rows - 1)
        moveCursorTo(row: 0, col: 0)
    }

    func scrollUp(_ count: Int) {
        lastWriteRow = -1; lastWriteCol = -1
        let curStyle = style; let alt = isAltScreen
        withActiveGrid { grid in
            TerminalBufferOps.scrollUp(
                grid: &grid, scrollback: &scrollback, topMargin: topMargin, bottomMargin: bottomMargin,
                cols: cols, rows: rows, isAltScreen: alt, style: curStyle, count: count
            )
        }
        if isAltScreen { altNanoDirty = true }
    }

    func scrollDown(_ count: Int) {
        lastWriteRow = -1; lastWriteCol = -1
        let curStyle = style
        withActiveGrid { grid in
            TerminalBufferOps.scrollDown(
                grid: &grid, topMargin: topMargin, bottomMargin: bottomMargin, cols: cols, style: curStyle, count: count
            )
        }
        if isAltScreen { altNanoDirty = true }
    }

    func eraseDisplay(_ mode: Int) {
        clearWrapPending()
        let curStyle = style; let r = cursorRow; let c = cursorCol; let alt = isAltScreen
        withActiveGrid { grid in
            TerminalBufferOps.eraseDisplay(
                grid: &grid, cursorRow: r, cursorCol: c, cols: cols, rows: rows, style: curStyle, mode: mode
            ) {
                if !alt { scrollback.clear() }
            }
        }
        if isAltScreen { altNanoDirty = true }
    }

    func eraseLine(_ mode: Int) {
        clearWrapPending(); let r = cursorRow; let c = cursorCol; let curStyle = style
        withActiveGrid { grid in TerminalBufferOps.eraseLine(row: &grid[r], cursorCol: c, cols: cols, style: curStyle, mode: mode) }
        markAltRowDirty(r)
    }

    func eraseChars(_ count: Int) {
        clearWrapPending(); let r = cursorRow; let c = cursorCol; let curStyle = style
        withActiveGrid { grid in TerminalBufferOps.eraseChars(row: &grid[r], cursorCol: c, cols: cols, style: curStyle, count: count) }
        markAltRowDirty(r)
    }

    func deleteChars(_ count: Int) {
        clearWrapPending(); let r = cursorRow; let c = cursorCol; let curStyle = style
        withActiveGrid { grid in TerminalBufferOps.deleteChars(row: &grid[r], cursorCol: c, cols: cols, style: curStyle, count: count) }
        markAltRowDirty(r)
    }

    func insertChars(_ count: Int) {
        clearWrapPending(); let r = cursorRow; let c = cursorCol; let curStyle = style
        withActiveGrid { grid in TerminalBufferOps.insertChars(row: &grid[r], cursorCol: c, cols: cols, style: curStyle, count: count) }
        markAltRowDirty(r)
    }

    func insertLines(_ count: Int) {
        clearWrapPending()
        guard cursorRow >= topMargin && cursorRow <= bottomMargin else { return }
        carriageReturn(); let r = cursorRow; let curStyle = style
        withActiveGrid { grid in
            TerminalBufferOps.scrollDown(grid: &grid, topMargin: r, bottomMargin: bottomMargin, cols: cols, style: curStyle, count: count)
        }
        if isAltScreen { altNanoDirty = true }
    }

    func deleteLines(_ count: Int) {
        clearWrapPending()
        guard cursorRow >= topMargin && cursorRow <= bottomMargin else { return }
        carriageReturn(); let r = cursorRow; let curStyle = style
        withActiveGrid { grid in
            TerminalBufferOps.scrollUp(
                grid: &grid, scrollback: &scrollback, topMargin: r, bottomMargin: bottomMargin,
                cols: cols, rows: rows, isAltScreen: true, style: curStyle, count: count
            )
        }
        if isAltScreen { altNanoDirty = true }
    }

    func enterAlternateScreen(saveCursor: Bool = true) {
        synchronizedBuffer {
            guard !_isAltScreen else { return }
            if saveCursor { mainCol = cursorCol; mainRow = cursorRow; mainStyle = style }
            altSavedCol = 0; altSavedRow = 0; altSavedStyle = TerminalStyle()
            altGrid = TerminalBufferOps.makeGrid(rows: rows, cols: cols)
            _isAltScreen = true; cursorCol = 0; cursorRow = 0
            cachedNanoHint = false; altNanoDirty = false; resetMargins()
        }
    }

    func exitAlternateScreen(restoreCursor: Bool = true) {
        synchronizedBuffer {
            guard _isAltScreen else { return }
            _isAltScreen = false
            altGrid = TerminalBufferOps.makeGrid(rows: rows, cols: cols)
            cachedNanoHint = false; altNanoDirty = false
            if restoreCursor { cursorCol = mainCol; cursorRow = mainRow; style = mainStyle }
            clampCursor(); resetMargins()
        }
    }

    func setMouseTrackingMode(_ code: Int, enable: Bool) {
        synchronizedBuffer {
            _mouseMask = TerminalModes.updateMouseMask(currentMask: _mouseMask, modeCode: code, enable: enable)
        }
    }

    func resetModes() {
        synchronizedBuffer {
            exitAlternateScreen(restoreCursor: false)
            _applicationCursorKeys = false; _mouseMask = 0; _sgrMouseMode = false
            _bracketedPaste = false; _cursorVisible = true; resetMargins()
        }
    }

    func resetForReconnect() {
        synchronizedBuffer {
            if isAltScreen { exitAlternateScreen(restoreCursor: true) }
            resetModes(); style = TerminalStyle()
            mainSavedCol = 0; mainSavedRow = 0; mainSavedStyle = TerminalStyle()
            altSavedCol = 0; altSavedRow = 0; altSavedStyle = TerminalStyle()
            mainCol = 0; mainRow = 0; mainStyle = TerminalStyle()
            clearWrapPending(); version &+= 1
        }
    }

    func cursorPosition() -> (row: Int, col: Int) { synchronizedBuffer { (cursorRow, cursorCol) } }
    func screenSize() -> (rows: Int, cols: Int) { synchronizedBuffer { (rows, cols) } }

    func isNanoScreenHint() -> Bool {
        synchronizedBuffer {
            guard isAltScreen else { cachedNanoHint = false; altNanoDirty = false; return false }
            if altNanoDirty {
                cachedNanoHint = TerminalModes.detectNanoHint(grid: altGrid, rows: rows)
                altNanoDirty = false
            }
            return cachedNanoHint
        }
    }

    func currentPromptContext() -> String {
        synchronizedBuffer {
            let grid = _isAltScreen ? altGrid : mainGrid
            guard rows > 0, !grid.isEmpty else { return "" }
            let r = max(0, min(grid.count - 1, cursorRow))
            let cLimit = max(0, min(grid[r].count, cursorCol))
            let curPrefix = rowSliceToTrimmedString(grid[r], endCol: cLimit)
            let curLine = curPrefix.isEmpty ? rowToTrimmedString(grid[r]) : curPrefix
            if curLine.isEmpty { return r > 0 ? rowToTrimmedString(grid[r - 1]) : "" }
            if let lastCh = curLine.last, r > 0, (lastCh == ":" || lastCh == "：" || lastCh == "?" || lastCh == "？") {
                let prev = rowToTrimmedString(grid[r - 1])
                if !prev.isEmpty { return "\(prev) \(curLine)" }
            }
            return curLine
        }
    }

    func activeCursorRowInspection() -> (prefixBeforeCursor: String, trailingBlank: Bool, cursorRow: Int, cursorCol: Int) {
        synchronizedBuffer {
            let grid = _isAltScreen ? altGrid : mainGrid
            guard rows > 0, !grid.isEmpty else { return ("", true, cursorRow, cursorCol) }
            let r = max(0, min(grid.count - 1, cursorRow))
            let row = grid[r]
            let col = max(0, min(row.count, cursorCol))
            var prefix = ""
            prefix.reserveCapacity(col)
            for c in 0..<col {
                row[c].appendTo(&prefix)
            }
            var trailingBlank = true
            if col < row.count {
                for c in col..<row.count {
                    let cell = row[c]
                    if cell.isContinuation { continue }
                    if !cell.isBlank {
                        trailingBlank = false
                        break
                    }
                }
            }
            return (prefix, trailingBlank, r, cursorCol)
        }
    }

    private func rowSliceToTrimmedString(_ row: [TerminalCell], endCol: Int) -> String {
        let limit = max(0, min(row.count, endCol))
        guard limit > 0 else { return "" }
        var out = ""
        out.reserveCapacity(limit)
        for c in 0..<limit { row[c].appendTo(&out) }
        while out.last == " " { out.removeLast() }
        return out
    }

    private func rowToTrimmedString(_ row: [TerminalCell]) -> String {
        var out = ""
        out.reserveCapacity(row.count)
        for cell in row { cell.appendTo(&out) }
        while out.last == " " { out.removeLast() }
        return out
    }

    func resize(_ newCols: Int, _ newRows: Int) { resize(cols: newCols, rows: newRows) }

    func resize(cols newCols: Int, rows newRows: Int) {
        synchronizedBuffer {
            let c = max(10, min(400, newCols)); let r = max(5, min(200, newRows))
            if c == cols && r == rows { return }
            let activeMainCursorRow = isAltScreen ? mainRow : cursorRow
            let drop = (r < rows && activeMainCursorRow >= r) ? max(0, min(mainGrid.count, activeMainCursorRow - r + 1)) : 0
            if drop > 0 {
                for i in 0..<drop { scrollback.append(mainGrid[i]) }
                if isAltScreen { mainRow = max(0, min(r - 1, mainRow - drop)) }
                else { cursorRow = max(0, min(r - 1, cursorRow - drop)) }
                mainSavedRow = max(0, min(r - 1, mainSavedRow - drop))
            }
            mainGrid = TerminalBufferOps.resizeGridWithTopDrop(mainGrid, newRows: r, newCols: c, dropTop: drop)
            altGrid = TerminalBufferOps.resizeGrid(altGrid, newRows: r, newCols: c)
            cols = c; rows = r; clampCursor(); resetMargins()
            if isAltScreen { altNanoDirty = true }
            version &+= 1
        }
    }

    func snapshot(scrollOffset: Int = 0) -> RenderSnapshot {
        synchronizedBuffer {
            TerminalBufferOps.buildSnapshot(
                cols: cols, rows: rows, cursorCol: cursorCol, cursorRow: cursorRow,
                cursorVisible: cursorVisible, grid: isAltScreen ? altGrid : mainGrid,
                scrollback: scrollback, isAltScreen: isAltScreen, bracketedPaste: bracketedPaste,
                version: version, scrollOffset: scrollOffset
            )
        }
    }

    func extractPlainText(scrollOffset: Int = 0) -> String {
        TerminalBufferOps.extractText(snapshot(scrollOffset: scrollOffset))
    }
}
