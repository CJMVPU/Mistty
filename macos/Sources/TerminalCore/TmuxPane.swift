/// tmux reports two captures per screen, followed by the pane registers.
/// Preserve their original VT bytes independently of the lifetime of the
/// control string. The enclosing PTY must never execute a pane's payload.
nonisolated final class TmuxPane {
    typealias Bytes = TmuxViewer.Bytes
    static let fields = [
        "pane_id", "cursor_x", "cursor_y", "cursor_flag", "cursor_shape", "cursor_colour", "cursor_blinking",
        "alternate_on", "alternate_saved_x", "alternate_saved_y", "insert_flag", "wrap_flag", "keypad_flag",
        "keypad_cursor_flag", "origin_flag", "mouse_all_flag", "mouse_any_flag", "mouse_button_flag",
        "mouse_standard_flag", "mouse_utf8_flag", "mouse_sgr_flag", "focus_flag", "bracketed_paste",
        "scroll_region_upper", "scroll_region_lower", "pane_tabs"
    ]

    struct State {
        let id: UInt
        let x, y, savedX, savedY: UInt
        let shape, color: [UInt8]
        let alternate: Bool
        let modes: UInt64
        let top, bottom: UInt
        var tabs: [UInt16]

        init?(_ line: Bytes) {
            let values = line.split(separator: 59, omittingEmptySubsequences: false)
            guard values.count == TmuxPane.fields.count,
                  values[0].first == 37, let id = TmuxViewer.number(values[0].dropFirst()),
                  let x = TmuxViewer.number(values[1]), let y = TmuxViewer.number(values[2]),
                  let savedX = TmuxViewer.number(values[8]), let savedY = TmuxViewer.number(values[9]),
                  let top = TmuxViewer.number(values[23]), let bottom = TmuxViewer.number(values[24]) else { return nil }
            self.id = id
            self.x = x
            self.y = y
            self.savedX = savedX
            self.savedY = savedY
            self.top = top
            self.bottom = bottom
            shape = Array(values[4])
            color = Array(values[5])
            func enabled(_ index: Int) -> Bool { values[index].count == 1 && values[index].first == 49 }
            alternate = enabled(7)
            let mapping: [(Int, TerminalMode)] = [
                (3, .cursorVisible), (6, .cursorBlinking), (10, .insert), (11, .wraparound),
                (12, .keypadKeys), (13, .cursorKeys), (14, .origin), (15, .mouseEventAny),
                (16, .mouseEventButton), (17, .mouseEventNormal), (18, .mouseEventX10),
                (19, .mouseFormatUtf8), (20, .mouseFormatSgr), (21, .focusEvent), (22, .bracketedPaste)
            ]
            var mask = TerminalMode.initialBits
            for (index, mode) in mapping {
                if enabled(index) { mask |= mode.mask } else { mask &= ~mode.mask }
            }
            modes = mask
            tabs = values[25].split(separator: 44).compactMap { TmuxViewer.number($0).flatMap(UInt16.init(exactly:)) }
        }
    }

    struct Screen {
        var history: [UInt8] = []
        var visible: [UInt8] = []
        var cursor: (x: UInt16, y: UInt16)?
    }

    var frame: TmuxLayout.Node
    private(set) var primary = Screen()
    private(set) var alternate = Screen()
    private(set) var state: State?
    private(set) var output: [UInt8] = []
    private var refreshing = false

    init(_ frame: TmuxLayout.Node) {
        self.frame = frame
    }

    func restore(_ registers: State) {
        var registers = registers
        registers.tabs.removeAll { $0 >= frame.width }
        state = registers
        if registers.x < frame.width, registers.y < frame.height {
            let point = (UInt16(registers.x), UInt16(registers.y))
            if registers.alternate { alternate.cursor = point } else { primary.cursor = point }
        }
        if registers.savedX < frame.width, registers.savedY < frame.height {
            alternate.cursor = (UInt16(registers.savedX), UInt16(registers.savedY))
        }
    }

    func capture(_ bytes: Bytes, alternate: Bool, history: Bool) {
        if alternate {
            if history { self.alternate.history = Array(bytes) } else { self.alternate.visible = Array(bytes) }
        } else if history {
            primary.history = Array(bytes)
        } else {
            primary.visible = Array(bytes)
            output.removeAll()
            refreshing = false
        }
    }

    /// Bound live changes between snapshots. Schedule a single refresh
    /// through the serialized command queue when the buffer fills.
    func append(_ bytes: Bytes) -> Bool {
        if refreshing { return true }
        guard bytes.count <= 1024 * 1024 - output.count else {
            refreshing = true
            return false
        }
        output += bytes
        return true
    }
}
