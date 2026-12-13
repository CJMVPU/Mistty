import Darwin

/// Owned by one PTY reader. Neither an incomplete string nor a pointer to
/// the decoder's current input span is published to a mailbox.
nonisolated final class SessionControlStrings {
    private var viewer: TmuxViewer?
    private let device = UnsafeMutablePointer<DeviceControlStorage>.allocate(capacity: 1)
    private let application = UnsafeMutablePointer<APCStorage>.allocate(capacity: 1)
    private static let capabilities = TerminalCapabilities(terminfo: NativeBuild.terminfo)
    private static let deviceLimit = 1024 * 1024
    private static let graphicsLimit = 65 * 1024 * 1024

    init() {
        device.initialize(to: .init())
        application.initialize(to: .init())
    }

    deinit {
        free(device.pointee.bytes)
        device.deinitialize(count: 1)
        device.deallocate()
        free(application.pointee.bytes)
        application.deinitialize(count: 1)
        application.deallocate()
    }

    private static func reserve(_ bytes: inout UnsafeMutablePointer<UInt8>?, capacity: inout Int, needed: Int, limit: Int) -> Bool {
        guard needed > 0 else {
            free(bytes)
            bytes = nil
            capacity = 0
            return true
        }
        guard needed <= limit else { return false }
        let size = min(limit, max(needed, capacity * 2))
        guard let replacement = realloc(bytes, size) else { return false }
        bytes = replacement.assumingMemoryBound(to: UInt8.self)
        capacity = size
        return true
    }

    private var dcs: DeviceControl {
        DeviceControl(state: device, allocator: UnsafeMutableRawPointer(device)) { _, state, needed in
            SessionControlStrings.reserve(&state!.pointee.bytes, capacity: &state!.pointee.capacity,
                                          needed: needed, limit: SessionControlStrings.deviceLimit)
        }
    }

    func beginDCS(_ prefix: UnsafeBufferPointer<UInt8>, params: UnsafeBufferPointer<UInt16>, final: UInt8) {
        let kind = dcs.begin(prefix, params: params, final: final)
        if kind == .enter {
            viewer = TmuxViewer()
        } else if kind == .capacityFailure {
            TerminalRuntime.logger.warning("Unable to allocate a DCS buffer")
        }
    }

    func readDCS(_ bytes: UnsafePointer<UInt8>, _ length: Int, send: ([UInt8]) -> Void) {
        var offset = 0
        while offset < length {
            var event = DeviceControlEvent()
            offset += dcs.read(.init(start: bytes + offset, count: length - offset), limit: Self.deviceLimit, event: &event)
            let kind = DeviceControl.Event(rawValue: event.kind)!
            switch kind {
            case .none: continue
            case .unknownNotification, .malformedNotification: TerminalRuntime.logger.warning("Unrecognized tmux notification")
            case .capacityFailure:
                viewer = nil
                TerminalRuntime.logger.warning("DCS buffer exhausted")
            case .capabilities, .status, .unsupportedHook, .enter: preconditionFailure("Unexpected DCS body event")
            case .exit: viewer = nil
            default:
                let range = event.first
                let start = device.pointee.bytes.map { $0 + range.start }
                let bytes = UnsafeBufferPointer(start: start, count: range.length)
                if let line = viewer?.receive(kind, id: event.id, bytes: Array(bytes)[...]) {
                    send(Array(line.utf8))
                }
            }
        }
    }

    func finishDCS(send: ([UInt8]) -> Void) -> UInt16? {
        var event = DeviceControlEvent()
        dcs.finish(&event)
        switch DeviceControl.Event(rawValue: event.kind)! {
        case .exit: viewer = nil
        case .status: return UInt16(event.id)
        case .capabilities:
            let request = device.pointee
            device.pointee = .init()
            defer { free(request.bytes) }
            Self.capabilities.respond(to: .init(start: request.bytes, count: request.count), send: send)
        default: break
        }
        return nil
    }

    private var apc: ApplicationProgramCommand {
        ApplicationProgramCommand(state: application, allocator: UnsafeMutableRawPointer(application)) { _, state, needed in
            SessionControlStrings.reserve(&state!.pointee.bytes, capacity: &state!.pointee.capacity,
                                          needed: needed, limit: SessionControlStrings.graphicsLimit)
        }
    }

    func startAPC() {
        _ = apc.close(next: APCPhase.identify, output: nil)
    }

    func readAPC(_ bytes: UnsafePointer<UInt8>, _ count: Int) {
        let result = apc.read(.init(start: bytes, count: count), kittyEnabled: true, kittyLimit: Self.graphicsLimit, unknownLimit: 0)
        if result != KittyResult.ok { _ = apc.close(next: APCPhase.ignore, output: nil) }
    }

    func finishAPC(terminated: Bool, execute: (inout KittyImageVisit) -> Void) {
        defer { _ = apc.close(next: UInt8(TerminalLimits.apcInactive), output: nil) }
        guard terminated, application.pointee.phase == APCPhase.kitty else { return }
        let reader = KittyCommandReader(state: application)
        var visit = KittyImageVisit()
        guard reader.finishFields(into: &visit.parameters) == KittyResult.ok else { return }
        if application.pointee.count > 0 {
            let input = UnsafeMutableBufferPointer(start: application.pointee.bytes, count: application.pointee.count)
            guard let length = TerminalBase64.decode(input) else { return }
            visit.payload = .init(bytes: input.baseAddress, count: length)
        }
        visit.request.action = application.pointee.kitty.action
        visit.request.quiet = application.pointee.kitty.quiet
        visit.request.image = reader.field(UInt8(ascii: "i")) ?? 0
        visit.request.number = reader.field(UInt8(ascii: "I")) ?? 0
        visit.reply.placement_id = reader.field(UInt8(ascii: "p")) ?? 0
        switch visit.request.action {
        case UInt8(ascii: "t"): visit.request.more = visit.parameters.transmission.more_chunks
        case UInt8(ascii: "T"): visit.request.more = visit.parameters.transmit_display.transmission.more_chunks
        case UInt8(ascii: "f"): visit.request.more = visit.parameters.frame.transmission.more_chunks
        default: break
        }
        execute(&visit)
    }
}

