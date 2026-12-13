import Synchronization
import Testing
@testable import Ghostty

struct TerminalSearchTests {
    // Search both physical portions of the ring and every possible join
    // between them. Byte folding must leave punctuation and UTF-8 literal.
    @Test func matchAcrossEverySplit() {
        let samples: [(String, String, Int)] = [
            ("0000000000000000@AB[z]1234567", "ab[Z]", 17),
            ("0000000000000000@AB[z]1234567", "ab{z}", -1),
            ("1234567目录abCdE", "目录AbC", 7),
            ("123456789Àbcd", "àBC", -1),
            (String(repeating: "a", count: 270) + "Z", String(repeating: "A", count: 257) + "z", 13),
        ]
        for (source, query, expected) in samples {
            let bytes = Array(source.utf8)
            let needle = Array(query.utf8)
            var skips = [UInt8](repeating: 0, count: 256)
            needle.withUnsafeBufferPointer { pattern in
                guard let patternStart = pattern.baseAddress else { return }
                prepareTerminalSearch(patternStart, pattern.count, &skips)
                bytes.withUnsafeBufferPointer { data in
                    for split in 0...data.count {
                        let result = findTerminalSearch(
                            data.baseAddress, split, data.baseAddress?.advanced(by: split), data.count - split,
                            patternStart, pattern.count, skips
                        )
                        #expect(result == expected)
                    }
                }
            }
        }
    }

    @Test func workerCoalescesSignalsAndStopsSynchronously() async throws {
        let probe = SearchWorkerProbe()
        let worker = TerminalSearchWorker()
        for _ in 0..<1_000 { worker.notify() }
        worker.start { event in probe.receive(event) }
        let deadline = ContinuousClock.now + .seconds(3)
        while !probe.events.withLock({ $0.refresh == 1 && $0.steps >= 8 }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        worker.stop()
        let counts = probe.events.withLock { $0 }
        #expect(counts.mailbox == 1)
        #expect(counts.refresh == 1)
        #expect(counts.steps >= 8)
        #expect(counts.quit == 1)
    }
}

private nonisolated final class SearchWorkerProbe: Sendable {
    struct Counts: Sendable {
        var mailbox = 0
        var refresh = 0
        var steps = 0
        var quit = 0
    }
    let events = Mutex(Counts())

    func receive(_ event: TerminalSearchWorkerEvent) -> Bool {
        events.withLock { counts in
            switch event {
            case .mailbox:
                counts.mailbox += 1
                return true
            case .step:
                counts.steps += 1
                return counts.steps < 8
            case .refresh:
                counts.refresh += 1
            case .quit:
                counts.quit += 1
            }
            return false
        }
    }
}
