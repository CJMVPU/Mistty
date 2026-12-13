// Notification fields are byte ranges. Pane output, window names, and client
// names may contain arbitrary bytes, including spaces and invalid UTF-8.
nonisolated struct TmuxControl {
    typealias Bytes = Slice<UnsafeBufferPointer<UInt8>>
    private let command: Bytes
    private let arguments: Bytes
    private let line: Bytes
    private let hasArguments: Bool

    init(_ data: UnsafeBufferPointer<UInt8>) {
        line = data.last == 13 ? data.dropLast() : data[...]
        let split = line.firstIndex(of: 32) ?? line.endIndex
        command = line[..<split]
        hasArguments = split < line.endIndex
        arguments = line[(hasArguments ? split + 1 : split)...]
    }

    var isBegin: Bool { command.elementsEqual("%begin".utf8) }

    private static func field(_ rest: inout Bytes) -> Bytes? {
        guard let space = rest.firstIndex(of: 32), space > rest.startIndex else { return nil }
        let value = rest[..<space]
        rest = rest[(space + 1)...]
        return value
    }

    private static func number(_ digits: Bytes, guardField: Bool = false) -> UInt? {
        var body = digits
        let negative = guardField && body.first == 45
        if guardField && (negative || body.first == 43) { body = body.dropFirst() }
        guard !body.isEmpty, body.first != 95, body.last != 95 else { return nil }
        var value: UInt = 0
        for byte in body {
            if guardField && byte == 95 { continue }
            guard byte >= 48, byte <= 57 else { return nil }
            let (scaled, mulOverflow) = value.multipliedReportingOverflow(by: 10)
            let (result, addOverflow) = scaled.addingReportingOverflow(UInt(byte - 48))
            if mulOverflow || addOverflow { return nil }
            value = result
        }
        return negative && value != 0 ? nil : value
    }

    private static func id(_ bytes: Bytes?, _ marker: UInt8) -> UInt? {
        guard let bytes, bytes.first == marker else { return nil }
        return number(bytes.dropFirst())
    }

    private static func event(_ kind: DeviceControl.Event, id: UInt = 0, pane: UInt = 0,
                              _ first: Bytes? = nil, _ second: Bytes? = nil, _ third: Bytes? = nil) -> DeviceControlEvent {
        func range(_ bytes: Bytes?) -> ControlByteRange {
            .init(start: bytes?.startIndex ?? 0, length: bytes?.count ?? 0)
        }
        return .init(id: id, pane: pane, first: range(first), second: range(second), third: range(third), kind: kind.rawValue)
    }

    func notification() -> DeviceControlEvent {
        var rest = arguments
        if command.elementsEqual("%output".utf8) {
            guard let id = Self.id(Self.field(&rest), 37), !rest.isEmpty else { return Self.event(.none) }
            return Self.event(.output, id: id, rest)
        }
        if command.elementsEqual("%session-changed".utf8) {
            guard let id = Self.id(Self.field(&rest), 36), !rest.isEmpty else { return Self.event(.none) }
            return Self.event(.sessionChanged, id: id, rest)
        }
        if command.elementsEqual("%sessions-changed".utf8) {
            return hasArguments ? Self.event(.malformedNotification, command, line) : Self.event(.sessionsChanged)
        }
        if command.elementsEqual("%layout-change".utf8) {
            guard let id = Self.id(Self.field(&rest), 64), let layout = Self.field(&rest),
                  let visible = Self.field(&rest) else { return Self.event(.none) }
            return Self.event(.layoutChange, id: id, layout, visible, rest)
        }
        if command.elementsEqual("%window-add".utf8) {
            guard let id = Self.id(rest, 64) else { return Self.event(.none) }
            return Self.event(.windowAdd, id: id)
        }
        if command.elementsEqual("%window-renamed".utf8) {
            guard let id = Self.id(Self.field(&rest), 64), !rest.isEmpty else { return Self.event(.none) }
            return Self.event(.windowRenamed, id: id, rest)
        }
        if command.elementsEqual("%window-pane-changed".utf8) {
            guard let window = Self.id(Self.field(&rest), 64), let pane = Self.id(rest, 37) else { return Self.event(.none) }
            return Self.event(.windowPaneChanged, id: window, pane: pane)
        }
        if command.elementsEqual("%client-detached".utf8) {
            return rest.isEmpty ? Self.event(.none) : Self.event(.clientDetached, rest)
        }
        if command.elementsEqual("%client-session-changed".utf8) { return clientSession() }
        return Self.event(.unknownNotification, command)
    }

    private func clientSession() -> DeviceControlEvent {
        // Match the last valid " $id " boundary so client and session names can both contain spaces.
        for space in arguments.indices.reversed() where arguments[space] == 32 && space > arguments.startIndex {
            var tail = arguments[(space + 1)...]
            guard tail.first == 36, let id = Self.id(Self.field(&tail), 36), !tail.isEmpty else { continue }
            return Self.event(.clientSessionChanged, id: id, arguments[..<space], tail)
        }
        return Self.event(.none)
    }

    static func blockEnd(_ data: UnsafeBufferPointer<UInt8>, lineStart: Int) -> DeviceControlEvent? {
        var line = data[lineStart...]
        if line.last == 13 { line = line.dropLast() }
        func token() -> Bytes {
            line = line.drop(while: { $0 == 32 })
            let end = line.firstIndex(of: 32) ?? line.endIndex
            let word = line[..<end]
            line = line[end...]
            return word
        }
        let command = token()
        let kind: DeviceControl.Event
        if command.elementsEqual("%end".utf8) {
            kind = .blockEnd
        } else if command.elementsEqual("%error".utf8) {
            kind = .blockError
        } else {
            return nil
        }
        for _ in 0..<3 where number(token(), guardField: true) == nil { return nil }
        guard token().isEmpty else { return nil }
        var output = data[..<lineStart]
        while output.last == 10 || output.last == 13 { output = output.dropLast() }
        return event(kind, output)
    }
}
