import AppKit
import AppIntents
import Metal
import QuartzCore
import Testing
@testable import Mistty

@Suite(.serialized)
@MainActor struct SurfaceBridgeTests {
    private func show(_ view: TerminalRuntime.SurfaceView) throws -> NSWindow {
        let surface = try #require(view.surfaceModel)
        let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFront(nil)
        // These tests bypass SurfaceScrollView, so publish the viewport size
        // explicitly. Focus and cursor blinking are not prerequisites to draw.
        view.sizeDidChange(view.bounds.size)
        surface.setVisible(true)
        return window
    }

    private func waitForFrame(after revision: UInt64, in view: TerminalRuntime.SurfaceView) async throws {
        let surface = try #require(view.surfaceModel)
        try await NativeTestWait.until("terminal frame completion", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { "expectedRevision>\(revision)\n" + NativeTestWait.surfaceState(surface, view: view) }, {
            surface.renderRevision > revision
        })
    }

    private func makeView(command: String = "/bin/cat", configPath: String = "/dev/null") -> TerminalRuntime.SurfaceView {
        let app = TerminalRuntime.App(configPath: configPath)
        var config = TerminalRuntime.SurfaceConfiguration()
        config.command = command
        config.workingDirectory = FileManager.default.temporaryDirectory.path
        return TerminalRuntime.SurfaceView(app, baseConfig: config)
    }

