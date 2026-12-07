import CoreGraphics
import Foundation

struct CellPos: Comparable, Equatable, Hashable, Sendable {
    var row: Int
    var col: Int

    static func < (lhs: CellPos, rhs: CellPos) -> Bool {
        lhs.row != rhs.row ? (lhs.row < rhs.row) : (lhs.col < rhs.col)
    }
}

struct TextSelection: Equatable, Hashable, Sendable {
    var anchor: CellPos
    var focus: CellPos

    var start: CellPos { anchor <= focus ? anchor : focus }
    var end: CellPos { anchor <= focus ? focus : anchor }

    func colRangeForRow(_ row: Int, totalCols: Int) -> ClosedRange<Int>? {
        guard totalCols > 0 else { return nil }
        let s = start
        let e = end
        guard row >= s.row && row <= e.row else { return nil }
        let maxC = totalCols - 1
        if s.row == e.row {
            let lo = max(0, min(maxC, s.col))
            let hi = max(lo, min(maxC, e.col))
            return lo...hi
        }
        if row == s.row {
            return max(0, min(maxC, s.col))...maxC
        }
        if row == e.row {
            return 0...max(0, min(maxC, e.col))
        }
        return 0...maxC
    }

    func colRangeForRow(row: Int, totalCols: Int) -> ClosedRange<Int>? {
        colRangeForRow(row, totalCols: totalCols)
    }

    func colRange(forRow row: Int, totalCols: Int) -> ClosedRange<Int>? {
        colRangeForRow(row, totalCols: totalCols)
    }
}

enum SelectionHandle: Equatable, Sendable {
    case none
    case start
    case end
}

struct TerminalSearchMatch: Equatable, Hashable, Sendable {
    let row: Int
    let startCol: Int
    let endCol: Int

    var col: Int { startCol }
    var length: Int { max(1, endCol - startCol + 1) }
}

enum TerminalSelectionHelper {
    private static let wordExtraScalars = Set("_-./:@~+=%?&#".unicodeScalars.map(\.value))
    private static let zeroSelection = TextSelection(anchor: CellPos(row: 0, col: 0), focus: CellPos(row: 0, col: 0))

    private static func isBlankCp(_ cp: UInt32) -> Bool {
        cp == 0x20 || cp == 0
    }

