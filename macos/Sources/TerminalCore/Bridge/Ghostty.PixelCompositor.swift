import GhosttyKit

typealias KittyBlitRect = ghostty_kitty_pixel_rect_s

nonisolated enum PixelLayout {
    static let gray = UInt8(GHOSTTY_PIXEL_GRAY)
    static let grayAlpha = UInt8(GHOSTTY_PIXEL_GRAY_ALPHA)
    static let rgb = UInt8(GHOSTTY_PIXEL_RGB)
    static let rgba = UInt8(GHOSTTY_PIXEL_RGBA)
    static let bgr = UInt8(GHOSTTY_PIXEL_BGR)
    static let bgra = UInt8(GHOSTTY_PIXEL_BGRA)
}
