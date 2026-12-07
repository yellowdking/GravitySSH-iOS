import Foundation

final class AnsiParser: @unchecked Sendable {
    private enum State { case ground, esc, csi, osc, oscEsc, charset, strSkip, strSkipEsc }

    private let buffer: TerminalBuffer
    private let onCwdChanged: (String) -> Void
    private let onReply: ((String) -> Void)?

    private var state: State = .ground
    private var csiBuf: [UInt8] = []
    private var csiIntermediates: [UInt8] = []
    private var csiPrivatePrefix: UInt8 = 0
    private var csiInvalid: Bool = false
    private var oscBuf: [UInt8] = []
    private var csiParams = [Int](repeating: 0, count: 32)
    private var csiParamCount: Int = 0

    private var lastPrintedCodePoint: UInt32 = 0
    private var charsetSlot: Int = 0
    private var g0DecGraphics: Bool = false
    private var g1DecGraphics: Bool = false
    private var useG1: Bool = false
    private var pendingCwds: [String] = []
    private var pendingReplies: [String] = []

    private var utf8Acc: UInt32 = 0
    private var utf8Needed: Int = 0
    private var utf8LowerBound: UInt32 = 0x80
    private var utf8UpperBound: UInt32 = 0xBF

    init(
        buffer: TerminalBuffer,
        onCwdChanged: @escaping (String) -> Void = { _ in },
        onReply: ((String) -> Void)? = nil
    ) {
        self.buffer = buffer
        self.onCwdChanged = onCwdChanged
        self.onReply = onReply
    }

    func reset() {
        state = .ground
        csiBuf.removeAll(keepingCapacity: true)
        csiIntermediates.removeAll(keepingCapacity: true)
        csiPrivatePrefix = 0; csiInvalid = false
        oscBuf.removeAll(keepingCapacity: true)
        csiParamCount = 0; lastPrintedCodePoint = 0
        charsetSlot = 0; g0DecGraphics = false; g1DecGraphics = false; useG1 = false
        pendingCwds.removeAll(keepingCapacity: true)
        pendingReplies.removeAll(keepingCapacity: true)
        utf8Acc = 0; utf8Needed = 0; utf8LowerBound = 0x80; utf8UpperBound = 0xBF
    }

    func pendingEscapePrefix() -> String {
        switch state {
        case .esc:
            return "\u{1B}"
        case .csi:
            var bytes: [UInt8] = [0x1B, 0x5B]
            if csiPrivatePrefix != 0 { bytes.append(csiPrivatePrefix) }
            bytes.append(contentsOf: csiBuf)
            bytes.append(contentsOf: csiIntermediates)
            return String(decoding: bytes, as: UTF8.self)
        default:
            return ""
        }
    }

    func feed(_ text: String) {
        if !text.isEmpty { feed(Data(text.utf8)) }
    }

