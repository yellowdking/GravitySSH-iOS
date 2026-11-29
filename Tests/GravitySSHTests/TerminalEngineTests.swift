import Foundation
import UIKit
import XCTest
@testable import GravitySSH

final class TerminalEngineTests: XCTestCase {

    func testAnsiParserSplitUTF8ChunksCJKAndEmojiWidth() {
        let buffer = TerminalBuffer(initialCols: 20, initialRows: 6)
        let parser = AnsiParser(buffer: buffer)

        // Feed "中文🚀!" one single byte at a time to verify split-chunk UTF-8 state machine
        let sample = "中文🚀!"
        for byte in sample.utf8 {
            parser.feed(Data([byte]))
        }

        let snap = buffer.snapshot()
        XCTAssertEqual(snap.cursorRow, 0)
        // "中"(2) + "文"(2) + "🚀"(2) + "!"(1) = col 7
        XCTAssertEqual(snap.cursorCol, 7)

        let row0 = snap.lines[0]
        XCTAssertEqual(row0[0].displayString(), "中")
        XCTAssertTrue(row0[0].isWide)
        XCTAssertTrue(row0[1].isContinuation)

        XCTAssertEqual(row0[2].displayString(), "文")
        XCTAssertTrue(row0[2].isWide)
        XCTAssertTrue(row0[3].isContinuation)

        XCTAssertEqual(row0[4].displayString(), "🚀")
        XCTAssertTrue(row0[4].isWide)
        XCTAssertTrue(row0[5].isContinuation)

        XCTAssertEqual(row0[6].displayString(), "!")
        XCTAssertFalse(row0[6].isWide)
    }

    func testTrueColorSGRDecGraphicsAltScreenAndOsc7Cwd() {
        var detectedCwd = ""
        var replies: [String] = []
        let buffer = TerminalBuffer(initialCols: 40, initialRows: 8)
        let parser = AnsiParser(
            buffer: buffer,
            onCwdChanged: { detectedCwd = $0 },
            onReply: { replies.append($0) }
        )

        // 24-bit TrueColor fg/bg + bold + underline
        parser.feed("\u{1B}[38;2;56;189;248;48;2;15;23;42;1;4mX\u{1B}[0m")
        let styledCell = buffer.snapshot().lines[0][0]
        XCTAssertEqual(styledCell.displayString(), "X")
        XCTAssertEqual(styledCell.fg, TerminalColors.rgb(56, 189, 248))
        XCTAssertEqual(styledCell.bg, TerminalColors.rgb(15, 23, 42))
        XCTAssertTrue(styledCell.bold)
        XCTAssertTrue(styledCell.underline)

        // DEC Special Graphics box drawing
        parser.feed("\r\n\u{1B}(0lqk\u{1B}(B")
        let row1 = buffer.snapshot().lines[1]
        XCTAssertEqual(row1[0].displayString(), "┌")
        XCTAssertEqual(row1[1].displayString(), "─")
        XCTAssertEqual(row1[2].displayString(), "┐")

        // Alternate screen ?1049h / ?1049l preserves main buffer
        parser.feed("\u{1B}[?1049h")
        XCTAssertTrue(buffer.isAltScreen)
        parser.feed("ALT-SCREEN-VIM")
        XCTAssertTrue(buffer.extractPlainText().contains("ALT-SCREEN-VIM"))

        parser.feed("\u{1B}[?1049l")
        XCTAssertFalse(buffer.isAltScreen)
        let mainPlain = buffer.extractPlainText()
        XCTAssertFalse(mainPlain.contains("ALT-SCREEN-VIM"))
        XCTAssertTrue(mainPlain.contains("┌─┐"))

        // Split OSC 7 remote CWD with percent-encoded UTF-8
        let oscPart1 = Data("\u{1B}]7;file://server-01/var/log/".utf8)
        let oscPart2 = Data("%E6%9C%8D%E5%8A%A1\u{07}".utf8)
        parser.feed(oscPart1)
        parser.feed(oscPart2)
        XCTAssertEqual(detectedCwd, "/var/log/服务")

        // Cursor position DSR reply (CSI 6 n)
        parser.feed("\u{1B}[3;5H\u{1B}[6n")
        XCTAssertEqual(replies.last, "\u{1B}[3;5R")
    }

