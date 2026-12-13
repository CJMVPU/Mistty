nonisolated enum GroundBoundary: UInt8 { case controls, linefeed, rendition, scalar }

nonisolated extension TerminalScalarWriter {
    /// Finish a scalar retained by the previous PTY read, print complete runs,
    /// and save a final partial scalar. An escape always belongs to the VT decoder.
    func consumeGround(_ input: UnsafePointer<UInt8>, count: Int, carry: UnsafeMutablePointer<UInt32>,
                       batch: UnsafeMutablePointer<GroundTextBatch>) -> Int {
        var offset = 0
        while offset < count && carry.pointee != 0 {
            let step = stepTerminalUTF8(carry, input[offset])
            if step != .max { printCarried(step & 0x1f_ffff, batch: batch.pointee) }
            if step != .max && step & 0x8000_0000 != 0 {
                if input[offset] == 0x1b { return offset }
                let retried = stepTerminalUTF8(carry, input[offset])
                if retried != .max { printCarried(retried, batch: batch.pointee) }
            }
            offset += 1
        }
        if offset == count || input[offset] == 0x1b { return offset }
        offset += printGround(input + offset, count: count - offset, batch: batch)
        while offset < count && input[offset] != 0x1b {
            // The bulk decoder leaves only a valid unfinished sequence here.
            _ = stepTerminalUTF8(carry, input[offset])
            offset += 1
        }
        return offset
    }

    private func printCarried(_ scalar: UInt32, batch: GroundTextBatch) {
        if scalar & ~0x9f == 0 {
            var value = scalar
            groundControls(&value, count: 1, batch: batch)
        } else if screen.pointee.main_display {
            _ = run(nil, countOrScalar: Int(scalar), flags: 0)
            if screen.pointee.failure.pointee != 0 {
                batch.controls!(batch.stream, screen, batch.scalars, 0, GroundBoundary.scalar.rawValue)
            }
        } else {
            screen.pointee.terminal_revision.pointee &+= 1
        }
    }

    /// The screen and cursor remain borrowed until an external effect can
    /// observe or replace them. A failed print still discards its run's suffix.
    func printGround(_ input: UnsafePointer<UInt8>, count: Int, batch: UnsafeMutablePointer<GroundTextBatch>) -> Int {
        let scalars = batch.pointee.scalars!
        var written = 0
        let consumed = decodeTerminalUTF8(input, count, scalars, &written)
        var start = 0
        while start < written {
            let run = terminalTextRun(scalars, from: start, count: written)
            applyGroundRun(from: start, run: run, batch: batch.pointee)
            start = Int(run & 0x7fff)
        }
        return consumed
    }

    func applyBatchItem(_ item: VTBatchItem, batch: GroundTextBatch) {
        if item.printable {
            let range = item.value.text
            applyGroundRun(from: Int(range.start), run: range.end, batch: batch)
            return
        }
        if screen.pointee.failure.pointee != 0 {
            batch.controls!(batch.stream, screen, batch.scalars, 0, GroundBoundary.controls.rawValue)
        }
        let item = item.value.command
        if item.final_byte == UInt8(ascii: "m") && item.prefix == 0 {
            let status = active.setStyle(item.rendition)
            if status != .success {
                screen.pointee.failure.pointee = status.rawValue
                batch.controls!(batch.stream, screen, batch.scalars, 0, GroundBoundary.rendition.rawValue)
            }
        } else {
            let word = item.command
            let command = VTCSICommand(.init(rawValue: UInt8(truncatingIfNeeded: word))!,
                                       UInt16(truncatingIfNeeded: word >> 16), UInt16(truncatingIfNeeded: word >> 32))
            batch.native.pointee.edit.apply(command.edit!)
        }
    }

    @inline(__always)
    func applyGroundRun(from start: Int, run: UInt16, batch: GroundTextBatch) {
        let source = batch.scalars! + start
        let count = Int(run & 0x7fff) - start
        if screen.pointee.failure.pointee != 0 {
            batch.controls!(batch.stream, screen, source, 0, GroundBoundary.controls.rawValue)
        }
        if run & 0x8000 != 0 {
            groundControls(source, count: count, batch: batch)
        } else {
            screen.pointee.terminal_revision.pointee &+= 1
            if screen.pointee.main_display {
                let printed = writeGroundRow(source, count: count)
                if printed < count { _ = self.run(source + printed, countOrScalar: count - printed, flags: 0) }
            } else {
                screen.pointee.terminal_revision.pointee &+= UInt64(count)
            }
        }
    }

    private func groundControls(_ input: UnsafePointer<UInt32>, count: Int, batch: GroundTextBatch) {
        guard let native = batch.native else {
            batch.controls!(batch.stream, screen, input, count, GroundBoundary.controls.rawValue)
            return
        }
        for index in 0..<count {
            let cp = input[index]
            // UTF-8-encoded C1 and unsupported C0s retain the stream's diagnostic.
            let command = cp < 32 ? VTControlCommand.execute(UInt8(cp)) : .init(operation: .invalid)
            switch command.operation {
            case .ignore: break
            case .carriageReturn, .backspace:
                active.move(command.operation == .backspace ? .cursorLeft : .carriageReturn,
                            geometry: native.pointee.edit.geometry, modes: native.pointee.edit.modes, first: 1, second: 0)
            case .horizontalTab:
                ActiveScreenCursor.tab(cursor, stops: native.pointee.edit.stops, region: screen.pointee.scroll.pointee.region,
                                       origin: false, forward: true, count: 1)
            case .invokeCharset:
                let charset = screen.pointee.charset!
                charset.pointee = ScreenCharset.change(charset.pointee, .lockGL, slot: UInt16(command.slot), set: 0)
            case .linefeed:
                if advanceLine(softWrap: false) {
                    if native.pointee.linefeed_cr {
                        active.move(.carriageReturn, geometry: native.pointee.edit.geometry, modes: native.pointee.edit.modes, first: 0, second: 0)
                    }
                } else {
                    batch.controls!(batch.stream, screen, input + index, 0, GroundBoundary.linefeed.rawValue)
                }
            default:
                batch.controls!(batch.stream, screen, input + index, 1, GroundBoundary.controls.rawValue)
            }
        }
    }

    /// Short labels between controls often fit before the right margin. Commit the
    /// matching cells directly; the full writer picks up at the first style or width change.
    @inline(__always)
    private func writeGroundRow(_ source: UnsafePointer<UInt32>, count: Int) -> Int {
        guard source.pointee <= 255, screen.pointee.wrap, !screen.pointee.insert, direct,
              cursor.pointee.pending_wrap == 0, Int(cursor.pointee.x) + count <= Int(screen.pointee.right) else { return 0 }
        let cells = cursor.pointee.page_cell!
        let template = pen
        let written = writeNarrowCells(cells, source, count, template, template & CellWord.pattern, clustered: screen.pointee.cluster)
        if written != 0 {
            cursor.pointee.page_row.pointee |= EraseRowFlag.dirty | (CellWord.style(template) == 0 ? 0 : EraseRowFlag.styled)
            screen.pointee.last_scalar = source[written - 1]
            ActiveScreenCursor.step(cursor, by: Int32(written))
        }
        return written
    }
}
