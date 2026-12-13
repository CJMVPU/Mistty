import Darwin

/// Placement offsets index the full instance buffer, including placements whose texture is still pending.
/// Texture pointers are borrowed from the renderer's image cache until its next upload.
nonisolated final class TerminalImageLayers {
    struct Record {
        let texture: UnsafeMutableRawPointer
        let index: Int
    }

    private var storage: UnsafeMutablePointer<Record>?
    private var capacity = 0
    private var count = 0
    private var placementRevision: UInt64?
    private(set) var textureRevision: UInt64?
    private(set) var belowBackground = 0
    private(set) var belowText = 0
    private let allocate: (Int) -> UnsafeMutableRawPointer?

    init(allocate: @escaping (Int) -> UnsafeMutableRawPointer? = { malloc($0) }) {
        self.allocate = allocate
    }

    var records: UnsafeBufferPointer<Record> { .init(start: storage, count: count) }

    func update(placements: UnsafeBufferPointer<FrameImagePlacement>, revision: UInt64, textures: UInt64,
                belowBackground: Int, belowText: Int, texture: (UInt32) -> UnsafeMutableRawPointer?) -> Bool {
        if placementRevision == revision && textureRevision == textures { return true }
        placementRevision = nil
        textureRevision = nil
        count = 0
        self.belowBackground = 0
        self.belowText = 0
        for (index, placement) in placements.enumerated() {
            guard let handle = texture(placement.image_id) else { continue }
            if count == capacity {
                let next = max(8, capacity + capacity / 2)
                let (bytes, overflow) = next.multipliedReportingOverflow(by: MemoryLayout<Record>.stride)
                guard !overflow, let replacement = allocate(bytes)?.bindMemory(to: Record.self, capacity: next) else { return false }
                if let storage { replacement.initialize(from: storage, count: count) }
                free(storage)
                storage = replacement
                capacity = next
            }
            storage![count] = Record(texture: handle, index: index)
            count += 1
            if index < belowBackground { self.belowBackground += 1 }
            if index < belowText { self.belowText += 1 }
        }
        placementRevision = revision
        textureRevision = textures
        return true
    }

    deinit { free(storage) }
}
