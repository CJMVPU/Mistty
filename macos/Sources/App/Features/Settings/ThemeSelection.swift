/// One theme name or a light/dark pair as accepted by the configuration parser.
nonisolated struct ThemeSelection {
    typealias Bytes = [UInt8]
    private(set) var light: Bytes?
    private(set) var dark: Bytes?
    private(set) var paired = false

    mutating func read(_ input: UnsafeBufferPointer<UInt8>) throws(ConfigurationFields.Failure) {
        guard !input.isEmpty else { throw .valueRequired }
        var fields = ConfigurationFields(bytes: input)
        paired = Self.needsPair(input)
        if !paired {
            light = Array(input[fields.trim(input.indices)])
            dark = light
            return
        }
        do {
            try fields.forEach { key, value in
                if key.elementsEqual("light".utf8) {
                    light = Array(value)
                } else if key.elementsEqual("dark".utf8) {
                    dark = Array(value)
                } else { return false }
                return true
            }
        } catch .rejected { throw .invalid }
        guard light != nil && dark != nil else { throw .invalid }
    }

    private static func needsPair(_ bytes: some Collection<UInt8>) -> Bool {
        bytes.contains { $0 == 44 || $0 == 61 || $0 == 58 }
    }

    static func editor(_ text: String) -> (light: String, dark: String, paired: Bool) {
        var result = Self()
        var text = text
        do { try text.withUTF8 { try result.read($0) } } catch {
            // Keep a partially entered branch visible while the user edits it.
            guard result.light != nil || result.dark != nil || text.hasPrefix("light:") || text.hasPrefix("dark:") else {
                return (text, text, false)
            }
        }
        guard let light = String(validating: result.light ?? [], as: UTF8.self),
              let dark = String(validating: result.dark ?? [], as: UTF8.self) else { return (text, text, false) }
        return (light, dark, result.paired)
    }

    static func single(_ name: Bytes) -> Bool {
        !needsPair(name) && !name.contains(10) && !name.contains(13) && !(name.first == 34 && name.last == 34) &&
            name.first != 32 && name.first != 9 && name.last != 32 && name.last != 9
    }

    static func pair(_ light: Bytes, _ dark: Bytes) -> Bytes {
        func name(_ bytes: Bytes) -> Bytes {
            let quote = bytes.contains { $0 == 44 || $0 == 34 || $0 == 92 || $0 == 10 || $0 == 13 } ||
                bytes.first == 32 || bytes.first == 9 || bytes.last == 32 || bytes.last == 9
            guard quote else { return bytes }
            var result: Bytes = [34]
            for byte in bytes {
                switch byte {
                case 34, 92: result += [92, byte]
                case 10: result += [92, 110]
                case 13: result += [92, 114]
                default: result.append(byte)
                }
            }
            result.append(34)
            return result
        }
        return Array("light:".utf8) + name(light) + ",dark:".utf8 + name(dark)
    }

    static func text(light: String, dark: String, paired: Bool) -> String {
        let lightBytes = Array(light.utf8)
        if !paired && single(lightBytes) { return light }
        return String(validating: pair(lightBytes, paired ? Array(dark.utf8) : lightBytes), as: UTF8.self)!
    }
}
