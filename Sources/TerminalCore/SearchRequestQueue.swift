import Darwin
import Synchronization

nonisolated enum SearchRequestKind: UInt8 { case query, next, previous }

/// Producers copy each query directly into queue-owned storage. Replacing the
/// last pending query preserves intervening navigation commands and their order.
nonisolated final class SearchRequestQueue {
    private struct Node {
        var previous: UnsafeMutablePointer<Node>?
        var next: UnsafeMutablePointer<Node>?
        let capacity: Int
        var count: Int
        let kind: SearchRequestKind
    }
    private typealias Link = UnsafeMutablePointer<Node>

    // The consumer has sole ownership after both links have been cleared.
    private struct RemovedNode: @unchecked Sendable { let pointer: Link }

    private struct State: @unchecked Sendable {
        var head: Link?
        var tail: Link?
        var count = 0
        var closed = false
    }

    private let state = Mutex(State())
    private let allocate: (Int) -> UnsafeMutableRawPointer?

    init(allocate: @escaping (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) {
        self.allocate = allocate
    }

    private func bytes(_ node: Link) -> UnsafeMutableRawPointer {
        UnsafeMutableRawPointer(node).advanced(by: MemoryLayout<Node>.stride)
    }

    private func release(_ address: UnsafeMutableRawPointer) {
        let node = address.assumingMemoryBound(to: Node.self)
        node.deinitialize(count: 1)
        free(address)
    }

    func close() { state.withLock { $0.closed = true } }

    func push(_ kind: SearchRequestKind, _ text: UnsafeRawPointer?, _ count: Int) -> SurfaceSearchResult {
        state.withLock { state in
            guard !state.closed else { return .stopped }
            guard count >= 0, count == 0 || (text != nil && kind == .query) else { return .unchanged }
            let replace = kind == .query && state.tail?.pointee.kind == .query
            if replace, let tail = state.tail, count <= tail.pointee.capacity {
                if let text, count > 0 { bytes(tail).copyMemory(from: text, byteCount: count) }
                tail.pointee.count = count
                return .performed
            }
            let capacity = kind == .query ? max(32, count) : 0
            guard capacity <= Int.max - MemoryLayout<Node>.stride,
                  let raw = allocate(MemoryLayout<Node>.stride + capacity) else { return .outOfMemory }
            let node = raw.bindMemory(to: Node.self, capacity: 1)
            let previous = replace ? state.tail?.pointee.previous : state.tail
            node.initialize(to: Node(previous: previous, next: nil, capacity: capacity, count: count, kind: kind))
            if let text, count > 0 { bytes(node).copyMemory(from: text, byteCount: count) }
            if let previous { previous.pointee.next = node } else { state.head = node }
            if replace, let tail = state.tail {
                release(UnsafeMutableRawPointer(tail))
            } else {
                state.count += 1
            }
            state.tail = node
            return .performed
        }
    }

    var count: Int { state.withLock { $0.count } }

    private func take() -> RemovedNode? {
        state.withLock { state in
            guard let node = state.head else { return nil }
            state.head = node.pointee.next
            if let next = state.head { next.pointee.previous = nil } else { state.tail = nil }
            state.count -= 1
            node.pointee.previous = nil
            node.pointee.next = nil
            return RemovedNode(pointer: node)
        }
    }

    /// Limit each wake so a stream of new requests cannot starve refresh or
    /// shutdown. Navigation is committed only after its preceding query succeeds.
    func drain(_ receive: (SearchRequestKind, UnsafeRawPointer, Int) -> UInt16) -> UInt16 {
        func deliver(_ node: Link) -> UInt16 {
            let result = receive(node.pointee.kind, bytes(node), node.pointee.count)
            release(UnsafeMutableRawPointer(node))
            return result
        }
        var query: Link?
        for _ in 0..<min(32, count) {
            guard let node = take()?.pointer else { break }
            if node.pointee.kind == .query {
                if let query { release(UnsafeMutableRawPointer(query)) }
                query = node
                continue
            }
            if let pending = query {
                let error = deliver(pending)
                query = nil
                if error != 0 {
                    release(UnsafeMutableRawPointer(node))
                    return error
                }
            }
            let error = deliver(node)
            if error != 0 { return error }
        }
        return query.map(deliver) ?? 0
    }

    deinit {
        state.withLock { state in
            while let current = state.head {
                state.head = current.pointee.next
                release(UnsafeMutableRawPointer(current))
            }
        }
    }
}