    private static func isWordCp(_ cp: UInt32) -> Bool {
        if wordExtraScalars.contains(cp) { return true }
        guard let scalar = UnicodeScalar(cp) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    private static func cpAt(_ line: [TerminalCell], _ c: Int) -> UInt32 {
        (c >= 0 && c < line.count) ? line[c].codePoint : 0x20
    }

    private static func isBlankAt(_ line: [TerminalCell], _ c: Int) -> Bool {
        (c >= 0 && c < line.count) ? line[c].isBlank : true
    }

    private static func isContAt(_ line: [TerminalCell], _ c: Int) -> Bool {
        c >= 0 && c < line.count && line[c].isContinuation
    }

    private static func isWideAt(_ line: [TerminalCell], _ c: Int) -> Bool {
        c >= 0 && c < line.count && line[c].isWide
    }

    private static func snapToLead(_ line: [TerminalCell], _ c: Int) -> Int {
        (c > 0 && isContAt(line, c)) ? (c - 1) : c
    }

    private static func expand(line: [TerminalCell], maxC: Int, r: Int, rawC: Int) -> TextSelection {
        let c = snapToLead(line, rawC)
        let matchWord = isWordCp(cpAt(line, c))
        let predicate: (UInt32) -> Bool = matchWord
            ? { isWordCp($0) }
            : { !isBlankCp($0) && !isWordCp($0) }

        var l = c
        while l > 0 {
            let prev = snapToLead(line, l - 1)
            if isBlankAt(line, prev) || !predicate(cpAt(line, prev)) { break }
            l = prev
        }

        var ri = c
        if isWideAt(line, ri) && ri + 1 <= maxC && isContAt(line, ri + 1) {
            ri += 1
        }
        while ri < maxC {
            let next = ri + 1
            if isContAt(line, next) {
                ri = next
                continue
            }
            if isBlankAt(line, next) || !predicate(cpAt(line, next)) { break }
            ri = next
            if isWideAt(line, ri) && ri + 1 <= maxC && isContAt(line, ri + 1) {
                ri += 1
            }
        }
        return TextSelection(anchor: CellPos(row: r, col: l), focus: CellPos(row: r, col: ri))
    }

    static func selectWordAt(snapshot: RenderSnapshot, row: Int, col: Int) -> TextSelection {
        guard !snapshot.lines.isEmpty, snapshot.cols > 0 else { return zeroSelection }
        let r = max(0, min(snapshot.lines.count - 1, row))
        let maxC = snapshot.cols - 1
        let line = snapshot.lines[r]
        let c = snapToLead(line, max(0, min(maxC, col)))
        if !isBlankAt(line, c) {
            return expand(line: line, maxC: maxC, r: r, rawC: c)
        }
        for d in 1...2 {
            if c - d >= 0 {
                let lc = snapToLead(line, c - d)
                if !isBlankAt(line, lc) {
                    return expand(line: line, maxC: maxC, r: r, rawC: lc)
                }
            }
            if c + d <= maxC {
                let rc = snapToLead(line, c + d)
                if !isBlankAt(line, rc) {
                    return expand(line: line, maxC: maxC, r: r, rawC: rc)
                }
            }
        }
        return selectLine(snapshot: snapshot, row: r)
    }

    static func selectLine(snapshot: RenderSnapshot, row: Int) -> TextSelection {
        guard !snapshot.lines.isEmpty, snapshot.cols > 0 else { return zeroSelection }
        let r = max(0, min(snapshot.lines.count - 1, row))
        let line = snapshot.lines[r]
        let limit = min(snapshot.cols, line.count)
        var first = -1
        var last = -1
        for c in 0..<limit {
            if line[c].isContinuation { continue }
            if !line[c].isBlank {
                if first < 0 { first = c }
                last = (line[c].isWide && c + 1 < limit && line[c + 1].isContinuation) ? (c + 1) : c
            }
        }
        if first < 0 {
            return TextSelection(anchor: CellPos(row: r, col: 0), focus: CellPos(row: r, col: 0))
        }
        return TextSelection(anchor: CellPos(row: r, col: first), focus: CellPos(row: r, col: last))
    }

    static func selectAllVisible(snapshot: RenderSnapshot) -> TextSelection {
        guard !snapshot.lines.isEmpty, snapshot.cols > 0 else { return zeroSelection }
        var first: CellPos?
        var last: CellPos?
        for r in snapshot.lines.indices {
            let line = snapshot.lines[r]
            let limit = min(snapshot.cols, line.count)
            for c in 0..<limit {
                if line[c].isContinuation { continue }
                if !line[c].isBlank {
                    let pStart = CellPos(row: r, col: c)
                    let endCol = (line[c].isWide && c + 1 < limit && line[c + 1].isContinuation) ? (c + 1) : c
                    if first == nil { first = pStart }
                    last = CellPos(row: r, col: endCol)
                }
            }
        }
        guard let first, let last else { return zeroSelection }
        return TextSelection(anchor: first, focus: last)
    }

    static func extractText(snapshot: RenderSnapshot, selection: TextSelection) -> String {
        guard !snapshot.lines.isEmpty, snapshot.cols > 0 else { return "" }
        let s = selection.start
        let e = selection.end
        if e.row < 0 || s.row >= snapshot.lines.count { return "" }

        var out = ""
        var firstRow = true
        let startRow = max(0, s.row)
        let endRow = min(snapshot.lines.count - 1, e.row)

        for r in startRow...endRow {
            guard let range = selection.colRangeForRow(r, totalCols: snapshot.cols) else { continue }
            let line = snapshot.lines[r]
            var buf = ""
            let startCol = snapToLead(line, range.lowerBound)
            for c in startCol...range.upperBound {
                if c < 0 || c >= line.count {
                    buf.append(" ")
                    continue
                }
                let cell = line[c]
                if cell.isContinuation { continue }
                cell.appendTo(&buf)
            }
            while buf.last == " " { buf.removeLast() }
            if !firstRow { out.append("\n") }
            firstRow = false
            out.append(buf)
        }
        return out
    }

    static func hitTestHandle(
        x: CGFloat,
        y: CGFloat,
        selection: TextSelection,
        cellW: CGFloat,
        cellH: CGFloat,
        padX: CGFloat,
        padY: CGFloat,
        radiusPt: CGFloat
    ) -> SelectionHandle {
        guard radiusPt > 0 else { return .none }
        let s = selection.start
        let e = selection.end
        let sx = padX + CGFloat(s.col) * cellW - radiusPt * 0.25
        let sy = padY + CGFloat(s.row + 1) * cellH + radiusPt * 0.45
        let ex = padX + CGFloat(e.col + 1) * cellW + radiusPt * 0.25
        let ey = padY + CGFloat(e.row + 1) * cellH + radiusPt * 0.45
        let rSq = radiusPt * radiusPt
        let dS = (x - sx) * (x - sx) + (y - sy) * (y - sy)
        let dE = (x - ex) * (x - ex) + (y - ey) * (y - ey)
        let hitS = dS <= rSq
        let hitE = dE <= rSq
        if hitS && hitE {
            return dS <= dE ? .start : .end
        }
        if hitS { return .start }
        if hitE { return .end }
        return .none
    }

    static func hitTestHandle(
        x: CGFloat,
        y: CGFloat,
        selection: TextSelection,
        cellW: CGFloat,
        cellH: CGFloat,
        padX: CGFloat,
        padY: CGFloat,
        radiusPx: CGFloat
    ) -> SelectionHandle {
        hitTestHandle(x: x, y: y, selection: selection, cellW: cellW, cellH: cellH, padX: padX, padY: padY, radiusPt: radiusPx)
    }

    static func findMatches(in snapshot: RenderSnapshot, query: String) -> [TerminalSearchMatch] {
        let needle = query.trimmingCharacters(in: .newlines)
        guard !needle.isEmpty, !snapshot.lines.isEmpty else { return [] }
        var matches: [TerminalSearchMatch] = []

        for (r, line) in snapshot.lines.enumerated() {
            var rowStr = ""
            var utf16ToCol: [Int] = []
            for (c, cell) in line.enumerated() {
                if cell.isContinuation { continue }
                let str = cell.displayString()
                let endCol = (cell.isWide && c + 1 < line.count && line[c + 1].isContinuation) ? (c + 1) : c
                let u16Count = str.utf16.count
                for idx in 0..<max(1, u16Count) {
                    utf16ToCol.append(idx == 0 ? c : endCol)
                }
                rowStr.append(str)
            }
            let nsRow = rowStr as NSString
            var searchRange = NSRange(location: 0, length: nsRow.length)
            while searchRange.length > 0 {
                let found = nsRow.range(of: needle, options: [.caseInsensitive], range: searchRange)
                if found.location == NSNotFound || found.length == 0 { break }
                let startU16 = found.location
                let lastU16 = found.location + found.length - 1
                if startU16 < utf16ToCol.count && lastU16 < utf16ToCol.count {
                    let sCol = utf16ToCol[startU16]
                    var eCol = utf16ToCol[lastU16]
                    if eCol < line.count && line[eCol].isWide && eCol + 1 < line.count && line[eCol + 1].isContinuation {
                        eCol += 1
                    }
                    matches.append(TerminalSearchMatch(row: r, startCol: sCol, endCol: max(sCol, eCol)))
                }
                let nextLoc = found.location + max(1, found.length)
                if nextLoc >= nsRow.length { break }
                searchRange = NSRange(location: nextLoc, length: nsRow.length - nextLoc)
            }
        }
        return matches
    }
}
