import Foundation

enum KeywordHighlighter {
    private static let ansiTokenRegex = try! NSRegularExpression(
        pattern: "(\\u001B\\[[0-9:;<=>?]*[ -/]*[@-~]|" +
            "\\u001B\\][^\\u0007\\u001B\\u009C]*(?:\\u0007|\\u009C|\\u001B\\\\)|" +
            "\\u001B[P_^X][^\\u0007\\u001B\\u009C]*(?:\\u0007|\\u009C|\\u001B\\\\)|" +
            "\\u001B[()*+][ -~]|" +
            "\\u001B[@-OQ-WYZ\\\\])"
    )
    private static let highlightRegex = try! NSRegularExpression(
        pattern: "(\\b(?:error|fatal|panic|failed|failure|exception|critical|denied)\\b|" +
            "\\b(?:warn|warning|deprecated|timeout|retry)\\b|" +
            "\\b(?:ok|success|succeeded|passed|healthy)\\b|" +
            "active \\(running\\)|" +
            "\\b(?:(?:25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)\\.){3}(?:25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)\\b)",
        options: [.caseInsensitive]
    )

    private static let darkRed = "\u{1B}[38;5;203m"
    private static let darkAmber = "\u{1B}[38;5;221m"
    private static let darkGreen = "\u{1B}[38;5;114m"
    private static let darkCyan = "\u{1B}[38;5;117m"
    private static let lightRed = "\u{1B}[31m"
    private static let lightAmber = "\u{1B}[33m"
    private static let lightGreen = "\u{1B}[32m"
    private static let lightCyan = "\u{1B}[36m"
    private static let fgReset = "\u{1B}[39m"
    private static let maxPendingEsc = 512

    static func highlight(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        return Session().process(text, holdIncompleteTail: false)
    }

    final class Session: @unchecked Sendable {
        private let lock = NSLock()
        private var inRemoteFgColor = false
        private var inAnsiString = false
        private var pendingEsc = ""

        func highlight(_ chunk: String) -> String {
            lock.lock()
            defer { lock.unlock() }
            return process(chunk, holdIncompleteTail: true)
        }

        func flushPending() -> String {
            lock.lock()
            defer { lock.unlock() }
            let out = pendingEsc
            pendingEsc = ""
            return out
        }

        func flushAndReset() -> String {
            lock.lock()
            defer { lock.unlock() }
            let out = pendingEsc
            pendingEsc = ""
            inRemoteFgColor = false
            inAnsiString = false
            return out
        }

        func reset() {
            lock.lock()
            pendingEsc = ""
            inRemoteFgColor = false
            inAnsiString = false
            lock.unlock()
        }

        func peekPending() -> String {
            lock.lock()
            defer { lock.unlock() }
            return pendingEsc
        }

