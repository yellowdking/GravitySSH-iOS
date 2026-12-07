import Foundation

enum TerminalModes {
    private static let mouseNormalBit = 1
    private static let mouseButtonBit = 2
    private static let mouseAnyBit = 4
    private static let altScreenEnterRegex = try? NSRegularExpression(
        pattern: "\\u001B\\[\\?(?:[0-9]*;)*0*(?:1049|1047|47)(?:;[0-9]*)*h"
    )

    static func updateMouseMask(currentMask: Int, modeCode: Int, enable: Bool) -> Int {
        let bit: Int
        switch modeCode {
        case 1000: bit = mouseNormalBit
        case 1002: bit = mouseButtonBit
        case 1003: bit = mouseAnyBit
        default: return currentMask
        }
        return enable ? (currentMask | bit) : (currentMask & ~bit)
    }

    static func applyPrivateMode(buffer: TerminalBuffer, code: Int, enable: Bool) {
        switch code {
        case 1:
            buffer.applicationCursorKeys = enable
        case 25:
            buffer.cursorVisible = enable
        case 47, 1047:
            if enable { buffer.enterAlternateScreen(saveCursor: false) }
            else { buffer.exitAlternateScreen(restoreCursor: false) }
        case 1048:
            if enable { buffer.saveCursor() }
            else { buffer.restoreCursor() }
        case 1049:
            if enable { buffer.enterAlternateScreen(saveCursor: true) }
            else { buffer.exitAlternateScreen(restoreCursor: true) }
        case 1000, 1002, 1003:
            buffer.setMouseTrackingMode(code, enable: enable)
        case 1006:
            buffer.sgrMouseMode = enable
        case 2004:
            buffer.bracketedPaste = enable
        default:
            break
        }
    }

    static func arrowSequence(dir: CursorDir, applicationCursorKeys: Bool) -> String {
        let prefix = applicationCursorKeys ? "\u{1B}O" : "\u{1B}["
        switch dir {
        case .up: return "\(prefix)A"
        case .down: return "\(prefix)B"
        case .right: return "\(prefix)C"
        case .left: return "\(prefix)D"
        }
    }

    static func sgrMouseTapSequence(col0Based: Int, row0Based: Int, cols: Int, rows: Int) -> String {
        let cx = max(0, min(max(0, cols - 1), col0Based)) + 1
        let cy = max(0, min(max(0, rows - 1), row0Based)) + 1
        return "\u{1B}[<0;\(cx);\(cy)M\u{1B}[<0;\(cx);\(cy)m"
    }

    static func sgrMouseWheelSequence(up: Bool, col0Based: Int, row0Based: Int, cols: Int, rows: Int) -> String {
        let cx = max(0, min(max(0, cols - 1), col0Based)) + 1
        let cy = max(0, min(max(0, rows - 1), row0Based)) + 1
        let code = up ? 64 : 65
        return "\u{1B}[<\(code);\(cx);\(cy)M"
    }

    static func detectNanoHint(grid: [[TerminalCell]], rows: Int) -> Bool {
        guard rows > 0, !grid.isEmpty else { return false }
        let last = min(rows - 1, grid.count - 1)
        if rowMatchesNano(grid[0]) { return true }
        if last > 0 && rowMatchesNano(grid[last]) { return true }
        if last > 1 && rowMatchesNano(grid[last - 1]) { return true }
        return false
    }

    static func containsAltScreenEnter(_ rawText: String) -> Bool {
        if rawText.contains("\u{1B}[?1049h") ||
            rawText.contains("\u{1B}[?1047h") ||
            rawText.contains("\u{1B}[?47h") {
            return true
        }
        guard rawText.contains("\u{1B}"), let regex = altScreenEnterRegex else { return false }
        let range = NSRange(rawText.startIndex..<rawText.endIndex, in: rawText)
        return regex.firstMatch(in: rawText, options: [], range: range) != nil
    }

    static func isSecretPrompt(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 240 else { return false }
        let low = trimmed.lowercased()
        if low.contains("[sudo]") { return true }
        guard let last = trimmed.last,
              last == ":" || last == "：" || last == "?" || last == "？" else { return false }
        for kw in ["密码", "口令", "验证码", "通行短语", "安全码"] where trimmed.contains(kw) {
            return true
        }
        for kw in [
            "password", "passwd", "passphrase", "passcode",
            "verification code", "authenticator code", "security code",
            "one-time", "2fa", "mfa", "totp", "hotp",
            "secret key", "access token", "api key", "private key"
        ] where low.contains(kw) {
            return true
        }
        return containsASCIIWord(low, "pin") || containsASCIIWord(low, "otp")
    }

