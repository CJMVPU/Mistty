import Darwin

// Large payloads use a fallible native allocation owned by the capture.
// No pointer into the inline buffer survives a call, so an idle or active receiver can move.
nonisolated struct OSCReceiver {
    let state: UnsafeMutablePointer<OSCStorage>
    let fixed: UnsafeMutablePointer<UInt8>
    let allowsAllocation: Bool
    var resize: (UnsafeMutablePointer<UInt8>?, Int) -> UnsafeMutablePointer<UInt8>? = { previous, capacity in
        realloc(previous, capacity)?.bindMemory(to: UInt8.self, capacity: capacity)
    }
    let warnings: OSCWarningSink

    static let start = UInt16.max - 1
    static let invalid = UInt16.max
    static let fixedCapacity = MemoryLayout.size(ofValue: OSCStorage().fixed)

    static func reset(_ state: UnsafeMutablePointer<OSCStorage>, keepColorCache: Bool) {
        free(state.pointee.heap)
        state.pointee.heap = nil
        state.pointee.count = 0
        state.pointee.capacity = 0
        state.pointee.limit = 0
        state.pointee.selector = start
        state.pointee.capturing = false

        // Small adjacent color batches share up to 512 bytes of backing storage.
        if keepColorCache && state.pointee.native_colors && state.pointee.colors.capacity <= 512 / MemoryLayout<UInt64>.stride {
            state.pointee.colors.count = 0
        } else {
            OSCColors.release(&state.pointee.colors)
        }
        state.pointee.native_colors = false
    }

    enum Rule {
        case unknown, prefix, fixed, allocating, color, kittyColor
    }

    static func rule(_ selector: UInt16) -> Rule {
        switch selector {
        case 0, 1, 2, 7, 8, 9, 22, 133, 777, 1337, 3008: .fixed
        case 52, 66, 72, 99, 5522: .allocating
        case 4, 5, 10...19, 104, 110...119: .color
        case 21: .kittyColor
        case 3, 6, 30, 55, 77, 300, 552: .prefix
        default: .unknown
        }
    }

    func begin(_ rule: Rule, limit: UInt) {
        switch rule {
        case .prefix, .unknown:
            state.pointee.selector = Self.invalid
            return
        case .color, .kittyColor:
            if !allowsAllocation {
                warnings(OSCWarning.missingAllocator.rawValue, fixed, 0, Int(state.pointee.selector))
                state.pointee.selector = Self.invalid
                return
            }
        default: break
        }
        state.pointee.capturing = true
        state.pointee.capacity = Self.fixedCapacity
        state.pointee.limit = UInt(Self.fixedCapacity)
        if rule == .allocating, allowsAllocation {
            let initial = Int(min(UInt(Self.fixedCapacity), limit))
            let buffer = initial == 0 ? nil : resize(nil, initial)
            if initial == 0 || buffer != nil {
                state.pointee.heap = buffer
                state.pointee.capacity = initial
                state.pointee.limit = limit
            }
        }
    }

    var buffer: UnsafeMutablePointer<UInt8> { state.pointee.heap ?? fixed }

    @inline(__always)
    func append(_ bytes: UnsafePointer<UInt8>, count: Int) {
        let used = state.pointee.count
        let remaining = state.pointee.limit - UInt(used)
        let copied = Int(min(UInt(count), remaining))
        let needed = used + copied
        if needed > state.pointee.capacity {
            let capacity = Int(min(UInt(Int.max), state.pointee.limit,
                                   max(UInt(state.pointee.capacity) * 2, UInt(needed))))
            guard let next = resize(state.pointee.heap, capacity) else {
                state.pointee.selector = Self.invalid
                return
            }
            state.pointee.heap = next
            state.pointee.capacity = capacity
        }
        if copied > 0 {
            if copied == 1 { buffer[used] = bytes.pointee } else { (buffer + used).update(from: bytes, count: copied) }
            state.pointee.count = needed
        }
        if copied < count { state.pointee.selector = Self.invalid }
    }

    @inline(__always)
    func consume(_ input: UnsafeBufferPointer<UInt8>, limit: UInt) {
        var index = 0
        while index < input.count {
            let selector = state.pointee.selector
            if selector == Self.invalid { return }
            if state.pointee.capturing {
                append(input.baseAddress! + index, count: input.count - index)
                return
            }
            let byte = input[index]
            index += 1
            if byte == UInt8(ascii: ";") {
                begin(Self.rule(selector), limit: limit)
            } else {
                let digit = byte &- UInt8(ascii: "0")
                guard digit < 10, selector != 0 else {
                    state.pointee.selector = Self.invalid
                    return
                }
                let next = (selector == Self.start ? 0 : selector * 10) + UInt16(digit)
                state.pointee.selector = Self.rule(next) == .unknown ? Self.invalid : next
            }
        }
    }

    @inline(__always)
    func streamAction(_ result: OSCTextResult, value: inout Int) -> OSCStreamAction {
        switch result.kind {
        case .invalid, .ignored: return .ignore
        case .title:
            let title = UnsafeBufferPointer(start: buffer + result.firstStart, count: result.firstCount)
            return (try? UTF8Span(validating: title.span)) == nil ? .invalidTitle : .windowTitle
        case .icon: return .ignoredIcon
        case .directory: return .reportPwd
        case .mouse:
            let name = UnsafeBufferPointer(start: buffer + result.firstStart, count: result.firstCount)
            guard let shape = OSCMouseShape(name) else { return .unknownMouse }
            value = Int(shape.rawValue)
            return .mouseShape
        case .clipboard: return .clipboardContents
        case .hyperlink: return .startHyperlink
        case .endHyperlink: return .endHyperlink
        case .notification: return .showDesktopNotification
        case .progress: return .progressReport
        case .prompt: return .semanticPrompt
        case .dragDrop: return .kittyDnd
        case .kittyClipboard: return .kittyClipboard
        case .color: return .colorOperation
        case .kittyColor: return .kittyColorReport
        case .sleep, .messageBox, .tabTitle, .resetTabTitle, .waitInput, .guiMacro, .runProcess,
             .environment, .emulation, .comment, .kittySizing, .kittyNotification, .context: return .unsupported
        }
    }

    func terminate() -> Bool {
        var sentinel: UInt8 = 0
        append(&sentinel, count: 1)
        return state.pointee.selector != Self.invalid
    }

    @inline(__always)
    func finish(debugITerm: Bool) -> OSCTextResult {
        let selector = state.pointee.selector
        switch Self.rule(selector) {
        case .prefix, .unknown: return .init(.invalid)
        case .color where allowsAllocation: return .init(.color)
        case .kittyColor where allowsAllocation && state.pointee.capturing: return .init(.kittyColor)
        case .color, .kittyColor:
            state.pointee.selector = Self.invalid
            return .init(.invalid)
        default: break
        }
        guard state.pointee.capturing else {
            state.pointee.selector = Self.invalid
            return .init(.invalid)
        }
        let count = state.pointee.count
        let preterminate = [8, 52, 66, 777, 1337].contains(selector)
        if preterminate && !terminate() { return .init(.invalid) }
        let reader = OSCText(bytes: .init(start: buffer, count: count), warnings: warnings)
        let result: OSCTextResult
        switch selector {
        case 0, 2: result = .init(.title, 0..<count, terminated: true)
        case 1: result = .init(.icon, 0..<count, terminated: true)
        case 7: result = .init(.directory, 0..<count, terminated: true)
        case 22: result = .init(.mouse, 0..<count, terminated: true)
        case 133: result = reader.prompt()
        default: result = reader.decode(selector)
        }
        if !preterminate && result.terminated && !terminate() { return .init(.invalid) }
        if result.kind == .invalid { state.pointee.selector = Self.invalid }
        if debugITerm, result.kind == .ignored {
            reader.reportIgnoredITermKey(result.firstStart..<(result.firstStart + result.firstCount))
        }
        return result
    }
}

