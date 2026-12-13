import Testing
@testable import Ghostty

struct TerminalSnapshotTests {
    @Test func boundedDimensionsPreserveAspectAndNeverUpscale() {
        #expect(TerminalSnapshotRenderer.dimensions(width: 3840, height: 2160, limit: 256) == (256, 144))
        #expect(TerminalSnapshotRenderer.dimensions(width: 2160, height: 3840, limit: 256) == (144, 256))
        #expect(TerminalSnapshotRenderer.dimensions(width: 100, height: 50, limit: 256) == (100, 50))
        #expect(TerminalSnapshotRenderer.dimensions(width: 100, height: 50, limit: 0) == (100, 50))
        #expect(TerminalSnapshotRenderer.dimensions(width: .max, height: 1, limit: 256) == (256, 1))
    }
}
