import CoreText
import SwiftUI
import UIKit

struct CoreTextFontSet {
    let fontSize: CGFloat
    let regularFont: CTFont
    let boldFont: CTFont
    let cjkRegularFont: CTFont
    let cjkBoldFont: CTFont
    let regularASCIIGlyphs: [CGGlyph]
    let boldASCIIGlyphs: [CGGlyph]
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let ascent: CGFloat

    init(size: CGFloat) {
        let clamped = min(22, max(10, size))
        self.fontSize = clamped
        let reg = CTFontCreateWithName("Menlo-Regular" as CFString, clamped, nil)
        let bld = CTFontCreateWithName("Menlo-Bold" as CFString, clamped, nil)
        self.regularFont = reg
        self.boldFont = bld
        self.cjkRegularFont = CTFontCreateWithName("PingFangSC-Regular" as CFString, clamped, nil)
        self.cjkBoldFont = CTFontCreateWithName("PingFangSC-Semibold" as CFString, clamped, nil)

        let asciiChars: [UniChar] = (0x20...0x7E).map { UniChar($0) }
        let asciiCount = asciiChars.count
        var regGlyphs = [CGGlyph](repeating: 0, count: asciiCount)
        var bldGlyphs = [CGGlyph](repeating: 0, count: asciiCount)
        _ = CTFontGetGlyphsForCharacters(reg, asciiChars, &regGlyphs, asciiCount)
        _ = CTFontGetGlyphsForCharacters(bld, asciiChars, &bldGlyphs, asciiCount)
        self.regularASCIIGlyphs = regGlyphs
        self.boldASCIIGlyphs = bldGlyphs

        var glyph = regGlyphs[0x4D - 0x20]
        var advance = CGSize.zero
        let adv = CTFontGetAdvancesForGlyphs(reg, .horizontal, &glyph, &advance, 1)
        self.cellWidth = max(6, CGFloat(adv > 0 ? adv : Double(clamped * 0.6)))
        let asc = CTFontGetAscent(reg)
        self.ascent = asc
        self.cellHeight = max(12, ceil(asc + CTFontGetDescent(reg) + CTFontGetLeading(reg) + 2.0))
    }
}

final class TerminalTextPosition: UITextPosition {
    let offset: Int
    init(_ offset: Int) { self.offset = max(0, offset) }
}

final class TerminalTextRange: UITextRange {
    let startPos: TerminalTextPosition
    let endPos: TerminalTextPosition

    init(start: Int, end: Int) {
        let s = max(0, min(start, end))
        let e = max(s, max(start, end))
        self.startPos = TerminalTextPosition(s)
        self.endPos = TerminalTextPosition(e)
    }

    override var start: UITextPosition { startPos }
    override var end: UITextPosition { endPos }
    override var isEmpty: Bool { startPos.offset == endPos.offset }
}

class TerminalKeyResponderView: UIView, UITextInput {
    var onCommitText: ((String) -> Void)?
    var onPasteText: ((String) -> Void)?
    var onSendRawSequence: ((String) -> Void)?
    var onSendSpecialKey: ((TerminalSpecialKey) -> Void)?
    var onHardwareArrow: ((CursorDir, Bool, Bool) -> Void)?
    var onCopyShortcut: (() -> Void)?
    var onPasteShortcut: (() -> Void)?
    var onSearchShortcut: (() -> Void)?
    var onResponderStateChanged: ((Bool) -> Void)?
    var onMarkedTextChanged: (() -> Void)?
    var onMarkedText: ((String, NSRange) -> Void)?
    var onInterceptTab: (() -> Bool)?

    private(set) var markedBuffer: String = ""
    private var markedSelectedNSRange = NSRange(location: 0, length: 0)
    var cursorScreenRect = CGRect(x: 8, y: 8, width: 8, height: 18)

    weak var inputDelegate: UITextInputDelegate?
    lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    var markedTextStyle: [NSAttributedString.Key: Any]?

    var autocapitalizationType: UITextAutocapitalizationType = .none
    var autocorrectionType: UITextAutocorrectionType = .no
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .default
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var returnKeyType: UIReturnKeyType = .default

    func setPreferASCIIKeyboard(_ preferASCII: Bool) {
        let target: UIKeyboardType = preferASCII ? .asciiCapable : .default
        guard keyboardType != target else { return }
        keyboardType = target
        if isFirstResponder { reloadInputViews() }
    }

    private lazy var cachedKeyCommands: [UIKeyCommand] = buildHardwareKeyCommands()