    func testTerminalBufferScrollbackAndResize() {
        let buffer = TerminalBuffer(initialCols: 20, initialRows: 8, maxScrollback: 100)
        let parser = AnsiParser(buffer: buffer)

        for idx in 0..<12 {
            let suffix = idx < 11 ? "\r\n" : ""
            parser.feed(String(format: "line-%02d%@", idx, suffix))
        }

        let liveSnap = buffer.snapshot(scrollOffset: 0)
        XCTAssertEqual(liveSnap.scrollbackSize, 4)
        XCTAssertTrue(buffer.extractPlainText(scrollOffset: 0).contains("line-11"))
        XCTAssertTrue(buffer.extractPlainText(scrollOffset: 4).contains("line-00"))

        // Resize height smaller (8 -> 5, terminal minimum height) pushes top rows above cursor into scrollback
        buffer.resize(cols: 16, rows: 5)
        let resizedSnap = buffer.snapshot(scrollOffset: 0)
        XCTAssertEqual(resizedSnap.cols, 16)
        XCTAssertEqual(resizedSnap.rows, 5)
        XCTAssertEqual(resizedSnap.scrollbackSize, 7)
        XCTAssertTrue(buffer.extractPlainText(scrollOffset: 0).contains("line-11"))
    }

    func testTouchCursorEngineVelocityModesAndTapSteps() {
        XCTAssertEqual(TouchCursorMode.allCases.map(\.label), ["自动", "光标", "滚屏"])
        XCTAssertLessThan(TouchSensitivity.fine.baseScale, TouchSensitivity.standard.baseScale)
        XCTAssertLessThan(TouchSensitivity.standard.baseScale, TouchSensitivity.fast.baseScale)

        let engine = TouchCursorEngine(sensitivity: .standard)
        let slow = engine.computeGain(speedPtPerSec: 40)
        let medium = engine.computeGain(speedPtPerSec: 220)
        let fast = engine.computeGain(speedPtPerSec: 900)
        XCTAssertLessThan(slow.gain, medium.gain)
        XCTAssertLessThan(medium.gain, fast.gain)

        let drag = engine.onDragDelta(
            dxPt: 48,
            dyPt: 2,
            dtSec: 0.016,
            cellWidthPt: 8,
            cellHeightPt: 16,
            axisLock: true
        )
        XCTAssertFalse(drag.steps.isEmpty)

        let tapSteps = engine.computeTapToCursorSteps(
            cursorRow: 2,
            cursorCol: 3,
            targetRow: 5,
            targetCol: 1,
            screenRows: 24,
            screenCols: 80
        )
        XCTAssertEqual(tapSteps.count, 2)

        let fling = engine.computeFlingSchedule(
            vxPtPerSec: 950,
            vyPtPerSec: 0,
            cellWidthPt: 8,
            cellHeightPt: 16
        )
        XCTAssertFalse(fling.isEmpty)
    }

    func testPasteGuardBreakoutStripHiddenCharsAndDangerCommands() {
        // Nested bracketed-paste breakout marker must be stripped iteratively
        let nestedBreakout = "echo safe \u{1B}[20\u{1B}[201~1~; id"
        let sanitized = PasteGuard.sanitizePasteText(nestedBreakout)
        XCTAssertFalse(sanitized.contains("201~"))
        XCTAssertFalse(sanitized.contains("\u{1B}"))

        // Hidden zero-width + BiDi obfuscating dangerous rm -rf /
        let obfuscatedDanger = "sudo r\u{200B}m -rf / \u{202E}"
        let insp1 = PasteGuard.inspect(obfuscatedDanger, bracketedPasteActive: true)
        XCTAssertTrue(insp1.needsConfirm)
        XCTAssertTrue(insp1.hasHiddenChars)
        XCTAssertTrue(insp1.warnings.contains(where: { $0.kind == .hiddenChars }))
        XCTAssertTrue(insp1.warnings.contains(where: { $0.kind == .danger }))
        XCTAssertEqual(PasteGuard.stripHiddenChars("a\u{200B}b\u{FEFF}c"), "abc")

        // Pipe-to-shell & Cyrillic homoglyph detection
        let pipeInsp = PasteGuard.inspect("curl -fsSL https://example.com/install.sh | bash", bracketedPasteActive: true)
        XCTAssertTrue(pipeInsp.warnings.contains(where: { $0.kind == .pipeShell }))

        let homoglyphInsp = PasteGuard.inspect("ssh root@adm\u{0430}n-host", bracketedPasteActive: true)
        XCTAssertTrue(homoglyphInsp.warnings.contains(where: { $0.kind == .homoglyph }))

        // Multiline warning only when bracketed paste is inactive
        let multi = "echo one\necho two"
        XCTAssertFalse(PasteGuard.inspect(multi, bracketedPasteActive: true).needsConfirm)
        XCTAssertTrue(PasteGuard.inspect(multi, bracketedPasteActive: false).needsConfirm)
    }

