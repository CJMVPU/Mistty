import CoreText
import Foundation

nonisolated func warmFontRegistry() {
    _ = CTFontCreateWithName("AppleColorEmoji" as CFString, 12, nil)
}

/// The Mach-O sections live for the process lifetime. Copies of this value
/// share their backing data and the sorted sprite ranges.
nonisolated struct FontResources: Sendable {
    let bundledData: Data
    let symbolsData: Data
    let sprites: [FontRange]

    var bundled: CTFont? { Self.embedded(bundledData) }
    var symbols: CTFont? { Self.embedded(symbolsData) }

    private static func embedded(_ data: Data) -> CTFont? {
        guard let descriptor = CTFontManagerCreateFontDescriptorFromData(data as CFData) else { return nil }
        return CTFontCreateWithFontDescriptor(descriptor, 12, nil)
    }
}
