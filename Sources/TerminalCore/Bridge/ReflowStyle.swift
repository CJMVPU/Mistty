nonisolated extension PageStyleTransfer {
    init(_ view: StyleTransfer) {
        self.init(sourceItems: view.source_items, table: .init(storage: view.destination, bounds: view.bounds, values: PageStyleKeys(), ledger: view.ledger))
    }

}
