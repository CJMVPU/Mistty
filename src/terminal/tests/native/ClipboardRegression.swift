import Foundation
import GhosttyKit

enum ClipboardRegression {
    private static let osc = "\u{1b}]5522;"
    private static let data = "type=wdata:mime=dGV4dC9wbGFpbg==;"
    private static let end = "\u{1b}\\"

    static func run() throws {
        try permissions()
        try paste()
        try responses()
        for chunk in [1, 2, 7, 4096] {
            try exchange(chunk)
            try malformed(chunk)
        }
    }

    private static func permissions() throws {
        let grants = KittyClipboardPermissions()
        let pw = Data("secret".utf8)
        let first = grants.check(pw, writing: false)
        try check(!first.granted, "new table")
        for size in [0, 1, 127, 128, 129, 512] {
            let stored = grants.remember(Data(repeating: 42, count: size), writing: true, generation: first.generation)
            try check(stored == (1...128).contains(size), "password size \(size)")
        }
        grants.remember(pw, writing: false, generation: first.generation, once: true)
        try check(!grants.check(pw, writing: true).granted && !grants.check(pw, writing: false).granted, "wrong direction spends OTP")
        guard let otp = grants.pastePassword() else { throw ReplayError("missing paste password") }
        try check(otp.count == 22 && !grants.check(otp, writing: false, listingOnly: true).granted, "listing")
        try check(grants.check(otp, writing: false).granted && !grants.check(otp, writing: false).granted, "OTP reuse")
        grants.remember(pw, writing: true, generation: first.generation)
        try check(!grants.check(pw, writing: false).granted, "write-only")
        grants.remember(pw, writing: false, generation: first.generation)
        for write in [false, true, false] { try check(grants.check(pw, writing: write).granted, "merge directions") }
        grants.reset()
        try check(!grants.valid(first) && !grants.remember(pw, writing: true, generation: first.generation), "expired approval")
        let generation = grants.check(pw, writing: true).generation
        for byte in 0...32 { grants.remember(Data([UInt8(byte)]), writing: true, generation: generation) }
        for byte in 0...32 {
            try check(grants.check(Data([UInt8(byte)]), writing: true).granted == (byte != 0), "eviction \(byte)")
        }
    }

    private static func exchange(_ chunk: Int) throws {
        let replay = try ReplayGrid(columns: 24, rows: 4)
        let seen = replay.capture
        func packet(_ header: String, _ tail: String = end) {
            replay.feed(Data((osc + header + tail).utf8), chunk: chunk)
        }
        let auth = ":name=YXBw:pw=cHc="
        packet("type=write:id=old")
        packet(data + "b2xk")
        packet("type=write:id=1!:loc=primary" + auth)
        packet("type=walias:mime=dGV4dC9wbGFpbg==;dGV4dC9odG1s")
        packet(data + "AP")
        packet(data + "8=")
        packet(data + "AA==")
        packet("type=wdata", "\u{7}")
        guard seen.requests.count == 1, let request = seen.requests.first, case .write(let items) = request.operation else {
            throw ReplayError("no clipboard commit at \(chunk)")
        }
        try check(request.bell && request.primary && request.id == "1" && request.name == "app", "write metadata")
        try check(items.map(\.mime) == ["text/plain", "text/html"] && items.allSatisfy { $0.data == Data([0, 255, 0]) }, "aliases")
        seen.grants.remember(request.password, writing: false, generation: request.grant.generation, once: true)
        packet("type=read" + auth + ";Lg==")
        packet("type=read" + auth + ";" + Data("a b\tc\nd e .".utf8).base64EncodedString())
        packet("type=read" + auth + ";YQ==")
        try check(seen.requests.map(\.grant.granted) == [false, false, true, false], "read authorization")
        guard case .read(let types, let list) = seen.requests[2].operation else { throw ReplayError("read expected") }
        try check(types == ["a", "b", "c", "d"] && list && !seen.requests[1].needsAccess, "target request")
        packet("type=write")
        packet(data + "YQ==")
        replay.feed(Data("\u{1b}c".utf8), chunk: chunk)
        packet("type=wdata")
        try check(seen.requests.count == 4 && !seen.grants.valid(request.grant), "RIS reset")
        for target in ["c", "s", "p"] {
            replay.feed(Data("\u{1b}]52;\(target);?\u{7}\u{1b}]52;\(target);YQ==\(end)".utf8), chunk: chunk)
        }
        let expected = [GHOSTTY_CLIPBOARD_STANDARD, GHOSTTY_CLIPBOARD_SELECTION, GHOSTTY_CLIPBOARD_PRIMARY]
        try check(seen.reads == expected && seen.writes.map(\.0) == expected, "OSC 52 destinations")
        for payload in ["t=a", "t=A", "t=q", "t=d;AAAA", "t=m:i=1;AA=="] {
            replay.feed(Data("\u{1b}]72;\(payload)\(end)".utf8), chunk: chunk)
        }
        try check(seen.requests.count == 4 && seen.writes.count == 3 && seen.replies.isEmpty, "unsupported OSC 72 effects")
        try check(SurfaceTextRead(view: replay.grid.textView()).snapshot(.screen)?.text == "", "OSC payload leaked")
    }

