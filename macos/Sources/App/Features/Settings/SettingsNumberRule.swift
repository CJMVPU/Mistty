/// Bounds shared by the settings editor and saved-settings recovery.
/// Normal command-line finalization has its own clamping behavior.
nonisolated enum SettingsNumberRule {
    case finite
    case range(ClosedRange<Double>)
    case greaterThan(Double)
    case atLeastOrZero(Double)

    init(_ key: String) {
        switch key {
        case "font-size": self = .greaterThan(0)
        case "window-width": self = .atLeastOrZero(10)
        case "window-height": self = .atLeastOrZero(4)
        case "background-opacity", "cursor-opacity", "faint-opacity": self = .range(0...1)
        case "unfocused-split-opacity": self = .range(0.15...1)
        case "font-thicken-strength": self = .range(0...255)
        case "minimum-contrast": self = .range(1...21)
        case "mouse-scroll-multiplier": self = .range(0.01...10000)
        default: self = .finite
        }
    }

    enum Violation {
        case nonFinite, below(Double), above(Double), exclusiveMinimum(Double), automaticMinimum(Double)
    }

    func violation(_ value: Double) -> Violation? {
        guard value.isFinite else { return .nonFinite }
        switch self {
        case .range(let range):
            if value < range.lowerBound { return .below(range.lowerBound) }
            if value > range.upperBound { return .above(range.upperBound) }
        case .greaterThan(let minimum):
            if value <= minimum { return .exclusiveMinimum(minimum) }
        case .atLeastOrZero(let minimum):
            if value != 0 && value < minimum { return .automaticMinimum(minimum) }
        case .finite: break
        }
        return nil
    }
}
