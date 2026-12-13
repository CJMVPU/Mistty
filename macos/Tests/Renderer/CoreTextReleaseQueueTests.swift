import CoreText
import Foundation
import Synchronization
import Testing
@testable import Ghostty

struct CoreTextReleaseQueueTests {
    private final class ReleaseCount: Sendable {
        let total = Mutex(0)
        var value: Int { total.withLock { $0 } }
    }

    private final class Probe: Sendable {
        let released: ReleaseCount
        init(_ released: ReleaseCount) { self.released = released }
        deinit { released.total.withLock { $0 += 1 } }
    }

    private func shape(_ client: CoreTextReleaseClient, released: ReleaseCount) {
        let text = "字a" as CFString
        let attributed = CFAttributedStringCreate(nil, text, nil)!
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let line = CTTypesetterCreateLine(typesetter, CFRange(location: 0, length: 0))
        client.append(text, attributed, typesetter, line)
        // Core Text caches recently used attributed strings. A separate object
        // in the same pool observes the client's own release deterministically.
        client.append(Probe(released))
    }

    @Test func acceptedBatchesDrainBeforeShaperDestruction() async throws {
        let service = CoreTextReleaseQueue(), gate = DispatchSemaphore(value: 0)
        let completed = ReleaseCount()
        let group = DispatchGroup()
        let qos = Mutex<qos_class_t?>(nil)
        try #require(service.submit(group: group) {
            qos.withLock { $0 = qos_class_self() }
            _ = gate.wait(timeout: .now() + 5)
        })
        defer { gate.signal() }
        let deadline = ContinuousClock.now + .seconds(2)
        while qos.withLock({ $0 == nil }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(qos.withLock { $0 } == QOS_CLASS_UTILITY)

        var client: CoreTextReleaseClient? = .init(service: service)
        for _ in 0...CoreTextReleaseClient.runsPerBatch { shape(client!, released: completed) }
        client!.endFrame()
        #expect(completed.value == 0)
        // An unused client can close while another client's accepted work is blocked.
        do {
            let idle = CoreTextReleaseClient(service: service)
            withExtendedLifetime(idle) {}
        }
        gate.signal()
        client = nil
        #expect(completed.value == CoreTextReleaseClient.runsPerBatch + 1)
    }

    @Test func fullClosedAndUnallocatedBatchesReleaseOnProducer() async throws {
        let service = CoreTextReleaseQueue(), group = DispatchGroup()
        let gate = DispatchSemaphore(value: 0)
        try #require(service.submit(group: group) {
            _ = gate.wait(timeout: .now() + 5)
        })
        defer { gate.signal() }
        for _ in 1..<CoreTextReleaseQueue.capacity {
            try #require(service.submit(group: group) {})
        }
        #expect(!service.submit(group: group) {})
        let completed = ReleaseCount()
        let client = CoreTextReleaseClient(service: service)
        shape(client, released: completed)
        client.endFrame()
        #expect(completed.value == 1)
        gate.signal()
        await withCheckedContinuation { continuation in
            group.notify(queue: .global(qos: .utility)) { @Sendable in continuation.resume() }
        }
        service.close()
        shape(client, released: completed)
        client.endFrame()
        #expect(completed.value == 2)

        let unallocated = CoreTextReleaseClient(service: CoreTextReleaseQueue(), allocate: { _ in nil })
        shape(unallocated, released: completed)
        #expect(completed.value == 3)
    }
}
