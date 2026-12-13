import Darwin
import Synchronization

/// Owns one CPU pixel plane and its packing journal. The grid lock protects pixel borrows and mutations.
nonisolated final class TerminalGlyphAtlas {
    private struct Node { var x, y, width: UInt32 }
    private struct Change {
        var version: UInt = 0
        var region = AtlasRegion()
    }

    private var pixels: UnsafeMutableRawPointer
    private(set) var size: UInt32
    let depth: Int
    var pixelPlane: UnsafeRawBufferPointer { .init(start: pixels, count: Int(size) * Int(size) * depth) }
    private var nodes: UnsafeMutablePointer<Node>
    private var capacity = 64
    private var count = 0
    private var history = InlineArray<256, Change>(repeating: Change())
    private let published = Atomic<UInt>(0)
    var version: UInt { published.load(ordering: .relaxed) }
    var nodeBytes: Int { capacity * MemoryLayout<Node>.stride }

    static func byteCount(size: UInt32, depth: Int) -> Int? {
        guard size >= 2, [1, 3, 4].contains(depth) else { return nil }
        let (area, areaOverflow) = Int(size).multipliedReportingOverflow(by: Int(size))
        let (bytes, byteOverflow) = area.multipliedReportingOverflow(by: depth)
        return areaOverflow || byteOverflow ? nil : bytes
    }

    init?(size: UInt32, depth: Int) {
        guard let bytes = Self.byteCount(size: size, depth: depth), let plane = calloc(1, bytes) else { return nil }
        guard let memory = malloc(64 * MemoryLayout<Node>.stride) else {
            free(plane)
            return nil
        }
        self.pixels = plane
        self.size = size
        self.depth = depth
        nodes = memory.bindMemory(to: Node.self, capacity: capacity)
        resetSkyline()
    }

    deinit {
        free(nodes)
        free(pixels)
    }

    private var full: AtlasRegion { .init(x: 0, y: 0, width: size, height: size) }

    func clear() {
        memset(pixels, 0, Int(size) * Int(size) * depth)
        resetSkyline()
    }

    private func resetSkyline() {
        count = 1
        nodes[0] = Node(x: 1, y: 1, width: size - 2)
        record(full)
    }

    private func spaceForNode() -> Bool {
        guard count == capacity else { return true }
        // Preserve the reported skyline capacity: half the demand plus one arm64 cache line.
        let minimum = capacity + 1
        let next = minimum + minimum / 2 + 128 / MemoryLayout<Node>.stride
        guard let memory = realloc(nodes, next * MemoryLayout<Node>.stride) else { return false }
        nodes = memory.bindMemory(to: Node.self, capacity: next)
        capacity = next
        return true
    }

    private func moveNodes(from: Int, to: Int, length: Int) {
        if length > 0 { memmove(nodes + to, nodes + from, length * MemoryLayout<Node>.stride) }
    }

    enum Status: UInt8 { case ok, full, outOfMemory }

    /// Skyline packing keeps a one-pixel border. Equal top edges choose the
    /// narrowest starting node, preserving the positions of previously packed glyphs.
    func reserve(_ region: inout AtlasRegion) -> Status {
        let width = region.width, height = region.height
        if width == 0 && height == 0 { return .ok }
        var best: Int?, bestWidth = UInt32.max, bestTop = UInt32.max
        for index in 0..<count {
            let node = nodes[index]
            guard width <= size - 1 - node.x else { continue }
            var y = node.y
            var remaining = width
            var i = index
            while remaining > 0 {
                let next = nodes[i]
                y = max(y, next.y)
                if y >= size || height > size - 1 - y { break }
                remaining -= min(remaining, next.width)
                i += 1
            }
            guard remaining == 0 else { continue }
            let (top, overflow) = y.addingReportingOverflow(height)
            guard !overflow, top < bestTop || (top == bestTop && node.width > 0 && node.width < bestWidth) else { continue }
            best = index
            bestTop = top
            bestWidth = node.width
            region.x = node.x
            region.y = y
        }
        guard let best else { return .full }
        guard spaceForNode() else { return .outOfMemory }
        moveNodes(from: best, to: best + 1, length: count - best)
        count += 1
        nodes[best] = Node(x: region.x, y: bestTop, width: width)
        let edge = region.x + width
        var end = best + 1
        while end < count && nodes[end].x < edge {
            let overlap = edge - nodes[end].x
            if overlap < nodes[end].width {
                nodes[end].x += overlap
                nodes[end].width -= overlap
                break
            }
            end += 1
        }
        let removed = end - best - 1
        if removed > 0 {
            moveNodes(from: end, to: best + 1, length: count - end)
            count -= removed
        }
        var i = 0
        while i + 1 < count {
            if nodes[i].y != nodes[i + 1].y { i += 1; continue }
            nodes[i].width += nodes[i + 1].width
            moveNodes(from: i + 2, to: i + 1, length: count - i - 2)
            count -= 1
        }
        return .ok
    }

    func insert(_ mask: TerminalSpriteMask, glyph: inout AtlasGlyph) -> Status {
        precondition(depth == 1)
        glyph = mask.glyph()
        let status = reserve(&glyph.region)
        if status == .ok, glyph.region.width > 0, glyph.region.height > 0 {
            let start = pixels + Int(glyph.region.y) * Int(size) + Int(glyph.region.x)
            mask.draw(into: start, stride: Int(size))
            record(glyph.region)
        }
        return status
    }

    func insert(_ region: inout AtlasRegion, source: UnsafeRawPointer?, stride: Int) -> Status {
        let status = reserve(&region)
        if status == .ok, let source, region.width > 0, region.height > 0 {
            write(region, source: source, stride: stride)
        }
        return status
    }

    /// Source begins at the selected glyph's top-left texel. It can point into
    /// a larger sprite canvas and retain that canvas's row stride.
    func write(_ region: AtlasRegion, source: UnsafeRawPointer, stride: Int) {
        let rowBytes = Int(region.width) * depth
        let targetStride = Int(size) * depth
        let target = pixels + Int(region.y) * targetStride + Int(region.x) * depth
        for row in 0..<Int(region.height) {
            memcpy(target + row * targetStride, source + row * stride, rowBytes)
        }
        record(region)
    }

    func grow(size newSize: UInt32) -> Bool {
        if newSize == size { return true }
        guard newSize > size, let bytes = Self.byteCount(size: newSize, depth: depth),
              let replacement = calloc(1, bytes) else { return false }
        guard spaceForNode() else {
            free(replacement)
            return false
        }
        let oldSize = size, oldPixels = pixels
        size = newSize
        pixels = replacement
        let oldStride = Int(oldSize) * depth
        write(.init(x: 0, y: 1, width: oldSize, height: oldSize - 2),
              source: oldPixels + oldStride, stride: oldStride)
        free(oldPixels)
        nodes[count] = Node(x: oldSize - 1, y: 1, width: newSize - oldSize)
        count += 1
        record(full)
        return true
    }

    private func record(_ region: AtlasRegion) {
        let next = version + 1
        history[Int(next % 256)] = .init(version: next, region: region)
        // Writers hold the grid's exclusive lock. Frame slots can check this stamp before taking a read lock.
        published.store(next, ordering: .releasing)
    }

    private static func union(_ a: AtlasRegion, _ b: AtlasRegion) -> AtlasRegion {
        let x = min(a.x, b.x), y = min(a.y, b.y)
        return .init(x: x, y: y, width: max(a.x + a.width, b.x + b.width) - x,
                     height: max(a.y + a.height, b.y + b.height) - y)
    }

    /// A reader advances its own version only after a successful GPU upload.
    /// Coalesce adjacent writes when this adds no texels, collapse at eight rectangles.
    func changes(since: UInt, into output: UnsafeMutableBufferPointer<AtlasRegion>) -> Int {
        if since == version { return 0 }
        guard since > 0, since < version, version - since <= 256 else { output[0] = full; return 1 }
        var length = 0, collapsed = false
        for v in (since + 1)...version {
            let change = history[Int(v % 256)]
            guard change.version == v else { output[0] = full; return 1 }
            var region = change.region
            if collapsed { output[0] = Self.union(output[0], region); continue }
            var i = 0
            while i < length {
                let old = output[i]
                let merged = Self.union(old, region)
                if UInt64(merged.width) * UInt64(merged.height) <=
                    UInt64(old.width) * UInt64(old.height) + UInt64(region.width) * UInt64(region.height) {
                    region = merged
                    length -= 1
                    output[i] = output[length]
                    i = 0
                } else { i += 1 }
            }
            if length == output.count {
                for index in 0..<length { region = Self.union(output[index], region) }
                output[0] = region
                length = 1
                collapsed = true
            } else {
                output[length] = region
                length += 1
            }
        }
        return length
    }
}
