import Foundation

struct RingScrollback: Sendable {
    private var storage: [[TerminalCell]] = []
    private var head: Int = 0
    private(set) var count: Int = 0
    let capacity: Int

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    mutating func append(_ row: [TerminalCell]) {
        if storage.count < capacity {
            storage.append(row)
            count = storage.count
        } else {
            storage[head] = row
            head = (head + 1) % capacity
            count = capacity
        }
    }

    subscript(index: Int) -> [TerminalCell] {
        let physical = (head + index) % storage.count
        return storage[physical]
    }

    mutating func clear() {
        storage.removeAll(keepingCapacity: false)
        head = 0
        count = 0
    }
}

enum TerminalBufferOps {
    static func clearWideAt(row: inout [TerminalCell], c: Int, cols: Int, style: TerminalStyle) {
        guard c >= 0, c < cols, c < row.count else { return }
        let existing = row[c]
        if existing.isWide && c + 1 < cols && c + 1 < row.count && row[c + 1].isContinuation {
            row[c + 1] = TerminalCell.blank(style)
        } else if existing.isContinuation && c > 0 && row[c - 1].isWide {
            row[c - 1] = TerminalCell.blank(style)
        }
    }

    static func writeCell(
        grid: inout [[TerminalCell]],
        r: Int,
        c: Int,
        rows: Int,
        cols: Int,
        codePoint: UInt32,
        style: TerminalStyle
    ) {
        guard r >= 0, r < rows, c >= 0, c < cols else { return }
        clearWideAt(row: &grid[r], c: c, cols: cols, style: style)
        grid[r][c] = TerminalCell(
            codePoint: codePoint,
            fg: style.fg,
            bg: style.bg,
            bold: style.bold,
            dim: style.dim,
            underline: style.underline,
            inverse: style.inverse
        )
    }

    static func writeWideCell(
        grid: inout [[TerminalCell]],
        r: Int,
        c: Int,
        rows: Int,
        cols: Int,
        codePoint: UInt32,
        style: TerminalStyle
    ) {
        guard r >= 0, r < rows, c >= 0, c < cols - 1 else { return }
        clearWideAt(row: &grid[r], c: c, cols: cols, style: style)
        clearWideAt(row: &grid[r], c: c + 1, cols: cols, style: style)
        grid[r][c] = TerminalCell(
            codePoint: codePoint,
            fg: style.fg,
            bg: style.bg,
            bold: style.bold,
            dim: style.dim,
            underline: style.underline,
            inverse: style.inverse,
            isWide: true
        )
        grid[r][c + 1] = TerminalCell.continuation(style)
    }

    static func scrollUp(
        grid: inout [[TerminalCell]],
        scrollback: inout RingScrollback,
        topMargin: Int,
        bottomMargin: Int,
        cols: Int,
        rows: Int,
        isAltScreen: Bool,
        style: TerminalStyle,
        count: Int
    ) {
        guard topMargin >= 0, bottomMargin < rows, topMargin <= bottomMargin else { return }
        let span = bottomMargin - topMargin + 1
        let steps = max(1, min(span, count))
        for _ in 0..<steps {
            if !isAltScreen && topMargin == 0 && bottomMargin == rows - 1 {
                scrollback.append(grid[0])
            }
            if topMargin < bottomMargin {
                for r in topMargin..<bottomMargin {
                    grid[r] = grid[r + 1]
                }
            }
            grid[bottomMargin] = blankRow(cols, style: style)
        }
    }

    static func scrollDown(
        grid: inout [[TerminalCell]],
        topMargin: Int,
        bottomMargin: Int,
        cols: Int,
        style: TerminalStyle,
        count: Int
    ) {
        guard topMargin >= 0, bottomMargin < grid.count, topMargin <= bottomMargin else { return }
        let span = bottomMargin - topMargin + 1
        let steps = max(1, min(span, count))
        for _ in 0..<steps {
            if bottomMargin > topMargin {
                var r = bottomMargin
                while r > topMargin {
                    grid[r] = grid[r - 1]
                    r -= 1
                }
            }
            grid[topMargin] = blankRow(cols, style: style)
        }
    }

