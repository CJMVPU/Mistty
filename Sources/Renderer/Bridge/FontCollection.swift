import CoreText

nonisolated extension CoreTextRasterFace {
    final class Loaded {
        let face: CoreTextRasterFace
        let view: UnsafeMutablePointer<LoadedFace>

        init?(_ face: CoreTextRasterFace, allocate: (Int) -> UnsafeMutableRawPointer? = malloc) {
            guard let memory = allocate(MemoryLayout<LoadedFace>.stride) else { return nil }
            self.face = face
            view = memory.bindMemory(to: LoadedFace.self, capacity: 1)
            view.initialize(to: face.borrowedView)
        }

        deinit { view.deinitialize(count: 1); free(view) }
    }

    var borrowedView: LoadedFace {
        .init(owner: Unmanaged.passUnretained(self).toOpaque(), font: Unmanaged.passUnretained(font).toOpaque(),
              colors: colors.map { Unmanaged.passUnretained($0).toOpaque() }, bold_width: boldWidth)
    }
}
