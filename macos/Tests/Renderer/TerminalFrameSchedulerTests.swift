import Dispatch
import Testing
@testable import Ghostty

struct TerminalFrameSchedulerTests {
    typealias Deadlines = TerminalFrameScheduler.Deadlines

    @Test nonisolated func continuousInputAndLateFramesPreserveTheEarliestImageDeadline() {
        var clock = Deadlines()
        let ms: UInt64 = 1_000_000
        clock.update(now: 0, imageDelay: 40, blinkInterval: nil, resetBlink: false)
        for time in UInt64(1)..<40 {
            clock.update(now: time * ms, imageDelay: 40 - time, blinkInterval: nil, resetBlink: false)
        }
        #expect(clock.next == 40 * ms)
        let early = clock.expire(at: 40 * ms - 1)
        #expect(!early)
        let due = clock.expire(at: 40 * ms)
        #expect(due)
        clock.update(now: 41 * ms, imageDelay: 0, blinkInterval: nil, resetBlink: false)
        #expect(clock.next == nil)
        #expect(clock.take(now: 42 * ms, blinkInterval: 600) == .image)
        #expect(clock.take(now: 42 * ms, blinkInterval: 600).isEmpty)
        clock.update(now: 42 * ms, imageDelay: 0, blinkInterval: nil, resetBlink: false)
        #expect(clock.next == 50 * ms)
        clock.update(now: 43 * ms, imageDelay: nil, blinkInterval: nil, resetBlink: false)
        clock.update(now: 44 * ms, imageDelay: .max, blinkInterval: nil, resetBlink: false)
        #expect(clock.next == .max)
        clock.update(now: 45 * ms, imageDelay: 12, blinkInterval: nil, resetBlink: false)
        #expect(clock.next == 57 * ms)
    }

    @Test nonisolated func blinkResetsFromInputAndCoalescesWithImageExpiry() {
        var clock = Deadlines()
        let ms: UInt64 = 1_000_000
        clock.update(now: 0, imageDelay: 90, blinkInterval: 50, resetBlink: false)
        clock.update(now: 40 * ms, imageDelay: 50, blinkInterval: 50, resetBlink: true)
        let superseded = clock.expire(at: 50 * ms)
        #expect(!superseded)
        let bothDue = clock.expire(at: 90 * ms)
        #expect(bothDue)
        #expect(clock.take(now: 92 * ms, blinkInterval: 50) == [.image, .blink])
        #expect(!clock.cursorVisible)
        #expect(clock.next == 142 * ms)
        let nextBlink = clock.expire(at: 142 * ms)
        #expect(nextBlink)
        // Hiding the surface discards even an already-posted event.
        clock.update(now: 143 * ms, imageDelay: nil, blinkInterval: nil, resetBlink: false)
        #expect(clock.take(now: 144 * ms, blinkInterval: 50).isEmpty)
        #expect(clock.next == nil)
        #expect(clock.cursorVisible)
        clock.update(now: 200 * ms, imageDelay: 25, blinkInterval: 50, resetBlink: false)
        let imageDue = clock.expire(at: 225 * ms)
        #expect(imageDue)
        // A second deadline expiring before the worker consumes the signal coalesces.
        let anotherWake = clock.expire(at: 250 * ms)
        #expect(!anotherWake)
        #expect(clock.take(now: 260 * ms, blinkInterval: 50) == [.image, .blink])
    }

    @Test nonisolated func liveSourceCancelsAndRestarts() {
        let signal = DispatchSemaphore(value: 0)
        let clock = TerminalFrameScheduler { signal.signal() }
        defer { clock.stop() }
        _ = clock.update(imageDelay: 100, blinking: false)
        _ = clock.update(imageDelay: nil, blinking: false)
        #expect(signal.wait(timeout: .now() + .milliseconds(150)) == .timedOut)
        _ = clock.update(imageDelay: 10, blinking: false)
        #expect(signal.wait(timeout: .now() + .seconds(3)) == .success)
        #expect(clock.take().0 == .image)
        #expect(clock.take().0.isEmpty)
    }

    @Test nonisolated func stopDrainsCallbackAndDiscardsPostedAndFutureWakes() {
        let callbackStarted = DispatchSemaphore(value: 0)
        let releaseCallback = DispatchSemaphore(value: 0)
        let stopStarted = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        let clock = TerminalFrameScheduler {
            callbackStarted.signal()
            _ = releaseCallback.wait(timeout: .now() + .seconds(5))
        }
        _ = clock.update(imageDelay: 8, blinking: true)
        #expect(callbackStarted.wait(timeout: .now() + .seconds(3)) == .success)
        DispatchQueue.global().async {
            stopStarted.signal()
            clock.stop()
            stopped.signal()
        }
        #expect(stopStarted.wait(timeout: .now() + .seconds(3)) == .success)
        #expect(stopped.wait(timeout: .now() + .milliseconds(30)) == .timedOut)
        releaseCallback.signal()
        #expect(stopped.wait(timeout: .now() + .seconds(3)) == .success)
        #expect(clock.take().0.isEmpty)
        _ = clock.update(imageDelay: 8, blinking: true)
        #expect(callbackStarted.wait(timeout: .now() + .milliseconds(50)) == .timedOut)
        clock.stop()
    }
}
