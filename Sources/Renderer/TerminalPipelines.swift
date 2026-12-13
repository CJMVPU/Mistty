import Metal
import os

/// All render states used by one pane, built from the window renderer's bundled MSL.
nonisolated final class TerminalPipelines {
    static let glyphStride = MemoryLayout<TerminalGlyphInstance>.stride

    let imageLayers = TerminalImageLayers()
    let scenes: TerminalScrollScene
    let snapshotScale, backgroundColor, scrollPresent, scrollCompose: any MTLRenderPipelineState
    let smoothCursor, cellBackground, cellText, image, backgroundImage: any MTLRenderPipelineState

    enum Failure: Error { case defaultLibraryMissing }

    init(device: any MTLDevice, format: MTLPixelFormat) throws {
        scenes = TerminalScrollScene(device: device, format: format)
        guard let library = device.makeDefaultLibrary() else { throw Failure.defaultLibraryMissing }
        let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())

        func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
            let function = MTL4LibraryFunctionDescriptor()
            function.library = library
            function.name = name
            return function
        }

        func make(_ vertex: String, _ fragment: String, blending: Bool,
                  vertices: MTLVertexDescriptor? = nil) throws -> any MTLRenderPipelineState {
            let descriptor = MTL4RenderPipelineDescriptor()
            descriptor.vertexFunctionDescriptor = function(vertex)
            descriptor.fragmentFunctionDescriptor = function(fragment)
            descriptor.vertexDescriptor = vertices
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = format
            color.blendingState = blending ? .enabled : .disabled
            if blending {
                color.rgbBlendOperation = .add
                color.alphaBlendOperation = .add
                color.sourceRGBBlendFactor = .one
                color.sourceAlphaBlendFactor = .one
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try compiler.makeRenderPipelineState(descriptor: descriptor)
        }

        snapshotScale = try make("snapshot_scale_vertex", "snapshot_scale_fragment", blending: false)
        backgroundColor = try make("full_screen_vertex", "bg_color_fragment", blending: false)
        scrollPresent = try make("full_screen_vertex", "scroll_compose_fragment", blending: true)
        scrollCompose = try make("full_screen_vertex", "scroll_compose_fragment", blending: false)
        smoothCursor = try make("smooth_cursor_vertex", "smooth_cursor_fragment", blending: true)
        cellBackground = try make("full_screen_vertex", "cell_bg_fragment", blending: true)
        cellText = try make("cell_text_vertex", "cell_text_fragment", blending: true,
                            vertices: Self.instances(stride: Self.glyphStride, [
                                (.uint2, 0), (.uint2, 8), (.short2, 16), (.ushort2, 20),
                                (.uchar4, 24), (.uchar, 28), (.uchar, 29)
                            ]))
        image = try make("image_vertex", "image_fragment", blending: true,
                         vertices: Self.instances(stride: MemoryLayout<TerminalFrameParameters.ImageInstance>.stride, [
                            (.float2, 0), (.float2, 8), (.float4, 16), (.float2, 32)
                         ]))
        backgroundImage = try make("bg_image_vertex", "bg_image_fragment", blending: true,
                                   vertices: Self.instances(stride: 8, [(.float, 0), (.uchar, 4)]))
    }

    /// Pay the first queue and driver compilation costs off the window creation path.
    static func warmup() {
        DispatchQueue.global(qos: .utility).async {
            autoreleasepool {
                guard let device = MTLCreateSystemDefaultDevice() else { return }
                _ = device.makeMTL4CommandQueue()
                for format: MTLPixelFormat in [.bgra8Unorm_srgb, .bgra8Unorm] {
                    do {
                        _ = try TerminalPipelines(device: device, format: format)
                    } catch {
                        Logger(subsystem: Bundle.main.bundleIdentifier ?? "Mistty", category: "renderer")
                            .error("MisttyGPU warmup failed: \(error)")
                    }
                }
            }
        }
    }

    private static func instances(stride: Int, _ fields: [(MTLVertexFormat, Int)]) -> MTLVertexDescriptor {
        let result = MTLVertexDescriptor()
        result.layouts[0].stride = stride
        result.layouts[0].stepFunction = .perInstance
        for (index, field) in fields.enumerated() {
            result.attributes[index].format = field.0
            result.attributes[index].offset = field.1
            result.attributes[index].bufferIndex = 0
        }
        return result
    }
}