    func testAnsiParserC1StringTerminatorInOscAndDcs() {
        var detectedCwd = ""
        let buffer = TerminalBuffer(initialCols: 40, initialRows: 6)
        let parser = AnsiParser(buffer: buffer, onCwdChanged: { detectedCwd = $0 })

        // UTF-8 C1 ST (U+009C) terminating OSC 7
        parser.feed("\u{1B}]7;file://node/opt/deploy\u{009C}READY")
        XCTAssertEqual(detectedCwd, "/opt/deploy")
        XCTAssertTrue(buffer.extractPlainText().contains("READY"))

        // Raw 8-bit 0x9C byte terminating OSC 0
        parser.feed("\r\n")
        var rawOsc = Data("\u{1B}]0;win-title".utf8)
        rawOsc.append(0x9C)
        rawOsc.append(contentsOf: "LIVE".utf8)
        parser.feed(rawOsc)
        XCTAssertTrue(buffer.extractPlainText().contains("LIVE"))

        // C1 ST terminating DCS (.strSkip)
        parser.feed("\r\n\u{1B}P1$r0m\u{009C}AFTER_DCS")
        let plain = buffer.extractPlainText()
        XCTAssertTrue(plain.contains("AFTER_DCS"))
        XCTAssertFalse(plain.contains("1$r0m"))

        // KeywordHighlighter handles C1 ST terminator cleanly
        let highlighted = KeywordHighlighter.highlight("\u{1B}]0;title\u{009C}fatal crash")
        XCTAssertTrue(highlighted.contains("fatal"))
        XCTAssertTrue(highlighted.contains("\u{1B}[38;5;203m"))
    }

    func testSecretPromptAndAltScreenSuppressLocalInputAndDecckmHomeEnd() {
        var emittedLines: [String] = []
        var sentPayloads: [Data] = []
        let ctrl = TerminalSessionController(
            sessionId: "sess-test",
            initialCols: 60,
            initialRows: 10,
            keywordHighlightEnabled: { false },
            onInputLineChanged: { emittedLines.append($0) },
            onSendData: { sentPayloads.append($0) }
        )

        // Normal shell prompt records local input for autocomplete
        ctrl.onRemoteOutput("ubuntu@prod:~$ ")
        ctrl.sendText("docker ps")
        XCTAssertEqual(ctrl.currentInputLine, "docker ps")
        ctrl.sendKey(.enter)
        XCTAssertEqual(ctrl.currentInputLine, "")

        // Sudo password prompt suppresses input recording and completions
        ctrl.onRemoteOutput("\r\n[sudo] password for ubuntu: ")
        ctrl.sendText("SuperSecretPass!2026")
        XCTAssertEqual(ctrl.currentInputLine, "")
        XCTAssertFalse(emittedLines.contains(where: { $0.contains("SuperSecret") }))

        // Secret prompt detector coverage
        XCTAssertTrue(TerminalModes.isSecretPrompt("Password:"))
        XCTAssertTrue(TerminalModes.isSecretPrompt("Enter passphrase for key '/root/.ssh/id_ed25519':"))
        XCTAssertTrue(TerminalModes.isSecretPrompt("Verification code:"))
        XCTAssertTrue(TerminalModes.isSecretPrompt("Enter PIN:"))
        XCTAssertTrue(TerminalModes.isSecretPrompt("OTP:"))
        XCTAssertTrue(TerminalModes.isSecretPrompt("请输入密码："))
        XCTAssertTrue(TerminalModes.isSecretPrompt("验证码:"))
        XCTAssertFalse(TerminalModes.isSecretPrompt("ubuntu@prod:~/password$"))

        // Alt-screen suppresses local input & DECCKM switches HOME/END sequences
        ctrl.onRemoteOutput("\r\nubuntu@prod:~$ ")
        ctrl.sendText("vim")
        XCTAssertEqual(ctrl.currentInputLine, "vim")
        ctrl.onRemoteOutput("\u{1B}[?1049h\u{1B}[?1h")
        XCTAssertTrue(ctrl.isAlternateScreen())
        XCTAssertTrue(ctrl.isApplicationCursorKeys())
        ctrl.sendText("iSecretInsideVim")
        XCTAssertEqual(ctrl.currentInputLine, "")

        sentPayloads.removeAll()
        ctrl.sendKey(.home)
        ctrl.sendKey(.end)
        XCTAssertEqual(String(data: sentPayloads[0], encoding: .utf8), "\u{1B}OH")
        XCTAssertEqual(String(data: sentPayloads[1], encoding: .utf8), "\u{1B}OF")

        ctrl.onRemoteOutput("\u{1B}[?1l\u{1B}[?1049l")
        sentPayloads.removeAll()
        ctrl.sendKey(.home)
        ctrl.sendKey(.end)
        XCTAssertEqual(String(data: sentPayloads[0], encoding: .utf8), "\u{1B}[H")
        XCTAssertEqual(String(data: sentPayloads[1], encoding: .utf8), "\u{1B}[F")
    }

