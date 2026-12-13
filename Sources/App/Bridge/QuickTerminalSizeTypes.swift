nonisolated extension QuickTerminalSize {
    init(from cStruct: ConfigQuickTerminalSize) {
        self.init(primary: Size(from: cStruct.primary), secondary: Size(from: cStruct.secondary))
    }

}

nonisolated extension QuickTerminalSize.Size {
    init?(from cStruct: QuickTerminalSizeRecord) {
        switch cStruct.tag {
        case QuickTerminalSizeTag.none:
            return nil
        case QuickTerminalSizeTag.percentage:
            self = .percentage(cStruct.value.percentage)
        case QuickTerminalSizeTag.pixels:
            self = .pixels(cStruct.value.pixels)
        default:
            assertionFailure()
            return nil
        }
    }

}

nonisolated extension QuickTerminalSize.Size {
    fileprivate var nativeValue: QuickTerminalSizeRecord {
        switch self {
        case .percentage(let value):
            .init(tag: QuickTerminalSizeTag.percentage, value: .init(percentage: value))
        case .pixels(let pixels):
            .init(tag: QuickTerminalSizeTag.pixels, value: .init(pixels: pixels))
        }
    }
}

nonisolated func configParseQuickTerminalSize(
    _ bytes: UnsafePointer<UInt8>, _ count: Int, _ output: UnsafeMutablePointer<ConfigQuickTerminalSize>
) -> Int32 {
    var size = QuickTerminalSize()
    let status: Int32
    do {
        try size.parse(.init(start: bytes, count: count))
        status = 0
    } catch {
        status = error.rawValue
    }
    if let primary = size.primary { output.pointee.primary = primary.nativeValue }
    if let secondary = size.secondary {
        output.pointee.secondary = secondary.nativeValue
    } else if status == 0 {
        output.pointee.secondary = .init()
    }
    return status
}
