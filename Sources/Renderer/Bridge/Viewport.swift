typealias RenderRowMarks = RenderGrapheme

nonisolated enum RenderCursorStyle {
    static let bar = UInt8(TerminalLimits.renderCursorBar)
    static let underline = UInt8(TerminalLimits.renderCursorUnderline)
    static let block = UInt8(TerminalLimits.renderCursorBlock)
    static let hollow = UInt8(TerminalLimits.renderCursorHollow)
    static let lock = UInt8(TerminalLimits.renderCursorLock)
    static let hidden = UInt8(TerminalLimits.renderCursorHidden)
}
