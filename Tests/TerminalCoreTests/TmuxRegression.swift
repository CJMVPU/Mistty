import Foundation

enum TmuxRegression {
    typealias Bytes = ArraySlice<UInt8>
    static func bytes(_ text: String) -> Bytes { Array(text.utf8)[...] }

    private static func checked(_ layout: String) -> String {
        var sum = 0
        for byte in layout.utf8 {
            sum = ((sum / 2) + (sum % 2) * 32768 + Int(byte)) % 65536
        }
        return String(format: "%04x,", sum) + layout
    }

    // Reconstruct from the flat node array. This checks split direction,
    // parent links, ordering and geometry without duplicating the parser.
    private static func describe(_ nodes: [TmuxLayout.Node], at index: Int) -> String {
        let node = nodes[index]
        let frame = "\(node.width)x\(node.height),\(node.x),\(node.y)"
        if case let .pane(id) = node.content { return frame + ",\(id)" }
        let content = nodes.indices.filter { nodes[$0].parent == index }
            .map { describe(nodes, at: $0) }.joined(separator: ",")
        return frame + (node.content == .horizontal ? "{\(content)}" : "[\(content)]")
    }

    private static func layouts() throws {
        for layout in valid {
            guard let tree = TmuxLayout(bytes(checked(layout))) else { throw ReplayError(layout) }
            try check(describe(tree.nodes, at: 0) == layout, layout)
            try check(TmuxLayout(bytes(checked(layout) + "0")) == nil, "bad checksum \(layout)")
        }
        for input in invalid { try check(TmuxLayout(bytes(checked(input))) == nil, input) }
        for input in ["", "bb62", "bb62x159x48,0,0", "0000,80x24,0,0,42", "D962,80x24,0,0,42"] {
            try check(TmuxLayout(bytes(input)) == nil, input)
        }
        try check(checked("159x48,0,0{79x48,0,0,79x48,80,0}").hasPrefix("bb62,"), "tmux checksum")
        let nested = String(repeating: "1x1,0,0[", count: 5000) + "1x1,0,0,1" + String(repeating: "]", count: 5000)
        try check(TmuxLayout(bytes(checked(nested)))?.nodes.count == 5001, "deep layout")
    }

    private static func state() throws {
        var fields = ["%42", "15", "2", "1", "bar", "#ffff00", "0", "0", "5", "6",
                      "0", "1", "0", "0", "0", "0", "0", "0", "0", "0", "0", "0", "0", "2", "23", "8,16,24,80"]
        let modes: [Int: TerminalMode] = [3: .cursorVisible, 6: .cursorBlinking, 10: .insert, 11: .wraparound,
            12: .keypadKeys, 13: .cursorKeys, 14: .origin, 15: .mouseEventAny, 16: .mouseEventButton, 17: .mouseEventNormal,
            18: .mouseEventX10, 19: .mouseFormatUtf8, 20: .mouseFormatSgr, 21: .focusEvent, 22: .bracketedPaste]
        for (index, mode) in modes {
            for value in ["", "0", "1"] {
                fields[index] = value
                guard let pane = TmuxPane.State(bytes(fields.joined(separator: ";"))) else { throw ReplayError("pane fields") }
                try check((pane.modes & mode.mask != 0) == (value == "1"), TmuxPane.fields[index])
                try check(pane.id == 42 && pane.x == 15 && pane.y == 2 && pane.savedX == 5 && pane.savedY == 6, "cursor")
                try check(pane.top == 2 && pane.bottom == 23 && pane.tabs == [8, 16, 24, 80], "region and tabs")
                try check(pane.shape.elementsEqual("bar".utf8) && pane.color.elementsEqual("#ffff00".utf8), "shape and color")
            }
        }
        for index in [0, 1, 2, 8, 9, 23, 24] {
            var invalid = fields
            for raw in ["", "-1", "xyz", "18446744073709551616"] {
                invalid[index] = raw
                try check(TmuxPane.State(bytes(invalid.joined(separator: ";"))) == nil, "invalid \(index) \(raw)")
            }
        }
        for invalid in [fields + ["text"], Array(fields.dropLast()), [""]] {
            try check(TmuxPane.State(bytes(invalid.joined(separator: ";"))) == nil, "wrong field count")
        }
    }

