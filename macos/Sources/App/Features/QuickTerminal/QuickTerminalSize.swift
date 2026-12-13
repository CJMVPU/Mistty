import CoreGraphics

enum QuickTerminalPosition: String, Sendable {
    case top
    case bottom
    case left
    case right
    case center
}

/// Primary and secondary dimensions are mapped to screen axes by the window position.
nonisolated struct QuickTerminalSize: Equatable, Sendable {
    private(set) var primary: Size?
    private(set) var secondary: Size?

    init(primary: Size? = nil, secondary: Size? = nil) {
        self.primary = primary
        self.secondary = secondary
    }

    enum Size: Equatable, Sendable {
        case percentage(Float)
        case pixels(UInt32)

        func toPixels(parentDimension: CGFloat) -> CGFloat {
            switch self {
            case .percentage(let value):
                return parentDimension * CGFloat(value) / 100.0
            case .pixels(let value):
                return CGFloat(value)
            }
        }
    }

    func calculate(position: QuickTerminalPosition, screenDimensions dims: CGSize) -> CGSize {
        switch position {
        case .left, .right:
            return CGSize(
                width: primary?.toPixels(parentDimension: dims.width) ?? 400,
                height: secondary?.toPixels(parentDimension: dims.height) ?? dims.height
            )

        case .top, .bottom:
            return CGSize(
                width: secondary?.toPixels(parentDimension: dims.width) ?? dims.width,
                height: primary?.toPixels(parentDimension: dims.height) ?? 400
            )

        case .center:
            if dims.width >= dims.height {
                // Landscape
                return CGSize(
                    width: primary?.toPixels(parentDimension: dims.width) ?? 800,
                    height: secondary?.toPixels(parentDimension: dims.height) ?? 400
                )
            } else {
                // Portrait
                return CGSize(
                    width: secondary?.toPixels(parentDimension: dims.width) ?? 400,
                    height: primary?.toPixels(parentDimension: dims.height) ?? 800
                )
            }
        }
    }
}

nonisolated extension QuickTerminalSize {
    enum ParseError: Int32, Error { case valueRequired = 1, invalidValue, missingUnit, tooManyArguments }

    /// Each axis is applied as soon as it parses. A later diagnostic preserves the
    /// accepted primary size, or both sizes if only an extra argument was invalid.
    mutating func parse(_ bytes: UnsafeBufferPointer<UInt8>) throws(ParseError) {
        let fields = bytes.split(separator: 44, maxSplits: 2, omittingEmptySubsequences: false)
        primary = try Self.dimension(fields[0])
        if fields.count == 1 {
            secondary = nil
        } else {
            secondary = try Self.dimension(fields[1])
            if fields.count > 2 { throw .tooManyArguments }
        }
    }

    private static func dimension(_ field: Slice<UnsafeBufferPointer<UInt8>>) throws(ParseError) -> Size {
        var value = field
        while value.first == 32 || value.first == 9 { value = value.dropFirst() }
        while value.last == 32 || value.last == 9 { value = value.dropLast() }
        guard !value.isEmpty else { throw .valueRequired }
        if value.suffix(2).elementsEqual("px".utf8) {
            guard let number = ConfigurationText.unsignedInteger(value.dropLast(2)) else { throw .invalidValue }
            return .pixels(number)
        }

        guard value.last == 37 else { throw .missingUnit }
        let digits = value.dropLast()
        let unsigned = digits.first == 43 || digits.first == 45 ? digits.dropFirst() : digits
        let hex = unsigned.starts(with: "0x".utf8) || unsigned.starts(with: "0X".utf8)
        func digit(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (hex && ((65...70).contains(byte) || (97...102).contains(byte)))
        }
        // A floating-point separator requires a single underscore between digits.
        for index in digits.indices where digits[index] == 95 {
            guard index > unsigned.startIndex, index + 1 < digits.endIndex,
                  digit(digits[index - 1]), digit(digits[index + 1]) else { throw .invalidValue }
        }
        guard let text = String(validating: digits.filter { $0 != 95 }, as: UTF8.self),
              let number = Float(text), !(number < 0)
        else { throw .invalidValue }
        if number.isNaN {
            guard unsigned.map({ $0 | 32 }).elementsEqual("nan".utf8) else { throw .invalidValue }
            return .percentage(.nan)
        }
        return .percentage(number)
    }
}