    static func eraseDisplay(
        grid: inout [[TerminalCell]],
        cursorRow: Int,
        cursorCol: Int,
        cols: Int,
        rows: Int,
        style: TerminalStyle,
        mode: Int,
        clearScrollback: () -> Void
    ) {
        guard rows > 0, cursorRow >= 0, cursorRow < rows else { return }
        switch mode {
        case 0:
            eraseLine(row: &grid[cursorRow], cursorCol: cursorCol, cols: cols, style: style, mode: 0)
            if cursorRow + 1 < rows {
                for r in (cursorRow + 1)..<rows {
                    grid[r] = blankRow(cols, style: style)
                }
            }
        case 1:
            if cursorRow > 0 {
                for r in 0..<cursorRow {
                    grid[r] = blankRow(cols, style: style)
                }
            }
            eraseLine(row: &grid[cursorRow], cursorCol: cursorCol, cols: cols, style: style, mode: 1)
        case 2, 3:
            for r in 0..<rows {
                grid[r] = blankRow(cols, style: style)
            }
            if mode == 3 {
                clearScrollback()
            }
        default:
            break
        }
    }

    static func eraseLine(row: inout [TerminalCell], cursorCol: Int, cols: Int, style: TerminalStyle, mode: Int) {
        let blank = TerminalCell.blank(style)
        switch mode {
        case 0:
            if cursorCol >= 0 && cursorCol < cols {
                clearWideAt(row: &row, c: cursorCol, cols: cols, style: style)
                for c in cursorCol..<cols {
                    row[c] = blank
                }
            }
        case 1:
            let end = min(max(0, cursorCol), max(0, cols - 1))
            if cols > 0 {
                clearWideAt(row: &row, c: end, cols: cols, style: style)
                for c in 0...end {
                    row[c] = blank
                }
            }
        case 2:
            for c in 0..<cols {
                row[c] = blank
            }
        default:
            break
        }
    }

    static func eraseChars(row: inout [TerminalCell], cursorCol: Int, cols: Int, style: TerminalStyle, count: Int) {
        guard cursorCol >= 0, cursorCol < cols else { return }
        let end = min(cols, cursorCol + max(1, count))
        clearWideAt(row: &row, c: cursorCol, cols: cols, style: style)
        if end - 1 >= 0 && end - 1 < cols {
            clearWideAt(row: &row, c: end - 1, cols: cols, style: style)
        }
        let blank = TerminalCell.blank(style)
        for c in cursorCol..<end {
            row[c] = blank
        }
    }

    static func deleteChars(row: inout [TerminalCell], cursorCol: Int, cols: Int, style: TerminalStyle, count: Int) {
        guard cursorCol >= 0, cursorCol < cols else { return }
        let n = max(1, min(cols - cursorCol, count))
        clearWideAt(row: &row, c: cursorCol, cols: cols, style: style)
        if cursorCol < cols - n {
            for c in cursorCol..<(cols - n) {
                row[c] = row[c + n]
            }
        }
        let blank = TerminalCell.blank(style)
        for c in (cols - n)..<cols {
            row[c] = blank
        }
        if row[cursorCol].isContinuation {
            row[cursorCol] = blank
        }
    }

    static func insertChars(row: inout [TerminalCell], cursorCol: Int, cols: Int, style: TerminalStyle, count: Int) {
        guard cursorCol >= 0, cursorCol < cols else { return }
        let n = max(1, min(cols - cursorCol, count))
        clearWideAt(row: &row, c: cursorCol, cols: cols, style: style)
        if cols - 1 >= cursorCol + n {
            var c = cols - 1
            while c >= cursorCol + n {
                row[c] = row[c - n]
                c -= 1
            }
        }
        let blank = TerminalCell.blank(style)
        for c in cursorCol..<(cursorCol + n) {
            row[c] = blank
        }
        if cols > 0 && row[cols - 1].isWide {
            row[cols - 1] = blank
        }
    }

