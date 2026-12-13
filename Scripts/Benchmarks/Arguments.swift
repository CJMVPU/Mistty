import Foundation

struct ReplayError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct Arguments {
    let action: String
    private var options: [String: String] = [:]

    init(_ arguments: [String]) throws {
        guard let action = arguments.first, action.hasPrefix("+") else {
            throw ReplayError("Expected a +command followed by its options")
        }
        self.action = String(action.dropFirst())
        var rest = arguments.dropFirst()
        while let argument = rest.popFirst() {
            let parts = argument.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard argument.hasPrefix("--"), let key = parts.first, !key.isEmpty, options[String(key)] == nil else {
                throw ReplayError("Unexpected or repeated option \(argument)")
            }
            if parts.count == 2 { options[String(key)] = String(parts[1]) }
            else if ["ascii-printable-only", "pin-map", "unwrap", "report", "cold"].contains(key),
                    rest.first?.hasPrefix("--") ?? true { options[String(key)] = "true" }
            else if let value = rest.popFirst() { options[String(key)] = value }
            else { throw ReplayError("Missing value for \(key)") }
        }
    }

    func validate(_ allowed: [String], data: Bool = true) throws {
        if let invalid = options.keys.first(where: { !allowed.contains($0) && (!data || $0 != "data") }) {
            throw ReplayError("Unsupported --\(invalid) for +\(action)")
        }
    }

    func value(_ key: String, _ fallback: String, allowed: [String]) throws -> String {
        let result = options[key] ?? fallback
        guard allowed.contains(result) else { throw ReplayError("Invalid --\(key)=\(result)") }
        return result
    }

    func flag(_ key: String) throws -> Bool {
        try value(key, "false", allowed: ["true", "false"]) == "true"
    }

    func number<T: FixedWidthInteger>(_ key: String, _ fallback: T, minimum: T = 1) throws -> T {
        guard let text = options[key] else { return fallback }
        guard let value = T(text), value >= minimum else { throw ReplayError("Invalid --\(key)=\(text)") }
        return value
    }

    func decimal(_ key: String, _ fallback: Double, maximum: Double = .greatestFiniteMagnitude) throws -> Double {
        guard let text = options[key] else { return fallback }
        guard let value = Double(text), (0...maximum).contains(value) else { throw ReplayError("Invalid --\(key)=\(text)") }
        return value
    }

    func data(limit: Int? = nil) throws -> Data {
        guard let path = options["data"] else { return Data() }
        if let limit {
            let input = try path == "-" ? FileHandle.standardInput : FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { if path != "-" { try? input.close() } }
            var bytes = Data()
            // Read one byte beyond the budget to distinguish exact size from overflow,
            // even for pipes where stat cannot supply the length.
            while let chunk = try input.read(upToCount: min(65536, limit - bytes.count + 1)), !chunk.isEmpty {
                guard chunk.count <= limit - bytes.count else { throw ReplayError("Input exceeds \(limit) bytes") }
                bytes.append(chunk)
            }
            return bytes
        }
        if path == "-" { return try FileHandle.standardInput.readToEnd() ?? Data() }
        return try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
    }
}