    private func waitForText(_ text: String, in surface: TerminalRuntime.Surface) async throws {
        try await NativeTestWait.until("terminal text readiness", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(surface, expectedText: text) }, {
            surface.readContents(viewport: false).contains(text)
        })
    }

    @Test func splitPTYReadsRetainUTF8CSIAndOSCState() async throws {
        let command = [
            #"stty -echo; printf "partA\360\237"; read gate"#,
            #"printf "\230\200B\033[3"; read gate"#,
            #"printf "1mC\033]2;split-"; read gate"#,
            #"printf "title\007D"; exec /bin/cat"#
        ].joined(separator: "; ")
        let view = makeView(command: "/bin/sh -c '\(command)'")
        defer { view.releaseSession() }
        let surface = try #require(view.surfaceModel)
        for prefix in ["partA", "partA😀B", "partA😀BC"] {
            try await waitForText(prefix, in: surface)
            surface.sendText("\n")
        }
        try await waitForText("partA😀BCD", in: surface)
        try await NativeTestWait.until("fragmented OSC title", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { "title=\(view.title)" }, { view.title == "split-title" })
    }

    @Test func malformedUTF8BeforeAnEscapeOrNewLeadPreservesBothInALivePTY() async throws {
        let command = [
            #"stty -echo; printf "G\360\237"; read gate"#,
            #"printf "\033[31mX\342"; read gate"#,
            #"printf "\344\270\255Y\302"; read gate"#,
            #"printf "\205Z"; exec /bin/cat"#
        ].joined(separator: "; ")
        let view = makeView(command: "/bin/sh -c '\(command)'")
        defer { view.releaseSession() }
        let surface = try #require(view.surfaceModel)
        for prefix in ["G", "G�X", "G�X�中Y"] {
            try await waitForText(prefix, in: surface)
            surface.sendText("\n")
        }
        try await waitForText("G�X�中YZ", in: surface)
    }

    @Test func synchronizedOutputWatchdogResetsTheModeOfALivePTY() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let command = [
            #"stty raw -echo; printf "\033[?2026h\033[?2026\044p"; head -c 11 > enabled"#,
            #"sleep 1.5; printf "\033[?2026\044p"; head -c 11 > expired"#,
            #"printf watchdog-done; exec /bin/cat"#
        ].joined(separator: "; ")
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/sh -c '\(command)'"
        base.workingDirectory = directory.path
        let view = TerminalRuntime.SurfaceView(TerminalRuntime.App(configPath: "/dev/null"), baseConfig: base)
        defer { view.releaseSession() }
        let surface = try #require(view.surfaceModel)
        try await waitForText("watchdog-done", in: surface)
        for (file, state) in [("enabled", 1), ("expired", 2)] {
            let reply = try Data(contentsOf: directory.appendingPathComponent(file))
            #expect(reply == Data("\u{1b}[?2026;\(state)$y".utf8))
        }
    }

    @Test func childExitPlanIncludesThresholdAndHandlesLongRunningProcesses() {
        for wait in [false, true] {
            for runtime in [UInt64(0), 249, 250, 251, UInt64.max] {
                let plan = sessionExitPlan(runtime, .milliseconds(250), wait)
                #expect(plan.abnormal == (runtime <= 250))
                #expect(plan.close == (runtime > 250 && !wait))
            }
        }
    }

    @Test func inputPolicySurvivesSourceDisposalAndReloadReplacesIt() throws {
        let view = makeView()
        defer { withExtendedLifetime(view) {} }
        let surface = try #require(view.surfaceModel)
        let right = TerminalRuntime.Input.KeyEvent(key: .q, text: "q", mods: [.alt, .altRight], unshiftedCodepoint: 113)
        do {
            let source = try TemporaryConfig("""
            confirm-close-surface = always
            macos-option-as-alt = right
            key-remap = right_alt=left_ctrl
            keybind = ctrl+q=text:BOUND
            """)
            #expect(surface.updateConfig(source))
        }
        #expect(surface.keyIsBinding(right) != nil)
        #expect(surface.keyTranslationMods([.alt, .altRight]) == [.altRight])
        #expect(surface.keyTranslationMods([.alt]) == [.alt])
        #expect(view.needsConfirmQuit)
        let replacement = try TemporaryConfig("confirm-close-surface = false\nmacos-option-as-alt = false\nkeybind = ctrl+q=text:BOUND")
        #expect(surface.updateConfig(replacement))
        #expect(surface.keyIsBinding(right) == nil)
        #expect(surface.keyTranslationMods([.alt, .altRight]) == [.alt, .altRight])
        #expect(!view.needsConfirmQuit)
    }

    @Test func quitConfirmationReadsThePromptOnlyForAnActiveConditionalSession() {
        for readOnly in [false, true] {
            for finished in [false, true] {
                for mode in [0, 1, 2] { // never, while running a command, always
                    for atPrompt in [false, true] {
                        var reads = 0
                        let confirm = sessionShouldConfirm(readOnly, finished, mode == 2, mode == 1) {
                            reads += 1
                            return atPrompt
                        }
                        #expect(confirm == (readOnly || (!finished && (mode == 2 || (mode == 1 && !atPrompt)))))
                        #expect(reads == ((!readOnly && !finished && mode == 1) ? 1 : 0))
                    }
                }
            }
        }
    }

    @Test func nativeTicksDeliverBothExitsWithoutPollingTheApp() async throws {
        let config = try TemporaryConfig("wait-after-command = true")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/sh -c 'stty raw -echo; printf exit-ready; head -c 1 >/dev/null'"
        let views = (0..<2).map { _ in TerminalRuntime.SurfaceView(app, baseConfig: base) }
        defer { withExtendedLifetime(views) {} }
        for view in views { try await waitForText("exit-ready", in: #require(view.surfaceModel)) }
        for view in views { view.surfaceModel?.sendText("x") }
        try await NativeTestWait.until("both child exits", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { views.map { String($0.processExited) }.joined(separator: ", ") }, {
            views.allSatisfy { $0.processExited }
        })
    }

    @Test(arguments: [false, true], [false, true])
    func childExitUsesSurfacePolicy(abnormal: Bool, attached: Bool) async throws {
        let threshold: UInt32 = abnormal ? .max : 0
        let config = try TemporaryConfig("abnormal-command-exit-runtime = \(threshold)\nwait-after-command = \(!abnormal)\nconfirm-close-surface = always")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        try #require(app.startupConfigurationErrors.isEmpty)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/sh -c 'stty raw -echo; printf child-ready; head -c 1 >/dev/null; exit 0'"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let surface = try #require(view.surfaceModel)
        surface.setSize(width: 1200, height: 600)
        try await waitForText("child-ready", in: surface)
        #expect(view.needsConfirmQuit)
        #expect(app.needsConfirmQuit)
        let window = attached ? NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false) : nil
        window?.contentView = view
        defer { window?.contentView = nil }
        surface.sendText("x")
        let message = abnormal ? "Press any key to close the window." : "Process exited. Press any key to close the terminal."
        try await NativeTestWait.until("terminal exit notice", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(surface, expectedText: message) }, {
                attached ? view.childExitedMessage != nil : surface.readContents(viewport: false).contains(message)
            })
        let contents = surface.readContents(viewport: false)
        #expect(contents.contains("child-ready"))
        if attached {
            let banner = try #require(view.childExitedMessage)
            #expect(banner.level == (abnormal ? .error : .success))
            #expect(banner.text.contains("exited after") == abnormal)
        }
        #expect(contents.contains("━━━━") == (abnormal && !attached))
        #expect(contents.contains("Mistty failed to launch the requested command:") == (abnormal && !attached))
        #expect(contents.contains("Runtime: ") == (abnormal && !attached))
        #expect(view.processExited)
        #expect(!view.needsConfirmQuit)
        #expect(!app.needsConfirmQuit)
        withExtendedLifetime(view) {}
    }

    @Test(arguments: [false, true])
    func controllingTTYUpdatesThePasswordCursorAndHonorsSecureInputPolicy(autoSecure: Bool) async throws {
        let config = try TemporaryConfig("macos-auto-secure-input = \(autoSecure)")
        let view = makeView(command: #"/bin/sh -c 'stty icanon -echo; printf password-ready; read gate; stty echo; exec /bin/cat'"#,
                            configPath: config.temporaryFile.path)
        let surface = try #require(view.surfaceModel)
        surface.setFocus(true)
        try await waitForText("password-ready", in: surface)
        func cursorPassword() -> Bool {
            var result = false
            surface.callbackContext.withGrid { grid in
                result = grid.state.pointee.password_input
                return false
            }
            return result
        }
        try await NativeTestWait.until("canonical PTY without echo", timeout: .seconds(4), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(surface) }, { cursorPassword() })
        #expect(view.passwordInput == autoSecure)
        surface.sendText("\n")
        try await NativeTestWait.until("terminal echo restored", timeout: .seconds(4), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(surface) }, { !cursorPassword() && !view.passwordInput })
    }

    @Test(arguments: [false, true])
    func claudeCompatibilityConfigReachesPTY(enabled: Bool) async throws {
        let config = try TemporaryConfig("claude-compatibility = \(enabled)")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.workingDirectory = FileManager.default.temporaryDirectory.path
        base.command = #"/bin/sh -c 'printf "compat=%s;terminal=%s" "${CGHOSTTY_CLAUDE_COMPATIBILITY:-off}" "$TERM_PROGRAM"; exec /bin/cat'"#
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let surface = try #require(view.surfaceModel)
        try await waitForText("compat=\(enabled ? "1" : "off");terminal=mistty", in: surface)
    }

    @Test func inputBurstSurvivesMailboxWrapAndOversizePasteWithoutReordering() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        var chunks = (0..<192).map { "(\($0))" }
        chunks.insert(String(repeating: "LongPaste-", count: 30_000), at: 80)
        let expected = Data(chunks.joined().utf8)
        let config = try TemporaryConfig("shell-integration = none")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.workingDirectory = directory.path
        base.command = "/bin/sh -c 'stty raw -echo; printf burst-ready; head -c \(expected.count) > captured; printf burst-done; exec /bin/cat'"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let surface = try #require(view.surfaceModel)
        try await waitForText("burst-ready", in: surface)
        for chunk in chunks { surface.sendText(chunk) }
        try await waitForText("burst-done", in: surface)
        #expect(try Data(contentsOf: directory.appendingPathComponent("captured")) == expected)
        withExtendedLifetime(view) {}
    }

    @Test func terminalQueriesReplyInOrderAcrossTextAndCursorChanges() async throws {
        // A complete UTF-8 scalar between replies moves the cursor two columns.
        // Origin mode makes the second position relative to the configured top margin.
        let csi = "\u{1b}["
        let request = csi + "2;3H中" + csi + "6n" + csi + "5n" + csi + "2;4r" + csi + "?6h"
            + csi + "2;3H" + csi + "6n" + csi + "?6$p" + csi + "?65535$p"
            + csi + "c" + csi + ">c" + csi + ">3u" + csi + "?u"
        // CNL and CPL both return to the left margin after moving vertically.
        let margins = csi + "?69h" + csi + "3;9s" + csi + "2;5r" + csi + "2;3H"
        let lines = csi + "20E" + csi + "6n" + csi + "2F" + csi + "6n"
        let expected = Data((csi + "2;5R" + csi + "0n" + csi + "2;3R" + csi + "?6;1$y"
            + csi + "?65535;0$y" + csi + "?62;22c" + csi + ">1;10;0c" + csi + "?3u" + csi + "4;1R" + csi + "2;1R").utf8)
        try await assertTerminalReplies(request + margins + lines, expected: expected)
    }

    @Test func modeRepliesStayOrderedAcrossRegisterAndScreenEffectsUnderPressure() async throws {
        let csi = "\u{1b}["
        // A single command can set a pure mode register and a mode with a screen effect.
        let setup = ["?7;6h", "?7;6s", "?7;6l", "?7$p", "?6$p", "?7;6r", "?7$p", "?6$p"].map { csi + $0 }.joined()
        let values = ["?7;2$y", "?6;2$y", "?7;1$y", "?6;1$y"].map { csi + $0 }.joined()
        // This read produces more replies than the control mailbox has slots.
        let repeats = SessionMailbox.capacity * 3
        let requests = String(repeating: csi + "?117$p" + csi + "5n", count: repeats)
        let replies = String(repeating: csi + "?117;4$y" + csi + "0n", count: repeats)
        try await assertTerminalReplies(setup + requests, expected: Data((values + replies).utf8))
    }

    @Test func promptAndGroundControlsRefreshCursorBeforeReporting() async throws {
        let csi = "\u{1b}["
        let prompt = "\u{1b}]133;A;redraw=last;click_events=1\u{7}"
        let query = csi + "6n"
        let request = csi + "2;9H" + prompt + query + "ab\u{5}cd" + query + prompt + query
        let expected = csi + "3;1R" + "ready" + csi + "3;5R" + csi + "4;1R"
        try await assertTerminalReplies(request, expected: Data(expected.utf8), configuration: "enquiry-response = ready")
    }

    @Test func titleAndStatusStringQueriesReachThePTY() async throws {
        let escape = "\u{1b}"
        let csi = escape + "["
        let end = escape + "\\"
        let title = "build · 终端"
        let setTitle = escape + "]2;" + title + end
        try await assertTerminalReplies(setTitle + csi + "21t", expected: Data((escape + "]l" + title + end).utf8), configuration: "title-report = true")
        let margins = csi + "2;5r"
        let request = margins + escape + "P$qr" + end + csi + "5n"
        let expected = escape + "P1$r2;5r" + end + csi + "0n"
        try await assertTerminalReplies(request, expected: Data(expected.utf8))
    }

    @Test func capabilityAndLongRenditionRepliesSurviveMailboxPressure() async throws {
        let esc = "\u{1b}"
        let end = esc + "\\"
        let colors = "38:2::123:145:167;48:2::210:232:254"
        let setup = esc + "[1;" + colors + "m"
        let request = esc + "P+q436f;FFFF;;616d;6b6273;637570" + end + esc + "P$qm" + end
        let fields = ["436F=323536", "616D", "6B6273=7F", "637570=5C455B256925703125643B257032256448"]
        let response = fields.map { esc + "P1+r" + $0 + end }.joined() + esc + "P1$r0;1;" + colors + "m" + end
        let count = SessionMailbox.capacity / 4 + 1
        let payload = setup + String(repeating: request, count: count) + esc + "[>q"
        let expected = String(repeating: response, count: count) + esc + "P>|mistty " + NativeBuild.version + end
        try await assertTerminalReplies(payload, expected: Data(expected.utf8))
    }

    @Test func tmuxNotificationRangesAreConsumedBeforeTheNextBlock() async throws {
        let esc = "\u{1b}"
        let control = esc + "P1000p%begin 1 1 0\n%end 1 1 0\n%session-changed $1 first\n" + esc + "\\"
        let request = control + control + esc + "[5n"
        let command = "display-message -p '#{version}'\n"
        try await assertTerminalReplies(request, expected: Data((command + command + esc + "[0n").utf8))
    }

    @Test func kittyCancellationAndMalformedPayloadsDoNotAffectTheNextImage() async throws {
        let start = "\u{1b}_G"
        let end = "\u{1b}\\"
        let transmit = start + "a=t,f=32,s=1,v=1,i="
        let request = transmit + "41;/wAA/w==\u{18}" + transmit + "42;/wAA=w==" + end
            + transmit + "43;/wAA/w" + end + start + "a=p,i=43,p=5" + end + "\u{1b}[5n"
        let expected = start + "i=43;OK" + end + start + "i=43,p=5;OK" + end + "\u{1b}[0n"
        try await assertTerminalReplies(request, expected: Data(expected.utf8))
    }

    @Test func cursorRegistersAndKeyboardStackRemainLocalToEachScreen() async throws {
        let esc = "\u{1b}"
        let csi = esc + "["
        let position = csi + "6n"
        let keyboard = csi + "?u"
        let save = csi + "3;6H" + esc + "7" + csi + "1;1H" + esc + "8" + position
        let move = esc + "D" + position + esc + "E" + position + esc + "M" + position
        let stack = csi + ">3u" + csi + "=4;2u" + keyboard + csi + "=2;3u" + keyboard
        let alternate = csi + "?1049h" + keyboard + csi + ">9u" + keyboard + csi + "?1049l" + keyboard
        let pop = csi + "<65535u" + keyboard
        let expected = ["3;6R", "4;6R", "5;1R", "4;1R", "?7u", "?5u", "?0u", "?9u", "?5u", "?0u"]
        try await assertTerminalReplies(save + move + stack + alternate + pop, expected: Data(expected.map { csi + $0 }.joined().utf8))
    }

    @Test func recreatedAlternateScreenStartsWithFreshRegistersAfterReset() async throws {
        let esc = "\u{1b}"
        let csi = esc + "["
        let restore = esc + "8" + csi + "6n" + csi + "?u"
        let primary = csi + "2;7H" + esc + "7" + csi + ">3u"
        let alternate = csi + "?47h" + csi + "4;6H" + esc + "7" + csi + ">9u" + restore
        // RIS destroys the alternate. Re-enter it in the same batch, even if
        // the allocator reused its address, then restore both empty registers.
        let recreate = esc + "c" + csi + "?47h" + csi + "5;5H" + restore + csi + "?47l" + restore
        let replies = ["4;6R", "?9u", "1;1R", "?0u", "1;1R", "?0u"]
        try await assertTerminalReplies(primary + alternate + recreate, expected: Data(replies.map { csi + $0 }.joined().utf8))
    }

    @Test func modeTransitionsAndHardResetShareTheLiveGrid() async throws {
        let esc = "\u{1b}"
        let csi = esc + "["
        let position = csi + "6n"
        let save = csi + "3;6H" + csi + "?1048h" + csi + "1;1H" + csi + "?1048l" + position
        let restore = csi + "?7l" + csi + "?7s" + csi + "?7h" + csi + "?7r" + csi + "?7$p"
        let alternate = csi + "?1049h" + csi + "2;6r" + csi + "?6h" + csi + "2;3H" + csi + ">3u"
        let reset = esc + "c" + position + csi + "?6$p" + csi + "?7$p" + csi + "?1049$p" + csi + "?u"
        let expected = ["3;6R", "?7;2$y", "1;1R", "?6;2$y", "?7;1$y", "?1049;2$y", "?0u"]
        try await assertTerminalReplies(save + restore + alternate + reset, expected: Data(expected.map { csi + $0 }.joined().utf8))
    }

    @Test func repeatedScalarsMarginsAndScrollCommandsPreservePositions() async throws {
        let csi = "\u{1b}["
        let position = csi + "6n"
        let edit = csi + "2;6r" + csi + "3;2H" + "X" + csi + "4b" + position + csi + "s"
        let scroll = csi + "2S" + csi + "T" + position + csi + "L" + csi + "M" + position
        let restore = csi + "1;1H" + csi + "u" + position
        try await assertTerminalReplies(edit + scroll + restore, expected: Data((csi + "3;7R" + csi + "3;7R" + csi + "3;1R" + csi + "3;7R").utf8))
    }

    @Test func tabsAndGroundControlsReportCursorPositionsAfterAlignment() async throws {
        let escape = "\u{1b}"
        let csi = escape + "["
        let query = csi + "6n"
        let align = csi + "2;5r" + csi + "?6h" + escape + "#8"
        let tabs = "\t" + csi + "2I" + csi + "Z" + query
        let controls = "\r\nAB\u{8}\t" + query + escape + "M" + query
        try await assertTerminalReplies(align + query + tabs + controls, expected: Data((csi + "1;1R" + csi + "1;17R" + csi + "2;9R" + csi + "1;9R").utf8))
    }

    @Test func columnModeReflowsAndHomesWithinOneOutputBatch() async throws {
        let csi = "\u{1b}["
        let edge = csi + "1;999H" + csi + "6n"
        let request = csi + "?40;3h" + edge + csi + "?3l" + csi + "6n" + edge + csi + "?40l"
        try await assertTerminalReplies(request, expected: Data((csi + "1;132R" + csi + "1;1R" + csi + "1;80R").utf8))
    }

    @Test func alternateScreenResizeReportsTheCommittedPTYSizeAndRestoresPrimaryText() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = #"""
        set -e
        stty raw -echo
        printf 'primary-resize-ready'
        head -c 1 >/dev/null
        printf '\033[?1049h\033[?2048h'
        IFS= read -r -d t initial
        printf 'alternate-resize-ready'
        # Enabling mode 2048 can report the current size while an earlier resize
        # is in flight. Keep reading until this test's requested size arrives.
        while [ ! -f expected ]; do sleep 0.01; done
        wanted=$(cat expected)
        while IFS= read -r -d t resized; do
            [ "$resized" = "$wanted" ] && break
        done
        printf '%st' "$resized" > report
        stty size > grid
        printf '\033[?2048l\033[?1049l\r\nresize-complete'
        exec /bin/cat
        """#
        try Data(script.utf8).write(to: directory.appendingPathComponent("resize.sh"))
        let config = try TemporaryConfig("shell-integration = none\nwindow-padding-x = 0\nwindow-padding-y = 0")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.workingDirectory = directory.path
        base.command = "/bin/bash resize.sh"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let surface = try #require(view.surfaceModel)
        surface.setSize(width: 720, height: 360)
        try await waitForText("primary-resize-ready", in: surface)
        surface.sendText("g")
        try await waitForText("alternate-resize-ready", in: surface)
        let before = surface.size
        surface.setSize(width: 920, height: 520)
        let after = surface.size
        let height = Int(after.rows) * Int(after.cellPixels.height)
        let width = Int(after.columns) * Int(after.cellPixels.width)
        let expected = "\u{1B}[48;\(after.rows);\(after.columns);\(height);\(width)"
        try Data(expected.utf8).write(to: directory.appendingPathComponent("expected"), options: .atomic)
        try await waitForText("resize-complete", in: surface)
        #expect(after.rows > before.rows && after.columns > before.columns)
        let grid = try String(contentsOf: directory.appendingPathComponent("grid"), encoding: .utf8)
        #expect(grid.trimmingCharacters(in: .whitespacesAndNewlines) == "\(after.rows) \(after.columns)")
        let report = try Data(contentsOf: directory.appendingPathComponent("report"))
        #expect(report == Data((expected + "t").utf8))
        let primary = surface.readContents(viewport: false)
        #expect(primary.contains("primary-resize-ready") && !primary.contains("alternate-resize-ready"))
        withExtendedLifetime(view) {}
    }

    @Test func linkedGraphemeMovesWithRowsInsideMargins() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = try TemporaryConfig("shell-integration = none")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        let escape = "\u{1b}", csi = escape + "["
        let linked = "e\u{301}界"
        let link = escape + "]8;id=word;https://example.test/word" + escape + "\\" + linked + escape + "]8;;" + escape + "\\"
        let contents = [csi + "2J" + csi + "Htop", csi + "2;1Hkeep", csi + "3;1Hdiscard",
                        csi + "4;1H" + link, csi + "5;1Htail", csi + "6;1Hbottom"].joined()
        let operations = csi + "2;5r" + csi + "3;1H" + csi + "M" + csi + "2;1H" + csi + "L" + csi + "7;1Hshift-done"
        try Data((contents + operations).utf8).write(to: directory.appendingPathComponent("request"))
        var base = TerminalRuntime.SurfaceConfiguration()
        base.workingDirectory = directory.path
        base.command = "/bin/sh -c 'stty raw -echo; printf shift-ready; head -c 1 >/dev/null; cat request; exec /bin/cat'"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let surface = try #require(view.surfaceModel)
        surface.setSize(width: 720, height: 360)
        try await waitForText("shift-ready", in: surface)
        surface.sendText("g")
        try await waitForText("shift-done", in: surface)
        let lines = surface.readContents(viewport: true).components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(Array(lines.prefix(7)) == ["top", "", "keep", linked, "tail", "bottom", "shift-done"])
        withExtendedLifetime(view) {}
    }

    @Test(arguments: ["none", "8-bit", "16-bit"])
    func colorQueriesPreserveBatchOrderAndTerminators(format: String) async throws {
        let osc = "\u{1b}]"
        let bell = "\u{7}"
        let st = "\u{1b}\\"
        let status = "\u{1b}[5n"
        let request = osc + "4;7;#123456;7;?;7;#987654;7;?" + bell
            + osc + "104;7" + st + osc + "4;7;?" + st
            + osc + "21;selection_foreground=?" + bell
            + osc + "21;foreground=#abcdef;foreground=?;7=?" + st + status
        let ansi: String
        switch format {
        case "8-bit": ansi = osc + "4;7;rgb:12/34/56" + bell + osc + "4;7;rgb:98/76/54" + bell + osc + "4;7;rgb:01/02/03" + st
        case "16-bit": ansi = osc + "4;7;rgb:1212/3434/5656" + bell + osc + "4;7;rgb:9898/7676/5454" + bell
            + osc + "4;7;rgb:0101/0202/0303" + st
        default: ansi = ""
        }
        let kitty = osc + "21" + bell + osc + "21;foreground=rgb:ab/cd/ef;7=rgb:01/02/03" + st
        let theme = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("palette = 7=#010203".utf8).write(to: theme)
        defer { try? FileManager.default.removeItem(at: theme) }
        try await assertTerminalReplies(request, expected: Data((ansi + kitty + "\u{1b}[0n").utf8),
                                        configuration: "theme = \(theme.path)\nosc-color-report-format = \(format)")
    }

    @Test func kittyZlibAndPNGRejectCorruptionAndRecoverAcrossChunks() async throws {
        func apc(_ contents: String) -> String { "\u{1b}_G" + contents + "\u{1b}\\" }
        let broken = apc("a=t,i=51,f=24,s=1,v=1,o=z;eJxjZGIGAAANAA==")
        let invalidPNG = apc("a=t,i=52,f=100;AQID")
        let raw = apc("a=t,i=53,f=24,s=1,v=1,o=z;eJxjZGIGAAANAAc=")
        let header = apc("a=t,i=54,f=100,o=z,m=1;eJzrDPBz5+WS4mJgYOD19HAJAtJMQMzIwQYkvyjVdwEpQU8X")
        let tail = apc("m=0;x5CKOckCJhcSHjyYws/KwDyf4f2RVAGQGgZPVz+XdU4JTQAbBhFW")
        let expected = apc("i=51;EINVAL: decompression failed") + apc("i=52;EINVAL: invalid data")
            + apc("i=53;OK") + apc("i=54;OK") + "\u{1b}[0n"
        try await assertTerminalReplies(broken + invalidPNG + raw + header + tail + "\u{1b}[5n", expected: Data(expected.utf8))
    }

    @Test func kittyFileInputHonorsRequestedRangeAndKeepsOrdinaryFiles() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bytes = Data([1, 2, 3, 4, 5, 6])
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let path = Data(file.path.utf8).base64EncodedString()
        func apc(_ contents: String) -> String { "\u{1b}_G" + contents + "\u{1b}\\" }
        let exact = apc("a=t,t=f,f=24,i=25,s=1,v=1,O=2,S=3;\(path)")
        let short = apc("a=t,t=f,f=24,i=26,s=1,v=1,O=4,S=3;\(path)")
        let expected = apc("i=25;OK") + apc("i=26;EINVAL: invalid data") + "\u{1b}[0n"
        try await assertTerminalReplies(exact + short + "\u{1b}[5n", expected: Data(expected.utf8))
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func kittyFrameContinuationAndScreenResetKeepUploadOwnershipLocal() async throws {
        func apc(_ contents: String) -> String { "\u{1b}_G" + contents + "\u{1b}\\" }
        let root = apc("a=t,f=24,s=2,v=1,i=91;////////")
        let frame = apc("a=f,i=91,f=24,s=2,v=1,m=1;/wAA")
        let continuation = apc("m=0;AAD/")
        let abandoned = apc("a=t,f=24,s=2,v=1,i=92,m=1;/wAA")
        let reset = "\u{1b}c"
        let fresh = apc("a=t,f=24,s=1,v=1,i=93;AQID")
        let query = apc("a=p,i=92,p=1") + "\u{1b}[5n"
        let expected = apc("i=91;OK") + apc("i=91,r=2;OK") + apc("i=93;OK")
            + apc("i=92,p=1;ENOENT: image not found") + "\u{1b}[0n"
        try await assertTerminalReplies(root + frame + continuation + abandoned + reset + fresh + query, expected: Data(expected.utf8))
    }

    @Test func kittyChunkCompletionAndPlacementRepliesReachThePTYInOrder() async throws {
        let start = "\u{1b}_G"
        let end = "\u{1b}\\"
        let request = start + "a=t,f=32,s=2,v=1,i=73,m=1;/wAA/w==" + end
            + start + "m=0;AP8A/w==" + end
            + start + "a=p,i=73,p=4" + end
            + start + "a=p,i=74,p=5" + end
            + "\u{1b}[5n"
        let expected = start + "i=73;OK" + end
            + start + "i=73,p=4;OK" + end
            + start + "i=74,p=5;ENOENT: image not found" + end
            + "\u{1b}[0n"
        try await assertTerminalReplies(request, expected: Data(expected.utf8))
    }

    @Test func enquiryAndResetPreserveReplyOrderAndClearTracking() async throws {
        let esc = "\u{1b}"
        let csi = esc + "["
        let query = "\u{5}"
        let response = String(repeating: "terminal", count: 23)
        let request = query + csi + "?1000h" + csi + "?1000$p" + esc + "c" + csi + "?1000$p" + query + csi + "5n"
        let expected = response + csi + "?1000;1$y" + csi + "?1000;2$y" + response + csi + "0n"
        try await assertTerminalReplies(request, expected: Data(expected.utf8), configuration: "enquiry-response = " + response)
    }

    @Test func displayEraseClearsVisibleKittyPlacementsAndPreservesCursor() async throws {
        func apc(_ contents: String) -> String { "\u{1b}_G" + contents + "\u{1b}\\" }
        let csi = "\u{1b}["
        let place = apc("a=t,i=42,s=1,v=1,f=24,q=2;AAAA") + apc("a=p,i=42,p=1,C=1")
        let clear = csi + "2J" + apc("a=p,i=42,p=2,C=1")
        let partial = csi + "?0J" + csi + "1J" + csi + "6n"
        let history = csi + "3J" + csi + "6n"
        let expected = apc("i=42,p=1;OK") + apc("i=42,p=2;ENOENT: image not found") + csi + "4;7R" + csi + "4;7R"
        try await assertTerminalReplies(csi + "4;7H" + place + clear + partial + history, expected: Data(expected.utf8))
    }

    @Test func nativeClearKeepsCurrentOutputAndOnlyDeletesVisiblePlacements() async throws {
        func apc(_ command: String) -> String { "\u{1b}_G" + command + "\u{1b}\\" }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let setup = String(repeating: "discard-me\r\n", count: 120)
            + apc("a=t,i=1,f=24,s=1,v=1,q=2;AQID") + apc("a=t,i=2,f=24,s=1,v=1,q=2;AQID")
            + apc("a=p,i=1,p=3,q=2,C=1") + "current-output"
        let query = apc("a=p,i=1,p=4,C=1") + apc("a=p,i=2,p=4,C=1") + "\u{1b}[5n"
        let expected = Data((apc("i=1,p=4;ENOENT: image not found") + apc("i=2,p=4;OK") + "\u{1b}[0n").utf8)
        try Data(setup.utf8).write(to: directory.appendingPathComponent("setup"))
        try Data(query.utf8).write(to: directory.appendingPathComponent("query"))
        let command = "/bin/sh -c 'cd \"\(directory.path)\"; stty raw -echo; cat setup; head -c 1 > gate; cat query; " +
            "head -c \(expected.count) > captured; printf clear-done; exec /bin/cat'"
        let view = makeView(command: command)
        let surface = try #require(view.surfaceModel)
        try await waitForText("current-output", in: surface)
        try #require(surface.perform(.selectAll))
        try #require(surface.hasSelection)
        try #require(surface.perform(action: "clear_screen"))
        try await NativeTestWait.until("clear released selection", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(surface) }, { !surface.hasSelection })
        let contents = surface.readContents(viewport: false)
        #expect(contents.contains("current-output"))
        #expect(!contents.contains("discard-me"))
        surface.sendText("g")
        try await waitForText("clear-done", in: surface)
        #expect(try Data(contentsOf: directory.appendingPathComponent("gate")) == Data("g".utf8))
        #expect(try Data(contentsOf: directory.appendingPathComponent("captured")) == expected)
        withExtendedLifetime(view) {}
    }

    @Test func nativeClearRequestsFormFeedAtPromptAndIgnoresAlternateScreen() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let command = "/bin/sh -c 'stty raw -echo; printf \"old-data\\r\\n\\033]133;A\\007prompt-ready\"; " +
            "head -c 1 > \"\(file.path)\"; printf \"\\033[?1049halt-ready\"; head -c 1 >/dev/null; " +
            "printf \"\\033[?1049lrestored-main\"; exec /bin/cat'"
        let view = makeView(command: command)
        let surface = try #require(view.surfaceModel)
        try await waitForText("prompt-ready", in: surface)
        try #require(surface.callbackContext.cursorAtPrompt)
        try #require(surface.perform(action: "clear_screen"))
        try await waitForText("alt-ready", in: surface)
        #expect(try Data(contentsOf: file) == Data([12]))
        #expect(!surface.callbackContext.cursorAtPrompt)
        #expect(!surface.perform(action: "clear_screen"))
        #expect(surface.readContents(viewport: false).contains("alt-ready"))
        surface.sendText("g")
        try await waitForText("restored-main", in: surface)
        let contents = surface.readContents(viewport: false)
        #expect(!contents.contains("old-data") && !contents.contains("prompt-ready"))
        withExtendedLifetime(view) {}
    }

    @Test func reloadedEnquiryUsesOwnedBytesInFIFOOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Keep each configuration line within the parser limit. Sixteen
        // sequential ENQ requests exercise 4 KiB of heap-owned replies.
        let chunk = String(repeating: "abCD", count: 64)
        let response = String(repeating: chunk, count: 16)
        let command = "/bin/sh -c 'cd \"\(directory.path)\"; stty raw -echo; printf reload-ready; " +
            #"head -c 1 > received; printf "\005\005\005\005\005\005\005\005\005\005\005\005\005\005\005\005\033[5n"; "# +
            "head -c \(response.utf8.count + 4) >> received; printf reply-done; exec /bin/cat'"
        let view = makeView(command: command)
        defer { withExtendedLifetime(view) {} }
        let surface = try #require(view.surfaceModel)
        try await waitForText("reload-ready", in: surface)
        do {
            let config = try TemporaryConfig("enquiry-response = " + chunk)
            try #require(surface.updateConfig(config))
        }
        surface.sendText("G")
        try await waitForText("reply-done", in: surface)
        #expect(try Data(contentsOf: directory.appendingPathComponent("received")) == Data(("G" + response + "\u{1b}[0n").utf8))
    }

    @Test func reloadPreservesPaletteOverridesAndUpdatesActiveAlternateCursor() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let osc = "\u{1b}]"
        let st = "\u{1b}\\"
        let theme = directory.appendingPathComponent("theme")
        try Data("palette = 7=#112233\npalette = 8=#445566".utf8).write(to: theme)
        let initial = "\u{1b}[?1049h\u{1b}[0 q" + osc + "4;7;#abcdef" + st + "grid-ready"
        let query = osc + "4;7;?;8;?" + st + osc + "104;7" + st + osc + "4;7;?" + st + "\u{1b}P$q q" + st + "\u{1b}[5n"
        let expected = Data((osc + "4;7;rgb:ab/cd/ef" + st + osc + "4;8;rgb:44/55/66" + st +
            osc + "4;7;rgb:11/22/33" + st + "\u{1b}P1$r4 q" + st + "\u{1b}[0n").utf8)
        try Data(initial.utf8).write(to: directory.appendingPathComponent("initial"))
        try Data(query.utf8).write(to: directory.appendingPathComponent("query"))
        let command = "/bin/sh -c 'cd \"\(directory.path)\"; stty raw -echo; cat initial; head -c 1 >/dev/null; cat query; " +
            "head -c \(expected.count) > captured; printf grid-done; exec /bin/cat'"
        let view = makeView(command: command)
        let surface = try #require(view.surfaceModel)
        try await waitForText("grid-ready", in: surface)
        let config = try TemporaryConfig("theme = \(theme.path)\nosc-color-report-format = 8-bit\ncursor-style = underline\ncursor-style-blink = false")
        try #require(surface.updateConfig(config))
        surface.sendText("g")
        try await waitForText("grid-done", in: surface)
        let actual = try Data(contentsOf: directory.appendingPathComponent("captured"))
        #expect(actual == expected, "PTY returned \(Array(actual))")
        withExtendedLifetime(view) {}
    }

    @Test func kittyImageLimitReloadDiscardsAnimationAndPendingUploadBeforeReuse() async throws {
        func apc(_ command: String) -> String { "\u{1b}_G" + command + "\u{1b}\\" }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var setup = apc("a=t,f=32,s=1,v=1,i=11,q=2;/wAA/w==") + apc("a=p,i=11,p=1,q=2,C=1")
        for _ in 0..<16 { setup += apc("a=f,i=11,f=32,s=1,v=1,q=2;AP8A/w==") }
        setup += apc("a=t,f=24,s=2,v=1,i=12,q=2,m=1;/wAA") + "upload-ready"
        let disabled = apc("a=t,f=24,s=1,v=1,i=13,q=2;AQID") + "disabled-ready"
        let query = apc("a=p,i=11,p=2") + apc("a=p,i=13,p=2") + apc("a=t,f=24,s=1,v=1,i=14;AQID") + "\u{1b}[5n"
        let expected = Data((apc("i=11,p=2;ENOENT: image not found") + apc("i=13,p=2;ENOENT: image not found") +
            apc("i=14;OK") + "\u{1b}[0n").utf8)
        for (name, text) in [("setup", setup), ("disabled", disabled), ("query", query)] {
            try Data(text.utf8).write(to: directory.appendingPathComponent(name))
        }
        let command = "/bin/sh -c 'cd \"\(directory.path)\"; stty raw -echo; cat setup; head -c 1 >/dev/null; cat disabled; " +
            "head -c 1 >/dev/null; cat query; head -c \(expected.count) > captured; printf reload-done; exec /bin/cat'"
        let view = makeView(command: command)
        let surface = try #require(view.surfaceModel)
        try await waitForText("upload-ready", in: surface)
        for (limit, marker) in [(0, "disabled-ready"), (1024, "reload-done")] {
            let config = try TemporaryConfig("image-storage-limit = \(limit)")
            try #require(surface.updateConfig(config))
            surface.sendText("g")
            try await waitForText(marker, in: surface)
        }
        #expect(try Data(contentsOf: directory.appendingPathComponent("captured")) == expected)
        withExtendedLifetime(view) {}
    }

    @Test func kittyReplacementEvictsUnusedImagesInTransmissionOrder() async throws {
        func apc(_ contents: String) -> String { "\u{1b}_G" + contents + "\u{1b}\\" }
        var request = (1...70).map { apc("a=t,f=32,s=1,v=1,i=\($0),q=2;/wAA/w==") }.joined()
        for id in [2, 11] { request += apc("a=p,i=\(id),p=1,q=2") }
        let pixels = Data(repeating: 255, count: 65 * 4).base64EncodedString()
        request += apc("a=t,f=32,s=65,v=1,i=69,q=2;\(pixels)")

        var expected = ""
        for (id, present) in [(1, false), (2, true), (11, true), (66, false), (67, true), (68, true), (69, true), (70, true)] {
            request += apc("a=p,i=\(id),p=7")
            expected += apc("i=\(id),p=7;" + (present ? "OK" : "ENOENT: image not found"))
        }
        try await assertTerminalReplies(request, expected: Data(expected.utf8), configuration: "image-storage-limit = 280")
    }

    @Test func kittyRelativePlacementErrorsAndCursorReachThePTY() async throws {
        let begin = "\u{1b}_G"
        let end = "\u{1b}\\"
        let commands = [
            "a=p,i=9,p=2,U=1,P=1",
            "a=t,i=1,s=1,v=1,f=24,q=2;AAAA",
            "a=p,i=1,p=1,C=1",
            "a=p,i=1,p=1,P=1,Q=1",
            "a=p,i=1,p=2,P=77",
            "a=p,i=1,p=2,P=1,Q=1",
        ]
        let replies = [
            "i=9,p=2;EINVAL: virtual placement cannot refer to a parent",
            "i=1,p=1;OK",
            "i=1,p=1;EINVAL: placement cannot be its own parent",
            "i=1,p=2;ENOPARENT: parent image not found",
            "i=1,p=2;OK",
        ]
        let request = "\u{1b}[4;7H" + commands.map { begin + $0 + end }.joined() + "\u{1b}[6n"
        let expected = replies.map { begin + $0 + end }.joined() + "\u{1b}[4;7R"
        try await assertTerminalReplies(request, expected: Data(expected.utf8))
    }

    @Test func kittyDeletionPreservesUnselectedImageData() async throws {
        func apc(_ text: String) -> String { "\u{1b}_G" + text + "\u{1b}\\" }
        var request = [41, 42, 43].map { apc("a=t,f=32,s=1,v=1,i=\($0),q=2;/wAA/w==") }.joined()
        request += apc("a=p,i=41,p=7,C=1,q=2") + apc("a=d,d=i,i=41,p=7")
        request += apc("a=d,d=I,i=42,p=99") + apc("a=d,d=R,x=43,y=43")
        let expected = apc("i=41,p=8;OK") + apc("i=42,p=8;OK") + apc("i=43,p=8;ENOENT: image not found")
        for id in [41, 42, 43] { request += apc("a=p,i=\(id),p=8,C=1") }
        try await assertTerminalReplies(request, expected: Data(expected.utf8))
    }

    private func assertTerminalReplies(_ request: String, expected: Data, configuration: String = "") async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = try TemporaryConfig("shell-integration = none\nclipboard-write = deny\n\(configuration)")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        try #require(app.startupConfigurationErrors.isEmpty)
        let file = directory.appendingPathComponent("request")
        try Data(request.utf8).write(to: file)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.workingDirectory = directory.path
        base.command = "/bin/sh -c 'stty raw -echo; printf reply-ready; head -c 1 >/dev/null; cat request; head -c \(expected.count) > captured; " +
            #"printf "\033[?6l\033[?69l\033[r\033[2J\033[Hreply-done"; exec /bin/cat'"#
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let surface = try #require(view.surfaceModel)
        surface.setSize(width: 720, height: 360)
        try await waitForText("reply-ready", in: surface)
        surface.sendText("g")
        try await waitForText("reply-done", in: surface)
        let actual = try Data(contentsOf: directory.appendingPathComponent("captured"))
        #expect(actual == expected, "PTY returned \(Array(actual))")
        withExtendedLifetime(view) {}
    }

    @Test func presentationReportsFollowChangesInOrderAndSuppressDuplicates() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = TerminalRuntime.App(configPath: "/dev/null")
        let visible = "\u{1b}[?999;1n"
        let hidden = "\u{1b}[?999;2n"
        let focusIn = "\u{1b}[I"
        let focusOut = "\u{1b}[O"
        let dark = "\u{1b}[?997;1n"
        let light = "\u{1b}[?997;2n"
        // Config publication refreshes palette-dependent clients, then the
        // explicit appearance notification follows it on the same IO queue.
        let expected = Data((hidden + focusOut + dark + dark + focusIn + visible + light + light + "Z").utf8)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.workingDirectory = directory.path
        base.command = #"/bin/sh -c 'stty raw -echo; printf report-start; head -c 1 >/dev/null; "# +
            #"printf "\033[?2033h\033[?1004h\033[?2031h"; "# +
            "head -c \(visible.utf8.count + focusIn.utf8.count) >/dev/null; printf report-ready; " +
            "head -c \(expected.count) > captured; printf report-done; exec /bin/cat'"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let surface = try #require(view.surfaceModel)
        try await waitForText("report-start", in: surface)
        surface.setFocus(true)
        surface.setVisible(true)
        surface.setColorScheme(dark: false)
        surface.sendText("g")
        try await waitForText("report-ready", in: surface)
        for _ in 0..<2 { surface.setVisible(false) }
        for _ in 0..<2 { surface.setFocus(false) }
        for _ in 0..<2 { surface.setColorScheme(dark: true) }
        surface.setFocus(true)
        surface.setVisible(true)
        surface.setColorScheme(dark: false)
        surface.sendText("Z")
        try await waitForText("report-done", in: surface)
        #expect(try Data(contentsOf: directory.appendingPathComponent("captured")) == expected)
        withExtendedLifetime(view) {}
    }

    @Test func wheelDeliversCursorKeysAndMouseReportsToThePTY() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = try TemporaryConfig("shell-integration = none\nmouse-scroll-multiplier = 1\nwindow-padding-x = 0\nwindow-padding-y = 0")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        let reports = "\u{1b}[<65;1;1M\u{1b}[<66;1;1M"
        var base = TerminalRuntime.SurfaceConfiguration()
        base.workingDirectory = directory.path
        base.command = #"/bin/sh -c 'stty raw -echo; printf "\033[?1049h\033[?1007h\033[?1lwheel-normal"; "# +
            #"head -c 3 > keys; printf "\033[?1hwheel-app"; head -c 3 >> keys; "# +
            #"printf "\033[?1000h\033[?1006hwheel-mouse"; "# +
            "head -c \(reports.utf8.count) >> keys; printf wheel-done; exec /bin/cat'"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let surface = try #require(view.surfaceModel)
        try await waitForText("wheel-normal", in: surface)
        surface.sendMouseScroll(.init(x: 1, y: 0.1))
        try await waitForText("wheel-app", in: surface)
        let half = surface.size.cellPixels.height / 2
        surface.sendMouseScroll(.init(x: 0, y: -half, mods: .init(precision: true)))
        surface.sendMouseScroll(.init(x: 0, y: -half, mods: .init(precision: true)))
        try await waitForText("wheel-mouse", in: surface)
        surface.sendMousePos(.init(x: 0, y: 0))
        surface.sendMouseScroll(.init(x: 0.5, y: -0.1))
        try await waitForText("wheel-done", in: surface)
        let captured = try Data(contentsOf: directory.appendingPathComponent("keys"))
        #expect(captured == Data(("\u{1b}[A\u{1b}OB" + reports).utf8))
        withExtendedLifetime(view) {}
    }

    @Test func draggingAtTopScrollsUntilMouseRelease() async throws {
        let config = try TemporaryConfig("shell-integration = none\ncopy-on-select = false\nsmooth-scroll = false")
        let command = #"/bin/sh -c 'stty -echo; read trigger; /usr/bin/seq 100 300; printf drag-ready; exec /bin/cat'"#
        let view = makeView(command: command, configPath: config.temporaryFile.path)
        defer { withExtendedLifetime(view) {} }
        let surface = try #require(view.surfaceModel)
        surface.setSize(width: 320, height: 160)
        surface.sendText("go\n")
        try await waitForText("drag-ready", in: surface)
        surface.sendMousePos(.init(x: 10, y: 30))
        surface.sendMouseButton(.init(action: .press, button: .left))
        surface.sendMousePos(.init(x: 24, y: 0))
        let status = surface.callbackContext.status
        try #require(status.pointee.selection_scroll_active)
        let before = surface.readContents(viewport: true)
        try await NativeTestWait.until("selection drag scroll", timeout: .seconds(3), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(surface, expectedText: "drag-ready") }, {
                surface.readContents(viewport: true) != before
            })
        surface.sendMouseButton(.init(action: .release, button: .left))
        #expect(!status.pointee.selection_scroll_active)
        let stopped = surface.readContents(viewport: true)
        try await Task.sleep(for: .milliseconds(75))
        #expect(surface.readContents(viewport: true) == stopped)
    }

    @Test func queuedViewportBindingsNavigateHistoryAndShellPrompts() async throws {
        let config = try TemporaryConfig("""
        shell-integration = none
        keybind = ctrl+q=scroll_to_top
        keybind = ctrl+w=jump_to_prompt:1
        keybind = ctrl+e=scroll_to_bottom
        """)
        let command = #"/bin/sh -c 'stty -echo; read trigger; printf "\033[2J\033[HSTART\n"; /usr/bin/seq 1 30; printf "\033]133;A\007PROMPT\033]133;B\007\n\033]133;C\007"; /usr/bin/seq 31 100; printf END_HISTORY; exec /bin/cat'"#
        let view = makeView(command: command, configPath: config.temporaryFile.path)
        defer { withExtendedLifetime(view) {} }
        let surface = try #require(view.surfaceModel)
        surface.setSize(width: 320, height: 120)
        surface.sendText("go\n")
        try await waitForText("END_HISTORY", in: surface)
        func waitForViewport(_ marker: String) async throws {
            try await NativeTestWait.until("queued viewport navigation", timeout: .seconds(5), polling: .milliseconds(10),
                diagnostics: { NativeTestWait.surfaceState(surface, expectedText: marker) }, {
                surface.readContents(viewport: true).contains(marker)
            })
        }
        #expect(surface.sendKeyEvent(.init(key: .q, text: "q", mods: [.ctrl], unshiftedCodepoint: 113)))
        try await waitForViewport("START")
        #expect(surface.sendKeyEvent(.init(key: .w, text: "w", mods: [.ctrl], unshiftedCodepoint: 119)))
        try await waitForViewport("PROMPT")
        #expect(surface.sendKeyEvent(.init(key: .e, text: "e", mods: [.ctrl], unshiftedCodepoint: 101)))
        try await waitForViewport("END_HISTORY")
    }

    @Test func viewportBindingsTruncatePartialPagesAndFollowTheMovingSelection() async throws {
        let config = try TemporaryConfig("shell-integration = none\ncopy-on-select = false\nsmooth-scroll = false")
        let command = #"/bin/sh -c 'stty -echo; read trigger; printf "\033[2J\033[H\033[3J"; /usr/bin/seq 100 300; printf history-end; exec /bin/cat'"#
        let view = makeView(command: command, configPath: config.temporaryFile.path)
        defer { withExtendedLifetime(view) {} }
        let surface = try #require(view.surfaceModel)
        surface.setSize(width: 320, height: 180)
        surface.sendText("go\n")
        try await waitForText("history-end", in: surface)
        let rows = Int(surface.size.rows)
        try #require(rows > 2)
        func navigate(_ action: String, to first: Int) async throws {
            try #require(surface.perform(action: action))
            try await NativeTestWait.until(action, timeout: .seconds(3), polling: .milliseconds(10),
                diagnostics: { "expected first row \(first), viewport \(surface.readContents(viewport: true).debugDescription)" }, {
                surface.readContents(viewport: true).hasPrefix("\(first)\n")
            })
        }
        try await navigate("scroll_to_row:10", to: 110)
        try await navigate("scroll_page_lines:3", to: 113)
        try await navigate("scroll_page_down", to: 113 + rows)
        try await navigate("scroll_page_fractional:-0.5", to: 113 + rows - rows / 2)
        try await navigate("scroll_page_fractional:0.5", to: 113 + rows)
        try await navigate("scroll_page_up", to: 113)
        try #require(surface.perform(.selectAll))
        try await navigate("adjust_selection:home", to: 100)
        try #require(surface.perform(action: "adjust_selection:end"))
        #expect(surface.readContents(viewport: true).contains("history-end"))
    }

    @Test func smoothWheelReversesWithinARowAndClampsAtHistoryEdges() async throws {
        let config = try TemporaryConfig("shell-integration = none\nsmooth-scroll = true\nmouse-scroll-multiplier = 1")
        let command = #"/bin/sh -c 'stty -echo; read trigger; /usr/bin/seq 100 200; printf wheel-history; exec /bin/cat'"#
        let view = makeView(command: command, configPath: config.temporaryFile.path)
        let surface = try #require(view.surfaceModel)
        surface.setSize(width: 320, height: 120)
        surface.sendText("go\n")
        try await waitForText("wheel-history", in: surface)
        let half = surface.size.cellPixels.height / 2
        func firstRow() -> String { String(surface.readContents(viewport: true).prefix { $0 != "\n" }) }
        #expect(surface.scroll(toRow: 15))
        let initial = try #require(Int(firstRow()))
        surface.sendMouseScroll(.init(x: 0, y: half, mods: .init(precision: true)))
        #expect(Int(firstRow()) == initial - 1)
        surface.sendMouseScroll(.init(x: 0, y: -half, mods: .init(precision: true)))
        #expect(Int(firstRow()) == initial)
        surface.sendMouseScroll(.init(x: 0, y: 1))
        #expect(Int(firstRow()) == initial - 1)
        surface.sendMouseScroll(.init(x: 0, y: 100_000, mods: .init(precision: true)))
        let top = firstRow()
        #expect(surface.scroll(toRow: 0))
        #expect(firstRow() == top)
        surface.sendMouseScroll(.init(x: 0, y: -100_000, mods: .init(precision: true)))
        #expect(surface.readContents(viewport: true).contains("wheel-history"))
        withExtendedLifetime(view) {}
    }

    @Test func configuredFileInputPrecedesNativeTextThroughTheWriterLoop() async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let file = directory.appendingPathComponent("source")
        let contents = String(repeating: "file-input-line\n", count: 16_384)
        try Data(contents.utf8).write(to: file)
        let expected = "prefix\n" + contents + "suffix\nkey\n"
        let config = try TemporaryConfig("""
        shell-integration = none
        input = raw:prefix\\n
        input = path:\(file.path)
        input = raw:suffix\\n
        """)
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.workingDirectory = directory.path
        base.command = "/bin/sh -c 'stty -echo; head -c \(expected.utf8.count) > captured; " +
            "printf source-done; exec /bin/cat'"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let surface = try #require(view.surfaceModel)
        // Submit through the native bridge while configured input is pending.
        // The subprocess must see every file chunk before this ordinary input.
        surface.sendText("key\n")
        try await waitForText("source-done", in: surface)
        let captured = try Data(contentsOf: directory.appendingPathComponent("captured"))
        #expect(captured == Data(expected.utf8))
    }

    private func rendererResources(_ surface: TerminalRuntime.Surface) async -> TerminalRuntime.Surface.RendererResources {
        await Task.detached(priority: .utility) { surface.rendererResources() }.value
    }

    @Test func imageResourcesTrackChunkCapacityDecodePeakAndBothScreens() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let view = makeView(command: #"/bin/sh -c 'stty -echo; printf resource-ready; while IFS= read -r path; do /bin/cat "$path"; done'"#)
        let surface = try #require(view.surfaceModel)
        surface.setVisible(false)
        try await waitForText("resource-ready", in: surface)
        // sendText deliberately sanitizes pasted ESC bytes. The child reads
        // owned files to produce protocol output; input is only a path trigger.
        func emit(_ output: String, marker: String) async throws {
            let file = directory.appendingPathComponent(UUID().uuidString)
            try output.write(to: file, atomically: true, encoding: .utf8)
            surface.sendText(file.path + "\n")
            try await waitForText(marker, in: surface)
        }
        let pixels = Data(repeating: 255, count: 16 * 16 * 4)
        let first = pixels.prefix(512).base64EncodedString()
        let last = pixels.suffix(512).base64EncodedString()
        try await emit("\u{1b}_Ga=t,f=32,s=16,v=16,i=1,m=1,q=2;\(first)\u{1b}\\chunk-ready", marker: "chunk-ready")
        let chunk = await Task.detached { surface.imageResources() }.value
        #expect(chunk.storagePixelBytes == 0 && chunk.storageReservedBytes == 0)
        #expect(chunk.loadingBytes == 512 && chunk.loadingCapacity >= chunk.loadingBytes)
        try await emit("\u{1b}_Gm=0;\(last)\u{1b}\\raw-ready", marker: "raw-ready")
        let raw = await Task.detached { surface.imageResources() }.value
        #expect(raw.storagePixelBytes == 1024 && raw.storageReservedBytes == 1024)
        #expect(raw.pendingReservedBytes == 0 && raw.loadingCapacity == 0)
        #expect(raw.completionPeakBytes >= 1024)

        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32))
        bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: 0, y: 0)
        let png = try #require(bitmap.representation(using: .png, properties: [:])).base64EncodedString()
        try await emit("\u{1b}_Ga=t,f=100,i=2,q=2;\(png)\u{1b}\\png-ready", marker: "png-ready")
        let decoded = await Task.detached { surface.imageResources() }.value
        #expect(decoded.storagePixelBytes == 1028 && decoded.storageReservedBytes == 1028)
        #expect(decoded.completionPeakBytes > raw.completionPeakBytes, "PNG heap scratch is included")
        try await emit("\u{1b}[?1049h\u{1b}_Ga=t,f=32,s=1,v=1,i=1,q=2;/wAA/w==\u{1b}\\alternate-ready",
            marker: "alternate-ready")
        let alternate = await Task.detached { surface.imageResources() }.value
        #expect(alternate.screenCount == 2)
        #expect(alternate.storagePixelBytes == 1032 && alternate.storageReservedBytes == 1032)
        #expect(alternate.completionPeakBytes == decoded.completionPeakBytes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = try #require(String(data: encoder.encode([chunk, raw, decoded, alternate]), encoding: .utf8))
        print("IMAGE_RESOURCE_JSON " + json)
    }

    @Test(.enabled(if: try MetalTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
    func atlasSnapshotsSeparateSharedCPUFromOwnedFrameTextures() async throws {
        let config = try TemporaryConfig("cursor-effect = false\ncursor-style-blink = false\nshell-integration = none")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/cat"
        base.workingDirectory = FileManager.default.temporaryDirectory.path
        let first = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let second = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let one = try #require(first.surfaceModel)
        let two = try #require(second.surfaceModel)
        let hidden = await rendererResources(one)
        #expect(hidden.gridID != 0)
        #expect(hidden.gpuTextureCount == 0)
        #expect(hidden.gpuQueueCount == 0)
        #expect(hidden.gpuSubmittedResidencyPeakBytes == 0)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 240),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = try #require(window.contentView)
        first.frame = NSRect(x: 0, y: 0, width: 320, height: 240)
        second.frame = NSRect(x: 320, y: 0, width: 320, height: 240)
        root.addSubview(first)
        root.addSubview(second)
        window.orderFront(nil)
        first.sizeDidChange(first.bounds.size)
        second.sizeDidChange(second.bounds.size)
        one.setVisible(true)
        two.setVisible(true)
        let owner = try #require(first.windowCompositor)
        #expect(second.windowCompositor === owner)
        owner.updateGeometry()
        for (view, surface) in [(first, one), (second, two)] {
            let revision = surface.renderRevision
            surface.sendText("atlas-ready🙂\n")
            try await waitForText("atlas-ready🙂", in: surface)
            try await waitForFrame(after: revision, in: view)
        }
        let a = await rendererResources(one)
        let b = await rendererResources(two)
        #expect(a.gridID == b.gridID)
        #expect(a.cpuGrayscaleBytes == b.cpuGrayscaleBytes)
        #expect(a.cpuColorBytes == b.cpuColorBytes)
        #expect(a.cpuNodeBytes == b.cpuNodeBytes)
        #expect(a.codepointEntries == b.codepointEntries)
        #expect(a.glyphEntries == b.glyphEntries)
        #expect(a.cpuGrayscaleBytes > 0 && a.cpuColorBytes > 0)
        #expect(a.codepointCapacity >= a.codepointEntries && a.glyphCapacity >= a.glyphEntries)
        for usage in [a, b] {
            #expect(usage.gpuTextureCount == 6)
            #expect(usage.gpuQueueCount == 0)
            #expect(usage.gpuAllocatedBytes >= usage.gpuTexelBytes)
            #expect(usage.gpuAllocatedBytes > 0)
            #expect(usage.gpuImageTextureCount == 0)
            #expect(usage.gpuBackgroundAllocatedBytes == 0)
            #expect(usage.gpuScrollTextureCount > 0)
            #expect(usage.gpuScrollAllocatedBytes > 0)
            #expect(usage.gpuSubmittedResidencyPeakBytes > 0)
        }
        owner.worker.pauseUpdatesForTesting(true)
        defer { owner.worker.pauseUpdatesForTesting(false) }
        #expect(await Task.detached { one.copySnapshot(maxDimension: 64) != nil }.value)
        #expect(await rendererResources(one).gpuQueueCount == 1)
        #expect(await rendererResources(two).gpuQueueCount == 0)
        #expect(await Task.detached { one.copySnapshot(maxDimension: 64) != nil }.value)
        #expect(await rendererResources(one).gpuQueueCount == 1)
        let retirementDeadline = ContinuousClock.now + .seconds(5)
        var retired = await rendererResources(one)
        while retired.gpuSubmittedResidencyBytes > 0 && ContinuousClock.now < retirementDeadline {
            try await Task.sleep(for: .milliseconds(10))
            retired = await rendererResources(one)
        }
        #expect(retired.gpuSubmittedResidencyBytes == 0, "\(owner.worker.stateForTesting)")
        #expect(await rendererResources(one).gpuSubmittedResidencyPeakBytes > 0)
        owner.worker.pauseUpdatesForTesting(false)
        #expect(one.changeFontSize(by: 2))
        let deadline = ContinuousClock.now + .seconds(5)
        var changed = await rendererResources(one)
        while changed.gridID == a.gridID && ContinuousClock.now < deadline {
            await Task.yield()
            changed = await rendererResources(one)
        }
        #expect(changed.gridID != a.gridID)
        #expect(await rendererResources(two).gridID == a.gridID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let encoded = try encoder.encode([a, b])
        let json = try #require(String(data: encoded, encoding: .utf8))
        print("RENDERER_RESOURCE_JSON " + json)
        print("ATLAS_RESOURCE_METRIC sharedCPUBytes=\(a.cpuGrayscaleBytes + a.cpuColorBytes + a.cpuNodeBytes) " +
            "gpuOwnedBytes=\(a.gpuAllocatedBytes + b.gpuAllocatedBytes) textures=\(a.gpuTextureCount + b.gpuTextureCount)")
    }

    @Test func physicalKeyIdentityIsSharedByHardwareEventsAndBindings() throws {
        for key in TerminalRuntime.Input.Key.allCases {
            let code = try #require(key.keyCode)
            #expect(TerminalRuntime.Input.Key(keyCode: code) == key)
            let event = TerminalRuntime.Input.KeyEvent(keyCode: UInt32(code), action: .press)
            event.withCValue { value in
                #expect(value.physical_key == (key.terminalBindingKey?.cKey ?? PhysicalKeyCode.unidentified))
            }
        }
        // JIS Yen can produce layout text but has no legacy physical binding.
        TerminalRuntime.Input.KeyEvent(keyCode: 0x5d, action: .press, text: "¥").withCValue {
            #expect($0.physical_key == PhysicalKeyCode.unidentified)
            #expect(String(cString: $0.text) == "¥")
        }
        // A code that cannot fit a macOS virtual key must never alias key A.
        TerminalRuntime.Input.KeyEvent(keyCode: 0x10000, action: .press).withCValue {
            #expect($0.physical_key == PhysicalKeyCode.unidentified)
        }
    }

    @Test func unknownHardwareCodesAndCommittedTextSurviveMarshalling() {
        let event = TerminalRuntime.Input.KeyEvent(
            keyCode: 65535, action: .repeat, text: "中文🙂", composing: true,
            mods: [.alt, .shiftRight], consumedMods: [.alt], unshiftedCodepoint: 0x4E2D)
        event.withCValue { value in
            #expect(event.keyCode == 65535)
            #expect(value.physical_key == PhysicalKeyCode.unidentified)
            #expect(value.action == InputAction.repeat)
            #expect(value.composing)
            #expect(String(cString: value.text) == "中文🙂")
            #expect(value.mods == event.mods.cMods)
            #expect(value.consumed_mods == event.consumedMods.cMods)
            #expect(value.unshifted_codepoint == 0x4E2D)
        }
        TerminalRuntime.Input.KeyEvent(keyCode: 0, action: .press, text: "提交").withCValue {
            #expect($0.physical_key == PhysicalKeyCode.a)
            #expect(!$0.composing)
            #expect(String(cString: $0.text) == "提交")
        }
    }

    @Test func selectionSnapshotOutlivesCoreMutationAndView() async throws {
        var view: TerminalRuntime.SurfaceView? = makeView(command: "/usr/bin/printf '桥接🙂snapshot'")
        var surface: TerminalRuntime.Surface? = try #require(view?.surfaceModel)
        try await waitForText("桥接🙂snapshot", in: surface!)
        #expect(surface!.perform(.selectAll))
        let snapshot = try #require(surface!.selection)
        #expect(snapshot.text.contains("桥接🙂snapshot"))
        #expect(snapshot.viewportCellRange.length > 0)
        #expect(surface!.perform(.reset))
        view = nil
        surface = nil
        #expect(snapshot.text.contains("桥接🙂snapshot"))
    }

    @Test func nativeTextInputUsesDocumentUTF16RangesAndSafeCompositionAnchor() async throws {
        let view = makeView(command: "/usr/bin/printf 'A中🙂e\u{301}Z'")
        let surface = try #require(view.surfaceModel)
        try await waitForText("A中🙂e\u{301}Z", in: surface)
        #expect(surface.perform(.selectAll))
        let document = try #require(surface.readAccessibility())
        #expect(view.selectedRange() == document.selectedRanges.first)
        let emoji = (document.text as NSString).range(of: "🙂")
        var actual = NSRange(location: NSNotFound, length: 0)
        let substring = view.attributedSubstring(
            forProposedRange: NSRange(location: emoji.location + 1, length: 1), actualRange: &actual)
        #expect(substring?.string == "🙂")
        #expect(actual == emoji)
        let fallback = view.attributedSubstring(
            forProposedRange: NSRange(location: NSNotFound, length: 1), actualRange: &actual)
        #expect(fallback?.string == document.text)
        #expect(actual == document.selectedRanges.first)
        view.setMarkedText("未提交", selectedRange: NSRange(location: 3, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        let rect = view.firstRect(forCharacterRange: NSRange(location: NSNotFound, length: 0), actualRange: nil)
        #expect(abs(rect.minX) < 100_000)
        view.unmarkText()
    }

    @Test func compositionCaretUsesRenderedWidthAndSurrogateBoundaries() async throws {
        let view = makeView()
        let surface = try #require(view.surfaceModel)
        surface.setSize(width: 640, height: 480)
        for scale in [1.0, 2.0] {
            surface.setContentScale(x: scale, y: scale)
            view.setMarkedText("中🙂e\u{301}", selectedRange: NSRange(location: 5, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            let base = surface.compositionPoint(atUTF16Offset: 0)
            let middle = surface.compositionPoint(atUTF16Offset: 1)
            let split = surface.compositionPoint(atUTF16Offset: 2)
            let end = surface.compositionPoint(atUTF16Offset: 5)
            let cell = surface.size.cellPixels.width / scale
            #expect(abs((middle.minX - base.minX) - 2 * cell) < 1)
            #expect(split.minX == middle.minX)
            #expect(abs((end.minX - base.minX) - 5 * cell) < 1)
            #expect(surface.compositionPoint(atUTF16Offset: 9999) == surface.imePoint)
            view.unmarkText()
        }
    }

    @Test func inputWithoutSelectionDoesNotSerializeHistory() async throws {
        let view = makeView(command: "/usr/bin/printf 'input probe 中🙂'")
        let surface = try #require(view.surfaceModel)
        try await waitForText("input probe 中🙂", in: surface)
        let captures = surface.accessibilityCaptureCount
        for _ in 0..<100 {
            #expect(view.selectedRange() == NSRange(location: NSNotFound, length: 0))
        }
        #expect(surface.accessibilityCaptureCount == captures)
        #expect(surface.perform(.selectAll))
        #expect(view.selectedRange().location != NSNotFound)
        let snapshot = try #require(surface.readAccessibility())
        #expect(view.selectedRange() == snapshot.selectedRanges.first)
    }

    @Test(.enabled(if: try MetalTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
    func selectionOnlyUpdateRepaintsNativeHighlight() async throws {
        let config = try TemporaryConfig("""
        background = #000000
        foreground = #ffffff
        selection-background = #ff0000
        selection-foreground = #000000
        cursor-style-blink = false
        cursor-effect = false
        shell-integration = none
        """)
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        try #require(app.startupConfigurationErrors.isEmpty)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.command = "/bin/sh -c 'printf selection-ready; exec /bin/cat'"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        let surface = try #require(view.surfaceModel)
        let window = try show(view)
        defer { window.close() }
        try await waitForText("selection-ready", in: surface)
        try await waitForFrame(after: 0, in: view)
        func redPixels(_ png: Data) throws -> Int {
            let bitmap = try #require(NSBitmapImageRep(data: png))
            try #require(bitmap.bitsPerSample == 8 && bitmap.samplesPerPixel >= 3)
            // The thumbnail is encoded as sRGB. Inspect its stored components:
            // colorAt returns calibrated RGB, whose conversion shifts pure red.
            var pixel = [Int](repeating: 0, count: bitmap.samplesPerPixel)
            var count = 0
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    bitmap.getPixel(&pixel, atX: x, y: y)
                    if pixel[0] > 153 && pixel[1] < 26 && pixel[2] < 26 {
                        count += 1
                    }
                }
            }
            return count
        }
        let before = try redPixels(#require(view.thumbnailPNG()))
        let revision = surface.renderRevision
        #expect(surface.perform(.selectAll))
        var selected = 0
        try await NativeTestWait.until("selection highlight pixels", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { "before=\(before), selected=\(selected)\n" + NativeTestWait.surfaceState(surface, view: view) }, {
            guard surface.renderRevision > revision else { return false }
            selected = try redPixels(#require(view.thumbnailPNG()))
            return selected > before + 100
        })
        #expect(selected > before + 100)
        #expect(view.healthy)
    }

    @Test func selectionUpdatesReuseAccessibilityDocumentAndLineIndex() async throws {
        // The DSR reply shares the IO mailbox with the initial resize. Wait
        // for that reply before publishing ready so a delayed startup resize
        // cannot invalidate the document during the selection assertions.
        let command = "/bin/sh -c 'stty -echo -icanon min 1 time 0; printf \"\\033[5n\"; " +
            "dd bs=1 count=4 >/dev/null 2>/dev/null; printf \"old\\n桥接🙂é\\nready\"; exec /bin/cat'"
        let view = makeView(command: command)
        let surface = try #require(view.surfaceModel)
        try await waitForText("ready", in: surface)
        let initial = try #require(surface.readAccessibility())
        let captures = surface.accessibilityCaptureCount
        var indexed = AccessibilityText(initial)
        #expect(surface.perform(.selectAll))
        for direction in Array(repeating: ["left", "right"], count: 20).flatMap({ $0 }) {
            #expect(surface.perform(action: "adjust_selection:\(direction)"))
            let update = try #require(surface.readAccessibility())
            #expect(update.textRevision == initial.textRevision)
            #expect(update.cocoaText === initial.cocoaText)
            #expect(surface.accessibilityCaptureCount == captures)
            indexed = AccessibilityText(update, reusing: indexed)
            #expect(indexed.selectedRanges == update.selectedRanges)
            #expect(view.selectedRange() == update.selectedRanges.first)
            let reference = AccessibilityText(update)
            #expect(indexed.utf16Length == reference.utf16Length)
            for offset in 0...indexed.utf16Length { #expect(indexed.line(for: offset) == reference.line(for: offset)) }
        }
        #expect(surface.perform(.reset))
        let reset = try #require(surface.readAccessibility())
        #expect(reset.textRevision > initial.textRevision)
        #expect(surface.accessibilityCaptureCount == captures + 1)
        #expect(initial.text.contains("桥接🙂"))
    }

    @Test func accessibilitySnapshotKeepsTextAndUTF16SelectionTogether() async throws {
        var view: TerminalRuntime.SurfaceView? = makeView()
        var surface: TerminalRuntime.Surface? = try #require(view?.surfaceModel)
        #expect(surface!.sendKeyEvent(.init(keyCode: 0, action: .press, text: "桥接🙂e\u{301}")))
        try await waitForText("桥接🙂e\u{301}", in: surface!)
        #expect(surface!.perform(.selectAll))
        let snapshot = try #require(surface!.readAccessibility())
        let value = AccessibilityText(snapshot)
        let reused = try #require(surface!.readAccessibility())
        #expect(reused.revision == snapshot.revision)
        #expect(reused.text == snapshot.text)
        #expect(value.text == surface!.readContents(viewport: false))
        // A login banner may precede the input. Select-all must still address
        // the exact captured UTF-16 string, including that prefix and emoji.
        #expect(value.selectedRanges == [NSRange(location: 0, length: value.utf16Length)])
        #expect(value.substring(in: value.selectedRanges[0]) == value.text)
        #expect(value.substring(in: value.visibleRange) != nil)
        #expect(surface!.perform(.reset))
        let reset = try #require(surface!.readAccessibility())
        #expect(reset.revision > snapshot.revision)
        #expect(reset.text != snapshot.text)
        view = nil
        surface = nil
        #expect(value.text.contains("桥接🙂e\u{301}"))
        #expect(value.substring(in: value.selectedRanges[0]) == value.text)
    }

    @Test(.enabled(if: try MetalTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
    func completedFramesAdvanceThumbnailRevisionAndMetadataSkipsImages() async throws {
        let config = try TemporaryConfig("cursor-effect = false\ncursor-style-blink = false\nshell-integration = none")
        let view = makeView(configPath: config.temporaryFile.path)
        let surface = try #require(view.surfaceModel)
        let window = try show(view)
        defer { window.close() }
        let initialRevision = surface.renderRevision
        #expect(surface.sendKeyEvent(.init(keyCode: 0, action: .press, text: "first frame")))
        try await waitForText("first frame", in: surface)
        try await waitForFrame(after: initialRevision, in: view)
        try await NativeTestWait.until("thumbnail completed frame is stable", timeout: .seconds(2), polling: .milliseconds(5),
                                      diagnostics: { NativeTestWait.surfaceState(surface, view: view) }, { view.windowCompositor?.worker.isIdle == true })
        let revision = surface.renderRevision
        #expect(TerminalEntity(view).displayRepresentation.image == nil)
        #expect((await TerminalEntity.withThumbnail(view)).displayRepresentation.image != nil)
        #expect(surface.sendKeyEvent(.init(keyCode: 0, action: .press, text: "new frame")))
        try await waitForText("new frame", in: surface)
        try await waitForFrame(after: revision, in: view)
        #expect(surface.renderRevision > revision)
    }

    @Test(.enabled(if: try MetalTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
    func focusVisibilityChangesAndAppKitInvalidationKeepRendering() async throws {
        let view = makeView()
        let surface = try #require(view.surfaceModel)
        let window = try show(view)
        defer { window.close() }
        for round in 0..<6 {
            surface.setFocus(false)
            surface.setVisible(false)
            surface.setVisible(true)
            surface.setFocus(true)
            let revision = surface.renderRevision
            let marker = "focus-frame-\(round)"
            #expect(surface.sendKeyEvent(.init(keyCode: 0, action: .press, text: marker)))
            try await waitForText(marker, in: surface)
            try await waitForFrame(after: revision, in: view)
            // AppKit may create a backing store for the structural input layer.
            // Invalidating it must not interrupt window rendering or snapshots.
            let layer = try #require(view.layer)
            layer.display()
            #expect(view.windowCompositor != nil)
            #expect(view.thumbnailPNG() != nil)
            #expect(view.healthy)
        }
    }

    @Test(.enabled(if: try MetalTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
    func kittyPlacementsAndSynchronizedFramesReachNativeRenderer() async throws {
        // Blue cell backgrounds hide the lowest red image. The other two
        // layers share its texture and draw distinct instance-buffer offsets.
        let output = "\u{1b}[H\u{1b}[48;2;0;0;255m\u{1b}[2K\u{1b}[2;1H\u{1b}[2K\u{1b}[0m" +
            "\u{1b}[H\u{1b}_Ga=T,f=32,s=1,v=1,i=1,q=2,z=1,c=4,r=2;/wAA/w==\u{1b}\\" +
            "\u{1b}[1;8H\u{1b}_Ga=p,i=1,p=2,q=2,z=-1,c=4,r=2\u{1b}\\" +
            "\u{1b}[1;15H\u{1b}_Ga=p,i=1,p=3,q=2,z=-2147483648,c=4,r=2\u{1b}\\" +
            "\u{1b}[4;1Hready-images\u{1b}[?2026h\u{1b}[5;1Hnext-frame\u{1b}[?2026l"
        let encoded = Data(output.utf8).base64EncodedString()
        let view = makeView(command: "/bin/sh -c 'printf %s \(encoded) | /usr/bin/base64 -D; exec /bin/cat'")
        let surface = try #require(view.surfaceModel)
        let window = try show(view)
        defer { window.close() }
        try await waitForText("next-frame", in: surface)
        let revision = surface.renderRevision
        #expect(surface.sendKeyEvent(.init(keyCode: 0, action: .press, text: "draw-check")))
        try await waitForText("draw-check", in: surface)
        try await waitForFrame(after: revision, in: view)
        #expect(view.healthy)
        // More snapshots than drawable slots, then resume normal rendering.
        // A preview must neither exhaust the pool nor mutate the image buffers.
        for _ in 0..<4 {
            let png = try #require(view.thumbnailPNG())
            let bitmap = try #require(NSBitmapImageRep(data: png))
            var redColumns = Set<Int>()
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                       color.redComponent > 0.8, color.greenComponent < 0.2, color.blueComponent < 0.2 {
                        redColumns.insert(x)
                    }
                }
            }
            let bands = redColumns.filter { !redColumns.contains($0 - 1) }.count
            #expect(bands == 2, "Exactly the two placements above cell backgrounds must remain visible")
        }
        let resources = await rendererResources(surface)
        #expect(resources.gpuImageTextureCount == 1, "All three placements share one image texture")
        #expect(resources.gpuImageTexelBytes == 4)
        #expect(resources.gpuImageAllocatedBytes >= resources.gpuImageTexelBytes)
        #expect(resources.cpuImagePendingBytes == 0, "Upload releases this state's CPU pixels")
        #expect(resources.gpuScrollAllocatedBytes > 0)
        let afterSnapshots = surface.renderRevision
        #expect(surface.sendKeyEvent(.init(keyCode: 0, action: .press, text: "after-snapshots")))
        try await waitForText("after-snapshots", in: surface)
        try await waitForFrame(after: afterSnapshots, in: view)
    }

    @Test func searchTracksHistoryReflowAndAlternateScreen() async throws {
        let command = [
            #"stty -echo; i=0; while [ "$i" -lt 600 ]; do printf "MiXeD历史-%03d\n" "$i"; i=$((i+1)); done"#,
            #"printf "primary-ready"; read gate; printf "\033[?1049halt-ready mixed历史"; read gate"#,
            #"printf "\033[?1049l\nback-ready"; exec /bin/cat"#
        ].joined(separator: "; ")
        let view = makeView(command: "/bin/sh -c '\(command)'")
        defer { view.releaseSession() }
        let surface = try #require(view.surfaceModel)
        surface.setVisible(true)
        try await waitForText("primary-ready", in: surface)
        view.searchState = TerminalRuntime.SearchState(from: .init(needle: nil), pasteboard: .withUniqueName())
        func wait(_ total: UInt, _ selected: UInt?) async throws {
            try await NativeTestWait.until("search total \(total) selected \(String(describing: selected))",
                timeout: .seconds(5), polling: .milliseconds(10), diagnostics: {
                    "total \(String(describing: view.searchState?.total)) selected \(String(describing: view.searchState?.selected))"
                }, { view.searchState?.total == total && view.searchState?.selected == selected })
        }
        #expect(surface.search("mixed历史"))
        #expect(surface.navigateSearch(.previous))
        try await wait(600, 599)
        #expect(surface.readContents(viewport: true).contains("MiXeD历史-000"))
        #expect(surface.navigateSearch(.next))
        try await wait(600, 0)
        #expect(surface.readContents(viewport: true).contains("MiXeD历史-599"))
        surface.setSize(width: 528, height: 240)
        try await NativeTestWait.until("search grid resize", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(surface) }, { surface.size.pixels == CGSize(width: 528, height: 240) })
        #expect(surface.navigateSearch(.next))
        try await wait(600, 1)
        surface.sendText("\n")
        try await waitForText("alt-ready", in: surface)
        try await wait(1, nil)
        #expect(surface.navigateSearch(.next))
        try await wait(1, 0)
        surface.sendText("\n")
        try await waitForText("back-ready", in: surface)
        try await wait(600, 1)
        #expect(surface.search("MiXeD历史-599\nprimary-ready"))
        try await wait(1, nil)
        #expect(surface.endSearch())
    }

    @Test(arguments: [false, true])
    func searchRefreshesFromPTYChangesAndAfterVisibilityRestoration(delayedStartup: Bool) async throws {
        // PTY echo can arrive before login prints its banner and launches the
        // command. Wait for the child after configuring raw, non-echoing input
        // so both writes below must make a real round trip through cat.
        let delay = delayedStartup ? "/bin/sleep 0.2; " : ""
        let command = "/bin/sh -c '\(delay)/bin/stty raw -echo && " +
            "printf \"search-pty-ready\\r\\n\" && exec /bin/cat'"
        let view = makeView(command: command)
        let surface = try #require(view.surfaceModel)
        try await waitForText("search-pty-ready", in: surface)
        let needle = "unique-search-word"
        view.searchState = TerminalRuntime.SearchState(from: TerminalRuntime.Action.StartSearch(needle: nil),
                                               pasteboard: .withUniqueName())
        #expect(surface.sendKeyEvent(.init(keyCode: 0, action: .press, text: needle)))
        try await waitForText(needle, in: surface)
        #expect(surface.search(needle))
        func waitForMatches(_ total: UInt) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while view.searchState?.total != total {
                try #require(ContinuousClock.now < deadline,
                             "Search total expected=\(total), actual=\(String(describing: view.searchState?.total))")
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        // Keep publishing on the main thread while the search worker consumes.
        // Navigation barriers must survive bursts, and the final query wins.
        for index in 0..<300 {
            #expect(surface.search("superseded-query-\(index)"))
            if index.isMultiple(of: 25) { #expect(surface.navigateSearch(.next)) }
        }
        #expect(surface.search(needle))
        try await waitForMatches(1)
        surface.setVisible(false)
        #expect(surface.sendKeyEvent(.init(keyCode: 0, action: .press, text: " " + needle)))
        try await waitForText(needle + " " + needle, in: surface)
        #expect(view.searchState?.total == 1)
        surface.setVisible(true)
        try await waitForMatches(2)
        #expect(surface.endSearch())
    }

    @Test(.enabled(if: try MetalTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
    func croppedAndUnicodeKittyPlacementsReachTheOffscreenFrame() async throws {
        let config = try TemporaryConfig("background = #000000\nforeground = #ffffff\ncursor-effect = false\nshell-integration = none")
        let output = "\u{1b}[?25l\u{1b}[2J\u{1b}[H" +
            "\u{1b}_Ga=T,f=32,s=2,v=1,i=1,q=2,z=1,C=1,c=3,r=2,x=1,w=1;/wAA/wD/AP8=\u{1b}\\" +
            "\u{1b}_Ga=T,f=32,s=1,v=1,i=3,q=2,U=1,c=1,r=1;AAD//w==\u{1b}\\" +
            "\u{1b}[1;9H\u{1b}[38;2;0;0;3m\u{10EEEE}\u{305}\u{305}\u{1b}[0m\u{1b}[4;1Hgeometry-ready"
        let encoded = Data(output.utf8).base64EncodedString()
        // Place both images after the terminal and PTY have applied the offscreen size.
        let command = #"/bin/sh -c 'stty -echo; printf kitty-wait; IFS= read -r size; while [ "$(stty size)" != "$size" ]; do sleep 0.02; done; printf %s \#(encoded) | /usr/bin/base64 -D; exec /bin/cat'"#
        let view = makeView(command: command, configPath: config.temporaryFile.path)
        let surface = try #require(view.surfaceModel)
        try await waitForText("kitty-wait", in: surface)
        surface.setSize(width: 320, height: 160)
        surface.setVisible(true)
        try await NativeTestWait.until("Kitty placement viewport", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(surface, view: view) }, {
                let size = surface.size
                return size.pixels == CGSize(width: 320, height: 160) && size.columns >= 14 && size.rows >= 4
            })
        surface.sendText("\(surface.size.rows) \(surface.size.columns)\n")
        try await waitForText("geometry-ready", in: surface)

        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeMTL4CommandQueue())
        let format = try #require(surface.compositorInfo.pixelFormat)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 320, height: 160, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        let target = try #require(device.makeTexture(descriptor: descriptor))
        let rect = CGRect(x: 0, y: 0, width: 320, height: 160)
        var sequence: UInt64 = 0
        var measured = "no snapshot"
        try await NativeTestWait.until("cropped green placement and blue Unicode fragment", timeout: .seconds(5), polling: .milliseconds(20),
            diagnostics: { "\(measured), viewport=\(surface.readContents(viewport: true).debugDescription)\n" + NativeTestWait.surfaceState(surface, view: view) }, {
                sequence += 1
                let result = surface.renderCompositor(texture: target, queue: queue, rect: rect, clip: rect,
                                                      frame: .init(targetTime: CACurrentMediaTime(), sequence: sequence))
                guard !result.contains(.failed), !result.contains(.geometryMismatch),
                      let png = view.thumbnailPNG(), let image = NSBitmapImageRep(data: png) else { return false }
                var green = Set<Int>()
                var blue = Set<Int>()
                var red = 0
                var pixel = [Int](repeating: 0, count: image.samplesPerPixel)
                for y in 0..<image.pixelsHigh {
                    for x in 0..<image.pixelsWide {
                        image.getPixel(&pixel, atX: x, y: y)
                        if pixel[0] > 200 && pixel[1] < 30 && pixel[2] < 30 { red += 1 }
                        if pixel[0] < 30 && pixel[1] > 200 && pixel[2] < 30 { green.insert(x) }
                        if pixel[0] < 30 && pixel[1] < 30 && pixel[2] > 200 { blue.insert(x) }
                    }
                }
                measured = "columns green=\(green.count) blue=\(blue.count) red pixels=\(red), snapshot=\(image.pixelsWide)x\(image.pixelsHigh)"
                guard let greenEnd = green.max(), let blueStart = blue.min() else { return false }
                return green.count > blue.count && greenEnd < blueStart && red == 0
            })
        withExtendedLifetime(view) {}
    }

    @Test(.enabled(if: try MetalTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
    func offscreenCursorMotionTracksPTYMovementAndWideCells() async throws {
        let config = try TemporaryConfig("""
        background = #000000
        foreground = #ffffff
        cursor-color = #ff0000
        cursor-text = #000000
        cursor-style-blink = false
        cursor-effect = true
        shell-integration = none
        """)
        // The child places a wide character before moving the cursor onto it.
        // Marker text lives on a separate row and contains no cursor-colored ink.
        let command = #"/bin/sh -c 'stty -echo; printf "\033[2J\033[2;12H中\033[Hstart\033[2;2H\033[2 q"; IFS= read -r step; printf "\033[Hwide\033[2;12H"; IFS= read -r step; printf "\033[Hbeam\033[2;12H\033[6 q"; exec /bin/cat'"#
        let view = makeView(command: command, configPath: config.temporaryFile.path)
        defer { withExtendedLifetime(view) {} }
        let surface = try #require(view.surfaceModel)
        let width = 480, height = 200
        surface.setSize(width: UInt32(width), height: UInt32(height))
        surface.setVisible(true)
        surface.setFocus(true)
        try await waitForText("start", in: surface)

        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeMTL4CommandQueue())
        let completed = try #require(device.makeSharedEvent())
        let format = try #require(surface.compositorInfo.pixelFormat)
        try #require(format == .bgra8Unorm || format == .bgra8Unorm_srgb)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget, .shaderRead]
        let target = try #require(device.makeTexture(descriptor: descriptor))
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        var sequence: UInt64 = 0
        // All samples stay in the future relative to the host clock, so PTY
        // scheduling and GPU readback latency cannot advance the animation.
        let origin = CACurrentMediaTime() + 60
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var bounds: ClosedRange<Int>?
        var flags = CompositorResult()
        let clear = [UInt8](repeating: 0, count: pixels.count)
        func draw(_ offset: Double) throws {
            sequence += 1
            // Each window frame clears its drawable before composing the panes.
            clear.withUnsafeBytes {
                target.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                               withBytes: $0.baseAddress!, bytesPerRow: width * 4)
            }
            flags = surface.renderCompositor(texture: target, queue: queue, rect: rect, clip: rect,
                frame: .init(targetTime: origin + offset, sequence: sequence, snapshot: false))
            bounds = nil
            guard flags.contains(.composed) else { return }
            queue.signalEvent(completed, value: sequence)
            try #require(completed.wait(untilSignaledValue: sequence, timeoutMS: 5000))
            pixels.withUnsafeMutableBytes {
                target.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            }
            var first = width, last = -1
            for index in stride(from: 0, to: pixels.count, by: 4)
                where pixels[index + 2] > 160 && pixels[index + 1] < 55 && pixels[index] < 55 {
                let x = index / 4 % width
                first = min(first, x)
                last = max(last, x)
            }
            if last >= first { bounds = first...last }
        }
        func waitForDraw(_ stage: String, at time: Double, matching accepts: (ClosedRange<Int>) -> Bool) async throws {
            try await NativeTestWait.until(stage, timeout: .seconds(5), polling: .milliseconds(10),
                diagnostics: { "red columns=\(String(describing: bounds)), flags=\(flags.rawValue)\n" + NativeTestWait.surfaceState(surface, view: view) }, {
                    try draw(time)
                    return bounds.map(accepts) ?? false
                })
        }

        try await waitForDraw("initial steady block", at: 0) { _ in !flags.contains(.needsFrame) }
        let initial = try #require(bounds)
        surface.sendText("go\n")
        try await waitForText("wide", in: surface)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try await waitForDraw("cursor motion scheduled", at: 1) { _ in flags.contains(.needsFrame) }
            try draw(1.080)
            let mid = try #require(bounds)
            #expect(mid.upperBound > initial.upperBound)
            // Commit the destination before sampling again to let the last
            // submitted trail segment fade from the rendered bounds.
            try draw(1.35)
            try draw(2)
            let destination = try #require(bounds)
            #expect(mid.upperBound < destination.lowerBound)
        }
        try await waitForDraw("stationary block over the wide glyph", at: 3) {
            $0.lowerBound > initial.upperBound && $0.count >= 2 * initial.count - 1 && !flags.contains(.needsFrame)
        }
        let wide = try #require(bounds)
        let settled = pixels
        try draw(4)
        #expect(flags.contains(.composed) && !flags.contains(.needsFrame))
        #expect(pixels == settled)

        surface.sendText("go\n")
        try await waitForText("beam", in: surface)
        // Let the renderer see the new style before advancing its shape clock.
        try await waitForDraw("beam update", at: 5) { $0.count < initial.count || flags.contains(.needsFrame) }
        try draw(5.35)
        try await waitForDraw("stationary beam at the wide cell's leading edge", at: 6) {
            $0.contains(wide.lowerBound) && $0.count < initial.count && !flags.contains(.needsFrame)
        }
    }

    @Test(.enabled(if: try MetalTestSupport.metal4Available(), "Requires a Metal 4 GPU"))
    func replacingMarkedTextUpdatesAndClearsRenderedGlyphs() async throws {
        let config = try TemporaryConfig("background = #000000\nforeground = #ffffff\ncursor-effect = false\nshell-integration = none")
        let view = makeView(command: #"/bin/sh -c 'printf "\033[?25lready\r\n"; exec /bin/cat'"#, configPath: config.temporaryFile.path)
        let surface = try #require(view.surfaceModel)
        surface.setSize(width: 320, height: 160)
        surface.setVisible(true)
        try await waitForText("ready", in: surface)
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeMTL4CommandQueue())
        let format = try #require(surface.compositorInfo.pixelFormat)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 320, height: 160, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        let target = try #require(device.makeTexture(descriptor: descriptor))
        let rect = CGRect(x: 0, y: 0, width: 320, height: 160)
        var sequence: UInt64 = 0
        func draw() -> Bool {
            sequence += 1
            let result = surface.renderCompositor(texture: target, queue: queue, rect: rect, clip: rect,
                                                  frame: .init(targetTime: CACurrentMediaTime(), sequence: sequence))
            return !result.contains(.failed) && !result.contains(.geometryMismatch)
        }
        func brightPixels() throws -> Int {
            let png = try #require(view.thumbnailPNG())
            let image = try #require(NSBitmapImageRep(data: png))
            var pixel = [Int](repeating: 0, count: image.samplesPerPixel)
            var count = 0
            for y in 0..<image.pixelsHigh {
                for x in 0..<image.pixelsWide {
                    image.getPixel(&pixel, atX: x, y: y)
                    if pixel[0] > 150 { count += 1 }
                }
            }
            return count
        }
        // Drive normal pane preparation into an offscreen Metal texture; a
        // covered window or inactive Space cannot delay these composition checks.
        var baseline = 0
        try await NativeTestWait.until("baseline glyph pixels", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(surface, view: view) }, {
            guard draw(), surface.renderRevision > 0 else { return false }
            baseline = try brightPixels()
            return baseline > 0
        })
        let document = surface.readContents(viewport: true)
        var revision = surface.renderRevision
        for value in ["中", "abc", "e\u{301}"] { surface.setPreedit(value) }
        surface.setPreedit(String(repeating: "W", count: 16))
        try await NativeTestWait.until("marked glyph pixels", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(surface, view: view) }, {
            guard draw(), surface.renderRevision > revision else { return false }
            return try brightPixels() > baseline + 30
        })

        revision = surface.renderRevision
        surface.setPreedit(nil)
        try await NativeTestWait.until("cleared marked glyphs", timeout: .seconds(5), polling: .milliseconds(10),
            diagnostics: { NativeTestWait.surfaceState(surface, view: view) }, {
            guard draw(), surface.renderRevision > revision else { return false }
            return try brightPixels() == baseline
        })
        #expect(surface.readContents(viewport: true) == document)
    }

    @Test func sequenceReplayAndBindingFlagsPreserveExactPTYBytes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = try TemporaryConfig(#"""
        shell-integration = none
        keybind = clear
        keybind = KeyA>KeyB>KeyC=text:\x00\u{4e2d}
        keybind = KeyA>KeyD=end_key_sequence
        keybind = unconsumed:KeyE=text:!
        keybind = performable:KeyF=deactivate_key_table
        keybind = KeyG=ignore
        keybind = modal/catch_all=ignore
        keybind = modal/KeyA>KeyB=text:NO
        """#)
        #expect(config.errors.isEmpty)
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.workingDirectory = directory.path
        base.command = #"/bin/sh -c 'stty raw -echo; printf "READY"; exec cat > captured'"#
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        defer { view.releaseSession() }
        let surface = try #require(view.surfaceModel)
        try await waitForText("READY", in: surface)
        func press(_ key: TerminalRuntime.Input.Key, _ text: String) -> Bool {
            surface.sendKeyEvent(.init(key: key, text: text, unshiftedCodepoint: text.unicodeScalars.first!.value))
        }
        #expect(press(.a, "a"))
        #expect(press(.b, "b"))
        #expect(press(.x, "x"))
        #expect(press(.a, "a"))
        #expect(press(.d, "d"))
        #expect(press(.a, "a"))
        #expect(press(.b, "b"))
        #expect(press(.c, "c"))
        let release = TerminalRuntime.Input.KeyEvent(key: .c, action: .release, unshiftedCodepoint: 99)
        #expect(surface.sendKeyEvent(release))
        #expect(surface.sendKeyEvent(release))
        #expect(surface.keyIsBinding(.init(key: .e))?.contains(.consumed) == false)
        #expect(press(.e, "e"))
        #expect(surface.keyIsBinding(.init(key: .f))?.contains(.performable) == true)
        #expect(press(.f, "f"))
        #expect(!press(.g, "g"))
        #expect(surface.perform(action: "activate_key_table:modal"))
        #expect(press(.a, "a"))
        #expect(!press(.x, "x"))
        #expect(surface.perform(action: "deactivate_all_key_tables"))
        #expect(surface.perform(action: "esc:Z"))
        #expect(surface.perform(action: "csi:12A"))
        #expect(surface.perform(action: "text:END"))
        let file = directory.appendingPathComponent("captured")
        func captured() -> Data { (try? Data(contentsOf: file)) ?? Data() }
        let expected = Data("abxa\0中!ef\u{1b}Z\u{1b}[12AEND".utf8)
        try await NativeTestWait.until("sequence replay and binary command writes", timeout: .seconds(5),
            polling: .milliseconds(10), diagnostics: { Array(captured()).description }, { captured() == expected })
    }

    @Test func oneShotOverridesProbeWithoutPoppingAndResetOnReload() async throws {
        let config = try TemporaryConfig("""
        keybind = clear
        keybind = base/f1=toggle_readonly
        keybind = modal/f2>f3=toggle_readonly
        """)
        let view = makeView(command: "/bin/cat", configPath: config.temporaryFile.path)
        defer { view.releaseSession() }
        let surface = try #require(view.surfaceModel)
        #expect(surface.perform(action: "activate_key_table:base"))
        #expect(!surface.perform(action: "activate_key_table_once:base"))
        #expect(surface.perform(action: "activate_key_table_once:modal"))
        #expect(surface.sendKeyEvent(.init(key: .f1)))
        #expect(view.readonly)
        let first = TerminalRuntime.Input.KeyEvent(key: .f2)
        #expect(surface.keyIsBinding(first) != nil)
        #expect(surface.keyIsBinding(first) != nil)
        #expect(surface.sendKeyEvent(first))
        #expect(surface.sendKeyEvent(.init(key: .f3)))
        #expect(!view.readonly)
        #expect(surface.keyIsBinding(first) == nil)
        for index in 1..<8 {
            let name = index.isMultiple(of: 2) ? "base" : "modal"
            #expect(surface.perform(action: "activate_key_table:\(name)"))
        }
        #expect(!surface.perform(action: "activate_key_table:base"))
        #expect(surface.sendKeyEvent(first))
        #expect(surface.updateConfig(try TemporaryConfig("keybind = clear")))
        #expect(surface.keyIsBinding(.init(key: .f3)) == nil)
        #expect(!surface.perform(action: "deactivate_all_key_tables"))
        #expect(surface.callbackContext.keys.pending.isEmpty)
        #expect(!view.readonly)
    }

    @Test func remappedBindingsAndFocusReleaseReachThePTY() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = try TemporaryConfig("shell-integration = none\nkey-remap = right_alt=left_ctrl\nkeybind = ctrl+q=text:BOUND")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.workingDirectory = directory.path
        base.command = #"/bin/sh -c 'stty raw -echo; printf "\033[>11uINPUT_READY"; exec cat > captured'"#
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        defer { withExtendedLifetime(view) {} }
        let surface = try #require(view.surfaceModel)
        try await waitForText("INPUT_READY", in: surface)
        let press = TerminalRuntime.Input.KeyEvent(key: .q, text: "q", mods: [.alt, .altRight], unshiftedCodepoint: 113)
        #expect(surface.keyIsBinding(press) != nil)
        #expect(surface.keyIsBinding(.init(key: .q, action: .release, mods: [.alt, .altRight])) == nil)
        #expect(surface.sendKeyEvent(press))
        #expect(surface.perform(action: "text:DYNAMIC"))
        #expect(!surface.perform(action: "unknown_native_binding"))
        let key = TerminalRuntime.Input.KeyEvent(key: .a, text: "a", unshiftedCodepoint: 97)
        #expect(surface.sendKeyEvent(key))
        surface.setFocus(false)
        let file = directory.appendingPathComponent("captured")
        func captured() -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
        try await NativeTestWait.until("mapped binding, command and Kitty focus release", timeout: .seconds(5),
            polling: .milliseconds(10), diagnostics: { captured().debugDescription }, {
            captured().hasPrefix("BOUNDDYNAMIC") && captured().contains("\u{1b}[97;1:3u")
        })
        #expect(!surface.callbackContext.status.pointee.has_pressed_key)
        surface.sendMousePos(.init(x: 0, y: 0))
        _ = surface.sendMouseButton(.init(action: .press, button: .eleven))
        #expect(surface.callbackContext.status.pointee.pressed_buttons == 1 << 11)
        _ = surface.sendMouseButton(.init(action: .release, button: .eleven))
        #expect(surface.callbackContext.status.pointee.pressed_buttons == 0)
    }

    @Test func pointerStyleAndVisibilityFollowModifiersAndLivePolicy() async throws {
        let config = try TemporaryConfig("shell-integration = none\nmouse-hide-while-typing = true")
        let view = makeView(command: #"/bin/sh -c 'stty raw -echo; printf "\033cready"; exec /bin/cat'"#,
                            configPath: config.temporaryFile.path)
        defer { view.releaseSession() }
        let surface = try #require(view.surfaceModel)
        try await waitForText("ready", in: surface)
        surface.sendMousePos(.init(x: 15, y: 8))
        _ = surface.sendKeyEvent(.init(key: .altLeft, mods: [.alt]))
        #expect(view.pointerStyle == .crosshair)
        _ = surface.sendKeyEvent(.init(key: .altLeft, action: .release))
        #expect(view.pointerStyle == .horizontalText)
        #expect(surface.sendKeyEvent(.init(key: .a, text: "a")))
        #expect(!view.cursorVisible)
        surface.sendMousePos(.init(x: 15, y: 8))
        #expect(!view.cursorVisible)
        let replacement = try TemporaryConfig("mouse-hide-while-typing = false")
        try #require(surface.updateConfig(replacement))
        #expect(view.cursorVisible)
        #expect(surface.perform(action: "toggle_mouse_reporting"))
        #expect(!surface.callbackContext.inputPolicy.reporting)
        try #require(surface.updateConfig(config))
        #expect(surface.callbackContext.inputPolicy.reporting)
    }

    @Test func commandHoverResolvesOSC8AndRechecksTextAfterMutation() async throws {
        try await withSelectionText { board in
            let config = try TemporaryConfig("shell-integration = none\nlink-url = true\nlink-previews = true")
            let command = #"/bin/sh -c 'stty raw -echo; printf "\033chttps://one.example/路径 \033]8;;https://actual.example/\007label\033]8;;\007"; "# +
                #"head -c 1 >/dev/null; printf "\033[Hhttps://two.example/路径 "; exec /bin/cat'"#
            let view = makeView(command: command, configPath: config.temporaryFile.path)
            defer { view.releaseSession() }
            let surface = try #require(view.surfaceModel)
            try await waitForText("label", in: surface)
            let layout = surface.callbackContext.status.pointee.layout
            let padding = layout.geometry.padding, cell = surface.size.cellPixels
            @MainActor func position(_ column: CGFloat, _ mods: TerminalRuntime.Input.Mods) {
                surface.sendMousePos(.init(x: (CGFloat(padding.left) + column * cell.width) / CGFloat(layout.scale_x),
                                           y: (CGFloat(padding.top) + cell.height / 2) / CGFloat(layout.scale_y), mods: mods))
            }
            position(3.5, [])
            #expect(view.hoverUrl == nil)
            _ = surface.sendKeyEvent(.init(key: .metaLeft, mods: [.super]))
            #expect(view.hoverUrl == "https://one.example/路径")
            #expect(surface.perform(action: "copy_url_to_clipboard"))
            #expect(board.string(forType: .string) == "https://one.example/路径")
            surface.sendText("x")
            try await waitForText("two.example", in: surface)
            position(4.5, [.super])
            #expect(view.hoverUrl == "https://two.example/路径")
            position(27.5, [.super])
            #expect(view.hoverUrl == "https://actual.example/")
            #expect(surface.perform(action: "copy_url_to_clipboard"))
            #expect(board.string(forType: .string) == "https://actual.example/")
            _ = surface.sendKeyEvent(.init(key: .metaLeft, action: .release))
            #expect(view.hoverUrl == nil)
            #expect(!surface.perform(action: "copy_url_to_clipboard"))
            position(2.5, [.super])
            #expect(view.hoverUrl == "https://two.example/路径")
            let disabled = try TemporaryConfig("link-url = false\nlink-osc8 = false")
            try #require(surface.updateConfig(disabled))
            #expect(view.hoverUrl == nil)
            position(3.5, [.super])
            #expect(view.hoverUrl == nil)
            position(28.5, [.super])
            #expect(view.hoverUrl == nil)
            #expect(!surface.perform(action: "copy_url_to_clipboard"))
        }
    }

    @Test func nativeKeyboardAndPointerWriteExactPTYBytes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = try TemporaryConfig("shell-integration = none\nmouse-reporting = true\nmouse-shift-capture = never")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        let text = String(repeating: "中🙂", count: 90)
        let expected = Data((text + "\u{1b}OA\u{1b}[<0;3;1M\u{1b}[<0;3;1m").utf8)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.workingDirectory = directory.path
        base.command = #"/bin/sh -c 'stty raw -echo; printf "\033c\033[?1h\033[?1000h\033[?1006hcapture-ready"; "# +
            "head -c \(expected.count) > captured; printf capture-done; exec /bin/cat'"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        defer { view.releaseSession() }
        let surface = try #require(view.surfaceModel)
        try await waitForText("capture-ready", in: surface)
        let cell = surface.size.cellPixels
        let layout = surface.callbackContext.status.pointee.layout, padding = layout.geometry.padding
        surface.sendMousePos(.init(x: (CGFloat(padding.left) + 2.5 * cell.width) / CGFloat(layout.scale_x),
                                   y: (CGFloat(padding.top) + cell.height / 2) / CGFloat(layout.scale_y)))
        for action in [TerminalRuntime.Input.MouseState.press, .release] {
            #expect(!surface.sendMouseButton(.init(action: action, button: .left, mods: [.shift])))
        }
        #expect(surface.sendKeyEvent(.init(key: .a, text: text)))
        #expect(surface.sendKeyEvent(.init(key: .arrowUp)))
        #expect(surface.sendMouseButton(.init(action: .press, button: .left)))
        #expect(surface.sendMouseButton(.init(action: .release, button: .left)))
        try await waitForText("capture-done", in: surface)
        let captured = try Data(contentsOf: directory.appendingPathComponent("captured"))
        #expect(captured == expected)
    }

    @Test func repeatedKeyAndPreeditBridgeReachPTY() async throws {
        let view = makeView()
        let surface = try #require(view.surfaceModel)
        // A native preedit is a renderer update and must not submit its text.
        view.setMarkedText("未提交", selectedRange: NSRange(location: 3, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.hasMarkedText())
        #expect(!surface.readContents(viewport: false).contains("未提交"))
        view.unmarkText()
        #expect(surface.sendKeyEvent(.init(keyCode: 0, action: .press, text: "提交🙂")))
        #expect(!view.hasMarkedText())
        for _ in 0..<20 {
            #expect(surface.sendKeyEvent(.init(key: .n, action: .repeat, text: "n")))
        }
        #expect(surface.sendKeyEvent(.init(key: .enter, text: "\r")))
        try await waitForText("提交🙂" + String(repeating: "n", count: 20), in: surface)
    }

    private func withSelectionText(_ body: (NSPasteboard) async throws -> Void) async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        let previous = NSPasteboard.terminalTestBoard
        NSPasteboard.terminalTestBoard = pasteboard
        defer {
            NSPasteboard.terminalTestBoard = previous
            pasteboard.releaseGlobally()
        }
        pasteboard.setString("bridge clipboard payload", forType: .string)
        try await body(pasteboard)
    }

    @Test func pointerSelectionCommitsOnlyOnReleaseAndPressureUsesTheWord() async throws {
        try await withSelectionText { board in
            let source = try TemporaryConfig("""
            shell-integration = none
            window-padding-x = 0
            window-padding-y = 0
            copy-on-select = clipboard
            click-repeat-interval = 2000
            right-click-action = copy
            """)
            let command = #"/bin/sh -c 'stty raw -echo; printf "\033calpha bravo charlie"; exec /bin/cat'"#
            let view = makeView(command: command, configPath: source.temporaryFile.path)
            defer { withExtendedLifetime(view) {} }
            let surface = try #require(view.surfaceModel)
            try await waitForText("charlie", in: surface)
            @MainActor func position(_ column: CGFloat) {
                let layout = surface.callbackContext.status.pointee.layout
                let padding = layout.geometry.padding
                let cell = surface.size.cellPixels
                surface.sendMousePos(.init(x: (CGFloat(padding.left) + column * cell.width) / CGFloat(layout.scale_x),
                                           y: (CGFloat(padding.top) + cell.height / 2) / CGFloat(layout.scale_y)))
            }
            position(1.5)
            for _ in 0..<2 {
                surface.sendMouseButton(.init(action: .press, button: .left))
                #expect(board.string(forType: .string) == "bridge clipboard payload")
                surface.sendMouseButton(.init(action: .release, button: .left))
            }
            let word = surface.selection?.text
            #expect(word == "alpha")
            #expect(board.string(forType: .string) == "alpha")
            surface.sendMouseButton(.init(action: .press, button: .left))
            surface.sendMouseButton(.init(action: .release, button: .left))
            #expect(board.string(forType: .string) == "alpha bravo charlie")
            position(7.5)
            surface.sendMouseButton(.init(action: .press, button: .left))
            surface.sendPressure(stage: 2, pressure: 1)
            #expect(surface.selection?.text == "bravo")
            surface.sendMouseButton(.init(action: .release, button: .left))
            board.clearContents()
            surface.sendMouseButton(.init(action: .press, button: .right))
            surface.sendMouseButton(.init(action: .release, button: .right))
            #expect(surface.selection == nil)
            #expect(board.string(forType: .string) == "bravo")
        }
    }

    @Test func promptClickWritesViewportCoordinatesToThePTY() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = try TemporaryConfig("shell-integration = none\nwindow-padding-x = 0\nwindow-padding-y = 0\ncursor-click-to-move = true")
        let app = TerminalRuntime.App(configPath: config.temporaryFile.path)
        var base = TerminalRuntime.SurfaceConfiguration()
        base.workingDirectory = directory.path
        let reply = Data("\u{1b}[<0;4;1M".utf8)
        base.command = #"/bin/sh -c 'stty raw -echo; printf "\033c\033]133;A;click_events=1\007>\033]133;B\007hello"; "# +
            "head -c \(reply.count) > captured; printf click-done; exec /bin/cat'"
        let view = TerminalRuntime.SurfaceView(app, baseConfig: base)
        defer { withExtendedLifetime(view) {} }
        let surface = try #require(view.surfaceModel)
        try await waitForText("hello", in: surface)
        let cell = surface.size.cellPixels
        let layout = surface.callbackContext.status.pointee.layout
        let padding = layout.geometry.padding
        surface.sendMousePos(.init(x: (CGFloat(padding.left) + cell.width * 3.5) / CGFloat(layout.scale_x),
                                   y: (CGFloat(padding.top) + cell.height / 2) / CGFloat(layout.scale_y)))
        surface.sendMouseButton(.init(action: .press, button: .left))
        surface.sendMouseButton(.init(action: .release, button: .left))
        try await waitForText("click-done", in: surface)
        let captured = try Data(contentsOf: directory.appendingPathComponent("captured"))
        #expect(Array(captured) == Array(reply))
    }

    @Test func selectionExportUsesLivePolicyAndPreservesEveryRepresentation() async throws {
        try await withSelectionText { board in
            let source = try TemporaryConfig("""
            shell-integration = none
            copy-on-select = clipboard
            clipboard-codepoint-map = U+03A3=SUM
            clipboard-codepoint-map = U+2500=U+002D
            """)
            let command = #"/bin/sh -c 'stty raw -echo; printf "\033c\033[31mΣ─<&\033[0m copy-ok"; exec /bin/cat'"#
            let view = makeView(command: command, configPath: source.temporaryFile.path)
            defer { withExtendedLifetime(view) {} }
            let surface = try #require(view.surfaceModel)
            try await waitForText("copy-ok", in: surface)
            try #require(surface.perform(.selectAll))
            #expect(board.string(forType: .string) == "SUM-<& copy-ok")
            let mixed = try #require(board.data(forType: .html))
            #expect(String(data: mixed, encoding: .utf8)?.contains("SUM-&lt;&amp;") == true)
            try #require(surface.perform(action: "copy_to_clipboard:vt"))
            #expect(board.string(forType: .string)?.contains("\u{1b}[") == true)
            try #require(surface.perform(action: "copy_to_clipboard:html"))
            let styled = try #require(board.data(forType: .html))
            #expect(String(data: styled, encoding: .utf8)?.contains("background-color: #") == true)
            try #require(surface.perform(action: "copy_to_clipboard:plain"))
            #expect(board.string(forType: .string) == "SUM-<& copy-ok")
            #expect(board.data(forType: .html) == nil)
            try #require(surface.perform(action: "write_selection_file:copy,html"))
            let path = try #require(board.string(forType: .string))
            let file = URL(fileURLWithPath: path)
            let parent = file.deletingLastPathComponent()
            try #require(file.lastPathComponent == "selection.html" && UUID(uuidString: parent.lastPathComponent) != nil)
            try #require(parent.deletingLastPathComponent().path == FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path)
            defer { try? FileManager.default.removeItem(at: parent) }
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
            #expect(try String(contentsOf: file, encoding: .utf8).contains("&#931;&#9472;&lt;&amp;"))
            do {
                let config = try TemporaryConfig("selection-clear-on-copy = true\nclipboard-codepoint-map = U+03A3=TOTAL")
                try #require(surface.updateConfig(config))
            }
            try #require(surface.perform(.copy))
            #expect(board.string(forType: .string) == "TOTAL─<& copy-ok")
            #expect(surface.selection == nil)
            #expect(!surface.perform(.copy))
        }
    }

    @Test func scrollbackFileExcludesVisibleRowsAndCleansRejectedPaths() async throws {
        let command = #"/bin/sh -c 'stty -echo; read trigger; printf "\033c"; /usr/bin/seq 100 200; printf file-ready; exec /bin/cat'"#
        let view = makeView(command: command)
        defer { withExtendedLifetime(view) {} }
        let surface = try #require(view.surfaceModel)
        surface.setSize(width: 400, height: 180)
        let channel = try #require(surface.callbackContext.sessionGrid)
        // Requested layout changes immediately. History has the new viewport
        // boundary only once the I/O worker commits the coalesced PTY resize.
        try await NativeTestWait.until("history viewport committed", timeout: .seconds(5), polling: .milliseconds(5),
            diagnostics: { NativeTestWait.surfaceState(surface) }, {
                channel.read {
                    let size = channel.window.pointee.screen
                    return size.width == 400 && size.height == 180
                }
            })
        surface.sendText("go\n")
        try await waitForText("file-ready", in: surface)
        var output: URL?
        let accepted = SessionScreenFile.write(.history, format: .plain, grid: channel) { file in
            output = file
            let lines = (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").compactMap { Int($0) }
            #expect(lines == Array(100...(201 - Int(surface.size.rows))))
            return false
        }
        #expect(!accepted)
        let path = try #require(output)
        #expect(!FileManager.default.fileExists(atPath: path.deletingLastPathComponent().path))
        #expect(!SessionScreenFile.write(.selection, format: .vt, grid: channel) { _ in true })
    }

    @Test func kittyClipboardReadsWritesAndErrorsThroughPTY() async throws {
        try await withSelectionText { board in
            let prefix = "\u{1b}]5522;type="
            let bell = "\u{7}"
            let stop = "\u{1b}\\"
            let mime = "dGV4dC9wbGFpbg=="
            let read = prefix + "read:id=7;" + mime + bell
            let contents = Data("bridge clipboard payload".utf8).base64EncodedString()
            let expected = prefix + "read:status=OK:id=7" + bell +
                prefix + "read:status=DATA:id=7:mime=\(mime);" + contents + bell + prefix + "read:status=DONE:id=7" + bell
            try await assertTerminalReplies(read, expected: Data(expected.utf8), configuration: "clipboard-read = allow")
            let denied = prefix + "read:status=EPERM:id=7" + bell
            try await assertTerminalReplies(read, expected: Data(denied.utf8), configuration: "clipboard-read = deny")
            let start = prefix + "write:id=9" + stop
            let chunk = prefix + "wdata:mime=" + mime + ";bmV3" + stop
            let commit = prefix + "wdata" + stop
            let limit = "clipboard-write = allow\nclipboard-write-limit-bytes = 2"
            try await assertTerminalReplies(start + chunk + commit, expected: Data((prefix + "write:status=EFBIG:id=9" + stop).utf8),
                                            configuration: limit)
            #expect(board.string(forType: .string) == "bridge clipboard payload")
            try await assertTerminalReplies(start + chunk + commit, expected: Data((prefix + "write:status=DONE:id=9" + stop).utf8),
                                            configuration: "clipboard-write = allow")
            #expect(board.string(forType: .string) == "new")
        }
    }

    @Test func kittyClipboardPasteEventOnlyAdvertisesTypesThroughBinding() async throws {
        try await withSelectionText { board in
            let names = Array(board.misttyAvailableMimes().prefix(16))
            let length = KittyClipboard.readReply(id: "", bell: false, primary: false, contents: [], listing: names,
                                                  password: Data(repeating: 0, count: 22)).count
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            let command = "/bin/sh -c 'stty raw -echo; printf \"\\033[?5522hevent-ready\"; head -c \(length) > \"\(file.path)\"; printf event-done; exec /bin/cat'"
            let view = makeView(command: command)
            let surface = try #require(view.surfaceModel)
            try await waitForText("event-ready", in: surface)
            try #require(surface.wantsPasteEvent)
            try #require(surface.perform(.paste))
            try await waitForText("event-done", in: surface)
            let bytes = try Data(contentsOf: file)
            let header = Data("\u{1b}]5522;type=read:status=OK:pw=".utf8)
            try #require(bytes.starts(with: header))
            let password = try #require(Data(base64Encoded: bytes.dropFirst(header.count).prefix(32)))
            #expect(password.count == 22)
            let expected = KittyClipboard.readReply(id: "", bell: false, primary: false, contents: [], listing: names, password: password)
            #expect(bytes == expected)
            let grants = surface.callbackContext.clipboardGrants
            #expect(grants.check(password, writing: false).granted)
            #expect(!grants.check(password, writing: false).granted)
            withExtendedLifetime(view) {}
        }
    }

    @Test func clipboardProtocolBracketedPasteThroughBinding() async throws {
        try await withSelectionText { board in
            board.clearContents()
            board.setString("one\ntwo", forType: .string)
            let expected = Data("\u{1b}[200~one\ntwo\u{1b}[201~".utf8)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            let command = "/bin/sh -c 'stty raw -echo; printf \"\\033[?2004hpaste-ready\"; head -c \(expected.count) > \"\(file.path)\"; printf paste-done; exec /bin/cat'"
            let view = makeView(command: command)
            let surface = try #require(view.surfaceModel)
            try await waitForText("paste-ready", in: surface)
            #expect(surface.perform(.paste))
            try await waitForText("paste-done", in: surface)
            #expect(try Data(contentsOf: file) == expected)
            withExtendedLifetime(view) {}
        }
    }

    @Test func selectionReadPolicyControlsPTYReplies() async throws {
        try await withSelectionText { _ in
            let request = "\u{1b}]52;s;?\u{7}"
            let expected = "\u{1b}]52;s;" + Data("bridge clipboard payload".utf8).base64EncodedString() + "\u{1b}\\"
            try await assertTerminalReplies(request, expected: Data(expected.utf8), configuration: "clipboard-read = allow")
            try await assertTerminalReplies(request + "\u{1b}[5n", expected: Data("\u{1b}[0n".utf8), configuration: "clipboard-read = deny")
        }
    }

    @Test func selectionConfirmationUsesPreviewAndRechecksPolicy() async throws {
        try await withSelectionText { pasteboard in
            for mode in ["approve", "cancel", "revoke"] {
                pasteboard.clearContents()
                pasteboard.setString("approved snapshot", forType: .string)
                let expectedData = mode == "approve" ? "YXBwcm92ZWQgc25hcHNob3Q=" : ""
                let expected = Data("\u{1b}]52;p;\(expectedData)\u{1b}\\".utf8)
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: file) }
                let command = "/bin/sh -c 'stty raw -echo; printf \"\\033]52;p;?\\007\"; head -c \(expected.count) > \"\(file.path)\"; printf selection-done; exec /bin/cat'"
                let view = makeView(command: command)
                let surface = try #require(view.surfaceModel)
                try await NativeTestWait.until("OSC 52 read confirmation", timeout: .seconds(5),
                    polling: .milliseconds(10), diagnostics: { NativeTestWait.surfaceState(surface, view: view) }, {
                    view.pendingClipboardConfirmation != nil
                })
                let pending = try #require(view.pendingClipboardConfirmation)
                #expect(pending.contents.contains("approved snapshot"))
                pasteboard.clearContents()
                pasteboard.setString("later contents", forType: .string)
                if mode == "revoke" { surface.callbackContext.status.pointee.policy.clipboard_read = SelectionAccess.deny.rawValue }
                if mode == "cancel" { pending.cancel() } else { pending.complete() }
                try await waitForText("selection-done", in: surface)
                #expect(try Data(contentsOf: file) == expected)
                withExtendedLifetime(view) {}
            }
        }
    }

    @Test func selectionWritesRejectBadEncodingAndHonorLivePermissions() async throws {
        let original = NSPasteboard.misttySelection
        let isolated = NSPasteboard.withUniqueName()
        NSPasteboard.misttySelection = isolated
        defer { NSPasteboard.misttySelection = original; isolated.releaseGlobally() }
        let config = try TemporaryConfig("clipboard-write = ask")
        let view = makeView(command: "/bin/sh -c 'printf \"\\033]52;s;YWI\\007\"; exec /bin/cat'", configPath: config.temporaryFile.path)
        let surface = try #require(view.surfaceModel)
        try await NativeTestWait.until("OSC 52 write confirmation", timeout: .seconds(5),
            polling: .milliseconds(10), diagnostics: { NativeTestWait.surfaceState(surface, view: view) }, {
            view.pendingClipboardConfirmation != nil
        })
        let pending = try #require(view.pendingClipboardConfirmation)
        #expect(pending.contents.contains("ab"))
        let context = surface.callbackContext
        context.status.pointee.policy.clipboard_write = SelectionAccess.deny.rawValue
        pending.complete()
        #expect(isolated.string(forType: .string) == nil)
        context.status.pointee.policy.clipboard_write = SelectionAccess.allow.rawValue
        TerminalRuntime.App.writeSelection(Array("YWI".utf8), to: Clipboard.selection, context: context)
        #expect(isolated.string(forType: .string) == "ab")
        for invalid in ["Y WJj", "YQ==abcd", "YQ!"] {
            TerminalRuntime.App.writeSelection(Array(invalid.utf8), to: Clipboard.selection, context: context)
            #expect(isolated.string(forType: .string) == "ab")
        }
        withExtendedLifetime(view) {}
    }

    @Test func coreClipboardConfirmationCancelsOnceAndReleasesSurface() async throws {
        try await withSelectionText { _ in
            var view: TerminalRuntime.SurfaceView? = makeView(command: "/usr/bin/printf '\\033]52;c;?\\007'")
            weak let weakView = view
            weak let weakSurface = view?.surfaceModel
            let deadline = ContinuousClock.now + .seconds(5)
            while view?.pendingClipboardConfirmation == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let request = try #require(view?.pendingClipboardConfirmation)
            #expect(request.contents.contains("bridge clipboard payload"))
            // Closing cancels with the explicit view while its weak reference is unavailable.
            view = nil
            request.cancel()
            request.complete()
            #expect(weakView == nil)
            #expect(weakSurface == nil)
        }
    }

    @Test func fixedCommandsAndInvalidFontDeltaUseTypedBridge() async throws {
        let view = makeView()
        let surface = try #require(view.surfaceModel)
        #expect(!surface.changeFontSize(by: .nan))
        #expect(!surface.changeFontSize(by: .infinity))
        #expect(surface.changeFontSize(by: 1.5))
        #expect(surface.perform(.resetFontSize))
        #expect(surface.perform(.toggleReadonly))
        await Task.yield()
        #expect(view.readonly)
        #expect(surface.perform(.toggleReadonly))
        await Task.yield()
        #expect(!view.readonly)
        surface.setSize(width: 640, height: 480)
        #expect(surface.size.pixels == CGSize(width: 640, height: 480))
        #expect(surface.size.columns > 0)
    }

    @Test func stateCallbacksReachOnlyTheirTargetAndPreserveQueueOrder() async throws {
        let app = TerminalRuntime.App(configPath: "/dev/null")
        var config = TerminalRuntime.SurfaceConfiguration()
        config.command = "/bin/cat"
        config.workingDirectory = FileManager.default.temporaryDirectory.path
        let view = TerminalRuntime.SurfaceView(app, baseConfig: config)
        let other = TerminalRuntime.SurfaceView(app, baseConfig: config)
        let core = try #require(view.surfaceModel)
        let target = ApplicationActionTarget(tag: TargetTag.surface,
                                     target: .init(surface: core.unsafeCValue),
                                     surface_userdata: Unmanaged.passUnretained(core.callbackContext).toOpaque())
        func deliver(_ tag: ActionKind, _ value: ActionPayload) {
            #expect(TerminalRuntime.App.action(app, target: target, action: .init(tag: tag, action: value)))
        }
        func drainQueue() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        #expect(core.perform(action: "toggle_readonly"))
        #expect(view.readonly)
        #expect(!other.readonly)
        deliver(ActionKind.rendererHealth, .init(renderer_health: ActionRendererHealth.unhealthy))
        #expect(view.healthy) // Presentation changes remain deferred.

        let keys = try TemporaryConfig("""
        keybind = clear
        keybind = navigation/ctrl+a>f2=ignore
        """)
        #expect(core.updateConfig(keys))
        #expect(core.perform(action: "activate_key_table:navigation"))
        #expect(core.sendKeyEvent(.init(key: .a, text: "a", mods: .ctrl, unshiftedCodepoint: 97)))
        await drainQueue()
        #expect(!view.healthy)
        #expect(other.healthy)
        #expect(view.keyTables == ["navigation"])
        #expect(other.keyTables.isEmpty)
        #expect(view.keySequence.count == 1)
        #expect(other.keySequence.isEmpty)

        #expect(core.perform(action: "deactivate_key_table"))
        #expect(core.perform(action: "end_key_sequence"))
        await drainQueue()
        #expect(view.keyTables.isEmpty)
        #expect(view.keySequence.isEmpty)
    }

}
