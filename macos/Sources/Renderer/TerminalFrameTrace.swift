import Darwin
import Foundation
import Synchronization

/// Nonblocking producers enqueue static event names. Only the utility queue
/// formats records or writes the private per-surface CSV file.
nonisolated final class TerminalFrameTrace: @unchecked Sendable {
    private struct Record {
        let name: UnsafeBufferPointer<UInt8>
        let time: UInt64
        let a: UInt64
        let b: UInt64
        let c: UInt64
    }

    struct Tick {
        let sequence: UInt64
        let time = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let deadline: Double
        let prediction: Double
    }

    private static let serial = Atomic<UInt64>(0)

    /// A nil directory disables tracing before performing any filesystem operation.
    static func open(directory: UnsafeBufferPointer<UInt8>?) -> TerminalFrameTrace? {
        guard let directory, directory.first == UInt8(ascii: "/"), !directory.contains(0) else { return nil }
        var path = directory.map { CChar(bitPattern: $0) }
        path.append(0)
        let folder = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return nil }
        let serial = Self.serial.wrappingAdd(1, ordering: .relaxed).oldValue
        let file = folder.appendingPathComponent("render-\(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))-\(serial).csv")
        let descriptor = file.withUnsafeFileSystemRepresentation { Darwin.open($0!, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600) }
        return descriptor >= 0 ? .init(descriptor: descriptor) : nil
    }

    private var lastTick: UInt64?
    private let lock = NSLock()
    private var records: [Record] = []
    private let dropped = Atomic<UInt64>(0)
    private let failed = Atomic<Bool>(false)
    private var closed = false
    private let file: FileHandle
    private let writer: DispatchQueue
    private let signal: DispatchSourceUserDataAdd
    private let revision = Atomic<UInt64>(0)

    init(descriptor: Int32, writer: DispatchQueue = DispatchQueue(label: "Mistty.frame-trace", qos: .utility)) {
        self.writer = writer
        file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        signal = DispatchSource.makeUserDataAddSource(queue: writer)
        records.reserveCapacity(288)
        signal.setEventHandler { [weak self] in self?.flush() }
        signal.activate()
    }

    func parsed(_ value: UInt64) { revision.store(value, ordering: .releasing) }

    func emit(_ bytes: UnsafeBufferPointer<UInt8>, _ a: UInt64, _ b: UInt64, _ c: UInt64) {
        guard !failed.load(ordering: .relaxed) else { return }
        guard lock.try() else {
            dropped.wrappingAdd(1, ordering: .relaxed)
            return
        }
        defer { lock.unlock() }
        guard !closed else { return }
        guard records.count < 256 else {
            dropped.wrappingAdd(1, ordering: .relaxed)
            return
        }
        records.append(.init(name: bytes, time: clock_gettime_nsec_np(CLOCK_UPTIME_RAW), a: a, b: b, c: c))
        if records.count == 64 { signal.add(data: 1) }
    }

    private static func nanoseconds(_ value: Double) -> UInt64 {
        value > 0 && value < 1e10 ? UInt64(value * 1e9) : 0
    }

    private func record(_ name: StaticString, time: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) {
        records.append(.init(name: .init(start: name.utf8Start, count: name.utf8CodeUnitCount), time: time, a: a, b: b, c: c))
        if records.count == 64 { signal.add(data: 1) }
    }

    // A PTY burst may fill all ordinary slots before its display tick. Reserve
    // 32 slots for correlated clock samples and never publish an orphan update.
    private func withClockSlots(_ count: Int, _ body: () -> Void) {
        guard !failed.load(ordering: .relaxed) else { return }
        guard lock.try() else {
            dropped.wrappingAdd(1, ordering: .relaxed)
            return
        }
        defer { lock.unlock() }
        guard !closed else { return }
        guard records.count + count <= 288 else {
            dropped.wrappingAdd(1, ordering: .relaxed)
            return
        }
        body()
    }

    func update(requests: UInt64, sequence: UInt64, duration: UInt64, tick: Tick?) {
        withClockSlots(tick == nil ? 1 : 2) {
            if let tick, lastTick != tick.sequence {
                record("metal_tick", time: tick.time, Self.nanoseconds(tick.deadline), Self.nanoseconds(tick.prediction), tick.sequence)
                lastTick = tick.sequence
            }
            record("compositor_update", time: clock_gettime_nsec_np(CLOCK_UPTIME_RAW), requests, sequence, duration)
        }
    }

    func emit(_ name: StaticString, _ a: UInt64, _ b: UInt64, _ c: UInt64) {
        emit(.init(start: name.utf8Start, count: name.utf8CodeUnitCount), a, b, c)
    }

    private func flush() {
        let batch = lock.withLock {
            let batch = records
            records = []
            records.reserveCapacity(288)
            return batch
        }
        guard !failed.load(ordering: .relaxed) else { return }
        let lost = dropped.exchange(0, ordering: .relaxed)
        var text = ""
        for r in batch {
            guard let name = String(bytes: r.name, encoding: .utf8) else { continue }
            text += "\(name),\(r.time),\(r.a),\(r.b),\(r.c)\n"
        }
        if lost != 0 { text += "trace_drop,\(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)),\(lost),0,0\n" }
        do {
            if !text.isEmpty { try file.write(contentsOf: Data(text.utf8)) }
        } catch {
            failed.store(true, ordering: .relaxed)
        }
    }

    func close() {
        lock.withLock { closed = true }
        signal.cancel()
        writer.sync {
            flush()
            try? file.close()
        }
    }

    func window(stage: UInt32, sequence: UInt64, time: Double, prediction: Double) {
        let time = Self.nanoseconds(time)
        switch stage {
        case 0:
            withClockSlots(1) {
                record("metal_tick", time: clock_gettime_nsec_np(CLOCK_UPTIME_RAW), time, Self.nanoseconds(prediction), sequence)
                lastTick = sequence
            }
        case 1: emit("metal_callback", time, sequence, 0)
        case 2: emit("present_submit", time, sequence, 0)
        case 3: emit("displayed", time, sequence, 0)
        case 4: emit("window_prepare", time, Self.nanoseconds(prediction), sequence)
        case 5: emit("window_lock", time, sequence, 0)
        case 6: emit("input_probe", time, sequence, 0)
        case 7: emit("input_ready", revision.load(ordering: .acquiring), sequence, 0)
        case 8: emit("clock_callback", time, sequence, UInt64(prediction))
        case 9: emit("clock_state", time, sequence, UInt64(prediction))
        case 11: emit("clock_skip", time, sequence, UInt64(prediction))
        case 12: emit("clock_target", time, Self.nanoseconds(prediction), sequence)
        case 13: emit("experiment_phase", time, sequence, UInt64(prediction))
        case 15: emit("clock_wake", time, sequence, 0)
        case 17: emit("window_gpu_first", time, Self.nanoseconds(prediction), sequence)
        case 18: emit("window_gpu_last", time, Self.nanoseconds(prediction), sequence)
        case 19: emit("window_enqueue", time, sequence, 0)
        default: break
        }
    }
}