private nonisolated extension OSCText {
    private static let unsupportedITermKeys: [StaticString] = [
        "AddAnnotation", "AddHiddenAnnotation", "Block", "Button",
        "ClearCapturedOutput", "ClearScrollback", "CopyToClipboard", "CursorShape",
        "Custom", "Disinter", "EndCopy", "File",
        "FileEnd", "FilePart", "HighlightCursorLine", "MultipartFile",
        "OpenURL", "PopKeyLabels", "PushKeyLabels", "RemoteHost",
        "ReportCellSize", "ReportVariable", "RequestAttention", "RequestUpload",
        "SetBackgroundImageFile", "SetBadgeFormat", "SetColors", "SetKeyLabel",
        "SetMark", "SetProfile", "SetUserVar", "ShellIntegrationVersion",
        "StealFocus", "UnicodeVersion"
    ]

    func reportIgnoredITermKey(_ range: Range<Int>) {
        for key in Self.unsupportedITermKeys where key.utf8CodeUnitCount == range.count {
            let equal = range.indices.allSatisfy { index in
                let lhs = bytes[index], rhs = key.utf8Start[index - range.lowerBound]
                return lhs == rhs || (lhs | 32 == rhs | 32 && (97...122).contains(lhs | 32))
            }
            if equal {
                warnings(OSCWarning.ignoredITermKey.rawValue, key.utf8Start, key.utf8CodeUnitCount, 0)
                return
            }
        }
    }
}
