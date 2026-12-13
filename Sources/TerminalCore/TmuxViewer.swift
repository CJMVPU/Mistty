/// The PTY reader owns a viewer for the duration of one DCS 1000p string.
/// Replies are untagged, so only the head command may be in flight.
nonisolated final class TmuxViewer {
    typealias Bytes = ArraySlice<UInt8>
    struct Window {
        let id, width, height: UInt
        var layout: TmuxLayout
    }

    private enum Command {
        case version, windows, state
        case capture(UInt, alternate: Bool, history: Bool)

        var line: String {
            switch self {
            case .version: "display-message -p '#{version}'\n"
            case .windows: "list-windows -F '#{session_id} #{window_id} #{window_width} #{window_height} #{window_layout}'\n"
            case .state: "list-panes -F '" + TmuxPane.fields.map { "#{" + $0 + "}" }.joined(separator: ";") + "'\n"
            case let .capture(id, alternate, history):
                "capture-pane -p -e -q " + (alternate ? "-a " : "") + (history ? "-S - -E -1 " : "") + "-t %\(id)\n"
            }
        }
    }

    private enum Phase { case startup, session, ready, stopped }
    private var phase = Phase.startup
    private var queue = ArraySlice<Command>()
    private(set) var windows: [Window] = []
    private(set) var panes: [UInt: TmuxPane] = [:]
    private(set) var sessionID: UInt?
    private(set) var version: [UInt8] = []

    func receive(_ kind: DeviceControl.Event, id: UInt, bytes: Bytes) -> String? {
        if kind == .exit { phase = .stopped }
        switch phase {
        case .stopped: return nil
        case .startup:
            if kind == .blockEnd || kind == .blockError { phase = .session }
            return nil
        case .session:
            guard kind == .sessionChanged else { return nil }
            phase = .ready
            sessionID = id
            queue = [.version, .windows]
            return queue.first?.line
        case .ready: break
        }

        var advance = queue.isEmpty
        switch kind {
        case .blockEnd, .blockError:
            if let command = queue.popFirst(), !complete(command, bytes) { return stop() }
            advance = true
        case .sessionChanged:
            windows.removeAll()
            panes.removeAll()
            sessionID = id
            queue = [.windows]
            advance = true
        case .windowAdd: queue.append(.windows)
        case .layoutChange:
            guard let index = windows.firstIndex(where: { $0.id == id }) else { return nil }
            guard let layout = TmuxLayout(bytes) else { return stop() }
            windows[index].layout = layout
            synchronize()
        case .output:
            if let pane = panes[id], !pane.append(bytes) { queueCapture(id); queue.append(.state) }
        default: break
        }
        return advance ? queue.first?.line : nil
    }

    private func stop() -> String? {
        phase = .stopped
        queue = []
        windows.removeAll()
        panes.removeAll()
        return nil
    }

    private func complete(_ command: Command, _ bytes: Bytes) -> Bool {
        switch command {
        case .version:
            let line = Self.trim(bytes)
            if line.contains(32) { return false }
            if !line.isEmpty { version = Array(line) }
        case .windows:
            var next: [Window] = []
            for raw in bytes.split(separator: 10) {
                let line = Self.trim(raw)
                if line.isEmpty { continue }
                let fields = line.split(separator: 32, maxSplits: 4, omittingEmptySubsequences: false)
                guard fields.count == 5, fields[0].first == 36, Self.number(fields[0].dropFirst()) != nil,
                      fields[1].first == 64, let id = Self.number(fields[1].dropFirst()),
                      let width = Self.number(fields[2]), let height = Self.number(fields[3]),
                      let layout = TmuxLayout(fields[4]) else { return false }
                next.append(.init(id: id, width: width, height: height, layout: layout))
            }
            windows = next
            synchronize()
        case .state:
            for raw in bytes.split(separator: 10) {
                let line = Self.trim(raw)
                if line.isEmpty { continue }
                guard let state = TmuxPane.State(line) else { return false }
                panes[state.id]?.restore(state)
            }
        case let .capture(id, alternate, history):
            panes[id]?.capture(bytes, alternate: alternate, history: history)
        }
        return true
    }

    private func queueCapture(_ id: UInt) {
        for alternate in [false, true] {
            queue.append(.capture(id, alternate: alternate, history: true))
            queue.append(.capture(id, alternate: alternate, history: false))
        }
    }

    private func synchronize() {
        var next: [UInt: TmuxPane] = [:]
        var added = false
        for window in windows {
            for node in window.layout.nodes {
                guard case let .pane(id) = node.content, next[id] == nil else { continue }
                if let pane = panes[id] {
                    pane.frame = node
                    next[id] = pane
                } else {
                    next[id] = TmuxPane(node)
                    queueCapture(id)
                    added = true
                }
            }
        }
        panes = next
        if added { queue.append(.state) }
    }

    private static func trim(_ raw: Bytes) -> Bytes {
        var line = raw
        while let first = line.first, first == 9 || first == 13 || first == 32 || first == 10 { line.removeFirst() }
        while let last = line.last, last == 9 || last == 13 || last == 32 || last == 10 { line.removeLast() }
        return line
    }

    static func number(_ value: Bytes) -> UInt? {
        guard let text = String(validating: value, as: UTF8.self) else { return nil }
        return UInt(text)
    }
}