    override var canBecomeFirstResponder: Bool { true }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onResponderStateChanged?(true) }
        return ok
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onResponderStateChanged?(false) }
        return ok
    }

    // MARK: - UIKeyInput & UIResponder Paste

    var hasText: Bool { true }

    static func shouldRouteInsertTextAsPaste(_ text: String) -> Bool {
        PasteGuard.shouldRouteInsertTextAsPaste(text)
    }

    private func clearMarkedTextIfNeeded() {
        if !markedBuffer.isEmpty {
            markedBuffer = ""
            markedSelectedNSRange = NSRange(location: 0, length: 0)
            onMarkedText?("", markedSelectedNSRange)
            onMarkedTextChanged?()
        }
    }

    func cancelMarkedTextWithoutCommit() {
        guard !markedBuffer.isEmpty else {
            onMarkedText?("", NSRange(location: 0, length: 0))
            return
        }
        inputDelegate?.selectionWillChange(self)
        inputDelegate?.textWillChange(self)
        markedBuffer = ""
        markedSelectedNSRange = NSRange(location: 0, length: 0)
        onMarkedText?("", markedSelectedNSRange)
        onMarkedTextChanged?()
        inputDelegate?.textDidChange(self)
        inputDelegate?.selectionDidChange(self)
        if isFirstResponder {
            reloadInputViews()
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.paste(_:)) {
            return UIPasteboard.general.hasStrings || (UIPasteboard.general.string?.isEmpty == false)
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        clearMarkedTextIfNeeded()
        if let raw = UIPasteboard.general.string, !raw.isEmpty, let onPasteText {
            onPasteText(raw)
        } else {
            onPasteShortcut?()
        }
    }

    func insertText(_ text: String) {
        guard !text.isEmpty else { return }
        clearMarkedTextIfNeeded()
        if Self.shouldRouteInsertTextAsPaste(text), let onPasteText {
            onPasteText(text)
            return
        }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\r")
            .replacingOccurrences(of: "\n", with: "\r")
        onCommitText?(normalized)
    }

    func deleteBackward() {
        if !markedBuffer.isEmpty {
            inputDelegate?.textWillChange(self)
            markedBuffer.removeLast()
            markedSelectedNSRange = NSRange(location: markedBuffer.utf16.count, length: 0)
            inputDelegate?.textDidChange(self)
            onMarkedText?(markedBuffer, markedSelectedNSRange)
            onMarkedTextChanged?()
            return
        }
        if let onSendSpecialKey { onSendSpecialKey(.backspace) }
        else { onSendRawSequence?("\u{7F}") }
    }

    // MARK: - UITextInput (Chinese / CJK Marked Text)

    private var virtualDocumentText: String {
        markedBuffer.isEmpty ? " " : markedBuffer
    }

    var beginningOfDocument: UITextPosition { TerminalTextPosition(0) }
    var endOfDocument: UITextPosition { TerminalTextPosition(virtualDocumentText.utf16.count) }

    var selectedTextRange: UITextRange? {
        get {
            if !markedBuffer.isEmpty {
                let s = markedSelectedNSRange.location
                return TerminalTextRange(start: s, end: s + markedSelectedNSRange.length)
            }
            let len = virtualDocumentText.utf16.count
            return TerminalTextRange(start: len, end: len)
        }
        set {}
    }

    var markedTextRange: UITextRange? {
        markedBuffer.isEmpty ? nil : TerminalTextRange(start: 0, end: markedBuffer.utf16.count)
    }

    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        markedBuffer = markedText ?? ""
        markedSelectedNSRange = selectedRange
        onMarkedText?(markedBuffer, markedSelectedNSRange)
        onMarkedTextChanged?()
    }

    func unmarkText() {
        guard !markedBuffer.isEmpty else { return }
        let committed = markedBuffer
        markedBuffer = ""
        markedSelectedNSRange = NSRange(location: 0, length: 0)
        onMarkedText?("", markedSelectedNSRange)
        onMarkedTextChanged?()
        onCommitText?(committed)
    }

    func text(in range: UITextRange) -> String? {
        guard let r = range as? TerminalTextRange else { return nil }
        let ns = virtualDocumentText as NSString
        let s = min(r.startPos.offset, ns.length)
        let e = min(max(s, r.endPos.offset), ns.length)
        return ns.substring(with: NSRange(location: s, length: e - s))
    }

    func replace(_ range: UITextRange, withText text: String) {
        if !markedBuffer.isEmpty {
            markedBuffer = ""
            markedSelectedNSRange = NSRange(location: 0, length: 0)
            onMarkedText?("", markedSelectedNSRange)
            onMarkedTextChanged?()
        }
        if !text.isEmpty { insertText(text) }
    }

    func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
        guard let f = fromPosition as? TerminalTextPosition,
              let t = toPosition as? TerminalTextPosition else { return nil }
        return TerminalTextRange(start: f.offset, end: t.offset)
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        guard let p = position as? TerminalTextPosition else { return nil }
        let target = p.offset + offset
        guard target >= 0 && target <= virtualDocumentText.utf16.count else { return nil }
        return TerminalTextPosition(target)
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        let delta = (direction == .left || direction == .up) ? -offset : offset
        return self.position(from: position, offset: delta)
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        guard let a = position as? TerminalTextPosition,
              let b = other as? TerminalTextPosition else { return .orderedSame }
        return a.offset < b.offset ? .orderedAscending : (a.offset > b.offset ? .orderedDescending : .orderedSame)
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        guard let a = from as? TerminalTextPosition,
              let b = toPosition as? TerminalTextPosition else { return 0 }
        return b.offset - a.offset
    }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        guard let r = range as? TerminalTextRange else { return nil }
        return (direction == .left || direction == .up) ? r.startPos : r.endPos
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        guard let p = position as? TerminalTextPosition else { return nil }
        return TerminalTextRange(start: p.offset, end: p.offset)
    }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection { .leftToRight }
    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}
    func firstRect(for range: UITextRange) -> CGRect { cursorScreenRect }
    func caretRect(for position: UITextPosition) -> CGRect { cursorScreenRect }
    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }
    func closestPosition(to point: CGPoint) -> UITextPosition? { endOfDocument }
    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { range.end }
    func characterRange(at point: CGPoint) -> UITextRange? { nil }

    // MARK: - iPad / Hardware Keyboard UIKeyCommand

    override var keyCommands: [UIKeyCommand]? { cachedKeyCommands }

    private func buildHardwareKeyCommands() -> [UIKeyCommand] {
        var cmds: [UIKeyCommand] = []
        func addCmd(_ input: String, _ flags: UIKeyModifierFlags, _ action: Selector) {
            let cmd = UIKeyCommand(input: input, modifierFlags: flags, action: action)
            cmd.wantsPriorityOverSystemBehavior = true
            cmds.append(cmd)
        }

        addCmd(UIKeyCommand.inputEscape, [], #selector(handleEscKey))
        addCmd("\t", [], #selector(handleTabKey))
        addCmd("\t", [.shift], #selector(handleBackTabKey))

        let arrows = [
            UIKeyCommand.inputUpArrow,
            UIKeyCommand.inputDownArrow,
            UIKeyCommand.inputLeftArrow,
            UIKeyCommand.inputRightArrow
        ]
        let modSets: [UIKeyModifierFlags] = [[], [.control], [.alternate], [.control, .alternate]]
        for input in arrows {
            for mods in modSets { addCmd(input, mods, #selector(handleArrowKey(_:))) }
        }

        addCmd(UIKeyCommand.inputHome, [], #selector(handleHomeKey))
        addCmd(UIKeyCommand.inputEnd, [], #selector(handleEndKey))
        addCmd(UIKeyCommand.inputPageUp, [], #selector(handlePageUpKey))
        addCmd(UIKeyCommand.inputPageDown, [], #selector(handlePageDownKey))

        for scalar in UInt8(ascii: "a")...UInt8(ascii: "z") {
            addCmd(String(UnicodeScalar(scalar)), [.control], #selector(handleCtrlKey(_:)))
        }
        for punct in ["[", "\\", "]", "-", "/", " "] {
            addCmd(punct, [.control], #selector(handleCtrlKey(_:)))
        }

        addCmd("c", [.command], #selector(handleCmdCopy))
        addCmd("v", [.command], #selector(handleCmdPaste))
        addCmd("f", [.command], #selector(handleCmdFind))
        addCmd("k", [.command], #selector(handleCmdClear))
        return cmds
    }

    @objc private func handleEscKey() { onSendSpecialKey?(.esc) }
    @objc private func handleTabKey() {
        if onInterceptTab?() == true { return }
        onSendSpecialKey?(.tab)
    }
    @objc private func handleBackTabKey() { onSendRawSequence?("\u{1B}[Z") }
    @objc private func handleHomeKey() { onSendSpecialKey?(.home) }
    @objc private func handleEndKey() { onSendSpecialKey?(.end) }
    @objc private func handlePageUpKey() { onSendSpecialKey?(.pageUp) }
    @objc private func handlePageDownKey() { onSendSpecialKey?(.pageDown) }
    @objc private func handleCmdCopy() { onCopyShortcut?() }
    @objc private func handleCmdPaste() { onPasteShortcut?() }
    @objc private func handleCmdFind() { onSearchShortcut?() }
    @objc private func handleCmdClear() { onSendRawSequence?("\u{0C}") }

    @objc private func handleArrowKey(_ sender: UIKeyCommand) {
        guard let input = sender.input else { return }
        let dir: CursorDir
        switch input {
        case UIKeyCommand.inputUpArrow: dir = .up
        case UIKeyCommand.inputDownArrow: dir = .down
        case UIKeyCommand.inputLeftArrow: dir = .left
        case UIKeyCommand.inputRightArrow: dir = .right
        default: return
        }
        onHardwareArrow?(dir, sender.modifierFlags.contains(.control), sender.modifierFlags.contains(.alternate))
    }

    @objc private func handleCtrlKey(_ sender: UIKeyCommand) {
        guard let input = sender.input?.first else { return }
        let upper = String(input).uppercased().first ?? input
        if let ascii = upper.asciiValue, ascii >= 65 && ascii <= 90 {
            onSendRawSequence?(String(UnicodeScalar(ascii - 64)))
            return
        }
        switch input {
        case "[": onSendRawSequence?("\u{1B}")
        case "\\": onSendRawSequence?("\u{1C}")
        case "]": onSendRawSequence?("\u{1D}")
        case "-", "/", "_": onSendRawSequence?("\u{1F}")
        case " ": onSendRawSequence?("\u{00}")
        default: break
        }
    }
}

struct TerminalRenderRepresentable: UIViewRepresentable {
    @ObservedObject var controller: TerminalSessionController
    let fontSize: CGFloat
    let autoSwitchEnglishIme: Bool
    let pasteGuardEnabled: Bool
    let touchMode: TouchCursorMode
    let touchSensitivity: TouchSensitivity
    let touchInertiaEnabled: Bool
    @Binding var keyboardFocused: Bool
    let onResize: (Int, Int) -> Void
    let onFontSizeChanged: (CGFloat) -> Void
    let onFontSizeCommitted: (Int) -> Void
    let onCanvasMetrics: (CGFloat, CGFloat, CGSize) -> Void
    let onCopySelection: () -> Void
    let onRequestPaste: () -> Void
    let onToggleSearch: () -> Void
    var onAcceptTopCompletion: (() -> Bool)? = nil

    func makeUIView(context: Context) -> TerminalCanvasUIView {
        let view = TerminalCanvasUIView(frame: .zero)
        view.setPreferASCIIKeyboard(autoSwitchEnglishIme)
        wireCallbacks(view)
        view.controller = controller
        view.setFontSize(fontSize)
        return view
    }

    func updateUIView(_ uiView: TerminalCanvasUIView, context: Context) {
        wireCallbacks(uiView)
        if uiView.controller !== controller { uiView.controller = controller }
        uiView.setPreferASCIIKeyboard(autoSwitchEnglishIme)
        uiView.touchMode = touchMode
        uiView.touchSensitivity = touchSensitivity
        uiView.touchInertiaEnabled = touchInertiaEnabled
        uiView.setFontSize(fontSize)

        if keyboardFocused && !uiView.isFirstResponder {
            DispatchQueue.main.async { _ = uiView.becomeFirstResponder() }
        } else if !keyboardFocused && uiView.isFirstResponder {
            DispatchQueue.main.async { _ = uiView.resignFirstResponder() }
        }
    }

    private func wireCallbacks(_ view: TerminalCanvasUIView) {
        let ctrl = controller
        let guardPaste = pasteGuardEnabled
        view.onCommitText = { text in ctrl.selection = nil; ctrl.sendText(text) }
        view.onPasteText = { raw in ctrl.selection = nil; ctrl.scrollToBottom(); ctrl.pasteText(raw, pasteGuardEnabled: guardPaste) }
        view.onSendRawSequence = { seq in ctrl.selection = nil; ctrl.sendRawString(seq) }
        view.onSendSpecialKey = { key in ctrl.selection = nil; ctrl.sendKey(key) }
        view.onHardwareArrow = { dir, hwCtrl, hwAlt in
            ctrl.selection = nil
            ctrl.scrollToBottom()
            if hwCtrl || hwAlt || ctrl.ctrlActive || ctrl.altActive {
                let useC = hwCtrl || ctrl.ctrlActive; let useA = hwAlt || ctrl.altActive
                if ctrl.ctrlActive { ctrl.toggleCtrl() }
                if ctrl.altActive { ctrl.toggleAlt() }
                let mod = 1 + (useA ? 2 : 0) + (useC ? 4 : 0)
                let code: String
                switch dir {
                case .up: code = "A"
                case .down: code = "B"
                case .right: code = "C"
                case .left: code = "D"
                }
                ctrl.sendRawString("\u{1B}[1;\(mod)\(code)")
            } else {
                _ = ctrl.sendArrow(dir, repeat: 1)
            }
        }
        view.onCopyShortcut = onCopySelection
        view.onPasteShortcut = onRequestPaste
        view.onSearchShortcut = onToggleSearch
        view.onInterceptTab = onAcceptTopCompletion
        view.onGridResize = onResize
        view.onFontSizeChanged = onFontSizeChanged
        view.onFontSizeCommitted = onFontSizeCommitted
        view.onCanvasMetricsChanged = onCanvasMetrics
        view.onResponderStateChanged = { active in
            if keyboardFocused != active { DispatchQueue.main.async { keyboardFocused = active } }
        }
    }
}
