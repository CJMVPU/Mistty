import Darwin

nonisolated let terminalReadChunk = 4096

/// Only the serial reader touches this state. No decoder pointer is lent to
/// the session backend, including while OSC owns an incomplete allocation.
nonisolated struct SessionDecoder {
    let clipboard = KittyClipboardStream()
    var header = VTHeader()
    var utf8State: UInt32 = 0
    var seenTitle = false
    var pending = false
    var capture = OSCStorage()
    var batch = InlineArray<32, VTBatchItem>(repeating: .init())

    init() {
        header.state = VTStateMachine.State.ground.rawValue
        capture.selector = OSCReceiver.start
        capture.max_allocating_bytes = UInt(TerminalLimits.oscMaxAllocatingBytes)
    }
}

/// Replacement and reads are serialized by the same grid lock as the cursor
/// and palette. A reader that yields the lock can see the new generation.
nonisolated final class SessionSettings: @unchecked Sendable {
    var current: SessionIOConfiguration
    init(_ configuration: SessionIOConfiguration) { current = configuration }
}

/// One serial consumer owns this state. PTY reads and file replay share
/// UTF-8 carry, control string capture, dispatch and the scalar workspace.
nonisolated struct SessionVTStream {
    let vt: SessionVTDispatch
    private let decoder: UnsafeMutablePointer<SessionDecoder>
    private let header: UnsafeMutablePointer<VTHeader>
    private let items: UnsafeMutablePointer<VTBatchItem>
    private let scalars: UnsafeMutablePointer<UInt32>

    init(dispatch: SessionVTDispatch, scalars: UnsafeMutablePointer<UInt32>) {
        vt = dispatch
        decoder = dispatch.decoder
        self.scalars = scalars
        let address = UnsafeMutableRawPointer(decoder)
        header = (address + MemoryLayout<SessionDecoder>.offset(of: \.header)!).assumingMemoryBound(to: VTHeader.self)
        items = (address + MemoryLayout<SessionDecoder>.offset(of: \.batch)!).assumingMemoryBound(to: VTBatchItem.self)
    }

    func consume(_ bytes: UnsafeRawBufferPointer, publication: SessionGrid) {
        var frame = TerminalWriteFrame(dispatch: vt, publication: publication)
        withUnsafeMutablePointer(to: &frame) { storage in
            decode(bytes.bindMemory(to: UInt8.self), publication: publication) {
                TerminalWriteFrame.write($0, storage: storage, scalars: scalars)
            }
        }
    }

    private func decode(_ input: UnsafeBufferPointer<UInt8>, publication: SessionGrid, writeGround: SessionVTDispatch.Ground) {
        guard let start = input.baseAddress else { return }
        var offset = 0
        var token = VTToken()
        while offset < input.count {
            let bytes = start + offset
            let count = min(input.count - offset, terminalReadChunk - offset % terminalReadChunk)
            if header.pointee.state == VTStateMachine.State.ground.rawValue, decoder.pointee.utf8State != 0 || bytes.pointee != 0x1b {
                offset += writeGround(.bytes(bytes, count, decoder.pointer(to: \.utf8State)!))
            } else {
                let used = readVTInputBatch(header, bytes, count, &token, items, scalars)
                vt.apply(&token, bytes: .init(start: bytes, count: used), items: items, publication: publication, ground: writeGround)
                offset += used
            }
        }
    }
}

nonisolated extension TerminalGrid {
    func resizeSession(_ request: GridSizeRequest) -> GridResizeResult {
        resize(request, reportReflow: { kind in
            if kind == 3 {
                TerminalRuntime.logger.warning("Reflow discarded managed data for an oversized cell")
            } else {
                TerminalRuntime.logger.error("Failed to transfer cell data after reflow capacity increase, kind \(kind)")
            }
        }, reportReplacement: { failed in
            if failed {
                TerminalRuntime.logger.warning("Failed to replace alternate screen, returning to primary")
            } else {
                TerminalRuntime.logger.warning("Failed to resize alternate screen, discarding it")
            }
        })
    }
}
