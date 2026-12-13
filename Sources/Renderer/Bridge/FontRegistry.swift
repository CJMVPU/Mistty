import CoreText
import Foundation

nonisolated func warmFontRegistry() {
    _ = CTFontCreateWithName("AppleColorEmoji" as CFString, 12, nil)
}

/// Borrowed static font bytes and the renderer's sorted sprite drawing ranges.
nonisolated final class FontResources {
    let assets: FontResourcesRecord
    init(_ assets: FontResourcesRecord) { self.assets = assets }

    var bundled: CTFont? { Self.embedded(assets.bundled, assets.bundled_len) }
    var symbols: CTFont? { Self.embedded(assets.symbols, assets.symbols_len) }

    private static func embedded(_ bytes: UnsafePointer<UInt8>, _ length: Int) -> CTFont? {
        guard let data = CFDataCreateWithBytesNoCopy(nil, bytes, length, kCFAllocatorNull),
              let descriptor = CTFontManagerCreateFontDescriptorFromData(data) else { return nil }
        return CTFontCreateWithFontDescriptor(descriptor, 12, nil)
    }
}
