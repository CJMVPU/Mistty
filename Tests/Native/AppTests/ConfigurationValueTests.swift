import Testing
@testable import Mistty

struct ConfigurationValueTests {
    @Test func scalarStorageKeepsWidthsAndResetsEachDefaultIndependently() {
        let schema = NativeOptions.shared
        let first = OptionGeneration(dark: true)
        let second = OptionGeneration(dark: false)
        for field in schema.fields where field.input.scalar_bytes != 0 {
            let bits = field.input.default_bits & field.input.scalarMask
            #expect(first[field] == bits)
            first[field] = ~bits
            #expect(first[field] == ~bits & field.input.scalarMask)
            #expect(second[field] == bits)
            let status = Array(field.key.utf8).withUnsafeBufferPointer {
                ConfigurationSchema.assign(key: $0, value: .init(start: nil, count: 0), isTheme: false, config: first)
            }
            #expect(status == .success)
            #expect(first[field] == bits)
        }
    }

    @Test func projectionsOwnLaunchAndDiagnosticBytesAfterParserRelease() {
        weak var released: OptionGeneration?
        func project() -> ConfigStorage {
            let value = ConfigurationStorage.openGeneration(dark: false)
            released = value
            func set(_ key: String, _ bytes: [UInt8]) {
                Array(key.utf8).withUnsafeBufferPointer { key in
                    bytes.withUnsafeBufferPointer {
                        ConfigurationStorage.assignOption(key: key, value: $0, line: 7, path: nil, into: value)
                    }
                }
            }
            set("command", Array("direct:echo ".utf8) + [255])
            set("initial-command", Array("shell:pwd".utf8))
            set("working-directory", [47, 255])
            set("title", Array("中文🙂".utf8))
            set("unknown-option", [255])
            return ConfigurationStorage.project(value)
        }
        let snapshot = project()
        #expect(released == nil)
        #expect(snapshot.session.command == .direct([Array("echo".utf8), [255]]))
        #expect(snapshot.session.initial_command == .shell(Array("pwd".utf8)))
        #expect(snapshot.session.directory == [47, 255])
        #expect(snapshot.display.title == "中文🙂")
        #expect(snapshot.metadata.diagnostics.first?.settings.rawMessage == "cli:7:unknown-option: unknown field")
    }

    @Test func remapsKeepBothSidesOfAllFourModifiersAndRespectOverrides() {
        var mappings = ConfigKeyRemaps()
        for option in ["shift=ctrl", "ctrl=alt", "alt=super", "super=shift", "right_alt=right_ctrl"] {
            let status = Array(option.utf8).withUnsafeBufferPointer { mappings.assign($0) }
            #expect(status == .success)
        }
        mappings.order()
        #expect(mappings.count == 8)
        #expect(mappedKeyModifiers(mappings, 4 | (4 << 6)) == 2 | (2 << 6))
        #expect(mappedKeyModifiers(mappings, 4) == 8)
        #expect(mappedKeyModifiers(mappings, 0) == 0)
    }
}
