import Darwin
import AppKit
import GhosttyKit

/// Clones share immutable byte strings. Mutating a list only copies its array
/// of references, so pointers already borrowed by the font plan stay stable.
nonisolated final class ConfigurationStrings {
    private final class Element {
        let bytes: UnsafeMutableBufferPointer<UInt8>

        init(_ value: UnsafeBufferPointer<UInt8>) {
            bytes = .allocate(capacity: value.count + 1)
            bytes.baseAddress!.initialize(from: value.baseAddress!, count: value.count)
            bytes[value.count] = 0
        }

        deinit { bytes.deallocate() }
    }
    private var items: [Element]

    init(copying source: ConfigurationStrings? = nil) { items = source?.items ?? [] }

    func append(_ value: UnsafeBufferPointer<UInt8>, replacing: Bool) {
        if replacing { items.removeAll(keepingCapacity: true) }
        items.append(Element(value))
    }

    var count: Int { items.count }
    func bytes(at index: Int) -> UnsafeBufferPointer<UInt8> {
        let element = items[index].bytes
        return .init(start: element.baseAddress!, count: element.count - 1)
    }
    func matches(_ other: ConfigurationStrings) -> Bool {
        count == other.count && items.indices.allSatisfy { bytes(at: $0).elementsEqual(other.bytes(at: $0)) }
    }
    static func borrow(_ address: UnsafeMutableRawPointer) -> ConfigurationStrings {
        Unmanaged<ConfigurationStrings>.fromOpaque(address).takeUnretainedValue()
    }
}

nonisolated func setConfigurationString(_ slot: UnsafeMutablePointer<ghostty_config_strings_s>, _ bytes: UnsafePointer<UInt8>, _ count: Int) {
    if count == 0 {
        if let owner = slot.pointee.owner { releaseConfigurationStrings(owner) }
        slot.pointee.owner = nil
        return
    }
    let owner = slot.pointee.owner.map(ConfigurationStrings.borrow) ?? ConfigurationStrings()
    owner.append(.init(start: bytes, count: count), replacing: slot.pointee.overwrite_next)
    slot.pointee.overwrite_next = false
    if slot.pointee.owner == nil { slot.pointee.owner = Unmanaged.passRetained(owner).toOpaque() }
}

nonisolated func copyConfigurationStrings(_ address: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer {
    Unmanaged.passRetained(ConfigurationStrings(copying: ConfigurationStrings.borrow(address))).toOpaque()
}

nonisolated func releaseConfigurationStrings(_ address: UnsafeMutableRawPointer) {
    Unmanaged<ConfigurationStrings>.fromOpaque(address).release()
}

nonisolated func countConfigurationStrings(_ address: UnsafeMutableRawPointer) -> Int { ConfigurationStrings.borrow(address).count }

nonisolated func getConfigurationString(_ address: UnsafeMutableRawPointer, _ index: Int, _ length: UnsafeMutablePointer<Int>) -> UnsafePointer<UInt8> {
    let bytes = ConfigurationStrings.borrow(address).bytes(at: index)
    length.pointee = bytes.count
    return bytes.baseAddress!
}

nonisolated func equalConfigurationStrings(_ left: UnsafeMutableRawPointer?, _ right: UnsafeMutableRawPointer?) -> Bool {
    if left == right { return true }
    guard let left, let right else { return false }
    return ConfigurationStrings.borrow(left).matches(ConfigurationStrings.borrow(right))
}

private nonisolated func inheritFontFamilies(_ regular: UnsafePointer<ghostty_config_strings_s>, _ bold: UnsafeMutablePointer<ghostty_config_strings_s>,
                                             _ italic: UnsafeMutablePointer<ghostty_config_strings_s>, _ boldItalic: UnsafeMutablePointer<ghostty_config_strings_s>) {
    guard let source = regular.pointee.owner else { return }
    for destination in [bold, italic, boldItalic] where destination.pointee.owner == nil {
        destination.pointee.owner = copyConfigurationStrings(source)
        destination.pointee.overwrite_next = false
    }
}

/// Resolve derived values once per generation, after its theme and launch resources exist.
nonisolated func finalizeEffectiveConfiguration(_ input: UnsafePointer<ghostty_option_effective_values_s>) {
    let values = input.pointee
    let families = values.families
    inheritFontFamilies(families.0!, families.1!, families.2!, families.3!)
    func clamp(_ slot: UnsafeMutablePointer<Double>, _ lower: Double, _ upper: Double) {
        slot.pointee = fmin(upper, fmax(lower, slot.pointee))
    }
    clamp(values.scroll_precision, 0.01, 10_000)
    clamp(values.scroll_discrete, 0.01, 10_000)
    clamp(values.split_opacity, 0.15, 1)
    clamp(values.contrast, 1, 21)
    values.faint_opacity.pointee = fmax(0, fmin(values.faint_opacity.pointee, 1))
    if values.window_width.pointee > 0 { values.window_width.pointee = max(10, values.window_width.pointee) }
    if values.window_height.pointee > 0 { values.window_height.pointee = max(4, values.window_height.pointee) }
    if let interval = values.click_interval, interval.pointee == 0 {
        interval.pointee = UInt32(ceil(NSEvent.doubleClickInterval * 1000))
    }
}
