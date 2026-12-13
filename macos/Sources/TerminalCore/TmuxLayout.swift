/// Flat preorder nodes avoid recursion on arbitrary-depth layouts from a PTY.
/// The path from a pane to its root retains every split and cell rectangle.
nonisolated struct TmuxLayout {
    struct Node: Equatable {
        enum Content: Equatable { case horizontal, vertical, pane(UInt) }
        let parent: Int?
        let width, height: UInt16
        let x, y: UInt
        let content: Content
    }
    let nodes: [Node]

    init?(_ input: ArraySlice<UInt8>) {
        guard input.count > 5, input[input.startIndex + 4] == 44 else { return nil }
        var rest = input.dropFirst(5)
        let checksum = rest.reduce(UInt16(0)) { (($0 >> 1) | ($0 << 15)) &+ UInt16($1) }
        let hex = Array("0123456789abcdef".utf8)
        for (index, byte) in input.prefix(4).enumerated() {
            guard hex[Int((checksum >> ((3 - index) * 4)) & 15)] == byte else { return nil }
        }

        var entries: [Node] = []
        var parent: Int?
        while !rest.isEmpty {
            guard let width = Self.number(&rest), let cols = UInt16(exactly: width), cols > 0,
                  rest.popFirst() == 120, let height = Self.number(&rest), let rows = UInt16(exactly: height), rows > 0,
                  rest.popFirst() == 44, let x = Self.number(&rest), rest.popFirst() == 44, let y = Self.number(&rest),
                  let marker = rest.popFirst() else { return nil }
            let content: Node.Content
            switch marker {
            case 123: content = .horizontal
            case 91: content = .vertical
            case 44:
                guard let id = Self.number(&rest) else { return nil }
                content = .pane(id)
            default: return nil
            }
            entries.append(.init(parent: parent, width: cols, height: rows, x: x, y: y, content: content))
            if marker != 44 {
                parent = entries.count - 1
                continue
            }
            while let index = parent {
                guard let delimiter = rest.popFirst() else { return nil }
                if delimiter == 44 { break }
                guard delimiter == (entries[index].content == .horizontal ? 125 : 93) else { return nil }
                parent = entries[index].parent
            }
            if parent == nil {
                guard rest.isEmpty else { return nil }
                nodes = entries
                return
            }
        }
        return nil
    }

    private static func number(_ input: inout ArraySlice<UInt8>) -> UInt? {
        var result: UInt = 0
        let start = input.startIndex
        while let byte = input.first, (48...57).contains(byte) {
            let (scaled, overflow) = result.multipliedReportingOverflow(by: 10)
            let (value, carry) = scaled.addingReportingOverflow(UInt(byte - 48))
            if overflow || carry { return nil }
            result = value
            input.removeFirst()
        }
        return input.startIndex == start ? nil : result
    }
}
