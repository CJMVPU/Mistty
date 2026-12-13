import Darwin

/// OSC 22 accepts W3C cursor names and the historical X11 aliases used by xterm and foot.
nonisolated enum OSCMouseShape: Int32 {
    case `default`, contextMenu, help, pointer, progress, wait, cell, crosshair, text, verticalText
    case alias, copy, move, noDrop, notAllowed, grab, grabbing, allScroll, colResize, rowResize
    case nResize, eResize, sResize, wResize, neResize, nwResize, seResize, swResize
    case ewResize, nsResize, neswResize, nwseResize, zoomIn, zoomOut

    private static let namesByLength: [[(StaticString, Self)]] = {
        let names: [(StaticString, Self)] = [
            ("default", .default), ("left_ptr", .default),
            ("context-menu", .contextMenu),
            ("help", .help), ("question_arrow", .help),
            ("pointer", .pointer), ("hand", .pointer),
            ("progress", .progress), ("left_ptr_watch", .progress),
            ("wait", .wait), ("watch", .wait),
            ("cell", .cell),
            ("crosshair", .crosshair), ("cross", .crosshair),
            ("text", .text), ("xterm", .text),
            ("vertical-text", .verticalText),
            ("alias", .alias), ("dnd-link", .alias),
            ("copy", .copy), ("dnd-copy", .copy),
            ("move", .move), ("dnd-move", .move),
            ("no-drop", .noDrop), ("dnd-no-drop", .noDrop),
            ("not-allowed", .notAllowed), ("crossed_circle", .notAllowed),
            ("grab", .grab), ("hand1", .grab),
            ("grabbing", .grabbing),
            ("all-scroll", .allScroll), ("fleur", .allScroll),
            ("col-resize", .colResize),
            ("row-resize", .rowResize),
            ("n-resize", .nResize), ("top_side", .nResize),
            ("e-resize", .eResize), ("right_side", .eResize),
            ("s-resize", .sResize), ("bottom_side", .sResize),
            ("w-resize", .wResize), ("left_side", .wResize),
            ("ne-resize", .neResize), ("top_right_corner", .neResize),
            ("nw-resize", .nwResize), ("top_left_corner", .nwResize),
            ("se-resize", .seResize), ("bottom_right_corner", .seResize),
            ("sw-resize", .swResize), ("bottom_left_corner", .swResize),
            ("ew-resize", .ewResize),
            ("ns-resize", .nsResize),
            ("nesw-resize", .neswResize),
            ("nwse-resize", .nwseResize),
            ("zoom-in", .zoomIn),
            ("zoom-out", .zoomOut)
        ]
        let longest = names.map { $0.0.utf8CodeUnitCount }.max() ?? 0
        var groups = Array(repeating: [(StaticString, Self)](), count: longest + 1)
        for (name, shape) in names { groups[name.utf8CodeUnitCount].append((name, shape)) }
        return groups
    }()

    init?(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard let start = bytes.baseAddress, bytes.count < Self.namesByLength.count else { return nil }
        for (name, shape) in Self.namesByLength[bytes.count] where memcmp(start, name.utf8Start, bytes.count) == 0 {
            self = shape
            return
        }
        return nil
    }
}
