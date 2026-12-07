import Combine
import Foundation

enum TerminalSpecialKey: String, CaseIterable, Sendable {
    case esc, tab, enter, backspace, up, down, left, right, home, end, pageUp, pageDown, delete
}

struct InputLineTracker: Equatable, Sendable {
    var scalars: [UnicodeScalar] = []
    var cursor: Int = 0
    var dirty: Bool = false

    var committedString: String {
        String(String.UnicodeScalarView(scalars))
    }

    var activeQuery: String {
        guard !dirty, cursor == scalars.count else { return "" }
        return String(String.UnicodeScalarView(scalars))
    }

    mutating func reset() {
        scalars.removeAll(keepingCapacity: true)
        cursor = 0
        dirty = false
    }

    mutating func resync(to text: String) {
        scalars = Array(text.unicodeScalars)
        cursor = scalars.count
        dirty = false
    }

    /// Processes outgoing local input bytes and returns the submitted line if a newline/CR occurred.
    @discardableResult
    mutating func applyInput(_ rawData: String) -> (submittedLine: String?, sawPrintableWhenDirty: Bool) {
        if rawData.hasPrefix("\u{1B}[200~") && rawData.hasSuffix("\u{1B}[201~") && rawData.count >= 12 {
            let inner = String(rawData.dropFirst(6).dropLast(6))
            if inner.contains("\n") || inner.contains("\r") {
                let sub = committedString
                reset()
                return (sub, false)
            }
            if dirty {
                return (nil, !inner.isEmpty)
            }
            let ins = Array(inner.unicodeScalars)
            let pos = max(0, min(scalars.count, cursor))
            scalars.insert(contentsOf: ins, at: pos)
            cursor = pos + ins.count
            return (nil, false)
        }

        let inputScalars = Array(rawData.unicodeScalars)
        var i = 0
        var lastSubmitted: String? = nil
        var sawPrintableDirty = false

        while i < inputScalars.count {
            let s = inputScalars[i]
            let v = s.value

            if v == 0x1B || v == 0x9B {
                let (consumed, action) = Self.parseEscapeSequence(inputScalars, from: i)
                i += max(1, consumed)
                switch action {
                case .left:
                    if !dirty { cursor = max(0, cursor - 1) }
                case .right:
                    if !dirty { cursor = min(scalars.count, cursor + 1) }
                case .home:
                    if !dirty { cursor = 0 }
                case .end:
                    if !dirty { cursor = scalars.count }
                case .deleteForward:
                    if !dirty && cursor < scalars.count {
                        scalars.remove(at: cursor)
                    }
                case .markDirty:
                    dirty = true
                case .ignore:
                    break
                }
                continue
            }

            i += 1
            switch v {
            case 0x0C: // Ctrl+L (clear screen / redraw prompt): preserve line tracker unchanged
                break
            case 0x0A, 0x0D: // Enter / LF
                lastSubmitted = committedString
                reset()
            case 0x03, 0x04: // ^C, ^D
                reset()
            case 0x01: // ^A (Home)
                if !dirty { cursor = 0 }
            case 0x05: // ^E (End)
                if !dirty { cursor = scalars.count }
            case 0x02: // ^B (Left)
                if !dirty { cursor = max(0, cursor - 1) }
            case 0x06: // ^F (Right)
                if !dirty { cursor = min(scalars.count, cursor + 1) }
            case 0x0B: // ^K (Kill to end of line)
                if !dirty {
                    let pos = max(0, min(scalars.count, cursor))
                    if pos < scalars.count {
                        scalars.removeSubrange(pos..<scalars.count)
                    }
                    cursor = scalars.count
                }
            case 0x15: // ^U (Kill to start of line)
                if !dirty {
                    let pos = max(0, min(scalars.count, cursor))
                    if pos > 0 {
                        scalars.removeSubrange(0..<pos)
                    }
                    cursor = 0
                }
            case 0x7F, 0x08: // Backspace
                if !dirty {
                    let pos = max(0, min(scalars.count, cursor))
                    if pos > 0 {
                        scalars.remove(at: pos - 1)
                        cursor = pos - 1
                    }
                }
            case 0x17: // ^W (backward-kill-word; bash/readline vs zsh differ across '/')
                if !dirty {
                    var pos = max(0, min(scalars.count, cursor))
                    while pos > 0 && Self.isASCIIWhitespace(scalars[pos - 1]) {
                        scalars.remove(at: pos - 1)
                        pos -= 1
                    }
                    var crossedSlash = false
                    while pos > 0 && !Self.isASCIIWhitespace(scalars[pos - 1]) {
                        if scalars[pos - 1].value == 0x2F { crossedSlash = true }
                        scalars.remove(at: pos - 1)
                        pos -= 1
                    }
                    cursor = pos
                    if crossedSlash {
                        dirty = true
                    }
                }
            case 0x09: // Raw shell Tab
                dirty = true
            default:
                if v >= 0x20 {
                    if dirty {
                        sawPrintableDirty = true
                    } else {
                        let pos = max(0, min(scalars.count, cursor))
                        scalars.insert(s, at: pos)
                        cursor = pos + 1
                    }
                } else {
                    dirty = true
                }
            }
        }
        return (lastSubmitted, sawPrintableDirty)
    }

