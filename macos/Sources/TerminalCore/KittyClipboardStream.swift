import Darwin
import Foundation

/// Mutated only by the session reader. An error aborts the entire write,
/// including all aliases. The main actor sees a single committed snapshot.
nonisolated final class KittyClipboardStream {
    typealias Bytes = UnsafeBufferPointer<UInt8>
    enum Event {
        case request(KittyClipboard)
        case reply(Data)
    }

    private var pending: Write?
    var hasWrite: Bool { pending != nil }

    func reset() { pending = nil }

    func consume(_ metadata: Bytes, payload: Bytes, bell: Bool, writable: Bool, limit: Int,
                 grants: KittyClipboardPermissions) -> Event? {
        var invalidWrite = false
        guard let packet = KittyClipboardMetadata.parse(metadata, invalidWrite: &invalidWrite) else {
            return invalidWrite ? abort(.invalid, bell: bell) : nil
        }
        switch packet.action {
        case .read:
            guard let text = KittyClipboardMetadata.text(payload, limit: payload.count) else { return nil }
            var targets = false
            var types: [String] = []
            var value = text
            value.withUTF8 { input in
                _ = KittyClipboardRead.requestedTypes(in: input, limit: 4, listTargets: &targets) { _, range in
                    if let type = String(bytes: input[range], encoding: .utf8) { types.append(type) }
                }
            }
            let decision = grants.check(packet.password, writing: false, listingOnly: types.isEmpty)
            return .request(.init(operation: .read(types, list: targets), id: packet.id, primary: packet.primary,
                                  password: packet.password, name: packet.name, bell: bell, grant: decision))
        case .write:
            pending = nil
            guard writable else {
                return .reply(KittyClipboard.packet(writing: true, id: packet.id, status: "EPERM", bell: bell))
            }
            pending = Write(packet, limit: limit)
        case .wdata, .walias:
            guard let write = pending else { return nil }
            do {
                if packet.action == .walias {
                    try write.alias(packet.mime, payload)
                } else if !packet.mime.isEmpty {
                    try write.append(packet.mime, payload)
                } else {
                    let items = try write.commit()
                    pending = nil
                    let header = write.header
                    let decision = grants.check(header.password, writing: true)
                    return .request(.init(operation: .write(items), id: header.id, primary: header.primary,
                                          password: header.password, name: header.name, bell: bell, grant: decision))
                }
            } catch { return abort(error, bell: bell) }
        }
        return nil
    }

    private func abort(_ status: KittyClipboard.Status, bell: Bool) -> Event? {
        guard let write = pending else { return nil }
        pending = nil
        return .reply(KittyClipboard.packet(writing: true, id: write.header.id, status: status.rawValue, bell: bell))
    }
}

private nonisolated extension KittyClipboardStream {
    final class Write {
        typealias Failure = KittyClipboard.Status

        struct Entry {
            let mime: String
            var bytes: Range<Int>
        }

        let header: KittyClipboardMetadata
        let limit: Int
        private var entries: [Entry] = []
        private var aliases: [(name: String, target: String)] = []
        private var current: Int?
        private var carry: UInt32 = 0
        private var spool: UnsafeMutableRawPointer?
        private var capacity = 0
        private var count = 0

        init(_ header: KittyClipboardMetadata, limit: Int) {
            self.header = header
            self.limit = limit
        }

        deinit { free(spool) }

        func append(_ mime: String, _ payload: Bytes) throws(Failure) {
            if let current, entries[current].mime.utf8.elementsEqual(mime.utf8) {
                try decode(payload)
                return
            }
            try finish()
            if let index = entries.firstIndex(where: { $0.mime.utf8.elementsEqual(mime.utf8) }) {
                current = index
                entries[index].bytes = count..<count
            } else {
                guard entries.count < 64 else { return }
                current = entries.count
                entries.append(.init(mime: mime, bytes: count..<count))
            }
            try decode(payload)
        }

        private func finish() throws(Failure) {
            guard carry == 0 else { throw .invalid }
            if let current {
                entries[current].bytes = entries[current].bytes.lowerBound..<count
                self.current = nil
            }
        }

        private func decode(_ payload: Bytes) throws(Failure) {
            // Decode each packet as one unit. A padded packet can be followed
            // by another, but padding in the middle of a packet is invalid.
            let maximum = (payload.count + Int(carry & 3)) / 4 * 3
            guard maximum <= Int.max - count else { throw .tooLarge }
            let needed = count + maximum
            if needed > capacity {
                // Permit up to two padding bytes over the decoded budget.
                let bound = min(limit, Int.max - 2) + 2
                let next = min(bound, max(needed, capacity + capacity / 2))
                guard needed <= bound else { throw .tooLarge }
                guard let replacement = realloc(spool, next) else { throw .io }
                spool = replacement
                capacity = next
            }
            let target = UnsafeMutableBufferPointer(start: spool?.advanced(by: count).assumingMemoryBound(to: UInt8.self),
                                                    count: capacity - count)
            guard let written = TerminalBase64.decode(payload, into: target, policy: .chunk, carry: &carry) else { throw .invalid }
            guard written <= limit - count else { throw .tooLarge }
            count += written
        }

        func alias(_ target: String, _ payload: Bytes) throws(Failure) {
            guard !target.isEmpty, let text = KittyClipboardMetadata.text(payload, limit: payload.count) else { throw .invalid }
            var remaining = text.utf8[...]
            while !remaining.isEmpty {
                let end = remaining.firstIndex { $0 == 32 || (9...13).contains($0) } ?? remaining.endIndex
                let token = remaining[..<end]
                remaining = remaining[end...].dropFirst()
                guard !token.isEmpty, token.count <= 256 else { continue }
                if let index = aliases.firstIndex(where: { $0.name.utf8.elementsEqual(token) }) {
                    aliases[index].target = target
                } else {
                    guard aliases.count < 64 else { return }
                    guard let name = String(bytes: token, encoding: .utf8) else { throw .invalid }
                    aliases.append((name, target))
                }
            }
        }

        func commit() throws(Failure) -> [KittyClipboard.Item] {
            try finish()
            let data: Data
            if let spool, count > 0 {
                data = Data(bytesNoCopy: spool, count: count, deallocator: .free)
                self.spool = nil
            } else { data = Data() }
            var result = entries.map { KittyClipboard.Item(mime: $0.mime, data: data[$0.bytes]) }
            for alias in aliases {
                guard let target = result.first(where: { $0.mime.utf8.elementsEqual(alias.target.utf8) }) else { continue }
                let item = KittyClipboard.Item(mime: alias.name, data: target.data)
                if let index = result.firstIndex(where: { $0.mime.utf8.elementsEqual(alias.name.utf8) }) {
                    result[index] = item
                } else { result.append(item) }
            }
            return result
        }
    }
}
