import CoreText
import GhosttyKit

typealias RasterFontSize = ghostty_pane_font_s
typealias RasterFontAxis = ghostty_font_axis_s

nonisolated extension CoreTextRasterFace {
    final class Loaded {
        let face: CoreTextRasterFace
        let view: UnsafeMutablePointer<ghostty_loaded_face_s>

        init?(_ face: CoreTextRasterFace, allocate: (Int) -> UnsafeMutableRawPointer? = malloc) {
            guard let memory = allocate(MemoryLayout<ghostty_loaded_face_s>.stride) else { return nil }
            self.face = face
            view = memory.bindMemory(to: ghostty_loaded_face_s.self, capacity: 1)
            view.initialize(to: face.borrowedView)
        }

        deinit { view.deinitialize(count: 1); free(view) }
    }

    var borrowedView: ghostty_loaded_face_s {
        .init(owner: Unmanaged.passUnretained(self).toOpaque(), font: Unmanaged.passUnretained(font).toOpaque(),
              colors: colors.map { Unmanaged.passUnretained($0).toOpaque() }, bold_width: boldWidth)
    }
}