    private enum EscAction {
        case left, right, home, end, deleteForward, markDirty, ignore
    }

    private static func isASCIIWhitespace(_ s: UnicodeScalar) -> Bool {
        s.value == 0x20 || s.value == 0x09
    }

    private static func parseEscapeSequence(_ scalars: [UnicodeScalar], from idx: Int) -> (Int, EscAction) {
        let n = scalars.count
        let first = scalars[idx].value
        if first == 0x9B {
            return parseCSI(scalars, csiBodyStart: idx + 1, prefixLen: 1)
        }
        guard idx + 1 < n else {
            return (1, .ignore)
        }
        let next = scalars[idx + 1].value
        if next == 0x5B { // ESC [
            return parseCSI(scalars, csiBodyStart: idx + 2, prefixLen: 2)
        }
        if next == 0x4F { // ESC O (SS3)
            guard idx + 2 < n else { return (2, .markDirty) }
            let code = scalars[idx + 2].value
            switch code {
            case 0x44: return (3, .left)  // ESC O D
            case 0x43: return (3, .right) // ESC O C
            case 0x48: return (3, .home)  // ESC O H
            case 0x46: return (3, .end)   // ESC O F
            case 0x41, 0x42: return (3, .markDirty) // ESC O A / B
            default: return (3, .markDirty)
            }
        }
        // Standalone ESC or Alt+<key>
        if next == 0x1B {
            return (1, .ignore)
        }
        return (2, .markDirty)
    }

    private static func parseCSI(_ scalars: [UnicodeScalar], csiBodyStart: Int, prefixLen: Int) -> (Int, EscAction) {
        let n = scalars.count
        var j = csiBodyStart
        var params = ""
        while j < n {
            let v = scalars[j].value
            if v >= 0x40 && v <= 0x7E {
                let consumed = (j - csiBodyStart) + prefixLen + 1
                // Modified arrows like \e[1;5C or \e[1;3D jump words -> markDirty
                if params.contains(";") {
                    return (consumed, .markDirty)
                }
                switch v {
                case 0x44: // D (Left)
                    return (consumed, (params.isEmpty || params == "1") ? .left : .markDirty)
                case 0x43: // C (Right)
                    return (consumed, (params.isEmpty || params == "1") ? .right : .markDirty)
                case 0x48: // H (Home)
                    return (consumed, (params.isEmpty || params == "1") ? .home : .markDirty)
                case 0x46: // F (End)
                    return (consumed, (params.isEmpty || params == "1") ? .end : .markDirty)
                case 0x7E: // ~
                    if params == "3" { return (consumed, .deleteForward) }
                    if params == "1" || params == "7" { return (consumed, .home) }
                    if params == "4" || params == "8" { return (consumed, .end) }
                    return (consumed, .markDirty)
                case 0x41, 0x42: // A (Up), B (Down)
                    return (consumed, .markDirty)
                default:
                    return (consumed, .markDirty)
                }
            }
            params.unicodeScalars.append(scalars[j])
            j += 1
        }
        return (n - (csiBodyStart - prefixLen), .markDirty)
    }
}

final class TerminalSessionController: ObservableObject, @unchecked Sendable {
    private static let frameCoalesceNs: UInt64 = 8_000_000 // ~120Hz ProMotion frame budget

    private var _sessionId: String
    var sessionId: String { ioLock.lock(); defer { ioLock.unlock() }; return _sessionId }
    let buffer: TerminalBuffer
    let touchEngine: TouchCursorEngine

