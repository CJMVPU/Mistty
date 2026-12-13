nonisolated public struct ConfigKeyRemaps {
    var sources: InlineArray<8, UInt16> = .init(repeating: 0)
    var targets: InlineArray<8, UInt16> = .init(repeating: 0)
    var count: Int = 0
}

nonisolated struct ConfigInput: Equatable {
    let path: Bool
    let bytes: [UInt8]
}

nonisolated public struct ConfigColor {
    var r: UInt8 = 0
    var g: UInt8 = 0
    var b: UInt8 = 0
}
