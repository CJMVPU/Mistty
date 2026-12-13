import Synchronization

/// Only the search queue mutates the index or consumes navigation commands.
/// The main actor owns the session and joins the queue before releasing the grid.
nonisolated final class SessionSearch: @unchecked Sendable {
    struct Status: Equatable, Sendable {
        let total: UInt
        let selected: UInt?
    }

    private let channel: SessionGrid
    private let redraw: @Sendable () -> Void
    private let wake: @Sendable () -> Void
    private let worker = TerminalSearchWorker()
    private let requests: SearchRequestQueue
    private let pending = Mutex<Status?>(nil)
    private var previous: Status?
    private var index: TerminalSearchIndex?
    private var navigation = ArraySlice<Int8>()
    private var stalled = false

    init(channel: SessionGrid, redraw: @escaping @Sendable () -> Void, wake: @escaping @Sendable () -> Void) {
        self.channel = channel
        self.redraw = redraw
        self.wake = wake
        requests = SearchRequestQueue()
        channel.lock.search.subscribe(worker)
        worker.start { [weak self] event in self?.handle(event) ?? false }
    }

    func submit(_ kind: SearchRequestKind, text: UnsafeRawPointer?, count: Int) -> SurfaceSearchResult {
        let result = requests.push(kind, text, count)
        if result == .performed { worker.notify() }
        return result
    }

    func stop() {
        channel.lock.search.subscribe(nil)
        requests.close()
        worker.stop()
    }

    func take() -> Status? {
        pending.withLock { value in
            defer { value = nil }
            return value
        }
    }

    private func handle(_ event: TerminalSearchWorkerEvent) -> Bool {
        switch event {
        case .mailbox:
            _ = requests.drain { kind, bytes, length in
                if kind == .query {
                    let query = UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: length)
                    guard let fresh = TerminalSearchIndex(query: query) else { return 1 }
                    navigation.removeAll(keepingCapacity: true)
                    previous = nil
                    stalled = false
                    channel.read {
                        index?.close(channel.grid)
                        fresh.refresh(channel.grid)
                    }
                    index = fresh
                } else {
                    navigation.append(kind == .next ? 1 : -1)
                }
                return 0
            }
            // Navigation must see a screen switch or resize immediately,
            // even while its normal 24 ms refresh is still pending.
            if !navigation.isEmpty, channel.lock.search.consume(), let index {
                stalled = false
                channel.read { index.refresh(channel.grid) }
            }
            if requests.count > 0 { worker.notify() }
            return channel.lock.search.pending
        case .refresh:
            if channel.lock.search.consume(), let index {
                stalled = false
                channel.read { index.refresh(channel.grid) }
            }
        case .step:
            return step()
        case .quit:
            channel.read { index?.close(channel.grid) }
            index = nil
            publish([], [])
        }
        return false
    }

    private func step() -> Bool {
        guard let index, !stalled else { return false }
        if !index.complete {
            guard let extra = channel.read({ index.capture(channel.grid) }) else {
                stalled = true
                return false
            }
            index.scan(overlap: extra)
            if index.complete { channel.read { index.finish(channel.grid) } }
        }
        if index.complete && !navigation.isEmpty {
            let applied = channel.read {
                guard index.isCurrent(channel.grid) else {
                    index.refresh(channel.grid)
                    return false
                }
                return index.navigate(navigation[navigation.startIndex], grid: channel.grid) || index.total == 0
            }
            if applied {
                navigation.removeFirst()
                if navigation.isEmpty { navigation = [] }
            } else if index.complete {
                stalled = true
                return false
            }
        }
        if index.needsPaint {
            let result = index.paint()
            publish(result.matches, result.selected)
        }
        // Never replace a completed count with a partial count while
        // rebuilding the active page or switching screens.
        guard index.complete || previous == nil else { return true }
        let status = Status(total: UInt(index.total), selected: index.selected.map(UInt.init))
        if status != previous {
            previous = status
            let notify = pending.withLock { value in
                defer { value = status }
                return value == nil
            }
            if notify { wake() }
        }
        return !index.complete || !navigation.isEmpty
    }

    private func publish(_ matches: [SearchPaintChunk], _ selection: [SearchPaintChunk]) {
        channel.highlights.publish(.init(matches: matches, selected: selection))
        redraw()
    }
}
