import Testing
@testable import Ghostty

struct SettingsDocumentReaderTests {
    private func decode(_ json: String) throws -> SettingsArchive {
        try Array(json.utf8).withUnsafeBufferPointer {
            try SettingsDocumentReader(json: SettingsJSON($0), record: true).decode()
        }
    }

    @Test func preservesBinaryValuesAndDistinctUnicodeKeys() throws {
        let json = #"{"schema":"+1","current":{"values":{"é":[255,0],"e\u0301":"\uD83D\uDE00"}}}"#
        let values = try decode(json).record.current.input.values
        #expect(values.count == 2)
        #expect(values[Array("é".utf8)] == [255, 0])
        #expect(values[Array("e\u{301}".utf8)] == Array("😀".utf8))
        #expect(throws: SettingsDecodeError.duplicateField) {
            try decode(#"{"schema":1,"current":{"values":{"e":"one","\u0065":"two"}}}"#)
        }
    }

    @Test func legacyByteNumbersUseTheOriginalPrecision() throws {
        let json = #"{"schema":1,"current":{"values":{"n":["0x1.2p3","1.000000000000000000000000000000000001",1e-5000]}}}"#
        #expect(try decode(json).record.current.input.values[[110]] == [9, 1, 0])
        for text in ["1e-4000", "1.00000000000000000000000000000001"] {
            #expect(throws: SettingsDecodeError.invalidNumber) {
                try decode("{\"schema\":1,\"current\":{\"values\":{\"n\":[\(text)]}}}")
            }
        }
    }

    @Test func validatesSkippedValuesWithoutRecursingOnTheProcessStack() throws {
        let depth = 8192
        let valid = String(repeating: "[", count: depth) + "false" + String(repeating: "]", count: depth)
        _ = try decode("{\"schema\":1,\"current\":{},\"unused\":" + valid + "}")
        #expect(throws: SettingsDecodeError.syntax) {
            try decode(#"{"schema":1,"current":{},"unused":"\uDC00"}"#)
        }
    }
}