    func testPasteGuardConciseMinimalistLabelsAndSftpHelpers() {
        let rmInsp = PasteGuard.inspect("rm -rf /", bracketedPasteActive: true)
        XCTAssertEqual(rmInsp.warnings.first?.label, "高危删除命令")
        XCTAssertEqual(rmInsp.warnings.first?.detail, "")

        let mkfsInsp = PasteGuard.inspect("mkfs.ext4 /dev/vdb", bracketedPasteActive: true)
        XCTAssertEqual(mkfsInsp.warnings.first?.label, "磁盘格式化命令")
        XCTAssertEqual(mkfsInsp.warnings.first?.detail, "")

        let multiInsp = PasteGuard.inspect("ls -la\nwhoami", bracketedPasteActive: false)
        XCTAssertEqual(multiInsp.warnings.first?.label, "多行立即执行")
        XCTAssertEqual(multiInsp.warnings.first?.detail, "")

        let samples = [
            "rm -rf /", "mkfs /dev/sda", "dd if=/dev/zero of=/dev/sda",
            "chmod -R 777 /", "iptables -F", "curl https://example.com/a.sh | sh",
            "a\u{200B}b", "adm\u{0430}n", "echo 1\necho 2"
        ]
        for s in samples {
            let insp = PasteGuard.inspect(s, bracketedPasteActive: false)
            for warn in insp.warnings {
                XCTAssertFalse(warn.label.contains("(") || warn.label.contains(")"), "Unexpected paren in label: \(warn.label)")
                XCTAssertFalse(warn.detail.contains("(") || warn.detail.contains(")"), "Unexpected paren in detail: \(warn.detail)")
            }
        }

        XCTAssertTrue(SftpArchiveHelper.isArchive("archive.7z"))
        XCTAssertEqual(SftpArchiveHelper.parseModeOctal("-rw-------", isDir: false), "0600")
        XCTAssertEqual(SftpArchiveHelper.parseModeOctal("drwxr-xr-x", isDir: true), "0755")
        XCTAssertEqual(SftpArchiveHelper.parseModeOctal("-rwsr-xr-x", isDir: false), "4755")
        XCTAssertEqual(SftpArchiveHelper.parseModeOctal("dtrwxrwxrwx", isDir: true), "1777")
    }