nonisolated extension SessionVTDispatch {
    func finishAPC(terminated: Bool, publication: SessionGrid, ground: Ground) {
        strings.finishAPC(terminated: terminated) { visit in
            grid.activeStorage.executeImage(&visit, geometry: grid.geometry.pointee)
            if visit.pin_failed { TerminalRuntime.logger.warning("Failed to create Kitty placement pin") }
            if visit.move_cursor, ground(.imageMove(visit.move)) != 0 { TerminalRuntime.logger.warning("Kitty cursor motion failed") }
            let warning = visit.warning
            if warning != 0 { TerminalRuntime.logger.warning("Kitty deletion warning \(warning)") }
            if visit.error.count != 0 { TerminalRuntime.logger.warning("Kitty graphics command failed") }
            guard visit.send else { return }
            let ok: StaticString = "OK"
            let message = visit.error.bytes.map { UnsafeBufferPointer(start: $0, count: visit.error.count) }
                ?? UnsafeBufferPointer(start: ok.utf8Start, count: ok.utf8CodeUnitCount)
            var bytes = [UInt8]()
            let encoded = withUnsafeMutablePointer(to: &bytes) { target in
                visit.reply.write(message: message, context: target) { context, start, count in
                    let buffer = context.assumingMemoryBound(to: [UInt8].self)
                    guard count <= 1024 - buffer.pointee.count else { return false }
                    buffer.pointee.append(contentsOf: UnsafeBufferPointer(start: start, count: count))
                    return true
                }
            }
            if encoded, !bytes.isEmpty { sendResponse(bytes, publication: publication) }
        }
    }

    func sendResponse(_ response: [UInt8], publication: SessionGrid) {
        response.withUnsafeBufferPointer { bytes in
            guard var reply = SessionIOCommand.write(count: bytes.count, fill: {
                $0.update(from: bytes.baseAddress!, count: bytes.count)
            }) else { return }
            write(&reply, publication: publication)
        }
    }

    func finishDCS(publication: SessionGrid, ground: Ground) {
        let status = strings.finishDCS { sendResponse($0, publication: publication) }
        if let status { query(.statusString, number: status, publication: publication, ground: ground) }
    }
}
