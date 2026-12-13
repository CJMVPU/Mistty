/// The config file, CLI and settings editor use the same duration units.
nonisolated enum ConfigurationDuration {
    enum Unit: String, CaseIterable {
        case year = "y", week = "w", day = "d", hour = "h", minute = "m"
        case second = "s", millisecond = "ms", microsecond = "µs", nanosecond = "ns"

        var nanoseconds: UInt64 {
            switch self {
            case .year: 365 * Unit.day.nanoseconds
            case .week: 7 * Unit.day.nanoseconds
            case .day: 24 * Unit.hour.nanoseconds
            case .hour: 60 * Unit.minute.nanoseconds
            case .minute: 60 * Unit.second.nanoseconds
            case .second: 1_000_000_000
            case .millisecond: 1_000_000
            case .microsecond: 1_000
            case .nanosecond: 1
            }
        }

        static let microsecondAlias = "us"
        static let editorNames = [Unit.millisecond, .second, .minute, .hour, .day, .week, .year].map(\.rawValue)
            + [microsecondAlias, Unit.microsecond.rawValue, Unit.nanosecond.rawValue]
    }

    enum Failure: UInt8, Error { case missing = 1, invalid }

    private static func whitespace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
    private static func digit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

    static func parse(_ bytes: UnsafeBufferPointer<UInt8>) throws(Failure) -> UInt64 {
        var index = 0
        var total: UInt64?
        while index < bytes.count {
            while index < bytes.count && whitespace(bytes[index]) { index += 1 }
            if index == bytes.count { break }
            guard digit(bytes[index]) else { throw .invalid }
            var magnitude: UInt64 = 0
            while index < bytes.count && digit(bytes[index]) {
                let (shifted, overflow) = magnitude.multipliedReportingOverflow(by: 10)
                let (next, carried) = shifted.addingReportingOverflow(UInt64(bytes[index] - 48))
                guard !overflow && !carried else { throw .invalid }
                magnitude = next
                index += 1
            }
            if index == bytes.count {
                guard magnitude == 0 else { throw .invalid }
                return 0
            }
            let start = index
            while index < bytes.count && !whitespace(bytes[index]) && !digit(bytes[index]) { index += 1 }
            guard index - start <= 3,
                  let name = String(validating: bytes[start..<index], as: UTF8.self),
                  let unit = name == Unit.microsecondAlias ? Unit.microsecond : Unit(rawValue: name)
            else { throw .invalid }
            let (part, overflow) = magnitude.multipliedReportingOverflow(by: unit.nanoseconds)
            let (sum, carried) = (total ?? 0).addingReportingOverflow(part)
            total = overflow || carried ? .max : sum
        }
        guard let total else { throw .missing }
        return total
    }

    static func format(_ nanoseconds: UInt64, largestUnitOnly: Bool = false) -> String {
        var remaining = nanoseconds
        var text = ""
        for unit in Unit.allCases where remaining >= unit.nanoseconds {
            let (count, rest) = remaining.quotientAndRemainder(dividingBy: unit.nanoseconds)
            if !text.isEmpty { text.append(" ") }
            text += String(count) + unit.rawValue
            if largestUnitOnly { break }
            remaining = rest
        }
        return text
    }

}
