import Darwin
import Foundation

nonisolated struct ConfigurationInitialInputs {
    struct Row: Equatable {
        let spelling: [UInt8]
        let input: ConfigInput
    }
    private(set) var rows = [Row]()

    mutating func assign(_ input: UnsafeBufferPointer<UInt8>) -> OptionAssignment {
        if input.isEmpty { rows.removeAll(); return .success }
        let colon = input.firstIndex(of: 58) ?? input.count
        let tag = input[ConfigurationFields(bytes: input).trim(0..<colon)]
        let path = tag.elementsEqual("path".utf8)
        let literal = input[(path || tag.elementsEqual("raw".utf8) ? min(input.count, colon + 1) : 0)...]
        let spelling = Array(literal)
        var decoded = spelling
        if literal.contains(92) {
            do {
                decoded = try ConfigurationFields(bytes: .init(rebasing: literal)).literalBytes()
            } catch ConfigurationFields.Failure.invalid {
                return .utf8CannotEncodeSurrogateHalf
            } catch { return .invalidString }
        }
        rows.append(.init(spelling: spelling, input: .init(path: path, bytes: decoded)))
        return .success
    }
}

nonisolated struct ConfigBoundaries: Equatable {
    private static let defaults = "\0 \t'\"│`|:;,()[]{}<>$，。；：！？、（）【】「」『』《》〈〉“”‘’　".unicodeScalars.map(\.value)
    private(set) var values = defaults

    mutating func assign(_ input: UnsafeBufferPointer<UInt8>) -> OptionAssignment {
        if input.isEmpty { values = Self.defaults; return .success }
        var reader = ConfigurationFields(bytes: input)
        var result: [UInt32] = [0]
        do {
            while reader.index < input.count {
                let begin = reader.index
                while reader.index < input.count && input[reader.index] != 92 { reader.index += 1 }
                if begin != reader.index {
                    guard let text = String(validating: input[begin..<reader.index], as: UTF8.self) else { return .invalidValue }
                    result.append(contentsOf: text.unicodeScalars.map(\.value))
                }
                if reader.index == input.count { break }
                reader.index += 1
                result.append(try reader.escape(limit: input.count).0)
            }
        } catch { return .invalidValue }
        values = result
        return .success
    }

    func formatted(limit: Int = 4096) -> [UInt8] {
        var result: [UInt8] = []
        for point in values.dropFirst() {
            guard let scalar = Unicode.Scalar(point) else { continue }
            let bytes = String(scalar).utf8
            if bytes.count > limit - result.count { break }
            result.append(contentsOf: bytes)
        }
        return result
    }
}
