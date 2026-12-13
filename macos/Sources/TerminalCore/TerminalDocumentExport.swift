// All positions and cursor data are borrowed under the caller's grid lock.
// Setup precedes content. Margins and keyboard state precede cursor restoration.
nonisolated struct TerminalDocumentExport {
    enum Section: String, Decodable {
        case palette, modes, tabstops, pwd, keyboard, scrollingRegion = "scrolling_region"
        case cursor, style, hyperlink, protection, kittyKeyboard = "kitty_keyboard", charsets
    }

    let grid: TerminalGrid
    let sections: Set<Section>
    let unwrap: Bool
    let trim: Bool

    func format(from top: PagePosition, through bottom: PagePosition, rectangle: Bool,
                includeContent: Bool, to output: UnsafePointer<ExportSink>) -> Bool {
        let view = grid.textView()
        guard let origin = SurfaceTextRead(view: view).bounds(.screen)?.start else { return false }
        let format = output.pointee.format
        var counter = ExportByteCounter(target: output)
        return withUnsafeMutablePointer(to: &counter) { counter in
            var metadata = output.pointee
            if metadata.map != nil { counter.pointee.install(on: &metadata, context: counter) }
            return withUnsafePointer(to: &metadata) { writer in
                let stream = ExportSections(content: output, writer: writer, counter: counter, origin: origin)
                guard stream.prepare(self, format: format) else { return false }
                if includeContent {
                    let options = PageTextOptions(columns: 0, rows: 0, rectangle: rectangle, unwrap: unwrap,
                                                  trim: trim, trackPoints: output.pointee.map != nil)
                    guard view.pages.format(from: top, through: bottom, options: options, to: output.pointee) else { return false }
                }
                guard format == 1 else { return true }
                guard stream.restore(self) else { return false }
                return stream.commit(atOrigin: false) { formatCursor(to: writer) }
            }
        }
    }
}

private nonisolated struct ExportSections {
    let content: UnsafePointer<ExportSink>
    let writer: UnsafePointer<ExportSink>
    let counter: UnsafePointer<ExportByteCounter>
    let origin: PagePosition

    func prepare(_ state: TerminalDocumentExport, format: UInt8) -> Bool {
        let grid = state.grid
        if state.sections.contains(.palette), format != 0 {
            guard section(atOrigin: true, { try TerminalStateExport.palette(grid.colors, html: format == 2, into: &$0) }) else { return false }
        }
        guard format == 1 else { return true }
        if state.sections.contains(.modes) {
            let modes = grid.modes.pointee
            guard section(atOrigin: true, { try TerminalStateExport.modes(modes.values, defaults: modes.defaults, into: &$0) }) else { return false }
        }
        if state.sections.contains(.tabstops) {
            let columns = Int(grid.geometry.pointee.cols)
            var success = false
            grid.buffers.pointee.tabs.withBits { bits in
                success = section(atOrigin: true) { try TerminalStateExport.tabStops(bits.baseAddress!, columns: columns, into: &$0) }
            }
            return success
        }
        return true
    }

    func restore(_ state: TerminalDocumentExport) -> Bool {
        let grid = state.grid
        let directory = state.sections.contains(.pwd) ? grid.buffers.pointee.directory : nil
        let keyboard = state.sections.contains(.keyboard) && grid.state.pointee.flags & TerminalGridFlags.modifyOtherKeys != 0
        let margins = state.sections.contains(.scrollingRegion) ? grid.geometry.pointee : nil
        guard margins != nil || keyboard || directory != nil else { return true }
        return section(atOrigin: false) { out in
            try TerminalStateExport.restore(margins: margins, keyboard: keyboard, directory: directory?.bytes,
                                            length: directory?.length ?? 0, into: &out)
        }
    }

    private func section(atOrigin: Bool, _ body: (inout PageTextOutput) throws -> Void) -> Bool {
        commit(atOrigin: atOrigin) {
            PageTextOutput.stream(trackPoints: false, previousPoint: 0,
                                  write: { writer.pointee.write(writer.pointee.context, $0, nil, $2) }, body: body)
        }
    }

    func commit(atOrigin: Bool, _ write: () -> Bool) -> Bool {
        let start = counter.pointee.count
        guard write() else { return false }
        guard let map = content.pointee.map, counter.pointee.count != start else { return true }
        let pin = atOrigin ? origin : map.pointee.position(at: map.pointee.count - 1) ?? origin
        return map.pointee.append(pin, count: counter.pointee.count - start)
    }
}

private nonisolated struct ExportByteCounter {
    let target: UnsafePointer<ExportSink>
    var count = 0

    // A replayed edge cell uses the same replacements as displayed text, but
    // its bytes belong to the cursor state and acquire the section's single pin.
    func install(on sink: inout ExportSink, context: UnsafeMutablePointer<Self>) {
        sink.map = nil
        sink.context = UnsafeMutableRawPointer(context)
        sink.write = { context, bytes, _, count in
            let state = context!.assumingMemoryBound(to: Self.self)
            let target = state.pointee.target.pointee
            guard target.write(target.context, bytes, nil, count) else { return false }
            state.pointee.count += count
            return true
        }
        if sink.rangeCount > 0 {
            sink.replacement = { context, index, value, length in
                let target = context!.assumingMemoryBound(to: Self.self).pointee.target.pointee
                return target.replacement(target.context, index, value, length)
            }
        }
    }
}
