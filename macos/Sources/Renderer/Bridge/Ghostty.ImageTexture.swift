import GhosttyKit

typealias RenderImageRecord = ghostty_renderer_image_s
typealias RenderImagePixels = ghostty_renderer_pixels_s
typealias RenderImageResources = ghostty_metal_resources_s
typealias RenderImageTexture = ghostty_metal_texture_s

nonisolated enum RenderImageStatus {
    static let keep = UInt8(GHOSTTY_RENDER_IMAGE_KEEP)
    static let remove = UInt8(GHOSTTY_RENDER_IMAGE_REMOVE)
    static let noMemory = UInt8(GHOSTTY_RENDER_IMAGE_NO_MEMORY)
    static let uploadFailed = UInt8(GHOSTTY_RENDER_IMAGE_UPLOAD_FAILED)
}

extension RenderImageResources {
    nonisolated func makeImage(_ device: UnsafeMutableRawPointer, _ pixels: RenderImagePixels) -> RenderImageTexture? {
        var result = RenderImageTexture()
        let width = Int(pixels.width), height = Int(pixels.height)
        guard texture(device, GHOSTTY_METAL_IMAGE, width, height, pixels.data, width * height * 4, &result) else { return nil }
        return result
    }
}

typealias RenderImageSlots = ghostty_renderer_image_slots_s
typealias RenderImageEntry = ghostty_renderer_image_entry_s
typealias RenderCapturePlacement = ghostty_metal_placement_s

typealias RenderImageAnchor = ghostty_render_anchor_s
typealias RenderPlacements = ghostty_render_placements_s
typealias RenderPlaceholder = ghostty_render_placeholder_s
typealias RenderLayerEnds = ghostty_render_layer_ends_s

typealias RenderStorageView = ghostty_render_storage_s
