import Foundation

nonisolated enum SSHCacheListing {
    static func timestamp(_ timestamp: Int64, relativeTo now: Int64) -> String {
        // The on-disk timestamp may be corrupt. The CLI uses a four-digit UTC year.
        let seconds = min(max(0, timestamp), 253_402_300_799)
        let iso = Date(timeIntervalSince1970: TimeInterval(seconds)).ISO8601Format()
        return "\(iso) (\(relativeAge(now: now, timestamp: timestamp)))"
    }

    private static func relativeAge(now: Int64, timestamp: Int64) -> String {
        guard timestamp < now else { return "now" }
        let (age, overflow) = now.subtractingReportingOverflow(timestamp)
        let nanosPerSecond = ConfigurationDuration.Unit.second.nanoseconds
        let seconds = min(overflow ? UInt64.max : UInt64(age), UInt64.max / nanosPerSecond)
        return ConfigurationDuration.format(seconds * nanosPerSecond, largestUnitOnly: true) + " ago"
    }
}