    private static func malformed(_ chunk: Int) throws {
        let replay = try ReplayGrid(columns: 24, rows: 4)
        let seen = replay.capture
        for (bad, status) in [(data + "!bad", "EINVAL"), (data + "YQ", "EINVAL"),
                              ("type=wdata:mime=/w==;YQ==", "EINVAL"), ("type=walias;YQ==", "EINVAL"),
                              (data + Data(repeating: 42, count: 4097).base64EncodedString(), "EFBIG")] {
            seen.replies.removeAll()
            for header in ["type=write:id=test", "type=read;/w==", bad, "type=wdata", "type=wdata"] {
                replay.feed(Data((osc + header + end).utf8), chunk: chunk)
            }
            try check(seen.replies == [Data((osc + "type=write:status=" + status + ":id=test" + end).utf8)] &&
                      seen.requests.isEmpty, "failed write \(bad.prefix(35)) at \(chunk) gave \(seen.replies)")
        }
    }

    private static func responses() throws {
        for bell in [true, false] {
            for size in [0, 1, 4095, 4096, 4097, 8193] {
                let bytes = Data(repeating: 42, count: size)
                let reply = KittyClipboard.readReply(id: "x", bell: bell, primary: true,
                                                     contents: [.init(mime: "a", data: bytes)], listing: ["a", "b"])
                let tail = bell ? "\u{7}" : end
                let prefix = osc + "type=read:status="
                var expected = prefix + "OK:loc=primary:id=x" + tail + prefix + "DATA:id=x:mime=Lg==;YSBiCg==" + tail
                for index in stride(from: 0, to: size, by: 4096) {
                    expected += prefix + "DATA:id=x:mime=YQ==;" + bytes[index..<min(size, index + 4096)].base64EncodedString() + tail
                }
                expected += prefix + "DONE:id=x" + tail
                try check(reply == Data(expected.utf8), "read reply size \(size)")
            }
        }
    }

    private static func paste() throws {
        let forbidden: Set<UInt8> = [0, 3, 4, 5, 8, 15, 17, 18, 19, 21, 22, 23, 26, 27, 28, 127]
        for bracketed in [true, false] {
            for source in [[], Array(UInt8.min...UInt8.max), [UInt8](repeating: 10, count: 65537)] {
                try source.withUnsafeBufferPointer { bytes in
                    let frame = TerminalPasteFrame(bytes: bytes, bracketed: bracketed)
                    var output = [UInt8](repeating: 0, count: frame.count + 1)
                    output.withUnsafeMutableBufferPointer { frame.write(to: $0.baseAddress!) }
                    var expected = source.map { forbidden.contains($0) ? 32 : (!bracketed && $0 == 10 ? 13 : $0) }
                    if bracketed { expected = Array("\u{1b}[200~".utf8) + expected + Array("\u{1b}[201~".utf8) }
                    try check(output == expected + [0], "paste frame \(bytes.count)")
                }
            }
            for (input, safe) in [("\n", bracketed), ("\u{1b}[201", true), ("a\u{1b}[201~b", false), ("好", true)] {
                let result = Array(input.utf8).withUnsafeBufferPointer { terminalPasteIsSafe($0.baseAddress!, $0.count, bracketed) }
                try check(result == safe, "paste safety")
            }
        }
    }
}
