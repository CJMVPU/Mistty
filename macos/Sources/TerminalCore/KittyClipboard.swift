import Foundation

/// The reader owns a request until it is posted to App. Only owned values
/// cross the queue, including the bytes eventually shown for confirmation.
nonisolated struct KittyClipboard: Sendable {
    struct Item: Sendable, Equatable {
        let mime: String
        let data: Data

        static func canonical(_ mime: String) -> String {
            switch mime {
            case "text/plain;charset=utf-8", "UTF8_STRING", "TEXT", "STRING": "text/plain"
            default: mime
            }
        }
    }

    enum Operation: Sendable {
        case read([String], list: Bool)
        case write([Item])
    }

    enum Status: String, Error {
        case done = "DONE", denied = "EPERM", invalid = "EINVAL", tooLarge = "EFBIG", unsupported = "ENOSYS", io = "EIO"
    }

    let operation: Operation
    let id: String
    let primary: Bool
    let password: Data
    let name: String
    let bell: Bool
    let grant: KittyClipboardPermissions.Decision

    var writing: Bool {
        if case .write = operation { return true }
        return false
    }

    var needsAccess: Bool {
        if case .read(let types, _) = operation { return !types.isEmpty }
        return true
    }

    func status(_ status: Status) -> Data {
        Self.packet(writing: writing, id: id, status: status.rawValue, bell: bell)
    }

    static func packet(writing: Bool, id: String, status: String, bell: Bool, primary: Bool = false,
                       mime: String? = nil, password: Data? = nil, payload: Data? = nil) -> Data {
        var header = "\u{1b}]5522;type=\(writing ? "write" : "read"):status=\(status)"
        if primary { header += ":loc=primary" }
        if !id.isEmpty { header += ":id=" + id }
        if let mime { header += ":mime=" + Data(mime.utf8).base64EncodedString() }
        if let password { header += ":pw=" + password.base64EncodedString() }
        var bytes = Data(header.utf8)
        if let payload, !payload.isEmpty {
            bytes.append(59)
            bytes.append(payload.base64EncodedData())
        }
        if bell { bytes.append(7) } else { bytes.append(contentsOf: [27, 92]) }
        return bytes
    }

    static func readReply(id: String, bell: Bool, primary: Bool, contents: [Item],
                          listing: [String]?, password: Data? = nil) -> Data {
        let limit = 4096
        var bytes = packet(writing: false, id: id, status: "OK", bell: bell, primary: primary, password: password)
        if let listing {
            var names = Data()
            for name in listing {
                guard names.count + (names.isEmpty ? 0 : 1) + name.utf8.count < limit else { break }
                if !names.isEmpty { names.append(32) }
                names.append(contentsOf: name.utf8)
            }
            if !listing.isEmpty { names.append(10) }
            bytes.append(packet(writing: false, id: id, status: "DATA", bell: bell, mime: ".", password: password, payload: names))
        }
        for item in contents {
            for start in stride(from: item.data.startIndex, to: item.data.endIndex, by: limit) {
                let end = min(start + limit, item.data.endIndex)
                bytes.append(packet(writing: false, id: id, status: "DATA", bell: bell, mime: item.mime,
                                    password: password, payload: item.data[start..<end]))
            }
        }
        bytes.append(packet(writing: false, id: id, status: "DONE", bell: bell, password: password))
        return bytes
    }
}

nonisolated struct KittyClipboardMetadata {
    typealias Bytes = UnsafeBufferPointer<UInt8>
    enum Action: String { case read, write, wdata, walias }
    let action: Action
    let primary: Bool
    let id: String
    let mime: String
    let name: String
    let password: Data

    // Resolve duplicate fields before decoding, including an invalid earlier
    // value. Structural failures drop a packet. Bad text can abort a write.
    static func parse(_ raw: Bytes, invalidWrite: inout Bool) -> Self? {
        var action: Action?
        let empty = Bytes(start: nil, count: 0)
        var primary = false, id = empty, mime = empty, name = empty, password = empty
        var start = 0
        for end in 0...raw.count where end == raw.count || raw[end] == 58 {
            guard let split = raw[start..<end].firstIndex(of: 61) else { return nil }
            let key = raw[start..<split]
            let value = Bytes(rebasing: raw[(split + 1)..<end])
            if key.elementsEqual("type".utf8) {
                action = value.count <= 6 ? Action(rawValue: String(bytes: value, encoding: .utf8) ?? "") : nil
            } else if key.elementsEqual("loc".utf8) {
                primary = value.elementsEqual("primary".utf8)
            } else if key.elementsEqual("id".utf8) {
                id = value
            } else if key.elementsEqual("mime".utf8) {
                mime = value
            } else if key.elementsEqual("name".utf8) {
                name = value
            } else if key.elementsEqual("pw".utf8) {
                password = value
            }
            start = end + 1
        }
        guard let action else { return nil }
        guard let type = text(mime, limit: 256), let program = text(name, limit: 256),
              let secret = text(password, limit: 128, ignoreOverflow: true) else {
            invalidWrite = action == .wdata || action == .walias
            return nil
        }
        let clean = id.lazy.filter { byte in
            switch byte {
            case 48...57, 65...90, 97...122, 45, 95, 43, 46: true
            default: false
            }
        }.prefix(512)
        return .init(action: action, primary: primary, id: String(bytes: clean, encoding: .ascii) ?? "",
                     mime: type, name: program, password: program.isEmpty ? Data() : Data(secret.utf8))
    }

    static func text(_ bytes: Bytes, limit: Int, ignoreOverflow: Bool = false) -> String? {
        guard bytes.count <= (limit + 2) / 3 * 4 else { return ignoreOverflow ? "" : nil }
        var carry: UInt32 = 0
        var buffer = [UInt8](repeating: 0, count: bytes.count / 4 * 3)
        let count = buffer.withUnsafeMutableBufferPointer { TerminalBase64.decode(bytes, into: $0, policy: .clipboard, carry: &carry) }
        guard let count, let value = String(validating: buffer.prefix(count), as: UTF8.self) else { return nil }
        guard count <= limit else { return ignoreOverflow ? "" : nil }
        return value
    }
}
