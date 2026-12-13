import Foundation

enum EditingRegression {
    private static let esc = "\u{1b}"

    static func run() throws {
        let cases = [
            ("你好", "\u{8}\u{8}\(esc)[K\u{8}\u{8}\(esc)[K", ""),
            ("你好", "\(esc)[4G ", "你  "),
            ("你好", "\(esc)[3G ", "你 "),
            ("你好世界", "\(esc)[4G\(esc)[K", "你"),
            ("你好世界", "\(esc)[4G\(esc)[X", "你  世界"),
            ("你好世界", "\(esc)[3G\(esc)[2P", "你世界"),
            ("你好世界", "\rabc\(esc)[K", "abc"),
            ("abcdefgh", "\r中文\(esc)[K", "中文"),
            // Darwin canonical echo advances by one column per BS.
            ("> 你好", "\u{8} \u{8}\u{8} \u{8}", "> 你  ")
        ]
        for chunk in [1, 2, 4096] {
            for (initial, edit, expected) in cases {
                let replay = try ReplayGrid(columns: 20, rows: 5)
                replay.feed(Data(initial.utf8), chunk: chunk)
                let cursor = replay.grid.activeStorage.activeCursor
                cursor.cursor.pointee.page_row.pointee &= ~EraseRowFlag.dirty
                replay.feed(Data(edit.utf8), chunk: chunk)
                try check(cursor.cursor.pointee.page_row.pointee & EraseRowFlag.dirty != 0, "edit left row clean")
                if initial.hasPrefix(">") { try check(cursor.cursor.pointee.x == 4, "canonical BS width") }
                try verify(replay, expected)
            }
            try wrapped(chunk)
            try protectedAndShifted(chunk)
            try scrolling(chunk)
        }
    }

    private static func verify(_ replay: ReplayGrid, _ text: String) throws {
        let output = SurfaceTextRead(view: replay.grid.textView()).snapshot(.screen)?.text
        try check(output?.utf8.elementsEqual(text.utf8) == true, "expected \(text.debugDescription), got \(String(describing: output))")
        let screen = replay.grid.activeStorage
        let active = screen.activeCursor
        let cursor = active.cursor.pointee
        let location = active.location(active.pin)
        try check(location.row == cursor.page_row && location.cell == cursor.page_cell && active.pin.x == cursor.x,
                  "stale cursor after editing")
        let grid = replay.grid.textView().grid.pointee
        for row in 0..<grid.total_rows {
            guard let first = PagePosition.locate(edge: grid.pages.first!, distance: UInt(row),
                                                   fromEnd: false, dimensions: active.dimensions) else { throw ReplayError("missing row") }
            let cells = active.location(first).cell
            for column in 0..<Int(grid.cols) {
                let width = cells[column] & CellWord.wide
                if width == 1 << 42 {
                    try check(column + 1 < grid.cols && cells[column + 1] & CellWord.wide == 2 << 42, "unpaired wide head")
                } else if width == 2 << 42 {
                    try check(column > 0 && cells[column - 1] & CellWord.wide == 1 << 42, "orphaned spacer")
                }
            }
        }
    }

    private static func wrapped(_ chunk: Int) throws {
        let replay = try ReplayGrid(columns: 10, rows: 5)
        replay.feed(Data("> 你好世界中".utf8), chunk: chunk)
        let active = replay.grid.activeStorage.activeCursor
        try check(active.cursor.pointee.y == 1, "expected wrap")
        let second = active.cursor.pointee.page_row!
        for index in -1...0 { second[index] &= ~EraseRowFlag.dirty }
        let edit = "\u{8}\u{8}\(esc)[K\(esc)[A\r\(esc)[8C\(esc)[K" + String(repeating: "\(esc)[2D\(esc)[K", count: 3)
        replay.feed(Data(edit.utf8), chunk: chunk)
        try check(active.cursor.pointee.x == 2 && active.cursor.pointee.y == 0, "prompt column")
        for index in -1...0 { try check(second[index] & EraseRowFlag.dirty != 0, "missing dirty row") }
        try verify(replay, "> ")
        replay.feed(Data("好".utf8), chunk: chunk)
        try verify(replay, "> 好")
    }

