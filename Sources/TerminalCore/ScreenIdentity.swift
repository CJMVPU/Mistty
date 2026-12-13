/// Cache identities contain only values. A recycled page address is distinguished by its serial.
nonisolated enum ScreenIdentity {
    struct Position: Equatable {
        let node: UInt
        let serial: UInt64
        let x, y: UInt16
        init(_ pin: PagePosition) {
            node = UInt(bitPattern: pin.node)
            serial = pin.node!.pointee.serial
            x = pin.x
            y = pin.y
        }
    }
    struct Content: Equatable {
        let terminal, screen, generation, serial: UInt64
        let alternate: Bool
        let columns, rows: UInt16
        let top, bottom: Position

        init(_ read: SurfaceTextRead) {
            let view = read.view, grid = view.grid.pointee
            let endpoints = read.bounds(.screen)!
            terminal = view.terminal_epoch
            screen = view.screen_epoch
            generation = view.screen_generation
            serial = grid.page_serial
            alternate = view.alternate
            columns = grid.cols
            rows = grid.rows
            top = Position(endpoints.start)
            bottom = Position(endpoints.end)
        }
    }
}
