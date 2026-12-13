import CoreText
import Foundation
import GhosttyKit
import OSLog

/// Font selection, lazy loading and raster face identity shared by the pane and +show-face.
nonisolated final class ConfiguredFontFaces {
    enum Face { case family(String), sprite, missing }
    enum Failure: Error { case configuration(String), grid(String), face(String) }
    typealias Style = CoreTextFontCollection.Style
    typealias Presentation = CoreTextFontCollection.Presentation
    private typealias Entry = CoreTextFontCollection.Face

    private let plan: FontGridPlan
    private let diagnostics: Logger?
    private let size: ghostty_pane_font_s
    private var points: Float { size.points }
    private let collection = CoreTextFontCollection()
    private struct Pending {
        let axes: [FontGridPlan.Key.Axis]
        let adjustSize: Bool
    }
    private var deferred: [ObjectIdentifier: Pending] = [:]
    // The grid packs a 13-bit slot above three style bits. The last slot is the sprite face.
    static let sprite = Int32(8191 << 3)
    init(_ plan: FontGridPlan, size: ghostty_pane_font_s, diagnostics: Bool = false) {
        self.plan = plan.forGrid()
        self.size = size
        self.diagnostics = diagnostics ? Logger(subsystem: "Mistty", category: "font_shared_grid_set") : nil
    }

    static func visit(_ config: ghostty_config_storage_s, scalars: [UInt32], style: Style,
                      presentation: Presentation?, _ body: (UInt32, Face) -> Void) -> Failure? {
        guard let raw = config.font_plan else { return .configuration("OutOfMemory") }
        let grid = ConfiguredFontFaces(Unmanaged<FontGridPlan>.fromOpaque(raw).takeUnretainedValue(), size: .init(points: config.font_points, xdpi: 96, ydpi: 96))
        do {
            try grid.populate()
            for scalar in scalars { body(scalar, try grid.resolve(scalar, style: style, presentation: presentation)) }
            return nil
        } catch { return error }
    }

    func populate() throws(Failure) {
        var failed: Failure?
        do {
            try plan.populate(points: points) { style, selection in
                do throws(Failure) {
                    try self.add(selection, style: style)
                    return true
                } catch {
                    failed = error
                    return false
                }
            }
        } catch { throw failed ?? .grid(error == .fontData ? "FontInitFailure" : "OutOfMemory") }
        guard let primary = collection.face(0, 0), (try? load(primary)) != nil else { throw .grid("CannotLoadPrimaryFont") }
    }

    private func add(_ selection: FontGridPlan.Selection, style: Style) throws(Failure) {
        switch selection {
        case .system(let font, let axes, let fallback):
            if !fallback { diagnostics?.info("font \(String(describing: style), privacy: .public): \(CTFontCopyDisplayName(font) as String, privacy: .public)") }
            guard append(font, axes: axes, style: style, fallback: fallback) >= 0 else { throw .grid("CollectionFull") }
        case .bundled(let font, let variant, let fallback):
            guard let base = CoreTextRasterFace.sized(font, size: size) else { throw .grid("FontInitFailure") }
            let result = variant.enabled(in: plan.settings.synthetic) ? base.styled(variant, points: points) : base
            guard let result else { throw .grid("FontInitFailure") }
            try addLoaded(result, style: style, fallback: fallback, adjustSize: fallback)
        case .symbols(let font):
            guard let face = CoreTextRasterFace.sized(font, size: size) else { throw .grid("FontInitFailure") }
            try addLoaded(face, style: .regular, fallback: true)
        case .completeStyles:
            do {
                try collection.completeStyles(plan.settings.synthetic) { face, operation, target in
                    guard (try? self.load(face)) != nil else { return false }
                    if operation == .regular { return true }
                    guard let base = face.raster?.face,
                          let copy = base.styled(operation, points: self.points) else { return false }
                    try self.addLoaded(copy, style: target, fallback: false, normalize: false)
                    return true
                }
            } catch CoreTextFontCollection.StyleError.noTextFace {
                throw .grid("DefaultUnavailable")
            } catch {
                throw .grid("OutOfMemory")
            }
        case .missing(let family):
            let name = String(data: family, encoding: .utf8) ?? ""
            diagnostics?.warning("font-family \(String(describing: style), privacy: .public) not found: \(name, privacy: .public)")
        }
    }

    private func addLoaded(_ font: CoreTextRasterFace, style: Style, fallback: Bool, adjustSize: Bool = false, normalize: Bool = true) throws(Failure) {
        guard collection.count(style.rawValue) < 8190 else { throw .grid("CollectionFull") }
        guard let raster = normalize ? resized(font, adjusting: adjustSize) : font else { throw .grid("SetSizeFailed") }
        let face = Entry(font: raster.font, fallback: fallback)
        try store(raster, for: face)
        collection.append(face, style: style.rawValue)
    }

    private func append(_ font: CTFont, axes: [FontGridPlan.Key.Axis], style: Style, fallback: Bool, adjustSize: Bool = false) -> Int32 {
        let slot = collection.count(style.rawValue)
        guard slot < 8190 else { return -1 }
        let face = Entry(font: font, fallback: fallback)
        deferred[ObjectIdentifier(face)] = Pending(axes: axes, adjustSize: adjustSize)
        collection.append(face, style: style.rawValue)
        return Int32(slot)
    }

    private func resized(_ face: CoreTextRasterFace, adjusting: Bool) -> CoreTextRasterFace? {
        var target = size
        if adjusting, let primary = collection.face(0, 0), (try? load(primary)) != nil {
            target.points *= Float(collection.primaryMetrics().scale(relativeTo: CoreTextFontMetrics.measure(face.font), adjustment: 1))
        }
        return CoreTextRasterFace.sized(face.font, size: target, bold: face.boldWidth >= 0)
    }

    private func load(_ face: Entry) throws(Failure) {
        let id = ObjectIdentifier(face)
        guard let pending = deferred[id] else { return }
        guard var raster = CoreTextRasterFace.sized(face.font, size: size) else { throw .face("OutOfMemory") }
        if !pending.axes.isEmpty {
            let axes = pending.axes.map { ghostty_font_axis_s(id: $0.id, value: $0.value) }
            guard let varied = axes.withUnsafeBufferPointer({ raster.varying($0) }) else { throw .face("OutOfMemory") }
            raster = varied
        }
        if pending.adjustSize, collection.face(0, 0) !== face {
            guard let resized = resized(raster, adjusting: true) else { throw .face("OutOfMemory") }
            raster = resized
        }
        try store(raster, for: face)
        deferred.removeValue(forKey: id)
    }

    private func store(_ raster: CoreTextRasterFace, for face: Entry) throws(Failure) {
        guard let loaded = CoreTextRasterFace.Loaded(raster) else { throw .face("OutOfMemory") }
        face.raster = loaded
        face.load(raster.font, colors: raster.colors)
    }

    // Only published slots may be read while holding the shared grid lock.
    func loadedFace(_ index: UInt16) -> CoreTextRasterFace? {
        collection.face(UInt8(index & 7), index >> 3)?.raster?.face
    }

    func raster(_ index: UInt16) -> UnsafeMutablePointer<ghostty_loaded_face_s>? {
        guard let face = collection.face(UInt8(index & 7), index >> 3), (try? load(face)) != nil else { return nil }
        return face.raster?.view
    }

    func supports(_ index: UInt16, scalar: UInt32, mode: UInt8) -> Bool {
        collection.match(UInt8(index & 7), Int32(index >> 3), scalar, mode) >= 0
    }

    var metrics: FontCellMetrics {
        var metrics = collection.primaryMetrics().cellMetrics()
        plan.settings.metrics.map(\.modifier).withUnsafeBufferPointer { metrics.apply($0) }
        return metrics
    }

    private static func contains(_ ranges: UnsafePointer<ghostty_font_range_s>, _ count: Int, _ scalar: UInt32) -> Bool {
        var first = 0, last = count
        while first < last {
            let middle = (first + last) / 2
            let range = ranges[middle]
            if scalar < range.first {
                last = middle
            } else if scalar > range.last {
                first = middle + 1
            } else {
                return true
            }
        }
        return false
    }

    func index(_ scalar: UInt32, style: Style, presentation: Presentation?) -> Int32 {
        guard let resources = plan.resources else { return -1 }
        let data = TerminalUnicode.shared
        let emoji = Self.contains(data.emoji, data.emojiCount, scalar)
        let mode = presentation ?? (emoji ? .defaultEmoji : .defaultText)
        let sprite = Self.contains(resources.assets.sprites, resources.assets.sprite_count, scalar) ? Self.sprite : nil
        return CoreTextFontCollection.lookup(.init(scalar: scalar, style: style, sprite: sprite, presentation: mode), plan: plan,
            collection: { self.collection }, mappedFace: { font, axes in
                font.map { self.append($0, axes: axes, style: .regular, fallback: false, adjustSize: true) } ?? -1
            }, discover: {
                let request = CoreTextFontRegistry.Request(family: nil, style: nil, scalar: scalar, size: self.points,
                                                           bold: false, italic: false, monospace: false)
                let list = CoreTextFontRegistry.matches(request, origin: { self.collection.face(0, 0)?.font })
                let required: UInt8 = mode == .any ? 0 : (mode.requiresColor(fallback: true) == true ? 2 : 1)
                guard let font = CoreTextFontRegistry.select(list, scalar: scalar, presentation: required) else { return -1 }
                self.diagnostics?.info("found codepoint \(scalar, format: .hex) in fallback face=\(CTFontCopyDisplayName(font) as String, privacy: .public)")
                let slot = self.append(font, axes: [], style: .regular, fallback: true, adjustSize: true)
                return slot < 0 ? -1 : slot << 3
            })
    }

    private func resolve(_ scalar: UInt32, style: Style, presentation: Presentation?) throws(Failure) -> Face {
        let index = index(scalar, style: style, presentation: presentation)
        if index == Self.sprite { return .sprite }
        guard index >= 0, let face = collection.face(UInt8(index & 7), UInt16(index >> 3)) else { return .missing }
        try load(face)
        return .family(CTFontCopyFamilyName(face.font) as String)
    }
}

nonisolated extension ConfiguredFontFaces {
    /// A missing glyph is cacheable. A temporarily unavailable raster face
    /// must be retried without publishing a half-loaded collection index.
    func loadedIndex(_ request: FontMatch) -> Int32 {
        let mode: Presentation? = request.presentation == 0 ? nil : .init(rawValue: request.presentation)
        let result = index(request.scalar, style: .init(rawValue: request.style)!, presentation: mode)
        if result >= 0 && result != Self.sprite && raster(UInt16(result)) == nil { return -3 }
        return result
    }
}
