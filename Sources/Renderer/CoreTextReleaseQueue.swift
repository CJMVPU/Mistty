import CoreText
import Dispatch
import Synchronization

/// One serial utility queue per app font set. Dispatch borrows a system thread
/// only while there is work. Closing a shaper waits on that shaper's group.
nonisolated final class CoreTextReleaseQueue: Sendable {
    static let capacity = 64
    private struct State: Sendable {
        var outstanding = 0
        var closed = false
    }
    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "com.Mistty.renderer.coretext-release", qos: .utility)

    func close() {
        state.withLock { $0.closed = true }
    }

    /// Counts both queued and executing batches. A full or closed queue gives
    /// ownership back to the submitting renderer for immediate disposal.
    func submit(group: DispatchGroup, _ dispose: @escaping @Sendable () -> Void) -> Bool {
        let accepted = state.withLock { state in
            guard !state.closed, state.outstanding < Self.capacity else { return false }
            state.outstanding += 1
            return true
        }
        guard accepted else { return false }
        queue.async(group: group, qos: .utility, flags: .enforceQoS) { [self] in
            autoreleasepool(invoking: dispose)
            state.withLock { $0.outstanding -= 1 }
        }
        return true
    }
}

/// Owned by a single shaper. Only sealed batches cross to the release queue;
/// none of their references borrow storage from the renderer.
nonisolated final class CoreTextReleaseClient {
    static let runsPerBatch = 64

    /// The submitting shaper transfers this allocation to exactly one disposer.
    /// Destruction happens inside the group operation, before its barrier opens.
    private struct Batch: @unchecked Sendable {
        let objects: UnsafeMutablePointer<AnyObject>
        var count = 0

        func dispose() {
            objects.deinitialize(count: count)
            free(objects)
        }
    }

    private let service: CoreTextReleaseQueue
    private let group = DispatchGroup()
    private let allocate: (Int) -> UnsafeMutableRawPointer?
    private var current: Batch?

    init(service: CoreTextReleaseQueue, allocate: @escaping (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) {
        self.service = service
        self.allocate = allocate
    }

    func append(_ text: CFString, _ attributed: CFAttributedString, _ typesetter: CTTypesetter, _ line: CTLine) {
        guard let destination = reserve(4) else { return }
        destination.initialize(to: text)
        (destination + 1).initialize(to: attributed)
        (destination + 2).initialize(to: typesetter)
        (destination + 3).initialize(to: line)
        if current!.count == Self.runsPerBatch * 4 { endFrame() }
    }

    /// Cache misses and grid invalidations can also retire individual font
    /// descriptors, fonts or attribute dictionaries into the same batch.
    func append(_ object: AnyObject) {
        guard let destination = reserve(1) else { return }
        destination.initialize(to: object)
        if current!.count == Self.runsPerBatch * 4 { endFrame() }
    }

    private func reserve(_ count: Int) -> UnsafeMutablePointer<AnyObject>? {
        let capacity = Self.runsPerBatch * 4
        if let current, current.count + count > capacity { endFrame() }
        if current == nil {
            guard let memory = allocate(capacity * MemoryLayout<AnyObject>.stride) else { return nil }
            current = Batch(objects: memory.bindMemory(to: AnyObject.self, capacity: capacity))
        }
        let destination = current!.objects + current!.count
        current!.count += count
        return destination
    }

    func endFrame() {
        guard let batch = current else { return }
        current = nil
        if !service.submit(group: group, { batch.dispose() }) {
            autoreleasepool { batch.dispose() }
        }
    }

    deinit {
        endFrame()
        group.wait()
    }
}
