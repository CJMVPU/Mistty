import Foundation

/// Keep the spelling used for reverse lookup and export separate from the
/// decoded bytes sent to the PTY. Text payloads need not be valid UTF-8.
nonisolated struct ParsedBindingAction {
    let command: BindingCommand
    let canonical: [UInt8]

    init?(_ bytes: [UInt8]) {
        let end = bytes.firstIndex(of: 58) ?? bytes.count
        guard let name = String(bytes: bytes[..<end], encoding: .utf8), let kind = BindingCommand.Kind(rawValue: name) else { return nil }
        let raw = end == bytes.count ? nil : Array(bytes[(end + 1)...])
        let parameter = raw.flatMap { String(bytes: $0, encoding: .utf8) }
        var text: [UInt8] = []
        var value = 0
        var option: UInt8 = 0
        var amount: Float = 0
        var normalized: String?
        var choices: [String] = []
        var fallback: String?

        func integer(_ data: [UInt8]?, signed: Bool, width: UInt8) -> UInt64? {
            data?.withUnsafeBufferPointer { ConfigurationSchema.integer($0, signed: signed, width: width, inferRadix: false) }
        }

        switch kind {
        case .cursorKey: return nil
        case .csi, .esc, .text, .search, .setSurfaceTitle, .setTabTitle, .setWindowTitle, .activateKeyTable, .activateKeyTableOnce:
            guard let raw else { return nil }
            switch kind {
            case .csi: text = [27, 91] + raw
            case .esc: text = [27] + raw
            case .text: text = raw.withUnsafeBufferPointer { (try? ConfigurationFields(bytes: $0).literalBytes()) ?? [] }
            default: text = raw
            }
        case .increaseFontSize, .decreaseFontSize, .setFontSize, .scrollPageFractional:
            guard let number = raw?.withUnsafeBufferPointer(ConfigurationSchema.floatText), let parsed = Float(number) else { return nil }
            amount = parsed
            normalized = SettingsValues.decimal(String(parsed))
        case .scrollToRow, .gotoTab, .moveTab, .scrollPageLines, .jumpToPrompt:
            let signed = kind != .scrollToRow && kind != .gotoTab
            let narrow = kind == .scrollPageLines || kind == .jumpToPrompt
            guard let bits = integer(raw, signed: signed, width: narrow ? 16 : 64) else { return nil }
            value = Int(truncatingIfNeeded: bits)
            normalized = signed ? String(value) : String(bits)
        case .resizeSplit:
            guard let parts = parameter?.split(separator: ",", omittingEmptySubsequences: false), parts.count == 2,
                  let direction = ["up", "down", "left", "right"].firstIndex(of: String(parts[0])),
                  let size = integer(Array(parts[1].utf8), signed: false, width: 16) else { return nil }
            option = UInt8(direction)
            value = Int(size)
            normalized = "\(parts[0]),\(size)"
        case .writeScreenFile, .writeSelectionFile, .writeScrollbackFile:
            guard let parts = parameter?.split(separator: ",", omittingEmptySubsequences: false), (1...2).contains(parts.count),
                  let action = ["copy", "paste", "open"].firstIndex(of: String(parts[0])) else { return nil }
            let format = parts.count == 1 ? "plain" : String(parts[1])
            guard let index = ["plain", "vt", "html"].firstIndex(of: format) else { return nil }
            option = UInt8(index)
            value = action
            normalized = "\(parts[0]),\(format)"
        case .copyToClipboard:
            choices = ["plain", "vt", "html", "mixed"]
            fallback = "mixed"
        case .newSplit:
            choices = ["right", "down", "left", "up", "auto"]
            fallback = "auto"
        case .closeTab:
            choices = ["this", "other", "right"]
            fallback = "this"
        case .openConfig:
            choices = ["os_open", "new_window"]
            fallback = "os_open"
        case .crash: choices = ["main", "io", "render"]
        case .navigateSearch, .gotoWindow: choices = ["previous", "next"]
        case .adjustSelection:
            // Surface actions use Selection.Adjustment order.
            choices = ["left", "right", "up", "down", "home", "end", "page_up", "page_down", "beginning_of_line", "end_of_line"]
        case .gotoSplit:
            choices = ["previous", "next", "up", "left", "down", "right"]
            if parameter == "top" { normalized = "up" }
            if parameter == "bottom" { normalized = "down" }
        default: guard raw == nil else { return nil }
        }
        if !choices.isEmpty {
            guard let name = normalized ?? (raw == nil ? fallback : parameter), let index = choices.firstIndex(of: name) else { return nil }
            value = index
            normalized = name
        }
        canonical = normalized.map { Array((kind.rawValue + ":" + $0).utf8) } ?? bytes
        command = .init(kind: kind, text: text, alternate: [], value: value, amount: amount, option: option)
    }
}
