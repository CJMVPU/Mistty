/// The settings format accepts integral floating-point spellings in schema and byte fields.
/// Old documents used binary128 rounding. Compare the exact digits with the half-ULP on
/// either side of an integer, without passing the input through a lower-precision Double.
nonisolated enum SettingsInteger {
    typealias Failure = SettingsDecodeError

    static func floating(_ text: [UInt8], maximum: UInt32) throws(Failure) -> UInt32 {
        let negative = text.first == 45
        var body = text.dropFirst(negative || text.first == 43 ? 1 : 0)
        let hex = body.starts(with: [48, 120]) || body.starts(with: [48, 88])
        if hex { body = body.dropFirst(2) }
        let radix = hex ? 16 : 10
        let marker = UInt8(hex ? 112 : 101)
        let split = body.firstIndex { $0 | 32 == marker }
        let mantissa = body[..<(split ?? body.endIndex)]
        let exponent = try split.map { index throws(Failure) in try power(body.suffix(from: index + 1)) } ?? 0
        var digits: [UInt8] = []
        var point: Int?
        for index in mantissa.indices {
            let byte = mantissa[index]
            if byte == 46 {
                guard point == nil else { throw .invalidCharacter }
                point = digits.count
            } else if byte == 95 {
                guard index > mantissa.startIndex, index + 1 < mantissa.endIndex,
                      digit(mantissa[index - 1]) < radix, digit(mantissa[index + 1]) < radix else { throw .invalidCharacter }
            } else {
                let value = digit(byte)
                guard value < radix else { throw .invalidCharacter }
                digits.append(value)
            }
        }
        guard !digits.isEmpty else { throw .invalidCharacter }
        guard let first = digits.firstIndex(where: { $0 != 0 }) else { return 0 }
        let position = (point ?? digits.count) - first
        let significant = digits[first...]
        let number = try hex ? hexadecimal(significant, point: position, exponent: exponent)
                             : decimal(significant, point: position + exponent)
        guard number <= maximum, !negative || number == 0 else { throw .overflow }
        return UInt32(number)
    }

    private static func digit(_ byte: UInt8) -> UInt8 {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 55
        case 97...102: byte - 87
        default: 255
        }
    }

    private static func power(_ text: ArraySlice<UInt8>) throws(Failure) -> Int {
        let negative = text.first == 45
        let digits = text.dropFirst(negative || text.first == 43 ? 1 : 0)
        guard !digits.isEmpty else { throw .invalidCharacter }
        var value = 0
        for index in digits.indices {
            if digits[index] == 95 {
                guard index > digits.startIndex, index + 1 < digits.endIndex,
                      digit(digits[index - 1]) < 10, digit(digits[index + 1]) < 10 else { throw .invalidCharacter }
            } else {
                let number = digit(digits[index])
                guard number < 10 else { throw .invalidCharacter }
                value = min(1_000_000_000, value * 10 + Int(number))
            }
        }
        return negative ? -value : value
    }

    private static func hexadecimal(_ digits: ArraySlice<UInt8>, point: Int, exponent: Int) throws(Failure) -> UInt128 {
        let firstWidth = 8 - digits.first!.leadingZeroBitCount
        let leadingPower = 4 * (point - 1) + firstWidth - 1 + exponent
        if leadingPower < -16495 { return 0 }
        if leadingPower == -16495 && digits.first!.nonzeroBitCount == 1 && digits.dropFirst().allSatisfy({ $0 == 0 }) { return 0 }
        guard leadingPower >= -1 else { throw .invalidNumber }
        if leadingPower >= 112 { throw .overflow }
        var significand: UInt128 = 0
        var bits = 0
        var round = false
        var sticky = false
        for index in digits.indices {
            let width = index == digits.startIndex ? firstWidth : 4
            for shift in (0..<width).reversed() {
                let one = digits[index] >> shift & 1
                if bits < 113 { significand = significand << 1 | UInt128(one) } else if bits == 113 { round = one == 1 } else if one == 1 { sticky = true }
                bits += 1
            }
        }
        significand <<= max(0, 113 - bits)
        if round && (sticky || significand & 1 == 1) { significand += 1 }
        let shift = 112 - leadingPower
        guard significand.trailingZeroBitCount >= shift else { throw .invalidNumber }
        return significand >> shift
    }

    private static func decimal(_ digits: ArraySlice<UInt8>, point: Int) throws(Failure) -> UInt128 {
        if point > 35 { throw .overflow } // Every binary128 value this large is integral.
        if point < 0 || point == 0 && digits.first! < 5 {
            if within(digits, point: point, power: 16495) { return 0 }
            throw .invalidNumber
        }
        var integer: UInt128 = 0
        for index in 0..<point {
            integer = integer * 10 + (index < digits.count ? UInt128(digits[digits.startIndex + index]) : 0)
        }
        let fraction = digits.dropFirst(point)
        guard let last = fraction.lastIndex(where: { $0 != 0 }) else { return integer }
        if integer >= UInt128(1) << 112 { throw .overflow }
        var distance = Array(fraction[...last])
        let below = distance[0] >= 5
        if below {
            integer += 1
            for index in distance.indices { distance[index] = 9 - distance[index] }
            distance[distance.count - 1] += 1
        }
        let first = distance.firstIndex(where: { $0 != 0 })!
        let lowerBinade = below && integer.nonzeroBitCount == 1 ? 1 : 0
        let power = 113 - (127 - integer.leadingZeroBitCount) + lowerBinade
        guard within(distance[first...], point: -first, power: power) else { throw .invalidNumber }
        return integer
    }

    /// 2^-n = 5^n × 10^-n. Compare normalized decimal digits without rounding.
    private static func within(_ digits: ArraySlice<UInt8>, point: Int, power: Int) -> Bool {
        if power == 16495 {
            if point != -4965 { return point < -4965 }
        }
        let threshold = power == 16495 ? halfMinimum : powerOfFive(power)
        let position = threshold.count - power
        if point != position { return point < position }
        for (index, byte) in digits.enumerated() {
            let limit = index < threshold.count ? threshold[index] : 0
            if byte != limit { return byte < limit }
        }
        return true
    }

    private static let halfMinimum = powerOfFive(16495)

    private static func powerOfFive(_ power: Int) -> [UInt8] {
        var remaining = power
        var limbs: [UInt64] = [1]
        while remaining > 0 {
            let step = min(remaining, 13)
            let multiplier = (0..<step).reduce(UInt64(1)) { value, _ in value * 5 }
            var carry: UInt64 = 0
            for index in limbs.indices {
                let next = limbs[index] * multiplier + carry
                limbs[index] = next % 1_000_000_000
                carry = next / 1_000_000_000
            }
            if carry > 0 { limbs.append(carry % 1_000_000_000) }
            if carry >= 1_000_000_000 { limbs.append(carry / 1_000_000_000) }
            remaining -= step
        }
        var result = String(limbs.removeLast())
        for limb in limbs.reversed() {
            let text = String(limb)
            result += String(repeating: "0", count: 9 - text.count) + text
        }
        return result.utf8.map { $0 - 48 }
    }
}
