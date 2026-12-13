import Testing
@testable import Ghostty

struct TerminalProtocolTests {
    private func block(_ bytes: String) -> TmuxViewer.Bytes { Array(bytes.utf8)[...] }

    @Test func layoutChecksumsBoundariesAndNestedSplits() throws {
        let layout = try #require(TmuxLayout(block("f8f9,80x24,0,0{40x24,0,0,1,40x24,40,0,2}")))
        #expect(layout.nodes.map(\.content) == [.horizontal, .pane(1), .pane(2)])
        #expect(layout.nodes.map(\.parent) == [nil, 0, 0])
        #expect(layout.nodes.last?.x == 40)
        #expect(TmuxLayout(block("f8f8,80x24,0,0{40x24,0,0,1,40x24,40,0,2}")) == nil)

        func checked(_ text: String) -> TmuxLayout? {
            let sum = text.utf8.reduce(UInt16(0)) { (($0 >> 1) | ($0 << 15)) &+ UInt16($1) }
            let prefix = String(("0000" + String(sum, radix: 16)).suffix(4))
            return TmuxLayout(block(prefix + "," + text))
        }
        for bad in ["", "80x0,0,0,1", "65536x1,0,0,1", "1x1,0,0,18446744073709551616", "3x4,0,0[1x2,0,0,3}",
                    "3x4,0,0[1x2,0,0,3,]", "3x4,0,0[]", "1x1,0,0,0junk"] {
            #expect(checked(bad) == nil)
        }
        let depth = 5_000
        let nested = String(repeating: "1x1,0,0[", count: depth) + "1x1,0,0,9" + String(repeating: "]", count: depth)
        #expect(checked(nested)?.nodes.count == depth + 1)
    }

    @Test func tmuxSerializedCapturesAndSessionReplacement() throws {
        let viewer = TmuxViewer()
        func receive(_ kind: DeviceControl.Event, _ text: String = "", id: UInt = 0) -> String? {
            viewer.receive(kind, id: id, bytes: block(text))
        }
        #expect(receive(.sessionChanged) == nil)
        #expect(receive(.blockError) == nil)
        #expect(receive(.sessionChanged, id: 4) == "display-message -p '#{version}'\n")
        #expect(receive(.blockEnd, "3.5a") == "list-windows -F '#{session_id} #{window_id} #{window_width} #{window_height} #{window_layout}'\n")
        #expect(receive(.blockEnd, "$4 @7 80 24 d962,80x24,0,0,42") == "capture-pane -p -e -q -S - -E -1 -t %42\n")
        #expect(receive(.blockEnd, "history") == "capture-pane -p -e -q -t %42\n")
        #expect(receive(.blockEnd, "main") == "capture-pane -p -e -q -a -S - -E -1 -t %42\n")
        #expect(receive(.blockEnd) == "capture-pane -p -e -q -a -t %42\n")
        #expect(receive(.blockEnd, "alt")?.hasPrefix("list-panes -F '#{pane_id};") == true)
        let state = "%42;15;2;1;bar;;0;0;4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;0;;;0;23;8,16,24,32,40,48,56,64,72,80"
        #expect(receive(.blockEnd, state) == nil)
        let pane = try #require(viewer.panes[42])
        #expect(pane.primary.history == Array("history".utf8))
        #expect(pane.primary.visible == Array("main".utf8))
        #expect(pane.alternate.visible == Array("alt".utf8))
        #expect(pane.primary.cursor?.x == 15)
        #expect(pane.alternate.cursor == nil)
        #expect(pane.state?.tabs.last == 72)
        #expect(receive(.output, "hello", id: 42) == nil)
        #expect(pane.output == Array("hello".utf8))
        #expect(receive(.windowAdd)?.hasPrefix("list-windows") == true)
        #expect(receive(.layoutChange, "f8f9,80x24,0,0{40x24,0,0,1,40x24,40,0,2}", id: 7) == nil)
        #expect(viewer.panes.count == 2 && viewer.panes[42] == nil)
        #expect(receive(.sessionChanged, id: 5)?.hasPrefix("list-windows") == true)
        #expect(viewer.sessionID == 5 && viewer.panes.isEmpty && viewer.windows.isEmpty)
        #expect(receive(.blockEnd, "$5 @1 80 24 ffff,80x24,0,0,42") == nil)
        #expect(receive(.windowAdd) == nil)
    }

    @Test func swiftUTF8BulkRunsPreservePartialReadsAndControlBoundaries() {
        for text in ["中文测试", "éñßα", "😁🍓🚀🫧", "a中β🍓", "한글テスト", "中中中中\u{d7ff}\u{e000}"] {
            let sample = String(repeating: text, count: 12)
            var bytes = Array(sample.utf8)
            let prefix = bytes.count
            let expected = sample.unicodeScalars.map(\.value)
            func decode(_ bytes: [UInt8]) -> (Int, [UInt32]) {
                var output = [UInt32](repeating: .max, count: bytes.count)
                var length = 0
                let consumed = decodeTerminalUTF8(bytes, bytes.count, &output, &length)
                return (consumed, Array(output.prefix(length)))
            }
            bytes += [0xf0, 0x9f]
            let partial = decode(bytes)
            #expect(partial.0 == prefix && partial.1 == expected)
            bytes += [27, 91, 109]
            let stopped = decode(bytes)
            #expect(stopped.0 == prefix + 2 && stopped.1 == expected + [0xfffd])
        }
    }

    @Test func base64PaddingWhitespaceAndTruncatedOutput() {
        func decode(_ input: String, _ policy: TerminalBase64.Policy, capacity: Int = 8) -> Int? {
            var target = [UInt8](repeating: 0, count: capacity)
            var carry: UInt32 = 0
            return Array(input.utf8).withUnsafeBufferPointer { source in
                target.withUnsafeMutableBufferPointer { TerminalBase64.decode(source, into: $0, policy: policy, carry: &carry) }
            }
        }
        #expect(decode(" YW Jj\n", .image) == 3)
        #expect(decode(" YW Jj\n", .selection) == nil)
        #expect(decode("YQ", .selection) == 1)
        #expect(decode("YQ", .clipboard) == nil)
        #expect(decode("YQ==", .clipboard) == 1)
        #expect(decode("YQ==YQ==", .chunk) == nil)
        #expect(decode("YWJj", .clipboard, capacity: 2) == nil)
    }
}
