import Foundation

// Only linked by test-native. Capture owned data at the two queue boundaries
// before the cancelled replay worker would discard a notice or a PTY reply.
final class SessionCapture {
    let grants = KittyClipboardPermissions()
    var bells = 0
    var progress: [Int8] = []
    var titles: [[UInt8]] = []
    var notifications: [[UInt8]] = []
    var reads: [Clipboard] = []
    var writes: [(Clipboard, [UInt8])] = []
    var requests: [KittyClipboard] = []
    var replies: [Data] = []
    enum Effect: Equatable {
        case bytes(Data), color, size, visibility, title(String), directory(String)
    }
    var effects: [Effect] = []

    func receive(_ event: AppEvent) {
        switch event.kind {
        case AppEventKind.bell: bells += 1
        case AppEventKind.progress: progress.append(event.detail.progress.progress)
        case AppEventKind.notice:
            let notice = Unmanaged<SessionNotice>.fromOpaque(event.detail.notice).takeUnretainedValue()
            switch notice.content {
            case .readSelection(let destination): reads.append(destination)
            case .writeSelection(let destination, let bytes): writes.append((destination, bytes))
            case .kittyClipboard(let request): requests.append(request)
            case .title(let bytes):
                titles.append(bytes)
                effects.append(.title(String(decoding: bytes.dropLast(), as: UTF8.self)))
            case .directory(let bytes):
                effects.append(.directory(String(decoding: bytes.dropLast(), as: UTF8.self)))
            case .notification(_, let body): notifications.append(body)
            default: break
            }
        default: break
        }
    }

    func receive(_ command: SessionIOCommand) {
        switch command.kind {
        case SessionIOOperation.colorSchemeReport: effects.append(.color)
        case SessionIOOperation.sizeReport: effects.append(.size)
        case SessionIOOperation.visibilityReport: effects.append(.visibility)
        case SessionIOOperation.writeSmall:
            replies.append(withUnsafeBytes(of: command.payload.small) { Data($0.prefix(Int(command.flags))) })
            effects.append(.bytes(replies.last!))
        case SessionIOOperation.writeAlloc:
            replies.append(Data(bytes: command.payload.buffer.bytes!, count: command.payload.buffer.count))
            effects.append(.bytes(replies.last!))
        default: break
        }
    }
}

enum SessionEffectsRegression {
    static func run() throws {
        let esc = "\u{1b}"
        let committed = "A\n\u{7}\(esc)]2;title\(esc)\\\(esc)[5n\(esc)]9;body\(esc)\\\(esc)]52;c;aA==\(esc)\\"
        let input = Data((committed + "\(esc)[31m中文😄\(esc)[0m").utf8) + Data([0xe0, 0xa0, 88])
        for cut in 0...input.count + 1 {
            let replay = try ReplayGrid(columns: 80, rows: 24)
            if cut <= input.count {
                replay.feed(input.prefix(cut))
                replay.feed(input.suffix(from: cut))
            } else {
                replay.feed(input, chunk: 1)
            }
            let snapshot = SurfaceTextRead(view: replay.grid.textView()).snapshot(.screen)
            let seen = replay.capture
            try check(snapshot?.text == "A\n 中文😄�X", "screen at split \(cut) \(String(describing: snapshot?.text))")
            try check(seen.bells == 1 && seen.titles == [Array("title".utf8) + [0]], "title or bell at split \(cut)")
            try check(seen.notifications == [Array("body".utf8) + [0]], "notification at split \(cut)")
            try check(seen.writes.count == 1 && seen.writes[0].0 == Clipboard.standard &&
                      seen.writes[0].1 == Array("aA==".utf8), "OSC 52 at split \(cut)")
            try check(seen.replies == [Data("\(esc)[0n".utf8)], "DSR at split \(cut)")
        }
        try queries()
        try orderedReports()
    }

    private static func orderedReports() throws {
        let esc = "\u{1b}"
        let replay = try ReplayGrid(columns: 10, rows: 3)
        let query = ["[2;4H", "[c", "[?996n", "[6n", "[14t", "[?u", "[?998n", "[?7$p", "[>c", "[>0q"]
        replay.feed(Data(query.flatMap { (esc + $0).utf8 }), chunk: 1)
        func reply(_ text: String) -> SessionCapture.Effect { .bytes(Data((esc + text).utf8)) }
        // ReplayGrid permits clipboard writes and advertises OSC 52.
        let expected: [SessionCapture.Effect] = [
            reply("[?62;22;52c"), .color, reply("[2;4R"), .size, reply("[?0u"), .visibility,
            reply("[?7;1$y"), reply("[>1;10;0c"), reply("P>|mistty \(NativeBuild.version)\(esc)\\")
        ]
        let seen = replay.capture
        try check(seen.effects == expected, "query ordering \(seen.effects) \(seen.replies.map { Array($0) })")
        seen.effects.removeAll()
        let metadata = ["2;", "7;file://local%68ost/a%20b/%zz?ignored#f", "0;named", "7;kitty-shell-cwd://localhost/%20?keep#all",
                        "7;file:///no-host", "7;file://remote.invalid/remote", "7;http://localhost/bad", "2;", "7;"]
        replay.feed(Data(metadata.flatMap { (esc + "]" + $0 + "\u{7}").utf8 }))
        try check(seen.effects == [.title(""), .directory("/a b/%zz"), .title("/a b/%zz"), .title("named"),
                                   .directory("/%20?keep#all"), .title("/%20?keep#all"), .title(""), .directory("")],
                  "metadata ordering \(seen.effects)")
    }

    private static func queries() throws {
        let esc = "\u{1b}"
        var buffer = [UInt8](repeating: 0, count: 64)
        let reply = buffer.withUnsafeMutableBufferPointer {
            VTQuery.version.answer(number: 0, ansi: true, state: QueryState(), output: $0)
        }
        try check(reply.effect == QueryEffect.bytes.rawValue &&
                  String(decoding: buffer.prefix(reply.length), as: UTF8.self) == "\(esc)P>|mistty\(esc)\\",
                  "version fallback without host metadata")
        let pairs = [
            ("[5n", "[0n"), ("[6n", "[1;1R"), ("[4;7H\(esc)[6n", "[4;7R"),
            ("[?u", "[?0u"), ("[>3u\(esc)[?u", "[?3u"), ("[<u\(esc)[?u", "[?0u"),
            ("[?2004$p", "[?2004;2$y"), ("[?2004h\(esc)[?2004$p", "[?2004;1$y"),
            ("[?9999$p", "[?9999;0$y"), ("[4$p", "[4;2$y"),
            ("[2;4r\(esc)P$qr\(esc)\\", "P1$r2;4r\(esc)\\"),
            ("P$qz\(esc)\\", "P0$r\(esc)\\"),
            ("]10;#12ab00\u{7}\(esc)]10;?\u{7}", "]10;rgb:1212/abab/0000\u{7}"),
            ("]4;123;#aabbcc\(esc)\\\(esc)]4;123;?\(esc)\\", "]4;123;rgb:aaaa/bbbb/cccc\(esc)\\")
        ]
        for chunk in [1, 3, 4096] {
            let replay = try ReplayGrid(columns: 24, rows: 5)
            for (request, answer) in pairs {
                replay.capture.replies.removeAll()
                replay.feed(Data((esc + request).utf8), chunk: chunk)
                let replies = replay.capture.replies.map { String(decoding: $0, as: UTF8.self) }
                try check(replies == [esc + answer], "query \(request.debugDescription) got \(replies)")
            }
        }
    }
}
