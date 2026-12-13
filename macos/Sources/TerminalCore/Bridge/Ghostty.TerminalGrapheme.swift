import GhosttyKit

nonisolated extension TerminalGrapheme {
    @inline(__always)
    static func property(of scalar: UInt32) -> UInt16 {
        let data = TerminalUnicode.shared
        return data.properties[Int(data.blocks[Int(scalar >> 8)]) + Int(scalar & 255)]
    }

    @inline(__always)
    static func transition(_ key: UInt16) -> UInt8 { TerminalUnicode.shared.boundaries[Int(key)] }
}
