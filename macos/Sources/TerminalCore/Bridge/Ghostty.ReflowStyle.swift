import GhosttyKit

nonisolated extension PageStyleTransfer {
    init(_ view: ghostty_style_transfer_s) {
        self.init(sourceItems: view.source_items, table: .init(storage: view.destination, bounds: view.bounds, values: PageStyleKeys(), ledger: view.ledger))
    }

}