    @Published private(set) var snapshot: RenderSnapshot
    @Published private(set) var frameVersion: UInt64 = 0
    @Published var scrollOffset: Int = 0
    @Published var ctrlActive: Bool = false
    @Published var altActive: Bool = false
    @Published private(set) var currentInputLine: String = ""
    @Published private(set) var committedInputLine: String = ""
    @Published private(set) var asciiComposingPreview: String = ""
    @Published private(set) var bracketedPaste: Bool = false
    @Published private(set) var alternateScreen: Bool = false
    @Published private(set) var isMultiplexerAlt: Bool = false
    @Published private(set) var isTuiSuppressed: Bool = false
    @Published private(set) var awaitingSecret: Bool = false
    @Published private(set) var nanoDetected: Bool = false
    @Published var searchQuery: String = ""
    @Published private(set) var searchMatches: [TerminalSearchMatch] = []
    @Published var activeSearchMatchIndex: Int = 0
    @Published var selection: TextSelection? = nil
    @Published var pendingPasteText: String? = nil
    @Published var pendingPasteInspection: PasteInspection? = nil
    @Published var velocityBadge: VelocitySample? = nil

    var onCancelImeComposition: (() -> Void)?

    private(set) var lineTracker = InputLineTracker()
    private let initialTmuxAutoAttach: Bool
    private var lastSubmittedCommand: String = ""
    private var wasAltScreen: Bool = false

    private let ioLock = NSLock()
    private var parser: AnsiParser!
    private let highlighter = KeywordHighlighter.Session()
    private var pendingUTF8Tail = Data()
    private var stagedCwds: [String] = []
    private var stagedReplies: [Data] = []
    private let keywordHighlightEnabled: () -> Bool
    private var onCwdDetected: (String) -> Void
    private var onInputLineChanged: (String) -> Void
    private var sendDataHandler: (Data) -> Void
    private var userInputHandler: ((Data) -> Void)?

    private var lastFrameEmitNs: UInt64 = 0
    private var frameFlushScheduled: Bool = false
    private let coalesceQueue = DispatchQueue(label: "com.yellowdking.gravityssh.term.coalesce", qos: .userInteractive)
    private var badgeClearWorkItem: DispatchWorkItem?

    var effectiveInputLine: String {
        currentInputLine
    }

    init(
        sessionId: String, initialCols: Int = 80, initialRows: Int = 24,
        tmuxAutoAttach: Bool = false,
        keywordHighlightEnabled: @escaping () -> Bool = { true },
        onCwdDetected: @escaping (String) -> Void = { _ in },
        onInputLineChanged: @escaping (String) -> Void = { _ in },
        onSendData: @escaping (Data) -> Void = { _ in },
        onUserInput: ((Data) -> Void)? = nil
    ) {
        self._sessionId = sessionId
        self.initialTmuxAutoAttach = tmuxAutoAttach
        self.isMultiplexerAlt = tmuxAutoAttach
        let buf = TerminalBuffer(initialCols: initialCols, initialRows: initialRows)
        self.buffer = buf; self.touchEngine = TouchCursorEngine()
        self.snapshot = buf.snapshot(scrollOffset: 0)
        self.keywordHighlightEnabled = keywordHighlightEnabled
        self.onCwdDetected = onCwdDetected
        self.onInputLineChanged = onInputLineChanged
        self.sendDataHandler = onSendData
        self.userInputHandler = onUserInput
        self.parser = AnsiParser(
            buffer: buf,
            onCwdChanged: { [weak self] path in self?.stagedCwds.append(path) },
            onReply: { [weak self] reply in if let d = reply.data(using: .utf8), !d.isEmpty { self?.stagedReplies.append(d) } }
        )
    }

    deinit { badgeClearWorkItem?.cancel() }
    private func invokeSendData(_ data: Data) {
        ioLock.lock(); let fn = userInputHandler ?? sendDataHandler; ioLock.unlock(); fn(data)
    }
    private func invokeInputLineChanged(_ line: String) { ioLock.lock(); let fn = onInputLineChanged; ioLock.unlock(); fn(line) }

    private func unlockAndDispatchParserCallbacks() {
        let cwds = stagedCwds; let replies = stagedReplies
        if !stagedCwds.isEmpty { stagedCwds.removeAll(keepingCapacity: true) }
        if !stagedReplies.isEmpty { stagedReplies.removeAll(keepingCapacity: true) }
        let cwdFn = onCwdDetected; let sendFn = sendDataHandler
        ioLock.unlock()
        for path in cwds { cwdFn(path) }
        for reply in replies { sendFn(reply) }
    }

    func rebindSession(
        newSessionId: String,
        tmuxAutoAttach: Bool? = nil,
        onSendData: @escaping (Data) -> Void,
        onCwdDetected: @escaping (String) -> Void, onInputLineChanged: @escaping (String) -> Void = { _ in },
        onUserInput: ((Data) -> Void)? = nil
    ) {
        ioLock.lock()
        self._sessionId = newSessionId; self.sendDataHandler = onSendData; self.userInputHandler = onUserInput
        self.onCwdDetected = onCwdDetected; self.onInputLineChanged = onInputLineChanged
        ioLock.unlock()
        if let tmuxAutoAttach {
            let apply = { [weak self] in
                guard let self else { return }
                self.isMultiplexerAlt = tmuxAutoAttach
                self.refreshSuppressionAndEffectiveLine(notifyIfChanged: true, allowBufferResync: false)
            }
            if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
        }
    }