    private static func protectedAndShifted(_ chunk: Int) throws {
        let protected = try ReplayGrid(columns: 5, rows: 2)
        protected.feed(Data("\(esc)V橋\u{301}\(esc)WXY\(esc)[2G\(esc)[2X".utf8), chunk: chunk)
        try verify(protected, "橋\u{301} Y")
        let active = protected.grid.activeStorage.activeCursor
        var start = active.pin
        start.x = 0
        let cells = active.location(start).cell
        try check(cells[0] & cells[1] & EraseRowFlag.cellProtected != 0, "protected wide cell")

        let saved = try ReplayGrid(columns: 16, rows: 2)
        saved.feed(Data("\(esc)(0\(esc)*A\(esc)N\(esc)7#\(esc)8\(esc)]8;;https://example.org/charset\u{7}#q\(esc)[2b".utf8), chunk: chunk)
        try verify(saved, "£───")
        try check(saved.grid.state.pointee.previous_scalar == 113, "REP must retain source scalar")
        try check(!ScreenCharset.singleShiftPending(saved.grid.activeStorage.charset.pointee), "unconsumed shift")

        let graphics = try ReplayGrid(columns: 40, rows: 2)
        graphics.feed(Data("\(esc))0\u{e}_`abcdefghijklmnopqrstuvwxyz{|}~\u{f}q".utf8), chunk: chunk)
        try verify(graphics, "_◆▒␉␌␍␊°±␤␋┘┐┌└┼⎺⎻─⎼⎽├┤┴┬│≤≥π≠£·q")
        let shifted = try ReplayGrid(columns: 3, rows: 2)
        shifted.feed(Data("ab\(esc)*A\(esc)N漢".utf8), chunk: chunk)
        let screen = shifted.grid.activeStorage
        let cursor = screen.activeCursor
        var prior = cursor.pin
        prior.y = 0
        prior.x = 2
        try check(cursor.location(prior).cell.pointee & CellWord.wide == 3 << 42, "wide wrap spacer")
        try check(!ScreenCharset.singleShiftPending(screen.charset.pointee), "wide spacer shift")
        try verify(shifted, "ab漢")
    }

    private static func scrolling(_ chunk: Int) throws {
        let replay = try ReplayGrid(columns: 6, rows: 5, budget: 1_000_000)
        replay.feed(Data("0\r\n1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7".utf8), chunk: chunk)
        let view = replay.grid.textView()
        let host = ScreenGesture(grid: replay.grid, view: view)
        var pin = SurfaceTextRead(view: view).viewport
        pin.x = 2
        try check(pin.moveRows(2, dimensions: host.dimensions, forward: true) == 0, "active row")
        guard let held = host.track(&pin) else { throw ReplayError("track failed") }
        defer { host.untrack(host.screens.active, held) }
        view.navigateViewport(.absolute, 1)
        let count = view.grid.pointee.total_rows
        let cursor = replay.grid.activeStorage.activeCursor.cursor
        for (sequence, increase, offset, row) in [("[2;4r\(esc)[4;2H\(esc)DX", 0, 1, 3), ("[1;3r\(esc)[5;3H\(esc)[S", 1, 0, 4)] {
            replay.feed(Data((esc + sequence).utf8), chunk: chunk)
            let grid = view.grid.pointee
            func absolute(_ position: PagePosition) -> Int {
                position.absoluteRow(last: grid.pages.last!, total: grid.total_rows, dimensions: host.dimensions)
            }
            try check(grid.total_rows == count + increase && absolute(SurfaceTextRead(view: view).viewport) == 1, "pinned viewport")
            try check(absolute(held.pointee.coordinates) == grid.total_rows - 5 + offset && held.pointee.x == 2, "tracked pin")
            try check(cursor.pointee.x == 2 && cursor.pointee.y == row, "scroll cursor")
        }
        try verify(replay, "0\n1\n2\n3\n5\n6\n\n X\n7")
    }
}
