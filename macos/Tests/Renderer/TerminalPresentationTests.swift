import CoreText
import Foundation
import GhosttyKit
import Synchronization
import Testing
@testable import Ghostty

struct TerminalPresentationTests {
    @Test func feedbackCoalescesAndScrollHitSurvivesDelivery() {
        let owner = TerminalPresentation()
        owner.publishHealth(false)
        owner.publishScrollbar(total: 120, offset: 10, length: 25)
        var frame = ScrollHitFrame()
        frame.viewport = 37
        owner.publishHit(frame)
        frame.viewport = 99
        owner.publishHealth(true)
        owner.publishScrollbar(total: 160, offset: 37, length: 40)
        let feedback = owner.flushFeedback()
        #expect(feedback.healthy == true)
        #expect(feedback.scrollbar?.total == 160)
        #expect(feedback.scrollbar?.offset == 37)
        #expect(feedback.scrollbar?.length == 40)
        let next = owner.flushFeedback()
        #expect(next.healthy == nil && next.scrollbar == nil)
        let viewport = owner.scrollHit.withLock { $0.viewport }
        #expect(viewport == 37)
    }

    @Test func fontCacheRechecksSharedMissesAndRetriesUnavailableFaces() throws {
        let owner = try #require(FontRasterResources(atlasSize: 8))
        var loads = 0
        func match(_ scalar: UInt32, missed: Bool, result: Int32) -> Int32 {
            let key = FontMatch(scalar: scalar, style: 0, presentation: 0)
            return FontMatchTable.resolve(owner.matches, lock: owner.lock, request: key, missed: missed) {
                loads += 1
                return result
            }
        }
        #expect(match(65, missed: false, result: -3) == -3)
        #expect(match(65, missed: true, result: 7) == 7)
        #expect(match(65, missed: true, result: 9) == 7)
        #expect(match(66, missed: false, result: -1) == -1)
        #expect(match(66, missed: true, result: 4) == -1)
        #expect(match(66, missed: false, result: 4) == -1)
        #expect(loads == 3)
    }

    @Test func frameRequestsSurviveFailuresAndOnlyFreshWorkRearmsRetries() {
        let demand = PaneFrameDemand()
        demand.request(2)
        for _ in 0..<3 { #expect(demand.begin(pending: true)) }
        demand.request(0)
        #expect(!demand.canRetry(pending: true))
        #expect(!demand.begin(pending: true))
        #expect(demand.requests == 2)
        demand.request(.max)
        #expect(demand.requests == .max)
        #expect(demand.begin(pending: true))
        demand.prepared()
        #expect(demand.requests == 0)
        #expect(!demand.canRetry(pending: false))
    }

    @Test func traceDirectoryOptInCreatesPrivateUniqueFilesAndFlushes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(TerminalFrameTrace.open(directory: nil) == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        let relative = Array("relative".utf8)
        #expect(relative.withUnsafeBufferPointer { TerminalFrameTrace.open(directory: $0) } == nil)
        let path = Array(directory.path.utf8)
        for i in 0..<2 {
            let trace = try #require(path.withUnsafeBufferPointer { TerminalFrameTrace.open(directory: $0) })
            trace.emit("present", UInt64(i), 2, 0)
            trace.close()
        }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 2)
        for file in files {
            #expect(file.lastPathComponent.hasPrefix("render-") && file.pathExtension == "csv")
            let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
            #expect(permissions?.intValue == 0o600)
            #expect(try String(contentsOf: file, encoding: .utf8).hasPrefix("present,"))
        }
    }

    @Test func rendererWorkerCanPublishAndWakeBeforeTheViewAttaches() async {
        let owner = TerminalPresentation()
        await Task.detached {
            owner.configure(.init(width: 640, height: 480, format: 80, latency: 1, tracing: false))
            owner.setFont(nil)
            owner.requestFrame()
        }.value
        #expect(owner.current.width == 640)
        #expect(owner.current.height == 480)
    }

