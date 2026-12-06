import Combine
import Foundation

enum TerminalSpecialKey: String, CaseIterable, Sendable {
    case esc, tab, enter, backspace, up, down, left, right, home, end, pageUp, pageDown, delete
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
    @Published private(set) var bracketedPaste: Bool = false
    @Published private(set) var alternateScreen: Bool = false
    @Published private(set) var nanoDetected: Bool = false
    @Published var searchQuery: String = ""
    @Published private(set) var searchMatches: [TerminalSearchMatch] = []
    @Published var activeSearchMatchIndex: Int = 0
    @Published var selection: TextSelection? = nil
    @Published var pendingPasteText: String? = nil
    @Published var pendingPasteInspection: PasteInspection? = nil
    @Published var velocityBadge: VelocitySample? = nil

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

    private var lastFrameEmitNs: UInt64 = 0
    private var frameFlushScheduled: Bool = false
    private let coalesceQueue = DispatchQueue(label: "com.yellowdking.gravityssh.term.coalesce", qos: .userInteractive)
    private var badgeClearWorkItem: DispatchWorkItem?

    init(
        sessionId: String, initialCols: Int = 80, initialRows: Int = 24,
        keywordHighlightEnabled: @escaping () -> Bool = { true },
        onCwdDetected: @escaping (String) -> Void = { _ in },
        onInputLineChanged: @escaping (String) -> Void = { _ in },
        onSendData: @escaping (Data) -> Void = { _ in }
    ) {
        self._sessionId = sessionId
        let buf = TerminalBuffer(initialCols: initialCols, initialRows: initialRows)
        self.buffer = buf; self.touchEngine = TouchCursorEngine()
        self.snapshot = buf.snapshot(scrollOffset: 0)
        self.keywordHighlightEnabled = keywordHighlightEnabled
        self.onCwdDetected = onCwdDetected
        self.onInputLineChanged = onInputLineChanged
        self.sendDataHandler = onSendData
        self.parser = AnsiParser(
            buffer: buf,
            onCwdChanged: { [weak self] path in self?.stagedCwds.append(path) },
            onReply: { [weak self] reply in if let d = reply.data(using: .utf8), !d.isEmpty { self?.stagedReplies.append(d) } }
        )
    }

