import GhosttyKit
import MachO

/// Process-lifetime, read-only storage generated from the pinned Unicode database.
/// The section is shared by the terminal, font selector and shortcut matcher.
nonisolated struct TerminalUnicode: @unchecked Sendable {
    static let shared = TerminalUnicode()
    let blocks: UnsafePointer<UInt16>
    let properties: UnsafePointer<UInt16>
    let boundaries: UnsafePointer<UInt8>
    let emoji: UnsafePointer<ghostty_font_range_s>
    let emojiCount: Int
    private let folds: UnsafePointer<UInt64>
    private let foldCount: Int

    private init() {
        let image = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
        var size: UInt = 0
        guard let section = getsectiondata(image, "__TEXT", "__cg_unicode", &size), size >= 24 else {
            preconditionFailure("Missing terminal Unicode data")
        }
        let bytes = UnsafeRawPointer(section)
        let offsets = (0..<6).map { Int(bytes.load(fromByteOffset: $0 * 4, as: UInt32.self)) }
        precondition(offsets[0] == 24 && offsets[5] <= size && offsets == offsets.sorted())
        precondition(offsets[1] - offsets[0] == 16384 && offsets[3] - offsets[2] == 8192)
        precondition(offsets[4] % 8 == 0 && (offsets[5] - offsets[4]) % 16 == 0)
        blocks = (bytes + offsets[0]).assumingMemoryBound(to: UInt16.self)
        properties = (bytes + offsets[1]).assumingMemoryBound(to: UInt16.self)
        boundaries = (bytes + offsets[2]).assumingMemoryBound(to: UInt8.self)
        emoji = (bytes + offsets[3]).assumingMemoryBound(to: ghostty_font_range_s.self)
        emojiCount = (offsets[4] - offsets[3]) / MemoryLayout<ghostty_font_range_s>.stride
        folds = (bytes + offsets[4]).assumingMemoryBound(to: UInt64.self)
        foldCount = (offsets[5] - offsets[4]) / 16
    }

    /// The binding index folds ASCII inline. Other keys can expand to three scalars.
    func fold(_ code: UInt32) -> UInt64 {
        var first = 0, end = foldCount
        while first < end {
            let mid = (first + end) / 2
            let key = folds[mid * 2]
            if code < key { end = mid } else if code > key { first = mid + 1 } else { return folds[mid * 2 + 1] }
        }
        return UInt64(code)
    }
}
