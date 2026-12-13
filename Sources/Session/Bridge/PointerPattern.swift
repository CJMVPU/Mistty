import Foundation
import PlatformSupport

/// Pointer hit testing and viewport highlighting compile the same grammar.
/// Each consumer owns its mutable match data and applies the same limits.
nonisolated final class PointerPattern {
    private static let urlPattern: StaticString = #"(?:https?://|mailto:|ftp://|file:|ssh:|git://|ssh://|tel:|magnet:|ipfs://|ipns://|gemini://|gopher://|news:)(?:(?:\[[:0-9a-fA-F]+(?:[:0-9a-fA-F]*)+\](?::[0-9]+)?)|[\p{L}\p{M}\p{N}\p{Pc}\-.~:/?#@!$&*+,;=%]+(?:[\(\[][\p{L}\p{M}\p{N}\p{Pc}]*[\)\]])?)+(?<![,.])|(?:\.\.\/|\.\/|(?<![\p{L}\p{M}\p{N}\p{Pc}])~\/|(?:[\p{L}\p{M}\p{N}\p{Pc}][\p{L}\p{M}\p{N}\p{Pc}\-.]*\/)*(?<![\p{L}\p{M}\p{N}\p{Pc}])\$[A-Za-z_][\p{L}\p{M}\p{N}\p{Pc}]*\/|\.[\p{L}\p{M}\p{N}\p{Pc}][\p{L}\p{M}\p{N}\p{Pc}\-.]*\/|(?<![\p{L}\p{M}\p{N}\p{Pc}~\/])\/(?!\/))(?:(?=[\p{L}\p{M}\p{N}\p{Pc}\-.~:\/?#@!$&*+;=%]*\.)[\p{L}\p{M}\p{N}\p{Pc}\-.~:\/?#@!$&*+;=%]+(?:(?<!:) (?![\p{L}\p{M}\p{N}\p{Pc}]+:\/\/)(?!\.{0,2}\/)(?!~\/)[\p{L}\p{M}\p{N}\p{Pc}\-.~:\/?#@!$&*+;=%]*[\/.])*(?<!:)|(?![\p{L}\p{M}\p{N}\p{Pc}\-.~:\/?#@!$&*+;=%]*\.)[\p{L}\p{M}\p{N}\p{Pc}\-.~:\/?#@!$&*+;=%]+(?:(?<!:) (?![\p{L}\p{M}\p{N}\p{Pc}]+:\/\/)(?!\.{0,2}\/)(?!~\/)[\p{L}\p{M}\p{N}\p{Pc}\-.~:\/?#@!$&*+;=%]+)*(?<!:))|(?=[\p{L}\p{M}\p{N}\p{Pc}\-.~:\/?#@!$&*+;=%]*\.)(?<![\p{L}\p{M}\p{N}\p{Pc}$])[\p{L}\p{M}\p{N}\p{Pc}][\p{L}\p{M}\p{N}\p{Pc}\-.]*\/[\p{L}\p{M}\p{N}\p{Pc}\-.~:\/?#@!$&*+;=%]+(?<!:)"#

    private let code, context, data: UnsafeMutableRawPointer

    init?(_ expression: StaticString = PointerPattern.urlPattern) {
        var error: Int32 = 0, offset = 0
        let utf: UInt32 = 0x80000, unicode = UInt32(0x20000), multiline = UInt32(0x400), noCapture = UInt32(0x2000)
        guard let code = pcre2_compile_8(expression.utf8Start, expression.utf8CodeUnitCount, utf | unicode | multiline | noCapture,
                                         &error, &offset, nil) else { return nil }
        guard let context = pcre2_match_context_create_8(nil) else { pcre2_code_free_8(code); return nil }
        guard let data = pcre2_match_data_create_from_pattern_8(code, nil) else {
            pcre2_match_context_free_8(context)
            pcre2_code_free_8(code)
            return nil
        }
        pcre2_set_match_limit_8(context, 100_000)
        pcre2_set_depth_limit_8(context, 1_000)
        pcre2_set_heap_limit_8(context, 8 * 1024)
        self.code = code
        self.context = context
        self.data = data
    }

    deinit {
        pcre2_match_data_free_8(data)
        pcre2_match_context_free_8(context)
        pcre2_code_free_8(code)
    }

    func scan(_ bytes: UnsafeBufferPointer<UInt8>, visit: (Range<Int>) -> Bool) -> Bool {
        var start = 0
        while start < bytes.count {
            let remaining = bytes.count - start
            let notEmpty: UInt32 = 4
            let rc = pcre2_match_8(code, bytes.baseAddress! + start, remaining, 0, notEmpty, data, context)
            if rc == -1 || rc == -47 || rc == -53 || rc == -63 { break }
            guard rc >= 0, let offsets = pcre2_get_ovector_pointer_8(data),
                  offsets[0] >= 0, offsets[0] < offsets[1], offsets[1] <= remaining else { return false }
            if !visit((start + offsets[0])..<(start + offsets[1])) { break }
            start += offsets[1]
        }
        return true
    }
}
