import Darwin
import Foundation

/// A link's URL is copied under the grid lock. Its span never leaves the
/// locked hit test. The only retained positions are guarded by the same
/// screen, page and viewport identity as the accessible document.
nonisolated struct ScreenLink {
    let text: String
    let osc8: Bool
    let span: GestureRange

    static func explicit(at pin: PagePosition, in view: SurfaceTextView) -> Self? {
        let page = view.pages.reader.pointee.page(pin.node!).pointee
        let offset = UInt32(truncatingIfNeeded: page.rowHeaders[Int(pin.y)]) + UInt32(pin.x) * 8
        let base = page.memory.memory!
        guard (base + Int(offset)).load(as: UInt64.self) & CellWord.hyperlink != 0,
              let id = PageCellMap<UInt16>(base: base, layout: page.hyperlink_map).lookup(offset) else { return nil }
        let address = Int(page.hyperlink_set.items) + Int(id) * MemoryLayout<PhysicalHyperlinkItem>.stride
        let link = (base + address).load(as: PhysicalHyperlinkEntry.self)
        let bytes = (base + Int(link.uri_offset)).assumingMemoryBound(to: UInt8.self)
        guard let text = String(bytes: UnsafeBufferPointer(start: bytes, count: link.uri_length), encoding: .utf8) else { return nil }
        return .init(text: text, osc8: true, span: .init(start: pin, end: pin, rectangle: false))
    }
}

nonisolated final class ScreenLinkIndex {
    typealias Scan = (UnsafeBufferPointer<UInt8>, (Range<Int>) -> Bool) -> Bool
    private struct Identity: Equatable {
        let document: SurfaceAccessibility.Content
        let viewport: SurfaceAccessibility.Position
    }
    private var identity: Identity?
    private var line: GestureRange?
    private var matches: [ScreenLink] = []

    func invalidate() {
        identity = nil
        line = nil
        matches.removeAll(keepingCapacity: true)
    }

    func lookup(_ pin: PagePosition, host: ScreenGesture, scan: Scan) -> ScreenLink? {
        let read = SurfaceTextRead(view: host.view)
        let key = Identity(document: .init(read), viewport: .init(read.viewport))
        if identity == key, let line, contains(pin, in: line) {
            return matches.first { contains(pin, in: $0.span) }
        }
        invalidate()
        guard let span = host.query(.fullLine, at: pin) else { return nil }
        var bytes = [UInt8]()
        var map = ExportPositionMap()
        var sink = ExportSink()
        defer { map.release() }
        let options = PageTextOptions(columns: 0, rows: 0, unwrap: true, trim: false, trackPoints: true)
        let success = withUnsafeMutablePointer(to: &bytes) { buffer in
            withUnsafeMutablePointer(to: &map) { positions in
                sink.map = positions
                sink.context = UnsafeMutableRawPointer(buffer)
                sink.write = { context, bytes, _, count in
                    context!.assumingMemoryBound(to: [UInt8].self).pointee.append(contentsOf: UnsafeBufferPointer(start: bytes, count: count))
                    return true
                }
                return host.view.pages.format(from: span.start, through: span.end, options: options, to: sink)
            }
        }
        guard success else { return nil }
        var found: ScreenLink?
        var cacheable = true
        let complete = bytes.withUnsafeBufferPointer { subject in
            scan(subject) { range in
                guard let first = map.position(at: range.lowerBound), let last = map.position(at: range.upperBound - 1) else {
                    cacheable = false
                    return false
                }
                let target = GestureRange(start: first, end: last, rectangle: false)
                let selected = contains(pin, in: target)
                if matches.count >= 1024 { cacheable = false }
                if cacheable || selected {
                    guard let text = String(bytes: subject[range], encoding: .utf8) else { return false }
                    let link = ScreenLink(text: text, osc8: false, span: target)
                    if selected && found == nil { found = link }
                    if cacheable { matches.append(link) }
                }
                return cacheable || found == nil
            }
        }
        if cacheable && complete {
            identity = key
            line = span
        } else { invalidate() }
        return found
    }

    private func contains(_ pin: PagePosition, in span: GestureRange) -> Bool {
        ScreenSelection.contains(top: span.start, bottom: span.end, position: pin, rectangle: false)
    }
}
