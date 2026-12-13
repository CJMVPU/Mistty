import GhosttyKit

/// The PTY reader lends this stack frame to the scalar writer. Every boundary
/// publishes the previous character before a potentially blocking event, then
/// resolves the screen and all pointers again under the reacquired grid lock.
nonisolated struct TerminalWriteFrame {
    private let grid: TerminalGrid
    private let parser: (dispatch: SessionVTDispatch, publication: SessionGrid)?
    private var screen = ScalarPrintScreen()
    private var operations = ScalarPrintOperations()
    private var native = ghostty_ground_controls_s()
    private var scroll = TerminalScrollFields()
    private var images = TerminalScrollImages()
    private var failure: UInt8 = 0

    init(dispatch: SessionVTDispatch, publication: SessionGrid) {
        grid = publication.grid
        parser = (dispatch, publication)
    }

    private init(grid: TerminalGrid) {
        self.grid = grid
        parser = nil
    }

    private typealias Storage = UnsafeMutablePointer<TerminalWriteFrame>

    private static func bind(_ frame: Storage) {
        let grid = frame.pointee.grid
        let resources = grid.activeStorage
        let revision = grid.state.pointer(to: \.accessibility_revision)!
        let geometry = grid.geometry.pointee
        let cursor = resources.scroll.cursor!
        let modes = grid.modes.pointee
        let state = grid.state
        let scroll = frame.pointer(to: \.scroll)!
        scroll.pointee.screen = resources.scroll
        scroll.pointee.grid = .init(x: cursor.pointee.x, y: cursor.pointee.y, columns: geometry.cols, rows: geometry.rows)
        scroll.pointee.region = geometry.scrolling_region
        let events = state.pointer(to: \.scroll_state.events)!
        let count = MemoryLayout.size(ofValue: events.pointee) / MemoryLayout<ghostty_scroll_event_s>.stride
        scroll.pointee.journal = .init(events: UnsafeMutableRawPointer(events).assumingMemoryBound(to: ghostty_scroll_event_s.self),
                                       serial: state.pointer(to: \.scroll_state.serial), mask: count - 1)
        scroll.pointee.revision = revision
        if let images = resources.scrollImages(geometry) {
            frame.pointee.images = images
            scroll.pointee.images = UnsafePointer(frame.pointer(to: \.images)!)
        } else {
            scroll.pointee.images = nil
        }

        let edit = grid.editView(resources)
        frame.pointee.native = .init(edit: edit, modes: grid.modes, preferences: grid.cursor,
                                     saved: resources.saved, has_saved: resources.has_saved,
                                     keyboard: resources.keyboard, previous: state.pointee.previous_scalar,
                                     visible: state.pointee.flags & TerminalGridFlags.visible != 0,
                                     clipboard: frame.pointee.parser?.dispatch.settings.current.writable ?? false, linefeed_cr: false)
        frame.pointee.screen = .init(context: frame, cursor: cursor, scroll: scroll, charset: resources.charset,
                                     terminal_revision: revision, screen_revision: resources.scroll.revision,
                                     failure: frame.pointer(to: \.failure), last_scalar: .max, columns: geometry.cols,
                                     left: geometry.scrolling_region.left, right: geometry.scrolling_region.right,
                                     wrap: modes.enabled(.wraparound), insert: modes.enabled(.insert), cluster: modes.enabled(.graphemeCluster),
                                     main_display: state.pointee.status_display == 0)
    }

    private static func publish(_ frame: Storage) {
        let last = frame.pointee.screen.last_scalar
        if last != .max { frame.pointee.grid.state.pointee.previous_scalar = last }
        let failure = frame.pointee.failure
        if failure != 0 {
            Ghostty.logger.warning("Terminal write capacity failure \(failure)")
            frame.pointee.failure = 0
        }
    }

    private static func writer(_ storage: Storage) -> TerminalScalarWriter {
        bind(storage)
        storage.pointee.operations = .init(access: storage.pointee.native.edit.access, link_error: { _, status in
            Ghostty.logger.warning("Failed to grow terminal hyperlink storage \(status)")
        }, invalid_combining: { Ghostty.logger.warning("Ignoring combining scalar without a base") })
        return TerminalScalarWriter(screen: storage.pointer(to: \.screen)!, operations: UnsafePointer(storage.pointer(to: \.operations)!))
    }

    static func write(_ input: SessionVTDispatch.GroundInput, storage: UnsafeMutablePointer<Self>, scalars: UnsafeMutablePointer<UInt32>) -> Int {
        let writer = writer(storage)
        defer { publish(storage) }
        let screen = storage.pointer(to: \.screen)!
        var batch = GroundTextBatch(stream: storage, native: storage.pointer(to: \.native), scalars: scalars) { raw, _, input, count, reason in
            let frame = raw!.assumingMemoryBound(to: TerminalWriteFrame.self)
            TerminalWriteFrame.publish(frame)
            if reason == GroundBoundary.linefeed.rawValue { Ghostty.logger.warning("Terminal line feed failed") }
            for index in 0..<count {
                let parser = frame.pointee.parser!
                parser.dispatch.groundControl(input![index], publication: parser.publication)
            }
            TerminalWriteFrame.bind(frame)
        }
        return withUnsafeMutablePointer(to: &batch) { batch in
            apply(input, writer: writer, screen: screen, batch: batch)
        }
    }

    private static func apply(_ input: SessionVTDispatch.GroundInput, writer: TerminalScalarWriter,
                              screen: UnsafeMutablePointer<ScalarPrintScreen>, batch: UnsafeMutablePointer<GroundTextBatch>) -> Int {
        switch input {
        case let .bytes(bytes, count, carry):
            return writer.consumeGround(bytes, count: count, carry: carry, batch: batch)
        case let .imageMove(move):
            var remaining = move.indexes
            while remaining > 0, writer.advanceLine(softWrap: false) { remaining -= 1 }
            writer.cursor.pointee.pending_wrap = 0
            writer.active.horizontal(UInt16(move.column))
            return Int(remaining)
        case .freshLine:
            writer.applyControl(.init(operation: .carriageReturn), batch: batch.pointee)
            return writer.advanceLine(softWrap: false) ? 1 : 0
        case let .control(command):
            writer.applyControl(command, batch: batch.pointee)
            return 0
        case let .erase(command, grid):
            return grid.eraseDisplay(command, edit: batch.pointee.native.pointee.edit, fields: screen.pointee.scroll.pointee.screen) ? 1 : 0
        case let .command(command):
            writer.applyCommand(command, batch: batch.pointee)
            return 0
        case let .query(kind, number, reply):
            let native = batch.pointee.native.pointee
            var state = QueryState()
            state.gui = true
            state.cursor = UnsafePointer(native.edit.cursor)
            state.geometry = UnsafePointer(native.edit.geometry)
            state.modes = UnsafePointer(native.modes)
            state.keyboard = native.keyboard.pointee.current
            state.clipboard = native.clipboard
            state.visible = native.visible
            return SessionVTDispatch.prepareReply(kind, number: number, state: state, reply: &reply.pointee)
        case let .items(items, count):
            for item in UnsafeBufferPointer(start: items, count: count) {
                writer.applyBatchItem(item, batch: batch.pointee)
            }
            return 0
        }
    }
}