        fileprivate func process(_ chunk: String, holdIncompleteTail: Bool) -> String {
            let text: String
            if !pendingEsc.isEmpty {
                text = pendingEsc + chunk
                pendingEsc = ""
            } else {
                text = chunk
            }
            guard !text.isEmpty else { return text }

            let ns = text as NSString
            let totalLen = ns.length
            var startOffset = 0

            if inAnsiString {
                let termEnd = KeywordHighlighter.findAnsiStringTerminatorEnd(ns, length: totalLen)
                if termEnd < 0 {
                    if holdIncompleteTail && text.hasSuffix("\u{1B}") {
                        pendingEsc = "\u{1B}"
                        return ns.substring(to: max(0, totalLen - 1))
                    }
                    return text
                }
                inAnsiString = false
                startOffset = termEnd
                if startOffset >= totalLen { return text }
            }

            let firstEsc = ns.range(of: "\u{1B}", options: [], range: NSRange(location: startOffset, length: totalLen - startOffset))
            if firstEsc.location == NSNotFound {
                if inRemoteFgColor { return text }
                var out = startOffset > 0 ? ns.substring(to: startOffset) : ""
                let changed = KeywordHighlighter.appendColorizedPlain(&out, ns: ns, start: startOffset, end: totalLen)
                return changed ? out : text
            }

            var out = startOffset > 0 ? ns.substring(to: startOffset) : ""
            var changed = false
            var lastEnd = startOffset

            let matches = KeywordHighlighter.ansiTokenRegex.matches(
                in: text,
                options: [],
                range: NSRange(location: startOffset, length: totalLen - startOffset)
            )
            for match in matches {
                let mStart = match.range.location
                let mEnd = mStart + match.range.length
                if mStart > lastEnd {
                    if inRemoteFgColor {
                        out.append(ns.substring(with: NSRange(location: lastEnd, length: mStart - lastEnd)))
                    } else if KeywordHighlighter.appendColorizedPlain(&out, ns: ns, start: lastEnd, end: mStart) {
                        changed = true
                    }
                }
                let seq = ns.substring(with: match.range)
                out.append(seq)
                inRemoteFgColor = KeywordHighlighter.updateFgColorState(current: inRemoteFgColor, seq: seq)
                lastEnd = mEnd
            }

            if lastEnd < totalLen {
                let tailRange = NSRange(location: lastEnd, length: totalLen - lastEnd)
                let escFound = holdIncompleteTail ? ns.range(of: "\u{1B}", options: [], range: tailRange) : NSRange(location: NSNotFound, length: 0)
                if escFound.location != NSNotFound && KeywordHighlighter.isIncompleteAnsiPrefix(ns, start: escFound.location, length: totalLen) {
                    let escIdx = escFound.location
                    if escIdx > lastEnd {
                        if inRemoteFgColor {
                            out.append(ns.substring(with: NSRange(location: lastEnd, length: escIdx - lastEnd)))
                        } else if KeywordHighlighter.appendColorizedPlain(&out, ns: ns, start: lastEnd, end: escIdx) {
                            changed = true
                        }
                    }
                    let remLen = totalLen - escIdx
                    if remLen <= KeywordHighlighter.maxPendingEsc {
                        pendingEsc = ns.substring(from: escIdx)
                        changed = true
                    } else if KeywordHighlighter.isStringIntroducer(ns, start: escIdx, length: totalLen) {
                        inAnsiString = true
                        if text.hasSuffix("\u{1B}") {
                            out.append(ns.substring(with: NSRange(location: escIdx, length: remLen - 1)))
                            pendingEsc = "\u{1B}"
                            changed = true
                        } else {
                            out.append(ns.substring(from: escIdx))
                        }
                    } else {
                        out.append(ns.substring(from: escIdx))
                    }
                } else {
                    if inRemoteFgColor {
                        out.append(ns.substring(from: lastEnd))
                    } else if KeywordHighlighter.appendColorizedPlain(&out, ns: ns, start: lastEnd, end: totalLen) {
                        changed = true
                    }
                }
            }
            return changed ? out : text
        }
    }

    private static func findAnsiStringTerminatorEnd(_ ns: NSString, length: Int) -> Int {
        var i = 0
        while i < length {
            let ch = ns.character(at: i)
            if ch == 0x07 || ch == 0x9C || ch == 0x18 || ch == 0x1A {
                return i + 1
            }
            if ch == 0x1B && i + 1 < length {
                return ns.character(at: i + 1) == 0x5C ? (i + 2) : i
            }
            i += 1
        }
        return -1
    }

    private static func isStringIntroducer(_ ns: NSString, start: Int, length: Int) -> Bool {
        guard start + 1 < length else { return false }
        let second = ns.character(at: start + 1)
        return second == 0x5D || second == 0x50 || second == 0x5F || second == 0x5E || second == 0x58
    }

    private static func isIncompleteAnsiPrefix(_ ns: NSString, start: Int, length: Int) -> Bool {
        let rem = length - start
        if rem <= 1 { return true }
        let second = ns.character(at: start + 1)
        switch second {
        case 0x5B: // '['
            for i in (start + 2)..<length {
                let code = ns.character(at: i)
                if code < 0x20 || code > 0x3F { return false }
            }
            return true
        case 0x5D, 0x50, 0x5F, 0x5E, 0x58:
            return true
        case 0x28, 0x29, 0x2A, 0x2B:
            return rem == 2
        default:
            return second == 0x1B
        }
    }