    @Test func completedVisibleFramesAdvanceWhileFailedFramesAndSnapshotsOnlyRetireTheirResources() {
        let owner = TerminalPresentation()
        owner.submitted(bytes: 100)
        owner.submitted(bytes: 200)
        owner.completed(bytes: 100, healthy: true, snapshot: false)
        owner.submitted(bytes: 50)
        #expect(owner.residency.current == 250)
        #expect(owner.residency.peak == 300)
        owner.completed(bytes: 200, healthy: true, snapshot: true)
        owner.completed(bytes: 50, healthy: false, snapshot: false)
        owner.waitForSubmissions()
        #expect(owner.presentedRevision == 1)
        #expect(owner.residency.current == 0)
        #expect(owner.residency.peak == 300)
    }

    @Test func paneHandoffWaitsForDelayedGPUFeedbackOnTheWorker() {
        let owner = TerminalPresentation()
        owner.submitted(bytes: 4096)
        let entered = DispatchSemaphore(value: 0)
        let switched = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            entered.signal()
            owner.attach(nil)
            switched.signal()
        }
        #expect(entered.wait(timeout: .now() + 2) == .success)
        #expect(switched.wait(timeout: .now() + .milliseconds(30)) == .timedOut)
        #expect(owner.generation == 0)
        owner.completed(bytes: 4096, healthy: true, snapshot: false)
        #expect(switched.wait(timeout: .now() + 2) == .success)
        #expect(owner.generation == 1)
    }

    @Test func traceDropsOverflowWithoutWaitingForTheWriterAndFlushesOnClose() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        try #require(descriptor >= 0)
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = DispatchQueue(label: "test.slow-frame-trace")
        writer.suspend()
        let trace = TerminalFrameTrace(descriptor: descriptor, writer: writer)
        trace.parsed(493)
        trace.window(stage: 7, sequence: 17, time: 0, prediction: 0)
        for i in 1..<300 { trace.emit("draw", UInt64(i), 0, 0) }
        writer.resume()
        trace.close()
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 257)
        #expect(lines.first?.hasPrefix("input_ready,") == true)
        #expect(lines.first?.hasSuffix(",493,17,0") == true)
        #expect(lines.last?.hasPrefix("trace_drop,") == true)
        #expect(lines.last?.hasSuffix(",44,0,0") == true)
    }

    @Test func traceRetainsTheOriginatingTickWhenOrdinaryProducersFillTheBuffer() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        try #require(descriptor >= 0)
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = DispatchQueue(label: "test.full-frame-trace")
        writer.suspend()
        let trace = TerminalFrameTrace(descriptor: descriptor, writer: writer)
        for _ in 0..<256 { trace.emit("draw", 0, 0, 0) }
        let first = TerminalFrameTrace.Tick(sequence: 90, deadline: 4, prediction: 5)
        let next = TerminalFrameTrace.Tick(sequence: 91, deadline: 6, prediction: 7)
        trace.window(stage: 0, sequence: first.sequence, time: first.deadline, prediction: first.prediction)
        trace.update(requests: 600, sequence: 90, duration: 100, tick: first)
        trace.update(requests: 2, sequence: 91, duration: 250, tick: next)
        writer.resume()
        trace.close()
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let ticks = lines.filter { $0.hasPrefix("metal_tick,") }
        #expect(ticks.count == 2)
        #expect(ticks.last?.hasSuffix(",6000000000,7000000000,91") == true)
        #expect(lines.filter { $0.hasPrefix("compositor_update,") }.count == 2)
    }

    @Test func quickLookFontUsesTheCurrentScaledPrimaryFace() throws {
        let owner = TerminalPresentation()
        let primary = CTFontCreateWithName("Menlo" as CFString, 28, nil)
        owner.setFont(primary)
        let actual = try #require(owner.font(scale: 2))
        #expect(CTFontGetSize(actual) == 14)
        #expect(CTFontCopyPostScriptName(actual) as String == CTFontCopyPostScriptName(primary) as String)
        owner.setFont(nil)
        #expect(owner.font(scale: 2) == nil)
    }

    @Test func exhaustedPaneCanComposeAgainWhenNewInputRearmsItsBudget() {
        var remaining: UInt8 = 3
        #expect(PaneRetry.begin(pending: false, remaining: &remaining))
        #expect(PaneRetry.begin(pending: true, remaining: &remaining))
        #expect(PaneRetry.begin(pending: true, remaining: &remaining))
        for _ in 0..<100 { #expect(!PaneRetry.begin(pending: true, remaining: &remaining)) }
        remaining = 3
        #expect(PaneRetry.begin(pending: true, remaining: &remaining))
    }
}
