nonisolated struct SettingsOverrides {
    typealias Bytes = [UInt8]
    enum Failure: Int32, Error { case source = 1, tooLong, unknownSetting, invalidValue, callback }
    enum Operation: Int32 { case userKey, scalar, load }
    let apply: (Operation, UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) -> Int32
    let limit: Int

    func load(_ payload: SettingsPayload, source: Bytes) throws(Failure) {
        let input = payload.input
        for layer in input.layers {
            guard layer.path.first == 0x2f else { throw .source }
            var filtered: Bytes = []
            for line in layer.text.split(separator: 0x0a, omittingEmptySubsequences: false) {
                guard line.count <= limit else { throw .tooLong }
                let trimmed = trim(line) { byte in byte == 32 || byte == 9 || byte == 13 || byte == 0xef || byte == 0xbb || byte == 0xbf }
                if trimmed.first != 0x23, let equal = trimmed.firstIndex(of: 0x3d) {
                    let key = Array(trim(trimmed[..<equal]) { $0 == 32 || $0 == 9 })
                    if fileManagement(key) || input.values[key] != nil { continue }
                    if try !call(.scalar, key, trimmed.suffix(from: equal + 1)) { continue }
                }
                filtered.append(contentsOf: line)
                filtered.append(0x0a)
            }
            _ = try call(.load, layer.path, filtered[...])
        }

        var overrides: Bytes = []
        for key in payload.orderedKeys {
            guard !fileManagement(key), try call(.userKey, key, []) else { throw .unknownSetting }
            guard let value = input.values[key], !value.contains(0), !value.contains(13) else { throw .invalidValue }
            if key.elementsEqual("keybind".utf8) && !value.isEmpty { overrides.append(contentsOf: "keybind = clear\n".utf8) }
            for line in value.split(separator: 0x0a, omittingEmptySubsequences: false) {
                guard key.count + line.count + 3 <= limit else { throw .tooLong }
                if try !call(.scalar, key, line) { continue }
                overrides.append(contentsOf: key)
                overrides.append(contentsOf: " = ".utf8)
                overrides.append(contentsOf: line)
                overrides.append(0x0a)
            }
        }
        _ = try call(.load, source, overrides[...])
    }

    private func trim(_ bytes: ArraySlice<UInt8>, where matches: (UInt8) -> Bool) -> ArraySlice<UInt8> {
        var first = bytes.startIndex
        var last = bytes.endIndex
        while first < last && matches(bytes[first]) { first += 1 }
        while first < last && matches(bytes[last - 1]) { last -= 1 }
        return bytes[first..<last]
    }

    private func fileManagement(_ key: Bytes) -> Bool {
        key.elementsEqual("config-file".utf8) || key.elementsEqual("config-default-files".utf8)
    }

    private func call(_ operation: Operation, _ key: Bytes, _ value: ArraySlice<UInt8>) throws(Failure) -> Bool {
        let result = key.withUnsafeBufferPointer { key in
            value.withUnsafeBufferPointer { value in
                apply(operation, key, value)
            }
        }
        if result < 0 { throw .callback }
        return result == 0
    }
}
