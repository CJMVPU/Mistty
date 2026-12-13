import Testing
@testable import Mistty

struct SettingsDocumentReaderTests {
    private func decode(_ json: String) throws -> SettingsDocumentReader.Record {
        try Array(json.utf8).withUnsafeBufferPointer {
            try SettingsDocumentReader(json: SettingsJSON($0)).decode()
        }
    }

    @Test func rejectsIncompleteRecordsBeforeSelectingAGeneration() {
        for text in [
            #"{"schema":1,"current":{"layers":[],"values":{}}}"#,
            #"{"schema":1,"revision":"invalid","current":{"layers":[],"values":{}}}"#,
            #"{"schema":1,"revision":"01234567-89AB-CDEF-0123-456789ABCDEF","current":{"values":{}}}"#,
            #"{"schema":1,"revision":"01234567-89AB-CDEF-0123-456789ABCDEF","current":{"layers":[]}}"#
        ] {
            #expect(throws: SettingsDecodeError.self) { try decode(text) }
        }
    }

    @Test func bothGenerationsIgnoreOnlyTheRetiredCursorMode() throws {
        let json = """
        {"schema":1,"revision":"01234567-89AB-CDEF-0123-456789ABCDEF","current":{"layers":[],"values":{"cursor-effect-mode":"instant","cursor-effect":"false"}},
         "previous":{"layers":[],"values":{"cursor-effect-mode":"responsive","unknown":"value"}}}
        """
        let record = try decode(json)
        #expect(record.current.values == [Array("cursor-effect".utf8): Array("false".utf8)])
        #expect(record.previous?.values == [Array("unknown".utf8): Array("value".utf8)])
    }

    @Test func preservesBinaryValuesAndDistinctUnicodeKeys() throws {
        let json = #"{"schema":"+1","revision":"01234567-89AB-CDEF-0123-456789ABCDEF","current":{"layers":[],"values":{"é":[255,0],"e\u0301":"\uD83D\uDE00"}}}"#
        let values = try decode(json).current.values
        #expect(values.count == 2)
        #expect(values[Array("é".utf8)] == [255, 0])
        #expect(values[Array("e\u{301}".utf8)] == Array("😀".utf8))
        #expect(throws: SettingsDecodeError.duplicateField) {
            try decode(#"{"schema":1,"revision":"01234567-89AB-CDEF-0123-456789ABCDEF","current":{"layers":[],"values":{"e":"one","\u0065":"two"}}}"#)
        }
    }

    @Test func legacyByteNumbersUseTheOriginalPrecision() throws {
        let json = #"{"schema":1,"revision":"01234567-89AB-CDEF-0123-456789ABCDEF","current":{"layers":[],"values":{"n":["0x1.2p3","1.000000000000000000000000000000000001",1e-5000]}}}"#
        #expect(try decode(json).current.values[[110]] == [9, 1, 0])
        for text in ["1e-4000", "1.00000000000000000000000000000001"] {
            #expect(throws: SettingsDecodeError.invalidNumber) {
                try decode("{\"schema\":1,\"revision\":\"01234567-89AB-CDEF-0123-456789ABCDEF\",\"current\":{\"layers\":[],\"values\":{\"n\":[\(text)]}}}")
            }
        }
    }

    @Test func validatesSkippedValuesWithoutRecursingOnTheProcessStack() throws {
        let depth = 8192
        let valid = String(repeating: "[", count: depth) + "false" + String(repeating: "]", count: depth)
        _ = try decode("{\"schema\":1,\"revision\":\"01234567-89AB-CDEF-0123-456789ABCDEF\",\"current\":{\"layers\":[],\"values\":{}},\"unused\":" + valid + "}")
        #expect(throws: SettingsDecodeError.syntax) {
            try decode(#"{"schema":1,"revision":"01234567-89AB-CDEF-0123-456789ABCDEF","current":{"layers":[],"values":{}},"unused":"\uDC00"}"#)
        }
    }
}
