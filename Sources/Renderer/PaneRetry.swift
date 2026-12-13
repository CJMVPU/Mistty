/// A fresh update allows its first attempt and two automatic retries.
/// Successful frame preparation can resume ordinary clock-driven updates.
nonisolated enum PaneRetry {
    static func begin(pending: Bool, remaining: inout UInt8) -> Bool {
        if remaining == 0 {
            if pending { return false }
            remaining = 3
        }
        remaining -= 1
        return true
    }
}

/// Access is serialized by the pane update gate. Requests survive failed
/// preparation and only a fresh input grants a new retry budget.
nonisolated final class PaneFrameDemand {
    private(set) var requests: UInt64 = 0
    private var remaining: UInt8 = 0

    func request(_ count: UInt64 = 1) {
        guard count > 0 else { return }
        requests += min(count, UInt64.max - requests)
        remaining = 3
    }

    func begin(pending: Bool) -> Bool { PaneRetry.begin(pending: pending, remaining: &remaining) }
    func prepared() { requests = 0 }
    func canRetry(pending: Bool) -> Bool { pending && remaining > 0 }
}
