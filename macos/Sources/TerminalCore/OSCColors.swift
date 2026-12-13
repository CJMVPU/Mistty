import Darwin

/// Packed request words use RGB in bits 0...23, target in 24...39 and action in 40...47.
/// A raw parser optionally mirrors the same accepted requests into its legacy tagged unions.
nonisolated struct OSCColors {
    let bytes: UnsafeBufferPointer<UInt8>
    let batch: UnsafeMutablePointer<OSCColorStorage>
    let raw: UnsafePointer<OSCRawColorSink>?
    let warnings: OSCWarningSink
    let kittyProtocol: Bool
    var position = 0

    static let inlineCapacity = MemoryLayout.size(ofValue: OSCColorStorage().local) / MemoryLayout<UInt64>.stride

    enum Outcome { case invalid, added, outOfMemory }

    static func release(_ batch: UnsafeMutablePointer<OSCColorStorage>) {
        if let heap = batch.pointee.heap {
            free(heap)
            batch.pointee.heap = nil
        }
        batch.pointee.count = 0
        batch.pointee.capacity = inlineCapacity
    }

    static func decode(_ selector: UInt16, bytes: UnsafeBufferPointer<UInt8>, batch: UnsafeMutablePointer<OSCColorStorage>,
                       raw: UnsafePointer<OSCRawColorSink>?, warnings: OSCWarningSink) -> Bool {
        batch.pointee.count = 0
        if batch.pointee.capacity == 0 { batch.pointee.capacity = inlineCapacity }
        var parser = Self(bytes: bytes, batch: batch, raw: raw, warnings: warnings, kittyProtocol: selector == 21)
        if selector == 21 { return parser.kitty() }
        if parser.ansi(Int(selector)) { return true }
        release(batch)
        warnings(OSCWarning.ansiColorAllocation.rawValue, bytes.baseAddress, bytes.count, Int(selector))
        return false
    }

    private func allocationFailure() -> Outcome {
        if kittyProtocol { warnings(OSCWarning.kittyColorAllocation.rawValue, bytes.baseAddress, 0, 0) }
        return .outOfMemory
    }

    func emit(_ action: OSCColorAction, _ target: Int = 0, _ spec: Range<Int> = 0..<0) -> Outcome {
        var rgb: UInt32 = 0
        if action == .set {
            let text = UnsafeBufferPointer(rebasing: bytes[spec])
            do {
                _ = try TerminalColorSpecification.parse(text, mode: .rgb, packed: &rgb)
            } catch {
                if kittyProtocol { warnings(OSCWarning.colorInvalidSpec.rawValue, text.baseAddress, text.count, 0) }
                return .invalid
            }
        }

        let count = batch.pointee.count
        let offset = MemoryLayout<OSCColorStorage>.offset(of: \.local)!
        let local = (UnsafeMutableRawPointer(batch) + offset).assumingMemoryBound(to: UInt64.self)
        var words = batch.pointee.heap ?? local
        if count == batch.pointee.capacity {
            // Each further request needs a separator and at least one key byte.
            let capacity = (bytes.count + 1) / 2
            let previous = batch.pointee.heap
            guard let allocation = realloc(previous, capacity * MemoryLayout<UInt64>.stride) else { return allocationFailure() }
            words = allocation.bindMemory(to: UInt64.self, capacity: capacity)
            if previous == nil { words.initialize(from: local, count: count) }
            batch.pointee.heap = words
            batch.pointee.capacity = capacity
        }

        let word = UInt64(action.rawValue) << 40 | UInt64(target) << 24 | UInt64(rgb)
        if let raw, !raw.pointee.append!(raw.pointee.context, word) { return allocationFailure() }
        words[count] = word
        batch.pointee.count = count + 1
        return .added
    }

    mutating func token() -> Range<Int>? {
        while position < bytes.count && bytes[position] == UInt8(ascii: ";") { position += 1 }
        guard position < bytes.count else { return nil }
        let start = position
        while position < bytes.count && bytes[position] != UInt8(ascii: ";") { position += 1 }
        return start..<position
    }

    func number(_ range: Range<Int>, signed: Bool) -> Int? {
        var start = range.lowerBound
        guard start < range.upperBound else { return nil }
        let negative = signed && bytes[start] == UInt8(ascii: "-")
        if negative || (signed && bytes[start] == UInt8(ascii: "+")) { start += 1 }
        guard start < range.upperBound, bytes[start] != UInt8(ascii: "_"), bytes[range.upperBound - 1] != UInt8(ascii: "_") else { return nil }
        var value = 0
        for index in start..<range.upperBound {
            if bytes[index] == UInt8(ascii: "_") { continue }
            let digit = bytes[index] &- UInt8(ascii: "0")
            guard digit < 10 else { return nil }
            value = value * 10 + Int(digit)
            if value > 511 { return nil }
        }
        return negative && value != 0 ? nil : value
    }

    func ansiTarget(_ digits: Range<Int>, special: Bool) -> Int? {
        guard let number = number(digits, signed: true) else { return nil }
        let index = special ? 256 + number : number
        return index <= 260 ? index : nil
    }

    func change(_ target: Int, _ spec: Range<Int>) -> Outcome {
        if spec.count == 1 && bytes[spec.lowerBound] == UInt8(ascii: "?") { return emit(.query, target) }
        return emit(.set, target, spec)
    }

    mutating func ansi(_ op: Int) -> Bool {
        switch op {
        case 4, 5:
            while let key = token(), let spec = token(), let target = ansiTarget(key, special: op == 5) {
                switch change(target, spec) {
                case .invalid: return true
                case .outOfMemory: return false
                case .added: continue
                }
            }
        case 104, 105:
            var any = false
            while let key = token() {
                guard let target = ansiTarget(key, special: op == 105) else { continue }
                guard emit(.reset, target) == .added else { return false }
                any = true
            }
            if !any { return emit(op == 104 ? .resetPalette : .resetSpecial) == .added }
        case 10...19:
            for color in op...19 {
                guard let spec = token() else { break }
                switch change(512 + color, spec) {
                case .invalid: return true
                case .outOfMemory: return false
                case .added: continue
                }
            }
        case 110...119:
            if token() == nil { return emit(.reset, 512 + op - 100) == .added }
        default: return false
        }
        return true
    }

    static let kittyNames: [StaticString] = [
        "foreground", "background", "selection_foreground", "selection_background",
        "cursor", "cursor_text", "visual_bell", "second_transparent_background"
    ]

    func kittyTarget(_ key: Range<Int>) -> Int? {
        if let index = number(key, signed: false), index < 256 { return index }
        // Keep the order of the terminal's Kitty color slots.
        for (index, name) in Self.kittyNames.enumerated() where key.count == name.utf8CodeUnitCount {
            if key.enumerated().allSatisfy({ bytes[$0.element] == name.utf8Start[$0.offset] }) { return 256 + index }
        }
        return nil
    }

    mutating func kitty() -> Bool {
        var count = 0
        repeat {
            guard count < (Int(UInt8.max) + Self.kittyNames.count) * 2 else {
                warnings(OSCWarning.colorCount.rawValue, bytes.baseAddress!, 0, 0)
                return false
            }
            let start = position
            while position < bytes.count && bytes[position] != UInt8(ascii: ";") { position += 1 }
            let end = position
            position += 1
            var equal = start
            while equal < end && bytes[equal] != UInt8(ascii: "=") { equal += 1 }
            guard let target = kittyTarget(start..<equal) else {
                let warning: OSCWarning = start == equal ? .colorEmptyKey : .colorUnknownKey
                warnings(warning.rawValue, bytes.baseAddress! + start, equal - start, 0)
                continue
            }
            var left = min(equal + 1, end), right = end
            while left < right && bytes[left] == UInt8(ascii: " ") { left += 1 }
            while right > left && bytes[right - 1] == UInt8(ascii: " ") { right -= 1 }
            let outcome = left == right ? emit(.reset, target) : change(target, left..<right)
            if outcome == .added { count += 1 }
        } while position <= bytes.count
        return true
    }
}
