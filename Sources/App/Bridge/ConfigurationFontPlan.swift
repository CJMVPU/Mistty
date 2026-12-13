import Foundation

/// Copies the font operands out of a configuration generation. Font keys retain
/// their exact bytes, including family names which are not valid Unicode.
nonisolated struct ConfigurationFontPlan {
    let config: UnsafeMutableRawPointer
    let fields: UnsafeBufferPointer<ConfigField>

    private func field(_ name: String) -> ConfigField {
        Array(name.utf8).withUnsafeBufferPointer { ConfigurationSchema.field($0, in: fields)! }
    }

    private func slot<T>(_ name: String, as type: T.Type) -> T {
        (config + field(name).input.offset).load(as: type)
    }

    private static func key(_ family: Data, style: Data? = nil, axes: [FontGridPlan.Key.Axis] = []) -> FontGridPlan.Key {
        .init(family: family, style: style, scalar: 0, size: 0, bold: false, italic: false, monospace: false, axes: axes)
    }

    func make(resources: FontResourcesRecord) -> FontGridPlan {
        var settings = FontGridPlan.Settings()
        settings.synthetic = UInt8(ConfigurationSchema.atom(field("font-synthetic-style"), in: config).bits)
        for (index, suffix) in ["", "-bold", "-italic", "-bold-italic"].enumerated() {
            let style = ConfigurationSchema.atom(field("font-style" + suffix), in: config)
            let bytes = Data(UnsafeBufferPointer(start: style.data, count: Int(style.bits)))
            let disabled = bytes.elementsEqual("false".utf8)
            if disabled && index > 0 { settings.enabled &= ~(1 << (index - 1)) }
            let name = disabled || bytes.elementsEqual("default".utf8) ? nil : bytes
            let variation = slot("font-variation" + suffix, as: ConfigAxes.self)
            let axes = UnsafeBufferPointer(start: variation.axes, count: variation.count).map { FontGridPlan.Key.Axis(id: $0.id, value: $0.value) }
            if let owner = slot("font-family" + suffix, as: ConfigStrings.self).owner {
                let families = ConfigurationStrings.borrow(owner)
                settings.families[index] = (0..<families.count).map { Self.key(Data(families.bytes(at: $0)), style: name, axes: axes) }
            }
        }
        if let owner = slot("font-codepoint-map", as: ConfigMappings.self).owner {
            settings.rules = CodepointMapping.Store.borrow(owner).rows.map {
                .init(first: $0.first, last: $0.last, key: Self.key(Data($0.bytes)))
            }
        }
        let values = Self.metricNames.map { slot("adjust-" + $0, as: ConfigMetric.self) }
        settings.metrics = Self.orderedMetrics(values)
        return FontGridPlan(settings: settings, resources: FontResources(resources))
    }

    static let metricNames = ["cell-width", "cell-height", "font-baseline", "underline-position", "underline-thickness",
                              "strikethrough-position", "strikethrough-thickness", "overline-position", "overline-thickness",
                              "box-thickness", "cursor-thickness", "cursor-height", "icon-height"]

    // Cell-height adjusts other metrics in place, so iteration order can affect
    // pixels. Keep the observable application order for existing configurations.
    static func orderedMetrics(_ values: [ConfigMetric]) -> [FontGridPlan.Metric] {
        let home = [5, 13, 16, 13, 10, 14, 1, 28, 30, 16, 6, 27, 9]
        var slots = [Int?](repeating: nil, count: 8)
        func insert(_ index: Int) {
            let mask = slots.count - 1
            var position = home[index] & mask
            while slots[position] != nil { position = (position + 1) & mask }
            slots[position] = index
        }
        var count = 0
        for index in [0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 9, 12] where values[index].kind != ConfigMetricKind.unset {
            count += 1
            if count > slots.count * 4 / 5 {
                let previous = slots
                slots = .init(repeating: nil, count: previous.count * 2)
                for case let value? in previous { insert(value) }
            }
            insert(index)
        }
        return slots.compactMap { entry in
            entry.map { index in .init(field: UInt8(index), percent: values[index].kind == ConfigMetricKind.scale, value: values[index].value) }
        }
    }
}