    deinit { badgeClearWorkItem?.cancel() }
    private func invokeSendData(_ data: Data) { ioLock.lock(); let fn = sendDataHandler; ioLock.unlock(); fn(data) }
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
        newSessionId: String, onSendData: @escaping (Data) -> Void,
        onCwdDetected: @escaping (String) -> Void, onInputLineChanged: @escaping (String) -> Void = { _ in }
    ) {
        ioLock.lock()
        self._sessionId = newSessionId; self.sendDataHandler = onSendData
        self.onCwdDetected = onCwdDetected; self.onInputLineChanged = onInputLineChanged
        ioLock.unlock()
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
        scheduleSnapshotPublish(immediate: false)
    }

    func onRemoteOutput(_ rawText: String) {
        guard !rawText.isEmpty else { return }
        let highlightOn = keywordHighlightEnabled()
        ioLock.lock()
        feedDecodedUnlocked(rawText, rawBytesFallback: Data(rawText.utf8), highlightOn: highlightOn)
        unlockAndDispatchParserCallbacks()
        scheduleSnapshotPublish(immediate: false)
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
        DispatchQueue.main.async { [weak self] in
            self?.currentInputLine = ""
            self?.selection = nil
        }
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
        case .up: seq = TerminalModes.arrowSequence(dir: .up, applicationCursorKeys: app)
        case .down: seq = TerminalModes.arrowSequence(dir: .down, applicationCursorKeys: app)
        case .left: seq = TerminalModes.arrowSequence(dir: .left, applicationCursorKeys: app)
        case .right: seq = TerminalModes.arrowSequence(dir: .right, applicationCursorKeys: app)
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

    func applyCompletion(_ item: CompletionItem) {
        let curScalars = Array(currentInputLine.unicodeScalars)
        let targetScalars = Array(item.insertText.unicodeScalars)
        var common = 0
        let limit = min(curScalars.count, targetScalars.count)
        while common < limit && curScalars[common] == targetScalars[common] { common += 1 }
        let backspaces = curScalars.count - common
        let suffix = String(String.UnicodeScalarView(targetScalars.dropFirst(common)))
        let wire = String(repeating: "\u{7F}", count: max(0, backspaces)) + suffix
        if !wire.isEmpty { sendRawString(wire) }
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

    func scrollToBottom() {
        if scrollOffset != 0 { scrollOffset = 0; scheduleSnapshotPublish(immediate: true) }
    }

    func updateVelocityBadge(_ sample: VelocitySample) {
        velocityBadge = sample
        badgeClearWorkItem?.cancel()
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

    func nextSearchMatch() {
        if !searchMatches.isEmpty { activeSearchMatchIndex = (activeSearchMatchIndex + 1) % searchMatches.count }
    }

    func previousSearchMatch() {
        if !searchMatches.isEmpty { activeSearchMatchIndex = (activeSearchMatchIndex - 1 + searchMatches.count) % searchMatches.count }
    }

    func resize(cols: Int, rows: Int) {
        buffer.resize(cols: cols, rows: rows)
        scheduleSnapshotPublish(immediate: true)
    }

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

    private func recordLocalInput(_ rawData: String) {
        let suppress = buffer.isAltScreen || TerminalModes.isSecretPrompt(buffer.currentPromptContext())
        let applyBlock = { [weak self] in
            guard let self else { return }
            if suppress {
                if !self.currentInputLine.isEmpty { self.currentInputLine = "" }
                self.invokeInputLineChanged("")
                return
            }
            let next = Self.applyInputToLine(current: self.currentInputLine, rawData: rawData)
            if next != self.currentInputLine {
                self.currentInputLine = next
                self.invokeInputLineChanged(next)
            }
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

    private func publishSnapshotNow() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let snap = self.buffer.snapshot(scrollOffset: self.scrollOffset)
            self.snapshot = snap
            self.bracketedPaste = snap.bracketedPaste
            self.alternateScreen = snap.altScreen
            self.nanoDetected = snap.altScreen ? self.buffer.isNanoScreenHint() : false
            if (snap.altScreen || TerminalModes.isSecretPrompt(self.buffer.currentPromptContext())), !self.currentInputLine.isEmpty {
                self.currentInputLine = ""
                self.invokeInputLineChanged("")
            }
            self.frameVersion &+= 1
            if !self.searchQuery.isEmpty {
                self.searchMatches = TerminalSelectionHelper.findMatches(in: snap, query: self.searchQuery)
            }
        }
    }

    private static func ctrlByte(for ch: Character) -> UInt8? {
        guard let ascii = ch.asciiValue else { return nil }
        switch ascii {
        case 0x61...0x7A: return ascii - 0x60
        case 0x41...0x5A: return ascii - 0x40
        case 0x40, 0x20: return 0x00
        case 0x5B, 0x5C, 0x5D, 0x5E, 0x5F: return ascii - 0x40
        case 0x2F: return 0x1F
        case 0x3F: return 0x7F
        default: return nil
        }
    }

    private static func applyInputToLine(current: String, rawData: String) -> String {
        var acc = current
        if rawData.hasPrefix("\u{1B}[200~") && rawData.hasSuffix("\u{1B}[201~") && rawData.count >= 12 {
            let inner = String(rawData.dropFirst(6).dropLast(6))
            return (inner.contains("\n") || inner.contains("\r")) ? "" : (acc + inner)
        }
        for scalar in rawData.unicodeScalars {
            let v = scalar.value
            if v == 0x1B || v == 0x9B { return "" }
            switch v {
            case 0x0A, 0x0D, 0x03, 0x04, 0x15, 0x09: acc = ""
            case 0x7F, 0x08: if !acc.isEmpty { acc.removeLast() }
            case 0x17:
                while acc.last?.isWhitespace == true { acc.removeLast() }
                while let last = acc.last, !last.isWhitespace { acc.removeLast() }
            default:
                if v >= 0x20 { acc.unicodeScalars.append(scalar) } else { return "" }
            }
        }
        return acc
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
