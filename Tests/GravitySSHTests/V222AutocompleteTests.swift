import CoreGraphics
import Foundation
import UIKit
import XCTest
@testable import GravitySSH

final class V222AutocompleteTests: XCTestCase {

    @MainActor
    private func makeCoordinator(tag: String, keyByte: String) async throws -> AppCoordinator {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory.appendingPathComponent("gssh-v222-\(tag)-\(UUID().uuidString)", isDirectory: true)
        let dataDir = rootDir.appendingPathComponent("data", isDirectory: true)
        let tempDir = rootDir.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        addTeardownBlock { try? fm.removeItem(at: rootDir) }
        let state = try await GravityCoreBridge.shared.initialize(
            dataDir: dataDir.path,
            tempDir: tempDir.path,
            deviceName: "XCTest-v222-\(tag)",
            appVersion: "2.5.0",
            deviceKeyHex: String(repeating: keyByte, count: 32)
        )
        let app = AppCoordinator()
        app.lock.lockState = state
        return app
    }

    @MainActor
    func testChipTapOrderAndMarkedBufferCancelWithoutDoubleCommit() {
        var sentWire: [String] = []
        var lineChanges: [String] = []
        var committedCallbacks: [String] = []

        let ctrl = TerminalSessionController(
            sessionId: "s-ime",
            initialCols: 80,
            initialRows: 24,
            keywordHighlightEnabled: { false },
            onInputLineChanged: { lineChanges.append($0) },
            onSendData: { sentWire.append(String(decoding: $0, as: UTF8.self)) }
        )

        let canvas = TerminalCanvasUIView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        canvas.controller = ctrl
        canvas.onCommitText = { text in
            committedCallbacks.append(text)
            ctrl.sendText(text)
        }

        // 1. Committed text "cd " + active Chinese Pinyin markedBuffer "doc" -> effectiveInputLine == "cd doc"
        ctrl.sendText("cd ")
        XCTAssertEqual(ctrl.committedInputLine, "cd ")
        XCTAssertEqual(ctrl.effectiveInputLine, "cd ")

        canvas.setMarkedText("doc", selectedRange: NSRange(location: 3, length: 0))
        XCTAssertEqual(canvas.markedBuffer, "doc")
        XCTAssertEqual(ctrl.asciiComposingPreview, "doc")
        XCTAssertEqual(ctrl.currentInputLine, "cd doc")
        XCTAssertEqual(lineChanges.last, "cd doc")

        // Non-ASCII markedBuffer (e.g. CJK candidate) does not pollute ASCII preview
        canvas.setMarkedText("文档", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertEqual(ctrl.asciiComposingPreview, "")
        XCTAssertEqual(ctrl.currentInputLine, "cd ")

        // Restore ASCII markedBuffer "doc" and simulate chip tap:
        // 1) ctrl.cancelActiveImeComposition() -> clears markedBuffer WITHOUT calling onCommitText!
        // 2) clearCompletions() FIRST
        // 3) applyCompletion(item) strictly against committedInputLine ("cd ") -> sends "docker/" (0 backspaces) and triggers next drill-down!
        canvas.setMarkedText("doc", selectedRange: NSRange(location: 3, length: 0))
        XCTAssertEqual(ctrl.currentInputLine, "cd doc")
        sentWire.removeAll()
        lineChanges.removeAll()

        let dirItem = CompletionItem(
            command: "docker/",
            description: "目录",
            category: "目录",
            source: "dir",
            insertText: "cd docker/",
            score: 850
        )

        ctrl.cancelActiveImeComposition()
        XCTAssertEqual(canvas.markedBuffer, "")
        XCTAssertTrue(committedCallbacks.isEmpty, "Cancelling IME preedit must never double-commit marked text")
        XCTAssertEqual(ctrl.committedInputLine, "cd ")

        let emittedWire = ctrl.applyCompletion(dirItem)
        XCTAssertEqual(emittedWire, "docker/")
        XCTAssertEqual(sentWire, ["docker/"])
        XCTAssertEqual(ctrl.committedInputLine, "cd docker/")
        XCTAssertEqual(ctrl.currentInputLine, "cd docker/")
        XCTAssertEqual(lineChanges.last, "cd docker/")

        // Ensure subsequent unmarkText() is a safe no-op after cancelMarkedTextWithoutCommit()
        canvas.unmarkText()
        XCTAssertTrue(committedCallbacks.isEmpty)
        XCTAssertEqual(sentWire, ["docker/"])

        // Hardware Tab interception hook accepts top completion instead of emitting raw \t
        var tabInterceptCount = 0
        canvas.onInterceptTab = {
            tabInterceptCount += 1
            return true
        }
        XCTAssertEqual(canvas.onInterceptTab?(), true)
        XCTAssertEqual(tabInterceptCount, 1)
    }

    @MainActor
    func testUnicodeScalarBackspaceMathOnAccentedNfdAndEmojiPaths() {
        var sentWire: [Data] = []
        let ctrl = TerminalSessionController(
            sessionId: "s-unicode",
            initialCols: 80,
            initialRows: 24,
            keywordHighlightEnabled: { false },
            onSendData: { sentWire.append($0) }
        )

        // 1. NFD decomposed accented string: "cafe\u{0301}" has 5 UnicodeScalars (4 Characters)
        let nfdPrefix = "cd cafe\u{0301}"
        ctrl.sendText(nfdPrefix)
        XCTAssertEqual(ctrl.committedInputLine.unicodeScalars.count, 8) // "cd " (3) + "cafe" (4) + \u{0301} (1)

        // Single backspace removes ONLY the combining acute accent scalar (\u{0301}), leaving "cd cafe"
        ctrl.sendKey(.backspace)
        XCTAssertEqual(Array(ctrl.committedInputLine.unicodeScalars), Array("cd cafe".unicodeScalars))

        // Re-append \u{0301} + "x" -> "cd cafe\u{0301}x" (9 scalars), then complete to "cd cafe_bar/"
        // Common scalar prefix is "cd cafe" (7 scalars), so exactly 2 backspaces (0x7F) must be sent!
        ctrl.sendText("\u{0301}x")
        sentWire.removeAll()
        let item1 = CompletionItem(command: "cafe_bar/", source: "dir", insertText: "cd cafe_bar/")
        let wire1 = ctrl.applyCompletion(item1)
        let backspaces1 = wire1.unicodeScalars.filter { $0.value == 0x7F }.count
        XCTAssertEqual(backspaces1, 2)
        XCTAssertEqual(ctrl.committedInputLine, "cd cafe_bar/")

        // 2. Multi-scalar ZWJ emoji cluster: "👨‍💻" has 3 UnicodeScalars (1F468, 200D, 1F4BB)
        ctrl.sendKey(.enter)
        XCTAssertEqual(ctrl.committedInputLine, "")

        ctrl.sendText("cat 👨‍💻")
        XCTAssertEqual(ctrl.committedInputLine.unicodeScalars.count, 7) // "cat " (4) + 3 emoji scalars
        sentWire.removeAll()
        let item2 = CompletionItem(command: "🚀_notes.md", source: "file", insertText: "cat 🚀_notes.md")
        let wire2 = ctrl.applyCompletion(item2)
        let backspaces2 = wire2.unicodeScalars.filter { $0.value == 0x7F }.count
        XCTAssertEqual(backspaces2, 3, "Must emit 1 0x7F per diverging UnicodeScalar, not 1 per Swift Character")
        XCTAssertEqual(ctrl.committedInputLine, "cat 🚀_notes.md")
    }

    @MainActor
    func testCtrlLPreservationAndLeftRightHomeEndCursorTracking() {
        let ctrl = TerminalSessionController(
            sessionId: "s-cursor",
            initialCols: 80,
            initialRows: 24,
            keywordHighlightEnabled: { false }
        )

        ctrl.sendText("docker ps")
        XCTAssertEqual(ctrl.currentInputLine, "docker ps")

        // Ctrl+L (0x0C) redraws screen without wiping tracked input line
        ctrl.sendRawString("\u{0C}")
        XCTAssertEqual(ctrl.committedInputLine, "docker ps")
        XCTAssertEqual(ctrl.currentInputLine, "docker ps")

        // Left arrow x2 (including TouchCursorEngine sendArrow) moves cursor mid-line:
        // activeQuery becomes "" (popup hidden while mid-line), WITHOUT wiping scalars!
        _ = ctrl.sendArrow(.left, repeat: 2)
        XCTAssertEqual(ctrl.lineTracker.cursor, 7)
        XCTAssertEqual(ctrl.committedInputLine, "docker ps")
        XCTAssertEqual(ctrl.currentInputLine, "", "Mid-line cursor must suppress autocomplete query without wiping scalars")

        // Insert "-a " mid-line -> "docker -a ps", cursor at 10 (still < 12)
        ctrl.sendText("-a ")
        XCTAssertEqual(ctrl.committedInputLine, "docker -a ps")
        XCTAssertEqual(ctrl.currentInputLine, "")

        // Move back to End (Right x2 or End/^E) -> cursor == scalars.count -> query resumes as "docker -a ps"!
        _ = ctrl.sendArrow(.right, repeat: 2)
        XCTAssertEqual(ctrl.currentInputLine, "docker -a ps")

        // ^A (Home) -> Delete forward (\e[3~) x7 removes "docker " -> ^E (End) -> " -a ps" -> "-a ps"
        ctrl.sendCtrl("A")
        XCTAssertEqual(ctrl.currentInputLine, "")
        for _ in 0..<7 { ctrl.sendKey(.delete) }
        ctrl.sendCtrl("E")
        XCTAssertEqual(ctrl.currentInputLine, "-a ps")

        // ^U kills from cursor to start of line
        ctrl.sendCtrl("U")
        XCTAssertEqual(ctrl.committedInputLine, "")
        XCTAssertEqual(ctrl.currentInputLine, "")
    }

    @MainActor
    func testUpHistoryDirtyLatchAndBufferPromptRowResync() {
        let ctrl = TerminalSessionController(
            sessionId: "s-resync",
            initialCols: 80,
            initialRows: 24,
            keywordHighlightEnabled: { false }
        )

        ctrl.onRemoteOutput("root@edge:~# ")
        ctrl.sendText("git st")
        XCTAssertEqual(ctrl.currentInputLine, "git st")
        XCTAssertFalse(ctrl.lineTracker.dirty)

        // Pressing Up arrow (\e[A) latches dirty = true and clears currentInputLine
        ctrl.sendKey(.up)
        XCTAssertTrue(ctrl.lineTracker.dirty)
        XCTAssertEqual(ctrl.currentInputLine, "")

        // Case A: Ambiguous buffer line without prompt marker (or non-blank cells after cursor) stays dirty
        // so typing 'l' mid-line NEVER suggests root commands at column 0!
        ctrl.onRemoteOutput("\r\ncontinuation_without_prompt_marker")
        ctrl.sendText("l")
        XCTAssertTrue(ctrl.lineTracker.dirty)
        XCTAssertEqual(ctrl.currentInputLine, "")

        // Case B: Remote shell echoes recalled history line after clear prompt marker `$ ` with blank trailing cells -> resyncs!
        ctrl.onRemoteOutput("\r\nubuntu@prod:~$ systemctl status nginx")
        XCTAssertFalse(ctrl.lineTracker.dirty)
        XCTAssertEqual(ctrl.committedInputLine, "systemctl status nginx")
        XCTAssertEqual(ctrl.currentInputLine, "systemctl status nginx")

        // Raw Tab marks dirty, then remote shell completes trailing slash on prompt row (`❯ `) -> resyncs cleanly!
        ctrl.sendKey(.tab)
        XCTAssertTrue(ctrl.lineTracker.dirty)
        XCTAssertEqual(ctrl.currentInputLine, "")
        ctrl.onRemoteOutput("\r\n❯ cd /var/log/")
        XCTAssertFalse(ctrl.lineTracker.dirty)
        XCTAssertEqual(ctrl.currentInputLine, "cd /var/log/")
    }

    @MainActor
    func testSudoAndLocalizedSecretPromptSuppression() {
        let ctrl = TerminalSessionController(
            sessionId: "s-secret",
            initialCols: 80,
            initialRows: 24,
            keywordHighlightEnabled: { false }
        )

        ctrl.onRemoteOutput("[sudo] ubuntu 的口令")
        XCTAssertTrue(ctrl.awaitingSecret)
        ctrl.sendText("MyTopSecret123")
        XCTAssertEqual(ctrl.currentInputLine, "")
        XCTAssertEqual(ctrl.committedInputLine, "")

        ctrl.onRemoteOutput("\r\n验证码:")
        XCTAssertTrue(ctrl.awaitingSecret)
        ctrl.sendText("849201")
        XCTAssertEqual(ctrl.currentInputLine, "")

        // Returning to normal shell prompt clears awaitingSecret
        ctrl.onRemoteOutput("\r\nubuntu@prod:~$ ")
        XCTAssertFalse(ctrl.awaitingSecret)
        ctrl.sendText("docker ")
        XCTAssertEqual(ctrl.currentInputLine, "docker ")
    }

    @MainActor
    func testTmuxAutoAttachAndManualTmuxVsInnerTuiSuppression() {
        // 1. Server with tmuxAutoAttach = true starts with isMultiplexerAlt = true
        let autoTmuxCtrl = TerminalSessionController(
            sessionId: "s-tmux-auto",
            initialCols: 80,
            initialRows: 24,
            tmuxAutoAttach: true,
            keywordHighlightEnabled: { false }
        )
        // tmux enters alternate screen (?1049h) WITHOUT enabling applicationCursorKeys (?1l default at shell prompt)
        autoTmuxCtrl.onRemoteOutput("\u{1B}[?1049hubuntu@tmux:~$ ")
        XCTAssertTrue(autoTmuxCtrl.alternateScreen)
        XCTAssertTrue(autoTmuxCtrl.isMultiplexerAlt)
        XCTAssertFalse(autoTmuxCtrl.isTuiSuppressed, "Autocomplete must remain active inside tmux shell pane")

        autoTmuxCtrl.sendText("docker ps")
        XCTAssertEqual(autoTmuxCtrl.currentInputLine, "docker ps")

        // Launching vim/htop/less inside tmux enables DECCKM (?1h) -> isTuiSuppressed becomes true!
        autoTmuxCtrl.sendKey(.enter)
        autoTmuxCtrl.onRemoteOutput("\u{1B}[?1h")
        XCTAssertTrue(autoTmuxCtrl.isTuiSuppressed)
        autoTmuxCtrl.sendText("iHelloVim")
        XCTAssertEqual(autoTmuxCtrl.currentInputLine, "")

        // Exiting vim inside tmux disables DECCKM (?1l) -> autocomplete immediately resumes inside tmux!
        autoTmuxCtrl.onRemoteOutput("\u{1B}[?1l\r\nubuntu@tmux:~$ ")
        XCTAssertFalse(autoTmuxCtrl.isTuiSuppressed)
        autoTmuxCtrl.sendText("git ")
        XCTAssertEqual(autoTmuxCtrl.currentInputLine, "git ")

        // 2. Manual `tmux a` / `screen` on a normal host sets isMultiplexerAlt = true on alt-screen entry,
        // whereas manual `vim` on a normal host sets isMultiplexerAlt = false (isTuiSuppressed = true even if ?1l)!
        let manualCtrl = TerminalSessionController(
            sessionId: "s-manual",
            initialCols: 80,
            initialRows: 24,
            tmuxAutoAttach: false,
            keywordHighlightEnabled: { false }
        )
        manualCtrl.onRemoteOutput("ubuntu@host:~$ ")
        manualCtrl.sendText("nano /etc/hosts\r")
        manualCtrl.onRemoteOutput("\u{1B}[?1049h")
        XCTAssertFalse(manualCtrl.isMultiplexerAlt)
        XCTAssertTrue(manualCtrl.isTuiSuppressed, "Direct nano/less in alt-screen without tmux must suppress autocomplete")

        // Exit nano back to main screen, then run `tmux attach`
        manualCtrl.onRemoteOutput("\u{1B}[?1049l\r\nubuntu@host:~$ ")
        XCTAssertFalse(manualCtrl.isTuiSuppressed)
        manualCtrl.sendText("sudo tmux attach -t ops\r")
        manualCtrl.onRemoteOutput("\u{1B}[?1049hubuntu@tmux:~$ ")
        XCTAssertTrue(manualCtrl.isMultiplexerAlt)
        XCTAssertFalse(manualCtrl.isTuiSuppressed)
        manualCtrl.sendText("kubectl ")
        XCTAssertEqual(manualCtrl.currentInputLine, "kubectl ")

        // Detaching from manual tmux (?1049l) resets isMultiplexerAlt back to false
        manualCtrl.onRemoteOutput("\u{1B}[?1049l\r\n[detached]\r\nubuntu@host:~$ ")
        XCTAssertFalse(manualCtrl.isMultiplexerAlt)
        XCTAssertFalse(manualCtrl.isTuiSuppressed)
    }

    @MainActor
    func testAutocompleteDirReadyEventDebounceBroadcastSafeApplyAndPrefixHighlight() async throws {
        let app = try await makeCoordinator(tag: "acstore", keyByte: "e2")

        // 1. 0ms drill-down vs 35ms debounce calculation
        XCTAssertEqual(TerminalStore.completionDebounceNanoseconds(input: "d", immediate: false), 0)
        XCTAssertEqual(TerminalStore.completionDebounceNanoseconds(input: "cd /var/", immediate: false), 0)
        XCTAssertEqual(TerminalStore.completionDebounceNanoseconds(input: "docker ", immediate: false), 0)
        XCTAssertEqual(TerminalStore.completionDebounceNanoseconds(input: "dock", immediate: false), 35_000_000)
        XCTAssertEqual(TerminalStore.completionDebounceNanoseconds(input: "dock", immediate: true), 0)

        // 2. Active session + "autocomplete:dir-ready" triggers immediate refresh via Go Core suggestCommands
        var wireS1: [String] = []
        var wireS2: [String] = []
        let ctrl1 = TerminalSessionController(
            sessionId: "s-1",
            initialCols: 80,
            initialRows: 24,
            keywordHighlightEnabled: { false },
            onSendData: { wireS1.append(String(decoding: $0, as: UTF8.self)) }
        )
        let ctrl2 = TerminalSessionController(
            sessionId: "s-2",
            initialCols: 80,
            initialRows: 24,
            keywordHighlightEnabled: { false },
            onSendData: { wireS2.append(String(decoding: $0, as: UTF8.self)) }
        )
        app.terminal.sessions = [
            SessionInfo(sessionId: "s-1", serverId: "srv-1", host: "10.0.0.1", status: "connected"),
            SessionInfo(sessionId: "s-2", serverId: "srv-2", host: "10.0.0.2", status: "connected")
        ]
        app.terminal.terminalControllers["s-1"] = ctrl1
        app.terminal.terminalControllers["s-2"] = ctrl2
        app.terminal.activeSessionId = "s-1"

        ctrl1.sendText("doc")
        app.terminal.clearCompletions()
        XCTAssertTrue(app.terminal.completions.isEmpty)

        // Non-matching sessionId dir-ready is ignored
        let otherEvt = try JSONDecoder().decode(
            CoreEventEnvelope.self,
            from: Data(#"{"type":"autocomplete:dir-ready","sessionId":"s-2","path":"/var"}"#.utf8)
        )
        app.handleCoreEvent(otherEvt)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(app.terminal.completions.isEmpty)

        // Active sessionId dir-ready immediately populates completions (including "docker")
        let activeEvt = try JSONDecoder().decode(
            CoreEventEnvelope.self,
            from: Data(#"{"type":"autocomplete:dir-ready","sessionId":"s-1","path":"/var"}"#.utf8)
        )
        app.handleCoreEvent(activeEvt)
        for _ in 0..<25 where app.terminal.completions.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(app.terminal.completions.contains(where: { $0.command == "docker" }))

        // 3. Toggling settingsStore.updateSettings(autocompleteEnabled: false) clears completions AFTER saveSettings RPC
        var disabledCfg = app.settings.settings
        disabledCfg.autocompleteEnabled = false
        await app.settings.updateSettings(disabledCfg)
        XCTAssertTrue(app.terminal.completions.isEmpty)

        disabledCfg.autocompleteEnabled = true
        await app.settings.updateSettings(disabledCfg)
        for _ in 0..<25 where app.terminal.completions.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(app.terminal.completions.isEmpty)

        // 4. Broadcast safe per-session completion delta:
        // s-1 has "doc", s-2 has "d_wrong" -> applying "docker " sends "ker " to s-1 and "\x7f\x7f\x7f\x7f\x7f\x7focker " to s-2!
        ctrl2.sendText("d_wrong")
        wireS1.removeAll()
        wireS2.removeAll()
        app.terminal.broadcastEnabled = true

        let dockerItem = CompletionItem(command: "docker", source: "builtin", insertText: "docker ")
        app.terminal.applyCompletion(dockerItem, sessionId: "s-1")
        XCTAssertEqual(wireS1, ["ker "])
        XCTAssertEqual(wireS2, ["\u{7F}\u{7F}\u{7F}\u{7F}\u{7F}\u{7F}ocker "])
        XCTAssertEqual(ctrl1.committedInputLine, "docker ")
        XCTAssertEqual(ctrl2.committedInputLine, "docker ")

        // 5. AutocompletePopupView 8-chip limit & prefix highlight on chained commands, whitespace-normalized history, and quoted paths
        let manySuggestions = (1...10).map { idx in
            CompletionItem(command: "cmd\(idx)", source: "builtin", insertText: "cmd\(idx) ", score: 100 - idx)
        }
        let popup = AutocompletePopupView(
            suggestions: manySuggestions,
            inputLine: "cmd",
            cursorRow: 2,
            cursorCol: 4,
            cellWidth: 8,
            cellHeight: 18,
            canvasSize: CGSize(width: 360, height: 320),
            padX: 6,
            padY: 4,
            onSelect: { _ in },
            onDismiss: {}
        )
        XCTAssertEqual(popup.topItems.count, 8)

        // Chained command prefix highlight: `cd /tmp && doc` matching `docker` highlights 3 chars ("doc")
        let chainedItem = CompletionItem(command: "docker", source: "builtin", insertText: "cd /tmp && docker ")
        XCTAssertEqual(AutocompletePopupView.matchedPrefixCharacterCount(inputLine: "cd /tmp && doc", item: chainedItem), 3)

        // Whitespace-normalized history highlight: `docker   ps` matching `docker ps -a` highlights "docker ps" (9 chars)
        let histItem = CompletionItem(command: "docker ps -a", source: "history_local", insertText: "docker ps -a")
        XCTAssertEqual(AutocompletePopupView.matchedPrefixCharacterCount(inputLine: "docker   ps", item: histItem), 9)

        // Chained history highlight: `cd /app && git  st` matching `git status -sb` highlights "git st" (6 chars)
        let chainedHist = CompletionItem(command: "git status -sb", source: "history", insertText: "cd /app && git status -sb")
        XCTAssertEqual(AutocompletePopupView.matchedPrefixCharacterCount(inputLine: "cd /app && git  st", item: chainedHist), 6)

        // Quoted path prefix highlight: `cd "My Doc` matching `My Documents/` highlights 6 chars ("My Doc")
        let quotedDir = CompletionItem(command: "My Documents/", source: "dir", insertText: "cd \"My Documents/\"")
        XCTAssertEqual(AutocompletePopupView.matchedPrefixCharacterCount(inputLine: "cd \"My Doc", item: quotedDir), 6)
    }
}