    static func extractBaseCommand(_ submittedLine: String) -> String {
        let trimmed = submittedLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        var i = 0
        while i < tokens.count {
            let tok = tokens[i]
            if tok.contains("=") && !tok.hasPrefix("-") && !tok.hasPrefix("/") {
                i += 1
                continue
            }
            let base = ((tok as NSString).lastPathComponent).lowercased()
            if base == "command" || base == "time" || base == "nohup" || base == "exec" {
                i += 1
                continue
            }
            if base == "sudo" || base == "env" {
                i += 1
                while i < tokens.count {
                    let f = tokens[i]
                    if f == "--" { i += 1; break }
                    if f.hasPrefix("-") {
                        if base == "sudo" && ["-u", "-g", "-C", "-p", "-t", "-h", "-D", "-r", "--user", "--group", "--chdir", "--prompt"].contains(f) {
                            i += 2
                        } else if base == "env" && ["-u", "-C", "--unset", "--chdir"].contains(f) {
                            i += 2
                        } else {
                            i += 1
                        }
                        continue
                    }
                    if base == "env" && f.contains("=") {
                        i += 1
                        continue
                    }
                    break
                }
                continue
            }
            return base
        }
        return ""
    }

    static func isMultiplexerCommand(_ submittedLine: String) -> Bool {
        let base = extractBaseCommand(submittedLine)
        return base == "tmux" || base == "screen"
    }

    static func extractPromptResyncCommand(prefixBeforeCursor: String, trailingBlank: Bool) -> String? {
        guard trailingBlank, !prefixBeforeCursor.isEmpty else { return nil }
        let markers = ["❯ ", "➜ ", "$ ", "# ", "% "]
        var bestEnd: String.Index? = nil
        for marker in markers {
            if let range = prefixBeforeCursor.range(of: marker, options: .backwards) {
                if let currentBest = bestEnd {
                    if range.upperBound > currentBest {
                        bestEnd = range.upperBound
                    }
                } else {
                    bestEnd = range.upperBound
                }
            }
        }
        guard let splitIdx = bestEnd else { return nil }
        return String(prefixBeforeCursor[splitIdx...])
    }

    private static func containsASCIIWord(_ s: String, _ word: String) -> Bool {
        let bytes = Array(s.utf8), w = Array(word.utf8)
        guard !w.isEmpty, bytes.count >= w.count else { return false }
        for i in 0...(bytes.count - w.count) {
            var match = true
            for j in 0..<w.count where bytes[i + j] != w[j] { match = false; break }
            if !match { continue }
            let leftOK = i == 0 || !isASCIIAlphaNum(bytes[i - 1])
            let rightOK = (i + w.count == bytes.count) || !isASCIIAlphaNum(bytes[i + w.count])
            if leftOK && rightOK { return true }
        }
        return false
    }

    private static func isASCIIAlphaNum(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    private static func rowMatchesNano(_ row: [TerminalCell]) -> Bool {
        rowContainsASCII(row, needle: Array("GNU nano".utf8), ignoreCase: true) ||
            rowContainsASCII(row, needle: Array("^X".utf8), ignoreCase: false) ||
            rowContainsASCII(row, needle: Array("^O".utf8), ignoreCase: false)
    }

    private static func rowContainsASCII(_ row: [TerminalCell], needle: [UInt8], ignoreCase: Bool) -> Bool {
        let nLen = needle.count
        guard nLen > 0, row.count >= nLen else { return false }
        let maxStart = row.count - nLen
        outer: for i in 0...maxStart {
            for j in 0..<nLen {
                let cp = row[i + j].codePoint
                if cp > 0x7F { continue outer }
                let a = UInt8(cp)
                let b = needle[j]
                if a != b {
                    if !ignoreCase || asciiLower(a) != asciiLower(b) {
                        continue outer
                    }
                }
            }
            return true
        }
        return false
    }

    private static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b + 32) : b
    }
}

enum AnsiSgrHelper {
    private enum ExtState {
        case none
        case fgMode, bgMode
        case fg256, bg256
        case fgR, fgG, fgB
        case bgR, bgG, bgB
    }

