import Testing
import AppKit
@testable import Mistty

@MainActor struct TransferablePasteboardTests {
    @Test func dragPayloadIsImmediatelyAvailableAndMatchesSurfaceID() {
        let id = UUID()
        let item = TerminalRuntime.SurfaceView.dragPasteboardItem(id: id)
        var bytes = id.uuid
        let expected = withUnsafeBytes(of: &bytes) { Data($0) }
        #expect(item.types == [.misttySurfaceId])
        #expect(item.data(forType: .misttySurfaceId) == expected)
        #expect(expected.count == 16)
    }

    @Test func dragItemsOwnIndependentSnapshots() {
        let first = TerminalRuntime.SurfaceView.dragPasteboardItem(id: UUID())
        let before = first.data(forType: .misttySurfaceId)
        let second = TerminalRuntime.SurfaceView.dragPasteboardItem(id: UUID())
        #expect(before == first.data(forType: .misttySurfaceId))
        #expect(before != second.data(forType: .misttySurfaceId))
    }
}