    private static func viewer() throws {
        for invalid in ["0x24,0,0,1", "65536x1,0,0,1", "1x1,0,0,1}"] {
            let viewer = TmuxViewer()
            func send(_ kind: DeviceControl.Event, _ data: String = "", _ id: UInt = 0) -> String? {
                viewer.receive(kind, id: id, bytes: bytes(data))
            }
            try check(send(.sessionChanged) == nil && send(.blockEnd) == nil, "startup")
            try check(send(.sessionChanged, "", 4) == "display-message -p '#{version}'\n", "version")
            try check(send(.blockEnd, " 3.4a\r\n")?.hasPrefix("list-windows") == true, "list windows")
            try check(viewer.version.elementsEqual("3.4a".utf8), "trimmed version")
            let two = "f8f9,80x24,0,0{40x24,0,0,1,40x24,40,0,2}"
            var command = send(.blockEnd, "$4 @7 80 24 " + two)
            try check(send(.layoutChange, two, 7) == nil, "queue must stay serialized")
            var rows = [String]()
            for id in [1, 2] {
                for option in ["-S - -E -1 ", "", "-a -S - -E -1 ", "-a "] {
                    try check(command == "capture-pane -p -e -q \(option)-t %\(id)\n", "capture \(command ?? "nil")")
                    command = send(.blockEnd, "\(id) \(option)")
                }
                rows.append("%\(id);15;2;1;bar;;0;0;9;4;0;1;0;0;0;0;0;0;0;0;0;0;1;0;23;8,16,40,80")
            }
            try check(command == "list-panes -F '" + TmuxPane.fields.map { "#{" + $0 + "}" }.joined(separator: ";") + "'\n", "state")
            try check(send(.blockEnd, rows.joined(separator: "\n")) == nil, "unexpected queued command")
            guard let pane = viewer.panes[2] else { throw ReplayError("second pane") }
            try check(pane.primary.visible.elementsEqual("2 ".utf8) && pane.alternate.visible.elementsEqual("2 -a ".utf8), "pane contents")
            try check(pane.primary.cursor?.x == 15 && pane.alternate.cursor?.y == 4 && pane.state?.tabs == [8, 16], "registers")
            try check(send(.output, "hello", 2) == nil && pane.output.elementsEqual("hello".utf8), "live data")
            let changed = checked("80x24,0,0{40x24,0,0,2,40x24,40,0,3}")
            try check(send(.layoutChange, changed, 7)?.hasPrefix("capture-pane") == true, "new pane")
            try check(viewer.panes[2] === pane && viewer.panes[1] == nil, "pane identity")
            try check(send(.windowAdd) == nil && send(.sessionChanged, "", 6)?.hasPrefix("list-windows") == true, "session replacement")
            try check(viewer.panes.isEmpty && viewer.windows.isEmpty && viewer.sessionID == 6, "stale state")
            _ = send(.blockEnd, "$6 @7 80 24 " + two)
            try check(send(.layoutChange, checked(invalid), 7) == nil && viewer.panes.isEmpty, "invalid layout")
            try check(send(.windowAdd) == nil, "stopped viewer")
        }
    }

    static func run() throws {
        try layouts()
        try state()
        try viewer()
        try TmuxNotifications.run()
    }
}

private extension TmuxRegression {
    static let valid = [
        "80x24,0,0,42",
        "40x12,10,5,7",
        "1920x1080,100,200,999",
        "80x24,0,0{40x24,0,0,1,40x24,40,0,2}",
        "80x24,0,0[80x12,0,0,1,80x12,0,12,2]",
        "120x24,0,0{40x24,0,0,1,40x24,40,0,2,40x24,80,0,3}",
        "80x24,0,0[80x12,0,0,1,80x12,0,12{40x12,0,12,2,40x12,40,12,3}]",
        "80x24,0,0{40x24,0,0,1,40x24,40,0[40x12,40,0,2,40x12,40,12,3]}",
        "80x24,0,0{40x24,0,0[40x12,0,0,1,40x12,0,12,2],40x24,40,0,3}",
    ]
    static let invalid = [
        "",
        "x24,0,0,1",
        "80x,0,0,1",
        "0x24,0,0,1",
        "80x0,0,0,1",
        "80x24,0,0{40x24,0,0,1,0x24,40,0,2}",
        "80x24,0,0[80x12,0,0,1,80x0,0,13,2]",
        "80x24,,0,1",
        "80x24,0,,1",
        "80x24,0,0,",
        "abcx24,0,0,1",
        "80x24,0,0,abc",
        "80x24,0,0{40x24,0,0,1",
        "80x24,0,0[40x24,0,0,1",
        "80x24,0,0{40x24,0,0,1]",
        "80x24,0,0[40x24,0,0,1}",
        "80x24,0,0,1extra",
        "8024,0,0,1",
        "80x24,0,0",
        "83x44,0,0[83x22,0,0,0,0x21,0,23,2]",
        "65536x1,0,0,1",
        "1x65536,0,0,1",
        "80x24,0,0,9999999999999999999999999999999999",
    ]
}
