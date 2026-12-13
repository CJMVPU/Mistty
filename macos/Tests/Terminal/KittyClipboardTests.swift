import Darwin
import Foundation
import GhosttyKit
import Testing
@testable import Ghostty

struct KittyClipboardTests {
    private let stream = KittyClipboardStream()
    private let grants = KittyClipboardPermissions()
    private let chunk = "type=wdata:mime=dGV4dC9wbGFpbg=="

    @discardableResult
    private func feed(_ header: String, _ payload: String = "", limit: Int = 1024,
                      writable: Bool = true) -> KittyClipboardStream.Event? {
        Array(header.utf8).withUnsafeBufferPointer { fields in
            Array(payload.utf8).withUnsafeBufferPointer { bytes in
                stream.consume(fields, payload: bytes, bell: true, writable: writable, limit: limit, grants: grants)
            }
        }
    }

    @Test func clipboardProtocolResolvesAliasesAtCommitAndKeepsBinaryBytes() {
        feed("type=write:id=1!")
        feed("type=walias:mime=dGV4dC9wbGFpbg==", Data("other text/html".utf8).base64EncodedString())
        feed(chunk, "AP")
        feed(chunk, "8=")
        feed(chunk, "AA==")
        guard case .request(let request)? = feed("type=wdata"), case .write(let items) = request.operation else {
            Issue.record("Missing committed upload")
            return
        }
        #expect(items.map(\.mime) == ["text/plain", "other", "text/html"])
        #expect(items.allSatisfy { $0.data == Data([0, 255, 0]) })
        #expect(request.id == "1")
        #expect(!stream.hasWrite)
        #expect(feed("type=wdata") == nil)
    }

    @Test func clipboardProtocolChecksBudgetAcrossPacketsAndRepresentations() {
        feed("type=write:id=x", limit: 2)
        feed(chunk, "YQ==")
        feed("type=wdata:mime=Yg==", "Yg==")
        guard case .reply(let bytes)? = feed(chunk, "Yw==") else { Issue.record("Expected EFBIG"); return }
        #expect(bytes == Data("\u{1b}]5522;type=write:status=EFBIG:id=x\u{7}".utf8))
        #expect(!stream.hasWrite)
        #expect(feed("type=wdata") == nil)
        feed("type=write", limit: 1)
        feed(chunk, "YQ==")
        guard case .request? = feed("type=wdata") else { Issue.record("Exact budget must fit"); return }
    }

    @Test func clipboardProtocolMalformedWritesNeverPartiallyCommit() {
        for (header, payload) in [(chunk, "!!=="), (chunk, "YQ==Yg=="), ("type=wdata:mime=/w==", "YQ=="),
                                  ("type=walias", "YQ=="), ("type=wdata", "")] {
            feed("type=write")
            feed(chunk, "Y")
            guard case .reply(let bytes)? = feed(header, payload) else { Issue.record("Invalid upload was accepted"); return }
            #expect(bytes == Data("\u{1b}]5522;type=write:status=EINVAL\u{7}".utf8))
            #expect(!stream.hasWrite)
        }
        feed("type=write")
        feed("type=wdata:malformed")
        #expect(stream.hasWrite)
        stream.reset()
        #expect(feed("type=wdata") == nil)
    }

    @Test func clipboardProtocolDeniedWriteAbandonsEarlierUpload() {
        feed("type=write")
        feed(chunk, "YQ==")
        guard case .reply(let reply)? = feed("type=write:id=b", writable: false) else { Issue.record("Missing denial"); return }
        #expect(reply == Data("\u{1b}]5522;type=write:status=EPERM:id=b\u{7}".utf8))
        #expect(!stream.hasWrite)
    }

    @Test func clipboardProtocolListingPreservesOneTimePermission() throws {
        let otp = try #require(grants.pastePassword())
        let header = "type=read:name=eA==:pw=" + otp.base64EncodedString()
        guard case .request(let listing)? = feed(header, "Lg==") else { Issue.record("No listing"); return }
        #expect(!listing.needsAccess && !listing.grant.granted)
        let data = Data("a b c d e .".utf8).base64EncodedString()
        guard case .request(let first)? = feed(header, data), case .read(let types, let list) = first.operation,
              case .request(let second)? = feed(header, data) else { Issue.record("Missing read"); return }
        #expect(list && types == ["a", "b", "c", "d"])
        #expect(first.grant.granted && !second.grant.granted)
    }

    @Test func clipboardProtocolSessionGrantsRespectDirectionNameAndReset() {
        let password = Data("token".utf8)
        let decision = grants.check(password, writing: true)
        #expect(grants.remember(password, writing: true, generation: decision.generation))
        #expect(grants.check(password, writing: true).granted)
        #expect(grants.check(password, writing: true).granted)
        #expect(!grants.check(password, writing: false).granted)
        feed("type=write:pw=" + password.base64EncodedString())
        guard case .request(let write)? = feed("type=wdata") else { Issue.record("Missing write"); return }
        #expect(!write.grant.granted && write.password.isEmpty)
        grants.reset()
        #expect(!grants.valid(decision))
        #expect(!grants.remember(password, writing: true, generation: decision.generation))
        #expect(!grants.check(password, writing: true).granted)
    }

    @Test func clipboardProtocolReadChunksHandleNonzeroDataIndices() {
        let bytes = Data(repeating: 255, count: 4100).dropFirst(3)
        let reply = KittyClipboard.readReply(id: "", bell: false, primary: false,
                                             contents: [.init(mime: "x", data: bytes)], listing: nil)
        let start = "\u{1b}]5522;type=read:status="
        let packet = start + "DATA:mime=eA==;"
        let stop = "\u{1b}\\"
        let expected = start + "OK" + stop + packet + bytes.prefix(4096).base64EncodedString() + stop +
            packet + "/w==" + stop + start + "DONE" + stop
        #expect(reply == Data(expected.utf8))
    }

    @Test func clipboardProtocolPasteFencesAndQueueOwnership() throws {
        for length in [1, 4096] {
            for framed in [false, true] {
                let text = String(repeating: "a", count: length)
                let bytes = Array((text + "\n\u{1b}").utf8)
                let expected = Array((framed ? "\u{1b}[200~" + text + "\n \u{1b}[201~" : text + "\r ").utf8)
                let value = bytes.withUnsafeBufferPointer { buffer in
                    let frame = TerminalPasteFrame(bytes: buffer, bracketed: framed)
                    return ghostty_io_command_s.write(count: frame.count, fill: frame.write)
                }
                let item = try #require(value)
                defer { item.discardPayload() }
                if item.kind == GHOSTTY_IO_WRITE_SMALL {
                    #expect(length == 1)
                    #expect(withUnsafeBytes(of: item.payload.small) { Array($0.prefix(Int(item.flags))) } == expected)
                } else {
                    #expect(length == 4096 && item.kind == GHOSTTY_IO_WRITE_ALLOC)
                    #expect(Array(UnsafeBufferPointer(start: item.payload.buffer.bytes, count: item.payload.buffer.count)) == expected)
                }
            }
        }
        let fence = Array("\u{1b}[201~".utf8)
        #expect(!terminalPasteIsSafe(fence, fence.count, true))
        #expect(ghostty_io_command_s.write(count: 0) { _ in Issue.record("Empty frame allocated") } == nil)
    }
}
