// A PTY often sends a sequence of short cursor, mode and color commands
// together. Their arguments fit in the returned values, independent of
// subsequent changes to the stream header.
nonisolated enum VTCommandBatch {
    private static let empty = 100
    private static let colors: [UInt32] = (0...empty).map { index in
        var parameter = UInt16(index)
        var word: UInt32 = 0
        _ = parseGraphicRendition(&parameter, index == empty ? 0 : 1, 0, &word)
        return word
    }

    static func read(
        _ bytes: UnsafePointer<UInt8>, count: Int, header: UnsafeMutablePointer<VTHeader>,
        token: UnsafeMutablePointer<VTToken>, items: UnsafeMutablePointer<VTBatchItem>, text: UnsafeMutablePointer<UInt32>
    ) -> Int {
        var end = 0, written = 0
        var lastShort: Int?
        while written < 32 && end < count {
            if written > 0 && bytes[end] != 0x1b {
                // Short ASCII labels, tabs and line endings between CSI sequences are
                // common in interactive redraws. Widen and classify these in one pass.
                if let run = shortASCIIRun(bytes + end, count: count - end, text: text + end) {
                    let start = end
                    end += Int(run & 0x7fff)
                    items[written].value.text = .init(start: UInt16(start), end: UInt16(end) | (run & 0x8000))
                    items[written].printable = true
                    written += 1
                    continue
                }
                var scalars = 0
                let length = decodeTerminalUTF8(bytes + end, count - end, text + end, &scalars)
                guard length > 0 else { break }
                var start = 0, nextItem = written
                while start < scalars && nextItem < 32 {
                    let run = terminalTextRun(text + end, from: start, count: scalars)
                    let next = Int(run & 0x7fff)
                    items[nextItem].value.text = .init(start: UInt16(end + start), end: UInt16(end + next) | (run & 0x8000))
                    items[nextItem].printable = true
                    nextItem += 1
                    start = next
                }
                // Retry the text with the regular stream decoder if its runs would exceed this batch.
                guard start == scalars else { break }
                end += length
                written = nextItem
                continue
            }
            guard count - end >= 3, bytes[end] == 0x1b, bytes[end + 1] == 0x5b else { break }
            var index = end + 2
            let prefix: UInt8 = (0x3c...0x3f).contains(bytes[index]) ? bytes[index] : 0
            if prefix != 0 { index += 1 }
            guard index < count else { break }
            var key = empty
            var byte = bytes[index]
            if byte &- 0x30 < 10 {
                key = Int(byte - 0x30)
                index += 1
                guard index < count else { break }
                byte = bytes[index]
                if byte &- 0x30 < 10 {
                    key = key * 10 + Int(byte - 0x30)
                    index += 1
                    guard index < count else { break }
                    byte = bytes[index]
                }
            }
            guard (0x40...0x7e).contains(byte) else {
                guard prefix == 0, byte == 0x3b || byte == 0x3a || byte &- 0x30 < 10 else { break }
                let consumed = readNumeric(bytes + end + 2, count: count - end - 2, header: header,
                                           token: token, items: items, written: &written)
                guard consumed > 0 else { break }
                lastShort = nil
                end += 2 + consumed
                continue
            }
            let parameter = key == empty ? UInt16.max : UInt16(key)
            var argument = parameter
            let command: UInt64
            if byte == 0x6d && prefix == 0 {
                command = VTCSICommand(.graphicRendition).encoded
            } else {
                let kind: VTCSICommand.Prefix = switch prefix {
                case 0: .plain
                case 0x3f: .question
                case 0x3e: .greater
                case 0x3c: .less
                default: .equal
                }
                command = withUnsafePointer(to: &argument) {
                    VTCSICommand.decode(final: byte, prefix: kind,
                                        parameters: .init(start: $0, count: key == empty ? 0 : 1)).encoded
                }
            }
            lastShort = written
            items[written].printable = false
            items[written].value.command = VTShortCommand(command: command, rendition: byte == 0x6d && prefix == 0 ? colors[key] : 0,
                                               parameter: parameter, prefix: prefix, final_byte: byte)
            written += 1
            end = index + 1
        }
        guard written > 0 else { return 0 }
        if let lastShort {
            let last = items[lastShort].value.command
            header.pointee.slots[0] = last.parameter == UInt16.max ? 0 : last.parameter
            header.pointee.parameters = last.parameter == UInt16.max ? 0 : UInt64(1) << 24
            header.pointee.intermediates[0] = last.prefix
            header.pointee.intermediate_count = last.prefix == 0 ? 0 : 1
        }
        token.pointee.short_count = UInt8(written)
        return end
    }

    @inline(__always)
    private static func shortASCIIRun(_ bytes: UnsafePointer<UInt8>, count: Int, text: UnsafeMutablePointer<UInt32>) -> UInt16? {
        let first = bytes[0]
        guard first < 0x80 else { return nil }
        let control = first < 0x20
        var index = 0
        while index < count {
            let byte = bytes[index]
            if byte >= 0x80 || byte == 0x1b || (byte < 0x20) != control { break }
            if index == 8 { return nil }
            text[index] = UInt32(byte)
            index += 1
        }
        return UInt16(index) | (control ? 0x8000 : 0)
    }

    // Batch the same complete SGR and cursor-position headers accepted by the scalar decoder.
    // Unknown renditions borrow the original parameter list. Leave those to the regular reader.
    private static func readNumeric(
        _ bytes: UnsafePointer<UInt8>, count: Int, header: UnsafeMutablePointer<VTHeader>,
        token: UnsafeMutablePointer<VTToken>, items: UnsafeMutablePointer<VTBatchItem>, written: inout Int
    ) -> Int {
        withUnsafeTemporaryAllocation(of: UInt16.self, capacity: 24) { slots in
            var parameters = VTParameters(word: 0)
            let length = parameters.scan(bytes, count, into: slots.baseAddress!)
            guard length < count, parameters.finish(into: slots.baseAddress!) else { return 0 }
            let final = bytes[length]
            let values = UnsafeBufferPointer(start: slots.baseAddress, count: parameters.count)
            if final == 0x6d {
                let words = (UnsafeMutableRawPointer(token) + MemoryLayout<VTToken>.offset(of: \.rendition)!)
                    .assumingMemoryBound(to: UInt32.self)
                let operations = parseGraphicRendition(slots.baseAddress!, parameters.count, parameters.colons, words)
                guard operations > 0, operations <= 32 - written else { return 0 }
                for index in 0..<operations where words[index] & 255 == Rendition.unknown.rawValue { return 0 }
                for index in 0..<operations {
                    items[written].printable = false
                    items[written].value.command = .init(command: VTCSICommand(.graphicRendition).encoded, rendition: words[index],
                                                        parameter: .max, prefix: 0, final_byte: final)
                    written += 1
                }
            } else {
                guard final == 0x48 || final == 0x66, parameters.colons == 0 else { return 0 }
                let command = VTCSICommand.decode(final: final, prefix: .plain, parameters: values)
                guard command.operation == .cursorPos else { return 0 }
                items[written].printable = false
                items[written].value.command = .init(command: command.encoded, rendition: 0, parameter: .max, prefix: 0, final_byte: final)
                written += 1
            }
            header.pointee.parameters = parameters.word
            header.pointee.intermediate_count = 0
            let destination = (UnsafeMutableRawPointer(header) + MemoryLayout<VTHeader>.offset(of: \.slots)!)
                .assumingMemoryBound(to: UInt16.self)
            destination.update(from: slots.baseAddress!, count: parameters.count)
            return length + 1
        }
    }
}
