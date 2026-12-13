public typealias TerminalKeySink = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<UInt8>, Int) -> Bool

/// Append a complete terminal reply or a chunk of a longer report to caller-owned storage.
nonisolated struct TerminalReportWriter {
    let bytes: UnsafeMutableBufferPointer<UInt8>
    var count = 0

    mutating func append(_ value: UInt8) {
        bytes[count] = value
        count += 1
    }

    mutating func literal(_ string: StaticString) {
        let n = string.utf8CodeUnitCount
        precondition(n <= bytes.count - count)
        (bytes.baseAddress! + count).update(from: string.utf8Start, count: n)
        count += n
    }

    mutating func decimal(_ value: Int64) {
        if value < 0 { append(UInt8(ascii: "-")) }
        var magnitude = value.magnitude
        let start = count
        repeat {
            append(UInt8(magnitude % 10) + UInt8(ascii: "0"))
            magnitude /= 10
        } while magnitude > 0
        var left = start
        var right = count - 1
        while left < right {
            let byte = bytes[left]
            bytes[left] = bytes[right]
            bytes[right] = byte
            left += 1
            right -= 1
        }
    }

    mutating func beginCSI() {
        append(0x1B)
        append(UInt8(ascii: "["))
    }

    mutating func parameter(_ value: Int64) {
        append(UInt8(ascii: ";"))
        decimal(value)
    }

    mutating func scalar(_ value: Unicode.Scalar) {
        for byte in value.utf8 { append(byte) }
    }
}