    static func apply(initial: TerminalStyle, rawBytes: [UInt8]) -> TerminalStyle {
        let len = rawBytes.count
        if len == 0 { return TerminalStyle() }

        var st = initial
        var ext: ExtState = .none
        var rgbR = 0
        var rgbG = 0
        var pos = 0

        while true {
            var sep = pos
            var hasColon = false
            while sep < len {
                let c = rawBytes[sep]
                if c == 0x3B { break } // ';'
                if c == 0x3A { hasColon = true } // ':'
                sep += 1
            }

            if hasColon {
                ext = .none
                st = applyColonSubparams(initial: st, raw: rawBytes, start: pos, end: sep)
            } else {
                let code = parseNonNegativeInt(raw: rawBytes, start: pos, end: sep, emptyValue: 0)
                if ext != .none {
                    let v = max(0, code)
                    switch ext {
                    case .fgMode:
                        ext = (v == 5) ? .fg256 : ((v == 2) ? .fgR : .none)
                    case .bgMode:
                        ext = (v == 5) ? .bg256 : ((v == 2) ? .bgR : .none)
                    case .fg256:
                        st.fg = TerminalColors.ansi256(v)
                        ext = .none
                    case .bg256:
                        st.bg = TerminalColors.ansi256(v)
                        ext = .none
                    case .fgR:
                        rgbR = v
                        ext = .fgG
                    case .fgG:
                        rgbG = v
                        ext = .fgB
                    case .fgB:
                        st.fg = TerminalColors.rgb(rgbR, rgbG, v)
                        ext = .none
                    case .bgR:
                        rgbR = v
                        ext = .bgG
                    case .bgG:
                        rgbG = v
                        ext = .bgB
                    case .bgB:
                        st.bg = TerminalColors.rgb(rgbR, rgbG, v)
                        ext = .none
                    case .none:
                        break
                    }
                } else if code >= 0 {
                    switch code {
                    case 0: st = TerminalStyle()
                    case 1: st.bold = true
                    case 2: st.dim = true
                    case 4: st.underline = true
                    case 7: st.inverse = true
                    case 22: st.bold = false; st.dim = false
                    case 24: st.underline = false
                    case 27: st.inverse = false
                    case 30...37: st.fg = TerminalColors.ansi256(code - 30)
                    case 38: ext = .fgMode
                    case 39: st.fg = TerminalColors.sentinelDefaultFG
                    case 40...47: st.bg = TerminalColors.ansi256(code - 40)
                    case 48: ext = .bgMode
                    case 49: st.bg = TerminalColors.sentinelDefaultBG
                    case 90...97: st.fg = TerminalColors.ansi256(code - 90 + 8)
                    case 100...107: st.bg = TerminalColors.ansi256(code - 100 + 8)
                    default: break
                    }
                }
            }

            if sep >= len { break }
            pos = sep + 1
        }
        return st
    }

    private static func applyColonSubparams(initial: TerminalStyle, raw: [UInt8], start: Int, end: Int) -> TerminalStyle {
        var subs = [Int](repeating: -1, count: 6)
        var count = 0
        var p = start
        while true {
            var c = p
            while c < end && raw[c] != 0x3A { c += 1 }
            let v = parseNonNegativeInt(raw: raw, start: p, end: c, emptyValue: -1)
            if count < subs.count {
                subs[count] = v
            }
            count += 1
            if c >= end { break }
            p = c + 1
        }

        var st = initial
        let s0 = subs[0], s1 = subs[1], s2 = subs[2], s3 = subs[3], s4 = subs[4], s5 = subs[5]
        if (s0 == 38 || s0 == 48) && count >= 3 {
            let isFg = (s0 == 38)
            if s1 == 5 && s2 >= 0 {
                let color = TerminalColors.ansi256(s2)
                if isFg { st.fg = color } else { st.bg = color }
                return st
            }
            if s1 == 2 {
                if count >= 6 && s3 >= 0 && s4 >= 0 && s5 >= 0 {
                    let color = TerminalColors.rgb(s3, s4, s5)
                    if isFg { st.fg = color } else { st.bg = color }
                    return st
                }
                if count >= 5 && s2 >= 0 && s3 >= 0 && s4 >= 0 {
                    let color = TerminalColors.rgb(s2, s3, s4)
                    if isFg { st.fg = color } else { st.bg = color }
                    return st
                }
            }
        } else if s0 == 4 && count >= 2 {
            st.underline = s1 > 0
            return st
        }
        return st
    }

    private static func parseNonNegativeInt(raw: [UInt8], start: Int, end: Int, emptyValue: Int) -> Int {
        if start >= end { return emptyValue }
        var value = 0
        for i in start..<end {
            let b = raw[i]
            guard b >= 0x30 && b <= 0x39 else { return -2 }
            value = min(999_999, value * 10 + Int(b - 0x30))
        }
        return value
    }
}