    func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        var cwdsToEmit: [String] = []
        var repliesToSend: [String] = []
        buffer.synchronizedBuffer {
            for byte in data { feedUTF8Byte(byte) }
            buffer.touch()
            if !pendingCwds.isEmpty {
                cwdsToEmit = pendingCwds
                pendingCwds.removeAll(keepingCapacity: true)
            }
            if !pendingReplies.isEmpty {
                repliesToSend = pendingReplies
                pendingReplies.removeAll(keepingCapacity: true)
            }
        }
        for path in cwdsToEmit { onCwdChanged(path) }
        if let onReply, !repliesToSend.isEmpty {
            for reply in repliesToSend { onReply(reply) }
        }
    }

    private func feedUTF8Byte(_ byte: UInt8) {
        if utf8Needed == 0 {
            if byte < 0x80 { processCodePoint(UInt32(byte)); return }
            if byte == 0x9C && (state == .osc || state == .strSkip) { processCodePoint(0x9C); return }
            switch byte {
            case 0xC2...0xDF: utf8Needed = 1; utf8Acc = UInt32(byte & 0x1F); utf8LowerBound = 0x80; utf8UpperBound = 0xBF
            case 0xE0: utf8Needed = 2; utf8Acc = UInt32(byte & 0x0F); utf8LowerBound = 0xA0; utf8UpperBound = 0xBF
            case 0xE1...0xEC, 0xEE...0xEF: utf8Needed = 2; utf8Acc = UInt32(byte & 0x0F); utf8LowerBound = 0x80; utf8UpperBound = 0xBF
            case 0xED: utf8Needed = 2; utf8Acc = UInt32(byte & 0x0F); utf8LowerBound = 0x80; utf8UpperBound = 0x9F
            case 0xF0: utf8Needed = 3; utf8Acc = UInt32(byte & 0x07); utf8LowerBound = 0x90; utf8UpperBound = 0xBF
            case 0xF1...0xF3: utf8Needed = 3; utf8Acc = UInt32(byte & 0x07); utf8LowerBound = 0x80; utf8UpperBound = 0xBF
            case 0xF4: utf8Needed = 3; utf8Acc = UInt32(byte & 0x07); utf8LowerBound = 0x80; utf8UpperBound = 0x8F
            default: processCodePoint(0xFFFD)
            }
            return
        }

        let b = UInt32(byte)
        if b < utf8LowerBound || b > utf8UpperBound {
            utf8Acc = 0; utf8Needed = 0; utf8LowerBound = 0x80; utf8UpperBound = 0xBF
            processCodePoint(0xFFFD)
            feedUTF8Byte(byte)
            return
        }
        utf8LowerBound = 0x80; utf8UpperBound = 0xBF
        utf8Acc = (utf8Acc << 6) | (b & 0x3F)
        utf8Needed -= 1
        if utf8Needed == 0 {
            let cp = utf8Acc
            utf8Acc = 0
            processCodePoint(cp)
        }
    }

    private func emitReply(_ reply: String) {
        if onReply != nil { pendingReplies.append(reply) }
    }

    private func processCodePoint(_ cp: UInt32) {
        switch state {
        case .ground: handleGround(cp)
        case .osc: handleOsc(cp)
        case .esc: if cp <= 0x7F { handleEsc(UInt8(cp)) } else { state = .ground }
        case .charset: if cp <= 0x7F { handleCharset(UInt8(cp)) } else { state = .ground }
        case .csi: if cp <= 0x7F { handleCsi(UInt8(cp)) } else { state = .ground }
        case .oscEsc:
            if cp == 0x5C { finishOsc(); state = .ground }
            else if cp <= 0x7F { state = .esc; handleEsc(UInt8(cp)) }
            else { state = .ground }
        case .strSkip:
            if cp == 0x07 || cp == 0x9C || cp == 0x18 || cp == 0x1A { state = .ground }
            else if cp == 0x1B { state = .strSkipEsc }
        case .strSkipEsc:
            if cp == 0x5C { state = .ground }
            else if cp == 0x1B { state = .strSkipEsc }
            else if cp <= 0x7F { state = .esc; handleEsc(UInt8(cp)) }
            else { state = .ground }
        }
    }

    private func handleGround(_ cp: UInt32) {
        switch cp {
        case 0x1B: state = .esc
        case 0x0D: buffer.carriageReturn()
        case 0x0A, 0x0B, 0x0C: buffer.lineFeed()
        case 0x08: buffer.backspace()
        case 0x09: buffer.tab()
        case 0x0E: useG1 = true
        case 0x0F: useG1 = false
        case 0x07, 0x00: break
        default:
            guard cp >= 0x20 else { return }
            let activeDec = useG1 ? g1DecGraphics : g0DecGraphics
            let mapped = (activeDec && cp >= 0x60 && cp <= 0x7E) ? Self.mapDecGraphics(UInt8(cp)) : cp
            buffer.putCodePoint(mapped)
            if codePointWidth(mapped) > 0 { lastPrintedCodePoint = mapped }
        }
    }

    private func handleEsc(_ b: UInt8) {
        switch b {
        case 0x5B: // '['
            csiBuf.removeAll(keepingCapacity: true)
            csiIntermediates.removeAll(keepingCapacity: true)
            csiPrivatePrefix = 0; csiInvalid = false; state = .csi
        case 0x5D: oscBuf.removeAll(keepingCapacity: true); state = .osc // ']'
        case 0x50, 0x5F, 0x5E, 0x58: state = .strSkip
        case 0x28: charsetSlot = 0; state = .charset
        case 0x29: charsetSlot = 1; state = .charset
        case 0x2A, 0x2B: charsetSlot = 2; state = .charset
        case 0x37: buffer.saveCursor(); state = .ground
        case 0x38: buffer.restoreCursor(); state = .ground
        case 0x44: buffer.lineFeed(); state = .ground
        case 0x45: buffer.carriageReturn(); buffer.lineFeed(); state = .ground
        case 0x4D: buffer.reverseIndex(); state = .ground
        case 0x63: // RIS
            buffer.resetModes(); buffer.style = TerminalStyle(); buffer.eraseDisplay(2)
            buffer.moveCursorTo(row: 0, col: 0); lastPrintedCodePoint = 0
            g0DecGraphics = false; g1DecGraphics = false; useG1 = false; state = .ground
        default:
            state = .ground
        }
    }

    private func handleCharset(_ b: UInt8) {
        if charsetSlot == 0 { g0DecGraphics = (b == 0x30) }
        else if charsetSlot == 1 { g1DecGraphics = (b == 0x30) }
        state = .ground
    }

    private func handleCsi(_ b: UInt8) {
        switch b {
        case 0x1B: state = .esc
        case 0x18, 0x1A: state = .ground
        case 0x00..<0x20: handleGround(UInt32(b))
        case 0x7F: break
        case 0x40...0x7E: executeCsi(b); state = .ground
        case 0x20...0x2F: if csiIntermediates.count < 8 { csiIntermediates.append(b) } else { csiInvalid = true }
        case 0x3C...0x3F:
            if csiPrivatePrefix == 0 && csiBuf.isEmpty && csiIntermediates.isEmpty { csiPrivatePrefix = b }
            else { csiInvalid = true }
        case 0x30...0x3B:
            if !csiIntermediates.isEmpty || csiBuf.count >= 128 { csiInvalid = true }
            else { csiBuf.append(b) }
        default: csiInvalid = true
        }
    }

    private func handleOsc(_ cp: UInt32) {
        switch cp {
        case 0x07, 0x9C: finishOsc(); state = .ground
        case 0x1B: state = .oscEsc
        case 0x18, 0x1A: state = .ground
        default:
            guard oscBuf.count < 1024, let scalar = UnicodeScalar(cp) else { return }
            oscBuf.append(contentsOf: String(scalar).utf8)
        }
    }

    private func finishOsc() {
        let raw = String(decoding: oscBuf, as: UTF8.self)
        guard let sepIdx = raw.firstIndex(of: ";") else { return }
        if raw[..<sepIdx] == "7" {
            let path = Self.parseOsc7Path(String(raw[raw.index(after: sepIdx)...]))
            if !path.isEmpty { pendingCwds.append(path) }
        }
    }

    private func executeCsi(_ finalByte: UInt8) {
        if csiInvalid { return }
        if !csiIntermediates.isEmpty {
            if csiPrivatePrefix == 0 && csiIntermediates == [0x21] && finalByte == 0x70 {
                buffer.applicationCursorKeys = false; buffer.cursorVisible = true
                buffer.style = TerminalStyle(); g0DecGraphics = false; g1DecGraphics = false; useG1 = false
            }
            return
        }
        let isPrivate = (csiPrivatePrefix == 0x3F)
        if !isPrivate && csiPrivatePrefix != 0 { return }
        if !isPrivate && finalByte == 0x6D {
            buffer.style = AnsiSgrHelper.apply(initial: buffer.style, rawBytes: csiBuf)
            return
        }
        parseCsiParams()
        if isPrivate {
            if finalByte == 0x68 || finalByte == 0x6C {
                let enable = (finalByte == 0x68)
                for i in 0..<csiParamCount {
                    TerminalModes.applyPrivateMode(buffer: buffer, code: csiParams[i], enable: enable)
                }
            }
            return
        }
        switch finalByte {
        case 0x41: buffer.moveCursorBy(dRow: -param(0, defaultVal: 1), dCol: 0)
        case 0x42, 0x65: buffer.moveCursorBy(dRow: param(0, defaultVal: 1), dCol: 0)
        case 0x43, 0x61: buffer.moveCursorBy(dRow: 0, dCol: param(0, defaultVal: 1))
        case 0x44: buffer.moveCursorBy(dRow: 0, dCol: -param(0, defaultVal: 1))
        case 0x45: buffer.moveCursorBy(dRow: param(0, defaultVal: 1), dCol: 0); buffer.carriageReturn()
        case 0x46: buffer.moveCursorBy(dRow: -param(0, defaultVal: 1), dCol: 0); buffer.carriageReturn()
        case 0x47, 0x60: buffer.moveCursorTo(row: buffer.cursorRow, col: param(0, defaultVal: 1) - 1)
        case 0x64: buffer.moveCursorTo(row: param(0, defaultVal: 1) - 1, col: buffer.cursorCol)
        case 0x48, 0x66: buffer.moveCursorTo(row: param(0, defaultVal: 1) - 1, col: param(1, defaultVal: 1) - 1)
        case 0x4A: buffer.eraseDisplay(param0(0))
        case 0x4B: buffer.eraseLine(param0(0))
        case 0x58: buffer.eraseChars(param(0, defaultVal: 1))
        case 0x50: buffer.deleteChars(param(0, defaultVal: 1))
        case 0x40: buffer.insertChars(param(0, defaultVal: 1))
        case 0x4C: buffer.insertLines(param(0, defaultVal: 1))
        case 0x4D: buffer.deleteLines(param(0, defaultVal: 1))
        case 0x53: buffer.scrollUp(param(0, defaultVal: 1))
        case 0x54: buffer.scrollDown(param(0, defaultVal: 1))
        case 0x72: buffer.setScrollRegion(top: param(0, defaultVal: 1) - 1, bottom: param(1, defaultVal: buffer.rows) - 1)
        case 0x73: buffer.saveCursor()
        case 0x75: buffer.restoreCursor()
        case 0x62:
            if lastPrintedCodePoint != 0 {
                for _ in 0..<min(4096, param(0, defaultVal: 1)) { buffer.putCodePoint(lastPrintedCodePoint) }
            }
        case 0x6E:
            if param0(0) == 5 { emitReply("\u{1B}[0n") }
            else if param0(0) == 6 { emitReply("\u{1B}[\(buffer.cursorRow + 1);\(buffer.cursorCol + 1)R") }
        case 0x63:
            if param0(0) == 0 { emitReply("\u{1B}[?62;c") }
        default: break
        }
    }

    private func parseCsiParams() {
        csiParamCount = 0
        guard !csiBuf.isEmpty else { return }
        var cur = 0; var hasDigits = false
        for b in csiBuf {
            if b >= 0x30 && b <= 0x39 {
                cur = min(999_999, cur * 10 + Int(b - 0x30)); hasDigits = true
            } else if b == 0x3B {
                if csiParamCount < csiParams.count { csiParams[csiParamCount] = hasDigits ? cur : 0; csiParamCount += 1 }
                cur = 0; hasDigits = false
            }
        }
        if csiParamCount < csiParams.count { csiParams[csiParamCount] = hasDigits ? cur : 0; csiParamCount += 1 }
    }

    private func param(_ index: Int, defaultVal: Int) -> Int {
        guard index < csiParamCount else { return defaultVal }
        let v = csiParams[index]
        return v > 0 ? v : defaultVal
    }

    private func param0(_ index: Int) -> Int { index < csiParamCount ? csiParams[index] : 0 }

    static func parseOsc7Path(_ arg: String) -> String {
        let rawPath: String
        if arg.lowercased().hasPrefix("file://") {
            let rest = arg.dropFirst(7)
            guard let slashIdx = rest.firstIndex(of: "/") else { return "" }
            rawPath = String(rest[slashIdx...])
        } else if arg.hasPrefix("/") {
            rawPath = arg
        } else {
            return ""
        }
        return rawPath.removingPercentEncoding ?? rawPath
    }

    private static let decGraphicsMap: [UInt8: UInt32] = [
        0x60: 0x25C6, 0x61: 0x2592, 0x66: 0x00B0, 0x67: 0x00B1, 0x6A: 0x2518,
        0x6B: 0x2510, 0x6C: 0x250C, 0x6D: 0x2514, 0x6E: 0x253C, 0x6F: 0x23BA,
        0x70: 0x23BB, 0x71: 0x2500, 0x72: 0x23BC, 0x73: 0x23BD, 0x74: 0x251C,
        0x75: 0x2524, 0x76: 0x2534, 0x77: 0x252C, 0x78: 0x2502, 0x79: 0x2264,
        0x7A: 0x2265, 0x7B: 0x03C0, 0x7C: 0x2260, 0x7D: 0x00A3, 0x7E: 0x00B7
    ]

    private static func mapDecGraphics(_ b: UInt8) -> UInt32 {
        decGraphicsMap[b] ?? UInt32(b)
    }
}