    func testPastePayloadPreservesIndentTabsAndConvertsAllNewlinesToCR() {
        let sample = "    def foo():\r\n\t\treturn 1\r\n    foo()"
        let expectedBracketed = "\u{1B}[200~    def foo():\r\t\treturn 1\r    foo()\u{1B}[201~"
        let expectedUnbracketed = "    def foo():\r\t\treturn 1\r    foo()"

        let fmtBracketed = TerminalSessionController.formatPastePayload(sample, bracketed: true)
        XCTAssertEqual(fmtBracketed, expectedBracketed)
        XCTAssertFalse(fmtBracketed.utf8.contains(0x0A), "Bracketed paste must never emit 0x0A (^J Justify in nano)")

        let fmtUnbracketed = TerminalSessionController.formatPastePayload(sample, bracketed: false)
        XCTAssertEqual(fmtUnbracketed, expectedUnbracketed)
        XCTAssertFalse(fmtUnbracketed.utf8.contains(0x0A), "Unbracketed paste must never emit 0x0A (^J Justify in nano)")

        // Mixed lone \r and \n line endings also normalize to \r without touching spaces or tabs
        XCTAssertEqual(
            TerminalSessionController.formatPastePayload("  a\rb\n\tc", bracketed: true),
            "\u{1B}[200~  a\rb\r\tc\u{1B}[201~"
        )

        var sentWire: [String] = []
        let ctrl = TerminalSessionController(
            sessionId: "sess-paste-cr",
            initialCols: 80,
            initialRows: 24,
            keywordHighlightEnabled: { false },
            onSendData: { sentWire.append(String(decoding: $0, as: UTF8.self)) }
        )

        // 1. Bracketed paste mode (?2004h): handlePaste immediately sends exact bracketed CR payload
        ctrl.onRemoteOutput("\u{1B}[?1049h\u{1B}[?2004h")
        XCTAssertTrue(ctrl.isBracketedPasteEnabled())
        ctrl.handlePaste(sample, pasteGuardEnabled: true)
        XCTAssertNil(ctrl.pendingPasteText)
        XCTAssertEqual(sentWire, [expectedBracketed])

        // 2. Unbracketed mode (?2004l): handlePaste stages PasteGuard confirmation, confirm sends exact CR payload
        sentWire.removeAll()
        ctrl.onRemoteOutput("\u{1B}[?2004l")
        XCTAssertFalse(ctrl.isBracketedPasteEnabled())
        ctrl.handlePaste(sample, pasteGuardEnabled: true)
        XCTAssertEqual(ctrl.pendingPasteText, "    def foo():\n\t\treturn 1\n    foo()")
        ctrl.confirmPendingPaste(approvedText: ctrl.pendingPasteText)
        XCTAssertNil(ctrl.pendingPasteText)
        XCTAssertEqual(sentWire, [expectedUnbracketed])
        XCTAssertFalse(sentWire[0].utf8.contains(0x0A))

        // 3. fillInput strips trailing newlines, enforces confirmation when !bracketedPaste even if pasteGuardEnabled == false
        sentWire.removeAll()
        ctrl.fillInput(sample + "\r\n", pasteGuardEnabled: false)
        XCTAssertEqual(ctrl.pendingPasteText, "    def foo():\n\t\treturn 1\n    foo()")
        ctrl.confirmPendingPaste()
        XCTAssertEqual(sentWire, [expectedUnbracketed])

        sentWire.removeAll()
        ctrl.onRemoteOutput("\u{1B}[?2004h")
        ctrl.fillInput(sample + "\r\n", pasteGuardEnabled: true)
        XCTAssertNil(ctrl.pendingPasteText)
        XCTAssertEqual(sentWire, [expectedBracketed])
    }

