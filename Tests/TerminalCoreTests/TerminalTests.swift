import Foundation

func check(_ condition: @autoclosure () -> Bool, _ detail: @autoclosure () -> String,
           file: StaticString = #fileID, line: UInt = #line) throws {
    if !condition() { throw ReplayError("\(file):\(line) \(detail())") }
}

@main enum TerminalTests {
    static func main() {
        do {
            let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            let suites: [(String, () throws -> Void)] = [
                ("launch", { try SessionLaunchRegression.run() }),
                ("pty", { try SessionWriterRegression.run() }),
                ("keyboard", { try KeyboardRegression.run(directory) }),
                ("accessibility", { try AccessibilityRegression.run(directory) }),
                ("links", { try LinkRegression.run(directory) }),
                ("search", { try SearchRegression.run() }),
                ("images", { try ImageRegression.run() }),
                ("grid", { try GridRegression.run(directory) }),
                ("editing", { try EditingRegression.run() }),
                ("export", { try ExportRegression.run(directory) }),
                ("effects", { try SessionEffectsRegression.run() }),
                ("clipboard", { try ClipboardRegression.run() }),
                ("selection", { try SelectionRegression.run() }),
                ("utf8", { try InputCodecRegression.utf8() }),
                ("base64", { try InputCodecRegression.base64() }),
                ("lz4", { try HistoryCodecRegression().run() }),
                ("osc", { try OSCRegression.run(directory) }),
                ("tmux", { try TmuxRegression.run() }),
            ]
            let selected = Set(CommandLine.arguments.dropFirst(2))
            let unknown = selected.subtracting(suites.map { $0.0 })
            guard unknown.isEmpty else { throw ReplayError("Unknown suite \(unknown.sorted())") }
            for (name, run) in suites where selected.isEmpty || selected.contains(name) {
                try run()
                print("PASS: \(name)")
            }
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
            exit(1)
        }
    }
}