    func cancelActiveImeComposition() {
        onCancelImeComposition?()
        if !asciiComposingPreview.isEmpty {
            asciiComposingPreview = ""
            recomputeEffectiveInputLine(notifyIfChanged: false)
        }
    }

    func updateComposingPreview(_ markedText: String) {
        let filtered: String
        if markedText.isEmpty {
            filtered = ""
        } else if markedText.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7E }) {
            filtered = markedText
        } else {
            filtered = ""
        }
        let apply = { [weak self] in
            guard let self else { return }
            guard self.asciiComposingPreview != filtered else { return }
            self.asciiComposingPreview = filtered
            self.recomputeEffectiveInputLine(notifyIfChanged: true)
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    func feedRemoteData(_ data: Data) {
        guard !data.isEmpty else { return }
        let highlightOn = keywordHighlightEnabled()
        ioLock.lock()
        let completeBytes = Self.extractCompleteUTF8Prefix(chunk: data, pendingTail: &pendingUTF8Tail)
        if !completeBytes.isEmpty {
            if !highlightOn && highlighter.peekPending().isEmpty {
                parser.feed(completeBytes)
            } else {
                feedDecodedUnlocked(String(decoding: completeBytes, as: UTF8.self), rawBytesFallback: completeBytes, highlightOn: highlightOn)
            }
        }
        unlockAndDispatchParserCallbacks()
        if Thread.isMainThread {
            publishSnapshotImmediateOnMain(allowBufferResync: true)
        } else {
            scheduleSnapshotPublish(immediate: false)
        }
    }

    func onRemoteOutput(_ rawText: String) {
        guard !rawText.isEmpty else { return }
        let highlightOn = keywordHighlightEnabled()
        ioLock.lock()
        feedDecodedUnlocked(rawText, rawBytesFallback: Data(rawText.utf8), highlightOn: highlightOn)
        unlockAndDispatchParserCallbacks()
        if Thread.isMainThread {
            publishSnapshotImmediateOnMain(allowBufferResync: true)
        } else {
            scheduleSnapshotPublish(immediate: false)
        }
    }

    private func feedDecodedUnlocked(_ rawText: String, rawBytesFallback: Data, highlightOn: Bool) {
        let pendingPrefix = highlighter.peekPending().isEmpty ? parser.pendingEscapePrefix() : highlighter.peekPending()
        let combinedCheck = pendingPrefix.isEmpty ? rawText : (pendingPrefix + rawText)
        let skipHighlight = buffer.isAltScreen || TerminalModes.containsAltScreenEnter(combinedCheck)
        if skipHighlight {
            let flushed = highlighter.flushAndReset()
            if !flushed.isEmpty { parser.feed(flushed) }
            parser.feed(rawBytesFallback)
        } else if highlightOn {
            let highlighted = highlighter.highlight(rawText)
            if !highlighted.isEmpty { parser.feed(highlighted) }
        } else {
            let flushed = highlighter.flushPending()
            if !flushed.isEmpty { parser.feed(flushed) }
            parser.feed(rawBytesFallback)
        }
    }

    func resetForReconnect(notice: String? = nil) {
        ioLock.lock()
        pendingUTF8Tail.removeAll()
        stagedCwds.removeAll(keepingCapacity: true)
        stagedReplies.removeAll(keepingCapacity: true)
        highlighter.reset()
        buffer.synchronizedBuffer { parser.reset() }
        buffer.resetForReconnect()
        if let notice, !notice.isEmpty { parser.feed(notice) }
        unlockAndDispatchParserCallbacks()
        let resetUI = { [weak self] in
            guard let self else { return }
            self.lineTracker.reset()
            self.committedInputLine = ""
            self.asciiComposingPreview = ""
            self.currentInputLine = ""
            self.lastSubmittedCommand = ""
            self.wasAltScreen = false
            self.isMultiplexerAlt = self.initialTmuxAutoAttach
            self.isTuiSuppressed = false
            self.awaitingSecret = false
            self.selection = nil
        }
        if Thread.isMainThread { resetUI() } else { DispatchQueue.main.async(execute: resetUI) }
        scheduleSnapshotPublish(immediate: true)
    }

    func sendText(_ text: String) {
        guard !text.isEmpty else { return }
        let outData = applyStickyModifiers(to: text)
        invokeSendData(outData)
        recordLocalInput(String(decoding: outData, as: UTF8.self))
        scrollToBottom()
    }

    func sendRawString(_ raw: String) {
        if let data = raw.data(using: .utf8), !data.isEmpty { sendRawBytes(data) }
    }

    func sendRawBytes(_ data: Data) {
        guard !data.isEmpty else { return }
        invokeSendData(data)
        recordLocalInput(String(decoding: data, as: UTF8.self))
        scrollToBottom()
    }

    func sendCtrl(_ char: Character) {
        if let ctrlByte = Self.ctrlByte(for: char) { sendRawBytes(Data([ctrlByte])) }
    }

    func sendKey(_ key: TerminalSpecialKey) {
        let app = buffer.applicationCursorKeys
        let seq: String
        switch key {
        case .esc: seq = "\u{1B}"
        case .tab: seq = "\t"
        case .enter: seq = "\r"
        case .backspace: seq = "\u{7F}"
        case .up, .down, .left, .right:
            let dir: CursorDir = (key == .up ? .up : (key == .down ? .down : (key == .left ? .left : .right)))
            seq = TerminalModes.arrowSequence(dir: dir, applicationCursorKeys: app)
        case .home: seq = app ? "\u{1B}OH" : "\u{1B}[H"
        case .end: seq = app ? "\u{1B}OF" : "\u{1B}[F"
        case .pageUp: seq = "\u{1B}[5~"
        case .pageDown: seq = "\u{1B}[6~"
        case .delete: seq = "\u{1B}[3~"
        }
        sendRawString(seq)
    }

    @discardableResult
    func sendArrow(_ dir: CursorDir, repeat count: Int = 1) -> String {
        guard count > 0 else { return "" }
        let seq = String(repeating: TerminalModes.arrowSequence(dir: dir, applicationCursorKeys: buffer.applicationCursorKeys), count: min(500, count))
        sendRawString(seq); return seq
    }

    @discardableResult
    func sendSgrMouseTap(col0Based: Int, row0Based: Int) -> String {
        let (rows, cols) = buffer.screenSize()
        let seq = TerminalModes.sgrMouseTapSequence(col0Based: col0Based, row0Based: row0Based, cols: cols, rows: rows)
        sendRawString(seq); return seq
    }

    @discardableResult
    func sendSgrMouseWheel(up: Bool, col0Based: Int, row0Based: Int) -> String {
        let (rows, cols) = buffer.screenSize()
        let seq = TerminalModes.sgrMouseWheelSequence(up: up, col0Based: col0Based, row0Based: row0Based, cols: cols, rows: rows)
        sendRawString(seq); return seq
    }

    func toggleCtrl() { ctrlActive.toggle() }
    func toggleAlt() { altActive.toggle() }
    func isMouseTrackingEnabled() -> Bool { buffer.mouseTrackingEnabled }
    func isSgrMouseMode() -> Bool { buffer.sgrMouseMode }
    func isApplicationCursorKeys() -> Bool { buffer.applicationCursorKeys }
    func isBracketedPasteEnabled() -> Bool { buffer.bracketedPaste }
    func isAlternateScreen() -> Bool { buffer.isAltScreen }

    static func formatPastePayload(_ payload: String, bracketed: Bool) -> String { PasteGuard.formatPastePayload(payload, bracketed: bracketed) }
    func pasteText(_ rawText: String, pasteGuardEnabled: Bool = true) { handlePaste(rawText, pasteGuardEnabled: pasteGuardEnabled) }

    func handlePaste(_ rawText: String, pasteGuardEnabled: Bool = true) {
        let sanitized = PasteGuard.sanitizePasteText(rawText)
        guard !sanitized.isEmpty else { return }
        let bpActive = buffer.bracketedPaste
        if pasteGuardEnabled {
            let inspection = PasteGuard.inspect(sanitized, bracketedPasteActive: bpActive)
            if inspection.needsConfirm { setPendingPasteState(text: sanitized, inspection: inspection); return }
        }
        dispatchPastePayload(sanitized, bracketed: bpActive)
    }

    func fillInput(_ rawText: String, pasteGuardEnabled: Bool = true) {
        var sanitized = PasteGuard.sanitizePasteText(rawText)
        while sanitized.last == "\n" { sanitized.removeLast() }
        guard !sanitized.isEmpty else { return }
        let bpActive = buffer.bracketedPaste
        if (!bpActive && sanitized.contains("\n")) || pasteGuardEnabled {
            let inspection = PasteGuard.inspect(sanitized, bracketedPasteActive: bpActive)
            if inspection.needsConfirm { setPendingPasteState(text: sanitized, inspection: inspection); return }
        }
        dispatchPastePayload(sanitized, bracketed: bpActive)
    }

    func confirmPendingPaste(approvedText: String? = nil, purifyHidden: Bool = false) {
        guard let base = approvedText ?? pendingPasteText else { return }
        let payload = purifyHidden ? PasteGuard.stripHiddenChars(base) : base
        pendingPasteText = nil; pendingPasteInspection = nil
        dispatchPastePayload(payload, bracketed: buffer.bracketedPaste)
    }

    func cancelPendingPaste() { pendingPasteText = nil; pendingPasteInspection = nil }
    func dispatchPastePayload(_ payload: String, bracketed: Bool) {
        let wire = Self.formatPastePayload(payload, bracketed: bracketed)
        if !wire.isEmpty { sendRawString(wire) }
    }

    private func setPendingPasteState(text: String, inspection: PasteInspection) {
        let apply = { [weak self] in self?.pendingPasteText = text; self?.pendingPasteInspection = inspection }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    static func computeCompletionWireDelta(committedLine: String, insertText: String) -> String {
        let curScalars = Array(committedLine.unicodeScalars)
        let targetScalars = Array(insertText.unicodeScalars)
        var common = 0
        let limit = min(curScalars.count, targetScalars.count)
        while common < limit && curScalars[common] == targetScalars[common] {
            common += 1
        }
        let backspaces = String(repeating: "\u{7F}", count: max(0, curScalars.count - common))
        let suffix = String(String.UnicodeScalarView(targetScalars.dropFirst(common)))
        return backspaces + suffix
    }

    /// Computes and applies a completion directly on this single controller (using `sendDataHandler` so callers like
    /// `TerminalStore.applyCompletion` can compute per-session deltas in broadcast mode without duplicating raw backspaces).
    @discardableResult
    func applyCompletion(_ item: CompletionItem, sendDirectlyToOwnSession: Bool = false) -> String {
        cancelActiveImeComposition()
        let baseLine = committedInputLine
        let wire = Self.computeCompletionWireDelta(committedLine: baseLine, insertText: item.insertText)
        guard !wire.isEmpty, let wireData = wire.data(using: .utf8) else { return "" }
        if sendDirectlyToOwnSession {
            ioLock.lock(); let fn = sendDataHandler; ioLock.unlock()
            fn(wireData)
        } else {
            invokeSendData(wireData)
        }
        recordLocalInput(wire)
        scrollToBottom()
        return wire
    }

    func handleViewportScroll(linesDelta: Int, col0Based: Int = 0, row0Based: Int = 0) {
        guard linesDelta != 0 else { return }
        guard buffer.isAltScreen else { scrollByLines(linesDelta); return }
        let count = min(8, abs(linesDelta)), up = linesDelta > 0
        if buffer.mouseTrackingEnabled {
            guard buffer.sgrMouseMode else { return }
            for _ in 0..<count { _ = sendSgrMouseWheel(up: up, col0Based: col0Based, row0Based: row0Based) }
        } else {
            for _ in 0..<count { sendKey(up ? .up : .down) }
        }
    }

    func scrollByLines(_ delta: Int) {
        guard !buffer.isAltScreen else { return }
        let next = max(0, min(snapshot.scrollbackSize, scrollOffset + delta))
        if next != scrollOffset { scrollOffset = next; selection = nil; scheduleSnapshotPublish(immediate: true) }
    }

    func scrollToBottom() { if scrollOffset != 0 { scrollOffset = 0; scheduleSnapshotPublish(immediate: true) } }

    func updateVelocityBadge(_ sample: VelocitySample) {
        velocityBadge = sample; badgeClearWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.velocityBadge = nil }
        badgeClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
    }

    func updateSearchQuery(_ query: String) {
        searchQuery = query
        let matches = TerminalSelectionHelper.findMatches(in: snapshot, query: query)
        searchMatches = matches
        activeSearchMatchIndex = matches.isEmpty ? 0 : min(activeSearchMatchIndex, matches.count - 1)
    }
    func nextSearchMatch() { if !searchMatches.isEmpty { activeSearchMatchIndex = (activeSearchMatchIndex + 1) % searchMatches.count } }
    func previousSearchMatch() { if !searchMatches.isEmpty { activeSearchMatchIndex = (activeSearchMatchIndex - 1 + searchMatches.count) % searchMatches.count } }
    func resize(cols: Int, rows: Int) { buffer.resize(cols: cols, rows: rows); scheduleSnapshotPublish(immediate: true) }

    func currentSnapshot() -> RenderSnapshot { buffer.snapshot(scrollOffset: scrollOffset) }
    func extractPlainText() -> String { buffer.extractPlainText(scrollOffset: scrollOffset) }
    func screenSize() -> (rows: Int, cols: Int) { buffer.screenSize() }
    func cursorPosition() -> (row: Int, col: Int) { buffer.cursorPosition() }

    func selectedText() -> String {
        guard let selection else { return "" }
        return TerminalSelectionHelper.extractText(snapshot: snapshot, selection: selection)
    }

    private func applyStickyModifiers(to text: String) -> Data {
        let useCtrl = ctrlActive; let useAlt = altActive
        if !useCtrl && !useAlt { return Data(text.utf8) }
        DispatchQueue.main.async { [weak self] in self?.ctrlActive = false; self?.altActive = false }
        var out = Data()
        if useAlt { out.append(0x1B) }
        if useCtrl, text.count == 1, let ch = text.first, let ctrl = Self.ctrlByte(for: ch) { out.append(ctrl) }
        else { out.append(contentsOf: text.utf8) }
        return out
    }

    static func computeTuiSuppressed(isAltScreen: Bool, isMultiplexerAlt: Bool, applicationCursorKeys: Bool) -> Bool {
        (isAltScreen && !isMultiplexerAlt) || (isAltScreen && isMultiplexerAlt && applicationCursorKeys)
    }

    private func updateAltScreenAndSuppressionState() {
        let alt = buffer.isAltScreen
        if alt && !wasAltScreen {
            if !isMultiplexerAlt && (initialTmuxAutoAttach || TerminalModes.isMultiplexerCommand(lastSubmittedCommand)) {
                isMultiplexerAlt = true
            }
        } else if !alt && wasAltScreen {
            isMultiplexerAlt = initialTmuxAutoAttach
        }
        wasAltScreen = alt
        alternateScreen = alt
        isTuiSuppressed = Self.computeTuiSuppressed(
            isAltScreen: alt,
            isMultiplexerAlt: isMultiplexerAlt,
            applicationCursorKeys: buffer.applicationCursorKeys
        )
        let promptCtx = buffer.currentPromptContext()
        awaitingSecret = TerminalModes.isSecretPrompt(promptCtx)
    }

    private func tryBufferResyncIfDirty(appendingLocalPrintable rawPrintable: String? = nil) {
        guard lineTracker.dirty, !isTuiSuppressed, !awaitingSecret else { return }
        let rowInfo = buffer.activeCursorRowInspection()
        if let recovered = TerminalModes.extractPromptResyncCommand(
            prefixBeforeCursor: rowInfo.prefixBeforeCursor,
            trailingBlank: rowInfo.trailingBlank
        ) {
            let merged = recovered + (rawPrintable ?? "")
            lineTracker.resync(to: merged)
        }
    }

    private func recomputeEffectiveInputLine(notifyIfChanged: Bool) {
        committedInputLine = lineTracker.committedString
        let nextEffective: String
        if isTuiSuppressed || awaitingSecret {
            nextEffective = ""
        } else if lineTracker.dirty || lineTracker.cursor < lineTracker.scalars.count {
            nextEffective = ""
        } else {
            nextEffective = lineTracker.activeQuery + asciiComposingPreview
        }
        if nextEffective != currentInputLine {
            currentInputLine = nextEffective
            if notifyIfChanged {
                invokeInputLineChanged(nextEffective)
            }
        }
    }

    private func refreshSuppressionAndEffectiveLine(notifyIfChanged: Bool, allowBufferResync: Bool) {
        updateAltScreenAndSuppressionState()
        if isTuiSuppressed || awaitingSecret {
            if !lineTracker.scalars.isEmpty || lineTracker.dirty {
                lineTracker.reset()
            }
        } else if allowBufferResync && lineTracker.dirty {
            tryBufferResyncIfDirty()
        }
        recomputeEffectiveInputLine(notifyIfChanged: notifyIfChanged)
    }

    private func recordLocalInput(_ rawData: String) {
        let applyBlock = { [weak self] in
            guard let self else { return }
            self.updateAltScreenAndSuppressionState()
            if self.isTuiSuppressed || self.awaitingSecret {
                self.lineTracker.reset()
                self.asciiComposingPreview = ""
                let hadInput = !self.currentInputLine.isEmpty
                self.committedInputLine = ""
                self.currentInputLine = ""
                if hadInput {
                    self.invokeInputLineChanged("")
                }
                return
            }

            let wasDirtyBefore = self.lineTracker.dirty
            let (submitted, sawPrintableWhenDirty) = self.lineTracker.applyInput(rawData)
            if let submitted {
                let trimmed = submitted.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    self.lastSubmittedCommand = trimmed
                }
            }
            if wasDirtyBefore && self.lineTracker.dirty && sawPrintableWhenDirty {
                // Only printable scalar tail if rawData is plain printable text
                let printableOnly = rawData.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && $0.value != 0x9B }) ? rawData : nil
                self.tryBufferResyncIfDirty(appendingLocalPrintable: printableOnly)
            }
            self.recomputeEffectiveInputLine(notifyIfChanged: true)
        }
        if Thread.isMainThread { applyBlock() } else { DispatchQueue.main.async(execute: applyBlock) }
    }

    private func scheduleSnapshotPublish(immediate: Bool) {
        let now = DispatchTime.now().uptimeNanoseconds
        ioLock.lock()
        if immediate || lastFrameEmitNs == 0 || (now &- lastFrameEmitNs) >= Self.frameCoalesceNs {
            lastFrameEmitNs = now
            frameFlushScheduled = false
            ioLock.unlock()
            publishSnapshotNow()
            return
        }
        if frameFlushScheduled { ioLock.unlock(); return }
        frameFlushScheduled = true
        let elapsed = now &- lastFrameEmitNs
        let waitNs = Self.frameCoalesceNs > elapsed ? (Self.frameCoalesceNs - elapsed) : 1_000_000
        ioLock.unlock()

        coalesceQueue.asyncAfter(deadline: .now() + .nanoseconds(Int(waitNs))) { [weak self] in
            guard let self else { return }
            self.ioLock.lock()
            self.frameFlushScheduled = false
            self.lastFrameEmitNs = DispatchTime.now().uptimeNanoseconds
            self.ioLock.unlock()
            self.publishSnapshotNow()
        }
    }

    private func publishSnapshotImmediateOnMain(allowBufferResync: Bool) {
        ioLock.lock()
        lastFrameEmitNs = DispatchTime.now().uptimeNanoseconds
        frameFlushScheduled = false
        ioLock.unlock()
        applyPublishedSnapshotOnMain(allowBufferResync: allowBufferResync)
    }

    private func publishSnapshotNow() {
        if Thread.isMainThread {
            applyPublishedSnapshotOnMain(allowBufferResync: true)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.applyPublishedSnapshotOnMain(allowBufferResync: true)
            }
        }
    }

    private func applyPublishedSnapshotOnMain(allowBufferResync: Bool) {
        let snap = buffer.snapshot(scrollOffset: scrollOffset)
        snapshot = snap
        bracketedPaste = snap.bracketedPaste
        nanoDetected = snap.altScreen ? buffer.isNanoScreenHint() : false
        refreshSuppressionAndEffectiveLine(notifyIfChanged: true, allowBufferResync: allowBufferResync)
        frameVersion &+= 1
        if !searchQuery.isEmpty {
            searchMatches = TerminalSelectionHelper.findMatches(in: snap, query: searchQuery)
        }
    }

    private static func ctrlByte(for ch: Character) -> UInt8? {
        guard let ascii = ch.asciiValue else { return nil }
        switch ascii {
        case 0x61...0x7A: return ascii - 0x60
        case 0x41...0x5A, 0x5B...0x5F: return ascii - 0x40
        case 0x40, 0x20: return 0x00
        case 0x2F: return 0x1F
        case 0x3F: return 0x7F
        default: return nil
        }
    }

    private static func extractCompleteUTF8Prefix(chunk: Data, pendingTail: inout Data) -> Data {
        var combined: Data
        if pendingTail.isEmpty { combined = chunk }
        else { combined = pendingTail; combined.append(chunk); pendingTail.removeAll(keepingCapacity: true) }
        let count = combined.count
        guard count > 0 else { return combined }

        var checkIdx = count - 1; var contCount = 0
        while checkIdx >= 0 && contCount < 3 && (combined[checkIdx] & 0xC0) == 0x80 {
            contCount += 1; checkIdx -= 1
        }
        guard checkIdx >= 0 else { return combined }
        let lead = combined[checkIdx]
        let expectedLen = (lead < 0x80) ? 1 : ((0xC2...0xDF).contains(lead) ? 2 : ((0xE0...0xEF).contains(lead) ? 3 : ((0xF0...0xF4).contains(lead) ? 4 : 1)))
        if count - checkIdx < expectedLen {
            pendingTail = combined.subdata(in: checkIdx..<count)
            return combined.subdata(in: 0..<checkIdx)
        }
        return combined
    }
}