    private static func appendColorizedPlain(_ out: inout String, ns: NSString, start: Int, end: Int) -> Bool {
        let len = end - start
        guard len >= 2 else {
            if len > 0 { out.append(ns.substring(with: NSRange(location: start, length: len))) }
            return false
        }
        let sub = ns.substring(with: NSRange(location: start, length: len))
        let subNS = sub as NSString
        let matches = highlightRegex.matches(in: sub, options: [], range: NSRange(location: 0, length: subNS.length))
        guard !matches.isEmpty else {
            out.append(sub)
            return false
        }
        var cursor = 0
        for m in matches {
            let ms = m.range.location
            let me = ms + m.range.length
            if ms > cursor {
                out.append(subNS.substring(with: NSRange(location: cursor, length: ms - cursor)))
            }
            let matched = subNS.substring(with: m.range)
            out.append(pickColor(matched))
            out.append(matched)
            out.append(fgReset)
            cursor = me
        }
        if cursor < subNS.length {
            out.append(subNS.substring(from: cursor))
        }
        return true
    }

    private static func pickColor(_ token: String) -> String {
        let isLight = AgPalette.currentSkin.isLight
        let lower = token.lowercased()
        if let first = lower.first, first.isNumber {
            return isLight ? lightCyan : darkCyan
        }
        if lower == "passed" || lower.hasPrefix("ok") || lower.hasPrefix("su") || lower.hasPrefix("he") || lower.hasPrefix("active") {
            return isLight ? lightGreen : darkGreen
        }
        if lower == "deprecated" || lower.hasPrefix("w") || lower.hasPrefix("ti") || lower.hasPrefix("re") {
            return isLight ? lightAmber : darkAmber
        }
        return isLight ? lightRed : darkRed
    }

    private static func updateFgColorState(current: Bool, seq: String) -> Bool {
        let bytes = Array(seq.utf8)
        guard bytes.count >= 3, bytes[0] == 0x1B, bytes[1] == 0x5B, bytes.last == 0x6D else { return current }
        if bytes.count == 3 { return false }
        let first = bytes[2]
        if first == 0x3F || first == 0x3E || first == 0x3D || first == 0x21 { return current }

        var fg = current
        var ext = 0
        var skip = 0
        var pos = 2
        let paramEnd = bytes.count - 1

        while true {
            var sep = pos
            var colonIdx = -1
            while sep < paramEnd {
                if bytes[sep] == 0x3B { break }
                if bytes[sep] == 0x3A && colonIdx < 0 { colonIdx = sep }
                sep += 1
            }
            if colonIdx >= 0 {
                ext = 0
                skip = 0
                if parseInt(bytes, start: pos, end: colonIdx, emptyVal: -1) == 38 {
                    fg = true
                }
            } else {
                let v = parseInt(bytes, start: pos, end: sep, emptyVal: 0)
                if ext != 0 {
                    skip = (v == 5) ? 1 : ((v == 2) ? 3 : 0)
                    ext = 0
                } else if skip > 0 {
                    skip -= 1
                } else {
                    switch v {
                    case 0, 39: fg = false
                    case 30...37, 90...97: fg = true
                    case 38: fg = true; ext = 1
                    case 48: ext = 2
                    default: break
                    }
                }
            }
            if sep >= paramEnd { break }
            pos = sep + 1
        }
        return fg
    }

    private static func parseInt(_ bytes: [UInt8], start: Int, end: Int, emptyVal: Int) -> Int {
        if start >= end { return emptyVal }
        var acc = 0
        for i in start..<end {
            let b = bytes[i]
            guard b >= 0x30 && b <= 0x39 else { return -1 }
            acc = min(999_999, acc * 10 + Int(b - 0x30))
        }
        return acc
    }
}
