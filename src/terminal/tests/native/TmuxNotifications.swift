import Foundation

enum TmuxNotifications {
    private struct Notice: Equatable {
        let kind: DeviceControl.Event
        let id, pane: UInt
        let first, second, third: [UInt8]

        init(_ kind: DeviceControl.Event, _ id: UInt = 0, _ value: String = "", _ second: String = "",
             _ third: String = "", pane: UInt = 0, suffix: [UInt8] = []) {
            self.kind = kind
            self.id = id
            self.pane = pane
            first = Array(value.utf8) + suffix
            self.second = Array(second.utf8)
            self.third = Array(third.utf8)
        }

        init(_ event: DeviceControlEvent, _ bytes: UnsafeMutablePointer<UInt8>) {
            func read(_ range: ControlByteRange) -> [UInt8] {
                Array(UnsafeBufferPointer(start: bytes + range.start, count: range.length))
            }
            kind = .init(rawValue: event.kind)!
            id = event.id
            pane = event.pane
            first = read(event.first)
            second = read(event.second)
            third = read(event.third)
        }
    }

    private static func parse(_ input: [UInt8], chunk: Int) throws -> [Notice] {
        var storage = DeviceControlStorage()
        return try withUnsafeMutablePointer(to: &storage) { state in
            defer { free(state.pointee.bytes) }
            let device = DeviceControl(state: state, allocator: UnsafeMutableRawPointer(state)) { _, state, size in
                guard let state else { return false }
                if size == 0 {
                    free(state.pointee.bytes)
                    state.pointee.bytes = nil
                    state.pointee.capacity = 0
                } else if size > state.pointee.capacity {
                    guard let bytes = realloc(state.pointee.bytes, size) else { return false }
                    state.pointee.bytes = bytes.assumingMemoryBound(to: UInt8.self)
                    state.pointee.capacity = size
                }
                return true
            }
            let entry = [UInt16(1000)].withUnsafeBufferPointer {
                device.begin(.init(start: nil, count: 0), params: $0, final: 0x70)
            }
            try check(entry == .enter, "DCS 1000p")
            var result = [Notice]()
            try input.withUnsafeBufferPointer { bytes in
                var cursor = 0
                while cursor < bytes.count {
                    var event = DeviceControlEvent()
                    let slice = UnsafeBufferPointer(rebasing: bytes[cursor..<min(cursor + chunk, bytes.count)])
                    let consumed = device.read(slice, limit: 65536, event: &event)
                    try check(consumed > 0 && consumed <= slice.count, "tmux parser progress")
                    if event.kind != DeviceControl.Event.none.rawValue {
                        result.append(Notice(event, state.pointee.bytes!))
                    }
                    cursor += consumed
                }
            }
            var exit = DeviceControlEvent()
            device.finish(&exit)
            try check(exit.kind == DeviceControl.Event.exit.rawValue, "DCS exit")
            return result
        }
    }

    static func run() throws {
        var stream = [UInt8]()
        var expected = [Notice]()
        func add(_ line: String, _ value: Notice) {
            stream += line.utf8
            stream.append(10)
            expected.append(value)
        }
        for word in ["end", "error"] {
            for text in ["", "hello\nworld", "%end not really\nhello", "%error not really\nhello",
                         "%end 1 1 1 trailing\nhello", "%end foo bar baz\nhello"] {
                add("%begin 1578922740 269 1\n\(text)\n%\(word) 1578922740 269 1", .init(word == "end" ? .blockEnd : .blockError, 0, text))
            }
        }
        add("%output %42 foo bar baz", .init(.output, 42, "foo bar baz"))
        stream += "%output %7  hello\\033".utf8
        stream += [255, 32, 10]
        expected.append(.init(.output, 7, " hello\\033", suffix: [255, 32]))
        add("%session-changed $42 foo", .init(.sessionChanged, 42, "foo"))
        add("%sessions-changed", .init(.sessionsChanged))
        add("%sessions-changed\r", .init(.sessionsChanged))
        add("%layout-change @1 layout visible ", .init(.layoutChange, 1, "layout", "visible"))
        add("%layout-change @2 layout visible *-", .init(.layoutChange, 2, "layout", "visible", "*-"))
        add("%window-renamed @7  工作 窗口 ", .init(.windowRenamed, 7, " 工作 窗口 "))
        add("%window-pane-changed @42 %2", .init(.windowPaneChanged, 42, pane: 2))
        add("%client-detached /dev/pts/1", .init(.clientDetached, 0, "/dev/pts/1"))
        add("%client-session-changed client name $1 first $2 final name ",
            .init(.clientSessionChanged, 2, "client name $1 first", "final name "))
        for line in malformed { add(line + "\n%window-add @2\r", .init(.windowAdd, 2)) }
        for size in [1, 2, 17, stream.count] {
            let result = try parse(stream, chunk: size)
            try check(result == expected, "DCS chunk \(size), count \(result.count), first difference " +
                      "\(zip(result, expected).first { $0 != $1 }.map { String(describing: $0) } ?? "length")")
        }
    }
}

private extension TmuxNotifications {
    static let malformed = [
        "%output",
        "%output %1",
        "%output %1 ",
        "%output @1 data",
        "%session-changed $1",
        "%session-changed $1 ",
        "%window-add @",
        "%window-add @-1",
        "%window-add @+1",
        "%window-add @1_0",
        "%window-add @99999999999999999999999999999999",
        "%window-add @1 extra",
        "%window-add  @1",
        "%window-renamed @1 ",
        "%window-pane-changed @1 %2 extra",
        "%window-pane-changed @1 @2",
        "%client-detached ",
        "%client-session-changed client $x name",
        "%client-session-changed client $1 ",
        "%layout-change @1 layout visible",
        "%layout-change @1  visible flags",
    ]
}
