import CoreText
import Foundation
import GhosttyKit

nonisolated func warmFontRegistry() {
    _ = CTFontCreateWithName("AppleColorEmoji" as CFString, 12, nil)
}

typealias FontMatchTable = ghostty_font_match_cache_s
typealias FontMatch = ghostty_font_match_s

/// Borrowed static font bytes and the renderer's sorted sprite drawing ranges.
nonisolated final class FontResources {
    let assets: ghostty_font_resources_s
    init(_ assets: ghostty_font_resources_s) { self.assets = assets }

    var bundled: CTFont? { Self.embedded(assets.bundled, assets.bundled_len) }
    var symbols: CTFont? { Self.embedded(assets.symbols, assets.symbols_len) }

    private static func embedded(_ bytes: UnsafePointer<UInt8>, _ length: Int) -> CTFont? {
        guard let data = CFDataCreateWithBytesNoCopy(nil, bytes, length, kCFAllocatorNull),
              let descriptor = CTFontManagerCreateFontDescriptorFromData(data) else { return nil }
        return CTFontCreateWithFontDescriptor(descriptor, 12, nil)
    }
}
