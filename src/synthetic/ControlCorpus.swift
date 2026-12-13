import Foundation

extension CorpusRandom {
    private static let url = CharacterSet(charactersIn: String(decoding: keys, as: UTF8.self)).subtracting(.whitespaces)
    private static let printable = Array(UInt8(32)...126)
    private static let keys = printable.filter { $0 != 59 && $0 != 61 }
    private static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
    private static let names = Array("0123456789".utf8) + letters
    private static let payload = (UInt8.min...UInt8.max).filter { $0 != 7 && $0 != 27 }

    private mutating func token(_ max: Int, from alphabet: [UInt8] = payload) -> [UInt8] {
        let count = length(1...max)
        return bytes(count, from: alphabet)
    }

    private mutating func path() -> [UInt8] {
        var result = [UInt8]()
        for _ in 0..<length(2...5) { result += [47] + token(16, from: Self.names) }
        return result
    }

    mutating func osc(parser: Bool, rate: Double) -> [UInt8] {
        let body: [UInt8]
        if decimal() > rate {
            let prefix: [UInt8] = coin() ? [49, 51, 51, 59] : []
            body = prefix + token(1021 - prefix.count)
        } else {
            body = command()
        }
        if !parser { return [27, 93] + body + [7] }
        return withUnsafeBytes(of: UInt64(body.count).littleEndian) { Array($0) } + body
    }

    private mutating func command() -> [UInt8] {
        switch length(0...12) {
        case 0: return [48, 59] + token(1018)
        case 1:
            var output = Array("133;A".utf8)
            if coin() { output += Array(";aid=".utf8) + token(16, from: Self.keys) }
            if coin() { output += (coin() ? ";redraw=1" : ";redraw=0").utf8 }
            return output
        case 2: return Array("133;B".utf8)
        case 3:
            var output = Array("133;C".utf8)
            if coin() {
                let command = String(decoding: token(128, from: Self.printable), as: UTF8.self)
                output += ";cmdline_url=".utf8
                output += (command.addingPercentEncoding(withAllowedCharacters: Self.url) ?? "").utf8
            }
            return output
        case 4: return Array((coin() ? "133;D;\(next() & 255)" : "133;D").utf8)
        case 5:
            var output = Array("777;notify;".utf8) + token(32, from: Self.keys) + [59]
            output += token(1021 - output.count)
            return output
        case 6: return Array("22;".utf8) + token(32, from: Self.letters)
        case 7:
            var output = Array("52;".utf8)
            if coin() { output += token(1, from: Self.letters) }
            output.append(59)
            if coin() { output += token(1021 - output.count) }
            return output
        case 8: return Array("7;file://localhost".utf8) + path()
        case 9:
            var output = Array("8;".utf8)
            if coin() { output += Array("id=".utf8) + token(16, from: Self.names) }
            return output + Array(";https://localhost".utf8) + path()
        case 10: return Array("8;;".utf8)
        case 11:
            let kind = length(0...4)
            let value = kind == 0 || kind == 3 || coin() ? "" : ";\(length(0...100))"
            return Array("9;;\(kind)\(value)".utf8)
        default: return Array("9;_".utf8) + token(1018, from: Self.printable)
        }
    }
}
