import Foundation
import GhosttyKit

enum ParserBenchmark {
    static func unicode(_ options: Arguments) throws {
        try options.validate(["mode"])
        let action = options.action
        let mode: String
        switch action {
        case "grapheme-break": mode = try options.value("mode", "table", allowed: ["noop", "table"])
        case "codepoint-width": mode = try options.value("mode", "noop", allowed: ["noop", "wcwidth", "simd", "table"])
        default: mode = try options.value("mode", "uucode", allowed: ["table", "uucode"])
        }
        let data = try options.data()
        var symbols = [Bool]()
        if action == "is-symbol" && mode == "uucode" {
            symbols = .init(repeating: false, count: 0x110000)
            for range in referenceSymbols {
                for code in range { symbols[code] = true }
            }
        }
        var count = 0
        var result = 0
        var carry: UInt32 = 0
        var previous = TerminalGrapheme.property(of: 0)
        var state: UInt16 = 0
        let interval = ReplayInterval(action)
        defer { interval.end() }
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var offset = 0
            while offset < bytes.count {
                let scalar = stepTerminalUTF8(&carry, bytes[offset])
                if scalar != 0x8000_fffd { offset += 1 }
                if scalar == .max { continue }
                let cp = scalar & 0x1f_ffff
                count += 1
                if mode == "noop" { continue }
                switch action {
                case "grapheme-break":
                    let property = TerminalGrapheme.property(of: cp)
                    let boundary = TerminalGrapheme.boundary(previous, property, state: state)
                    result += Int(boundary & 1)
                    state = UInt16(boundary >> 1)
                    previous = property
                case "codepoint-width":
                    switch mode {
                    case "wcwidth": result += Int(wcwidth(Int32(cp)))
                    case "simd": result += Int(benchmarkSIMDCodepointWidth(cp))
                    default: result += Int(TerminalGrapheme.property(of: cp) & 3)
                    }
                default:
                    if symbols.isEmpty ? TerminalSymbol.isSymbol(cp) : symbols[Int(cp)] { result += 1 }
                }
            }
        }
        print("\(action) mode=\(mode) scalars=\(count) result=\(result) elapsed_ns=\(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start)")
    }

    static func osc(_ options: Arguments) throws {
        try options.validate([])
        let data = try options.data()
        var capture = OSCStorage()
        var callbacks = ghostty_osc_callbacks_s(warn: { _, _, _, _ in }, debug_iterm: false)
        var records = 0
        var checksum: UInt64 = 0
        defer { OSCReceiver.reset(&capture, keepColorCache: false) }
        let interval = ReplayInterval(options.action)
        defer { interval.end() }
        try withUnsafeMutablePointer(to: &capture) { storage in
            try data.withUnsafeBytes { raw in
                var offset = 0
                while raw.count - offset >= 8 {
                    let length = raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
                    guard length <= 4096 else { throw ReplayError("Oversized OSC record") }
                    offset += 8
                    guard raw.count - offset >= Int(length) else { break }
                    OSCReceiver.reset(storage, keepColorCache: true)
                    let receiver = OSCReceiver(storage, allowsAllocation: true, callbacks: &callbacks)
                    let bytes = raw.bindMemory(to: UInt8.self)
                    receiver.consume(.init(rebasing: bytes[offset..<(offset + Int(length))]), limit: 4096)
                    let result = receiver.completed(debugITerm: false)
                    checksum = checksum &* 31 &+ UInt64(result.kind.rawValue)
                    records += 1
                    offset += Int(length)
                }
            }
        }
        print("osc-parser records=\(records) checksum=\(checksum)")
    }

    static func apc(_ options: Arguments) throws {
        try options.validate([])
        let data = try options.data()
        let strings = SessionControlStrings()
        var state = VTStateMachine.State.ground
        var records = 0
        let interval = ReplayInterval(options.action)
        defer { interval.end() }
        var commands = 0
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for index in bytes.indices {
                let byte = bytes[index]
                let transition = VTStateMachine.transition(from: state, byte: byte)
                if transition.exit == .apcEnd {
                    strings.finishAPC(terminated: byte == 0x1b || byte == 0x9c) { _ in commands += 1 }
                    records += 1
                }
                if transition.entry == .apcStart { strings.startAPC() }
                if transition.action == .apcPut { strings.readAPC(bytes.baseAddress! + index, 1) }
                state = transition.state
            }
        }
        print("apc-parser records=\(records) commands=\(commands)")
    }
}
