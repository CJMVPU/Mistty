import GhosttyKit

nonisolated extension QuickTerminalSize {
    init(from cStruct: ghostty_config_quick_terminal_size_s) {
        self.init(primary: Size(from: cStruct.primary), secondary: Size(from: cStruct.secondary))
    }

}

nonisolated extension QuickTerminalSize.Size {
    init?(from cStruct: ghostty_quick_terminal_size_s) {
        switch cStruct.tag {
        case GHOSTTY_QUICK_TERMINAL_SIZE_NONE:
            return nil
        case GHOSTTY_QUICK_TERMINAL_SIZE_PERCENTAGE:
            self = .percentage(cStruct.value.percentage)
        case GHOSTTY_QUICK_TERMINAL_SIZE_PIXELS:
            self = .pixels(cStruct.value.pixels)
        default:
            assertionFailure()
            return nil
        }
    }

}

nonisolated extension QuickTerminalSize.Size {
    fileprivate var nativeValue: ghostty_quick_terminal_size_s {
        switch self {
        case .percentage(let value):
            .init(tag: GHOSTTY_QUICK_TERMINAL_SIZE_PERCENTAGE, value: .init(percentage: value))
        case .pixels(let pixels):
            .init(tag: GHOSTTY_QUICK_TERMINAL_SIZE_PIXELS, value: .init(pixels: pixels))
        }
    }
}

nonisolated func configParseQuickTerminalSize(
    _ bytes: UnsafePointer<UInt8>, _ count: Int, _ output: UnsafeMutablePointer<ghostty_config_quick_terminal_size_s>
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