nonisolated extension TerminalWriteFrame {
    /// Use the same live cursor and wrap logic as PTY output. Neither escape
    /// sequences nor a partial UTF-8 sequence in the PTY decoder participate.
    static func notice(on grid: TerminalGrid, _ body: (Notice) -> Bool) -> Bool {
        var frame = TerminalWriteFrame(grid: grid)
        return withUnsafeMutablePointer(to: &frame) { storage in
            defer { publish(storage) }
            return body(Notice(grid: grid, writer: writer(storage)))
        }
    }

    struct Notice {
        let grid: TerminalGrid
        let writer: TerminalScalarWriter

        private func move(_ command: TerminalCursorCommand) {
            writer.active.move(command, geometry: grid.geometry, modes: grid.modes.pointee.values, first: 1, second: 1)
        }

        private func linefeed() -> Bool {
            guard writer.advanceLine(softWrap: false) else { return false }
            if grid.modes.pointee.enabled(.linefeed) { move(.carriageReturn) }
            return true
        }

        private func write(_ scalar: UInt32) -> Bool {
            if !writer.screen.pointee.main_display {
                grid.state.pointee.accessibility_revision &+= 1
                return true
            }
            return writer.run(nil, countOrScalar: Int(scalar), flags: 0) == 1
        }

        private func text(_ text: String) -> Bool {
            grid.state.pointee.accessibility_revision &+= 1
            for scalar in text.unicodeScalars {
                if scalar.value == 10 {
                    move(.carriageReturn)
                    guard linefeed() else { return false }
                } else if !write(scalar.value) { return false }
            }
            return true
        }

        private func resetStyle() -> Bool { writer.active.setStyle(Rendition.reset.word()) == .success }

        private func paragraph() -> Bool {
            move(.carriageReturn)
            return linefeed() && linefeed()
        }

        private func separateOutput() -> Bool {
            guard let viewport = SurfaceTextRead(view: grid.textView()).snapshot(.viewport) else { return false }
            if viewport.text.isEmpty { return true }
            guard linefeed() else { return false }
            for _ in 0..<grid.geometry.pointee.cols {
                guard write(0x2501) else { return false }
            }
            return paragraph()
        }

        func fault(_ failure: SessionFailure) -> Bool {
            grid.modes.pointee.set(.cursorVisible, enabled: false)
            let screen = grid.activeStorage
            _ = grid.eraseDisplay(.init(.eraseDisplayComplete), edit: grid.editView(screen), fields: screen.scroll)
            move(.cursorPos)
            return resetStyle() && text(failure.fallbackText)
        }

        func exit(abnormal: Bool, runtime: UInt64, command: UnsafeBufferPointer<UInt8>?) -> Bool {
            move(.carriageReturn)
            if abnormal {
                guard resetStyle(), separateOutput(),
                      writer.active.setStyle(Rendition.foreground.word(9)) == .success,
                      writer.active.setStyle(Rendition.bold.word()) == .success,
                      text("Mistty failed to launch the requested command:"), resetStyle(), paragraph() else { return false }
                let name: String
                if let command {
                    guard let valid = String(validating: command, as: UTF8.self) else { return false }
                    name = valid
                } else { name = "/bin/sh" }
                guard text(name), resetStyle(), paragraph(), text("Runtime: "),
                      writer.active.setStyle(Rendition.foreground.word(1)) == .success,
                      text("\(runtime) ms"), resetStyle(), paragraph(), text("Press any key to close the window.") else { return false }
            } else {
                guard linefeed(), text(SessionExitNotice.normal) else { return false }
                grid.modes.pointee.set(.disableKeyboard, enabled: false)
                grid.activeStorage.keyboard.pointee.update(.replace, value: 0)
            }
            grid.modes.pointee.set(.cursorVisible, enabled: false)
            return true
        }
    }
}