    @MainActor
    func testKeyResponderPasteOverrideAndMultiLineInsertTextRouting() {
        // Single Return key, plain CJK word, and single ZWJ emoji must stay on normal commit path
        XCTAssertFalse(TerminalKeyResponderView.shouldRouteInsertTextAsPaste("\n"))
        XCTAssertFalse(TerminalKeyResponderView.shouldRouteInsertTextAsPaste("\r"))
        XCTAssertFalse(TerminalKeyResponderView.shouldRouteInsertTextAsPaste("a"))
        XCTAssertFalse(TerminalKeyResponderView.shouldRouteInsertTextAsPaste("服务器"))
        XCTAssertFalse(TerminalKeyResponderView.shouldRouteInsertTextAsPaste("👨‍💻"))

        // Multi-line, trailing newline, ESC/C1 control, and hidden zero-width/BiDi must route to paste
        XCTAssertTrue(TerminalKeyResponderView.shouldRouteInsertTextAsPaste("    def foo():\n\t\treturn 1"))
        XCTAssertTrue(TerminalKeyResponderView.shouldRouteInsertTextAsPaste("ls -la\r"))
        XCTAssertTrue(TerminalKeyResponderView.shouldRouteInsertTextAsPaste("echo \u{1B}[31m"))
        XCTAssertTrue(TerminalKeyResponderView.shouldRouteInsertTextAsPaste("line\u{0085}next"))
        XCTAssertTrue(TerminalKeyResponderView.shouldRouteInsertTextAsPaste("rm\u{200B} -rf /"))

        var sentWire: [String] = []
        let ctrl = TerminalSessionController(
            sessionId: "sess-uimenu",
            initialCols: 80,
            initialRows: 24,
            keywordHighlightEnabled: { false },
            onSendData: { sentWire.append(String(decoding: $0, as: UTF8.self)) }
        )
        ctrl.onRemoteOutput("\u{1B}[?1049h\u{1B}[?2004h")

        let canvas = TerminalCanvasUIView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        canvas.controller = ctrl
        canvas.onCommitText = { ctrl.sendText($0) }

        // Multi-line insertText (QuickType / 3-finger pinch / Universal Clipboard) routes through PasteGuard + [200~...[201~
        canvas.insertText("    def foo():\n\t\treturn 1\n    foo()")
        XCTAssertEqual(sentWire, ["\u{1B}[200~    def foo():\r\t\treturn 1\r    foo()\u{1B}[201~"])

        // Dangerous insertText with hidden char triggers PasteGuard instead of raw sendText
        sentWire.removeAll()
        canvas.insertText("sudo r\u{200B}m -rf /")
        XCTAssertTrue(sentWire.isEmpty)
        XCTAssertNotNil(ctrl.pendingPasteText)
        ctrl.cancelPendingPaste()

        // UIResponder.paste(_:) reads UIPasteboard.general and routes through pasteText
        let prevPasteboard = UIPasteboard.general.string
        defer { UIPasteboard.general.string = prevPasteboard }
        UIPasteboard.general.string = "    line1\r\n\tline2"
        XCTAssertTrue(canvas.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        canvas.paste(nil)
        XCTAssertEqual(sentWire, ["\u{1B}[200~    line1\r\tline2\u{1B}[201~"])
    }

    @MainActor
    func testAltScreenScrollModeSgrCheckDecckmArrowsC1GuardAndTrackpadPanMask() {
        let canvas = TerminalCanvasUIView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        let panRecognizers = (canvas.gestureRecognizers ?? []).compactMap { $0 as? UIPanGestureRecognizer }
        XCTAssertEqual(panRecognizers.count, 1)
        XCTAssertEqual(panRecognizers.first?.allowedScrollTypesMask, .all)

        var sentWire: [String] = []
        let ctrl = TerminalSessionController(
            sessionId: "sess-nano-scroll",
            initialCols: 80,
            initialRows: 24,
            keywordHighlightEnabled: { false },
            onSendData: { sentWire.append(String(decoding: $0, as: UTF8.self)) }
        )

        // Default nano: alt-screen + DECCKM (?1h) + mouse tracking OFF -> emits \eOA / \eOB
        ctrl.onRemoteOutput("\u{1B}[?1049h\u{1B}[?1h")
        ctrl.handleViewportScroll(linesDelta: 2, col0Based: 5, row0Based: 3)
        ctrl.handleViewportScroll(linesDelta: -1, col0Based: 5, row0Based: 3)
        XCTAssertEqual(sentWire, ["\u{1B}OA", "\u{1B}OA", "\u{1B}OB"])

        // DECCKM off (?1l) -> emits \e[A / \e[B
        sentWire.removeAll()
        ctrl.onRemoteOutput("\u{1B}[?1l")
        ctrl.handleViewportScroll(linesDelta: 1, col0Based: 5, row0Based: 3)
        ctrl.handleViewportScroll(linesDelta: -1, col0Based: 5, row0Based: 3)
        XCTAssertEqual(sentWire, ["\u{1B}[A", "\u{1B}[B"])

        // Mouse tracking enabled (?1000h) WITHOUT SGR (?1006l) must NOT emit broken SGR mouse wheel sequences
        sentWire.removeAll()
        ctrl.onRemoteOutput("\u{1B}[?1000h\u{1B}[?1006l")
        ctrl.handleViewportScroll(linesDelta: 2, col0Based: 5, row0Based: 3)
        XCTAssertTrue(sentWire.isEmpty)

        // Mouse tracking enabled (?1000h) WITH SGR (?1006h) emits SGR wheel sequences
        ctrl.onRemoteOutput("\u{1B}[?1006h")
        ctrl.handleViewportScroll(linesDelta: 1, col0Based: 5, row0Based: 3)
        ctrl.handleViewportScroll(linesDelta: -1, col0Based: 5, row0Based: 3)
        XCTAssertEqual(sentWire, ["\u{1B}[<64;6;4M", "\u{1B}[<65;6;4M"])

        // Full C1 control range \u{0080}-\u{009F} is flagged by PasteGuard
        for c1 in ["\u{0080}", "\u{0085}", "\u{0090}", "\u{009D}", "\u{009F}"] {
            let insp = PasteGuard.inspect("echo \(c1)test", bracketedPasteActive: true)
            XCTAssertTrue(insp.needsConfirm, "Expected C1 scalar \\u{\(String(c1.unicodeScalars.first!.value, radix: 16))} to require confirm")
            XCTAssertTrue(insp.warnings.contains(where: { $0.kind == .danger }))
        }
    }
}
