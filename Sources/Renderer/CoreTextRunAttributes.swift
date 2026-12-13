import CoreText
import Foundation

/// Per-shaper Core Text attributes. Slot numbers are valid only within one font grid lifetime.
nonisolated final class CoreTextRunAttributes {
    private let standard, explicit: CFDictionary
    private let allocate: (Int) -> UnsafeMutableRawPointer?
    private var grid: UInt64?
    private var slots: UnsafeMutablePointer<CFDictionary?>?
    private var capacity = 0

    init(features: [OpenTypeFeature] = [], allocate: @escaping (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) {
        func settings(_ values: [OpenTypeFeature]) -> CFDictionary {
            let list = values.map { [kCTFontOpenTypeFeatureTag: $0.tag as NSString, kCTFontOpenTypeFeatureValue: NSNumber(value: Int32(bitPattern: $0.value))] }
            return [kCTFontFeatureSettingsAttribute: list] as CFDictionary
        }
        standard = settings([.init(tag: "liga", value: 1)] + features)
        explicit = settings(features)
        self.allocate = allocate
    }

    private func discard(retiringInto client: CoreTextReleaseClient?) {
        guard let slots else { return }
        for i in 0..<capacity {
            if let value = slots[i] {
                client?.append(value)
                slots[i] = nil
            }
        }
    }

    func attributes(grid id: UInt64, slot: UInt16, releases: CoreTextReleaseClient, load: () -> (CTFont, Bool)?) -> CFDictionary? {
        if grid != id {
            discard(retiringInto: releases)
            grid = id
        }
        let index = Int(slot)
        if index < capacity, let value = slots?[index] {
            return value
        }
        if index >= capacity {
            let next = max(index + 1, max(8, capacity * 2))
            guard let buffer = allocate(next * MemoryLayout<CFDictionary?>.stride) else { return nil }
            let expanded = buffer.bindMemory(to: CFDictionary?.self, capacity: next)
            if let slots { expanded.moveInitialize(from: slots, count: capacity); free(slots) }
            (expanded + capacity).initialize(repeating: nil, count: next - capacity)
            slots = expanded
            capacity = next
        }
        guard let (original, suppressDefaults) = load() else { return nil }
        let descriptor = CTFontDescriptorCreateWithAttributes(suppressDefaults ? explicit : standard)
        let font = CTFontCreateCopyWithAttributes(original, 0, nil, descriptor)
        let attributes = [kCTFontAttributeName: font] as CFDictionary
        slots![index] = attributes
        releases.append(descriptor)
        releases.append(font)
        return attributes
    }

    deinit {
        slots?.deinitialize(count: capacity)
        free(slots)
    }
}