    static func buildSnapshot(
        cols: Int,
        rows: Int,
        cursorCol: Int,
        cursorRow: Int,
        cursorVisible: Bool,
        grid: [[TerminalCell]],
        scrollback: RingScrollback,
        isAltScreen: Bool,
        bracketedPaste: Bool,
        version: UInt64,
        scrollOffset: Int
    ) -> RenderSnapshot {
        let clampedOffset = isAltScreen ? 0 : max(0, min(scrollback.count, scrollOffset))
        var lines: [[TerminalCell]] = []
        lines.reserveCapacity(rows)

        if clampedOffset == 0 {
            for r in 0..<rows {
                lines.append(r < grid.count ? grid[r] : blankRow(cols))
            }
        } else {
            let sbStart = max(0, scrollback.count - clampedOffset)
            for i in 0..<rows {
                let idx = sbStart + i
                if idx < scrollback.count {
                    let sbRow = scrollback[idx]
                    lines.append(sbRow.count == cols ? sbRow : resizeRow(sbRow, newCols: cols))
                } else {
                    let gr = idx - scrollback.count
                    lines.append((gr >= 0 && gr < grid.count) ? grid[gr] : blankRow(cols))
                }
            }
        }

        return RenderSnapshot(
            cols: cols,
            rows: rows,
            cursorCol: cursorCol,
            cursorRow: cursorRow,
            cursorVisible: cursorVisible && clampedOffset == 0,
            lines: lines,
            scrollbackSize: isAltScreen ? 0 : scrollback.count,
            scrollOffset: clampedOffset,
            altScreen: isAltScreen,
            bracketedPaste: bracketedPaste,
            version: version
        )
    }

    static func extractText(_ snapshot: RenderSnapshot) -> String {
        var rowStrings: [String] = []
        rowStrings.reserveCapacity(snapshot.lines.count)
        for row in snapshot.lines {
            var line = ""
            line.reserveCapacity(row.count)
            for cell in row {
                cell.appendTo(&line)
            }
            while line.last == " " {
                line.removeLast()
            }
            rowStrings.append(line)
        }
        while let last = rowStrings.last, last.isEmpty {
            rowStrings.removeLast()
        }
        return rowStrings.joined(separator: "\n")
    }

    static func makeGrid(rows: Int, cols: Int) -> [[TerminalCell]] {
        (0..<rows).map { _ in blankRow(cols) }
    }

    static func blankRow(_ cols: Int, style: TerminalStyle = TerminalStyle()) -> [TerminalCell] {
        [TerminalCell](repeating: TerminalCell.blank(style), count: max(0, cols))
    }

    static func resizeGrid(_ old: [[TerminalCell]], newRows: Int, newCols: Int) -> [[TerminalCell]] {
        resizeGridWithTopDrop(old, newRows: newRows, newCols: newCols, dropTop: 0)
    }

    static func resizeGridWithTopDrop(
        _ old: [[TerminalCell]],
        newRows: Int,
        newCols: Int,
        dropTop: Int
    ) -> [[TerminalCell]] {
        var next = makeGrid(rows: newRows, cols: newCols)
        let start = max(0, min(old.count, dropTop))
        let count = min(max(0, old.count - start), newRows)
        for r in 0..<count {
            next[r] = resizeRow(old[start + r], newCols: newCols)
        }
        return next
    }

    static func resizeRow(_ old: [TerminalCell], newCols: Int) -> [TerminalCell] {
        var next = blankRow(newCols)
        let limit = min(old.count, newCols)
        for c in 0..<limit {
            next[c] = old[c]
        }
        if newCols > 0 && next[newCols - 1].isWide {
            next[newCols - 1] = TerminalCell.empty
        }
        return next
    }
}
