import Darwin

/// Build the 216 extended colors and the grayscale ramp from the active theme.
nonisolated enum TerminalThemePalette {
    // Indices 0–15 belong to the user. The next 216 entries interpolate a
    // 6×6×6 CIELAB cube. The final 24 divide its neutral diagonal into 25 steps.
    // Reference: https://gist.github.com/jake-stewart/0a8ea46159a7da2c808e5be2177e1783
    static func generate(_ colors: UnsafeMutablePointer<UInt32>, preserving mask: UnsafePointer<UInt64>,
                         background: UInt32, foreground: UInt32, harmonious: Bool) {
        if mask[0] | 0xffff == .max && mask[1] == .max && mask[2] == .max && mask[3] == .max { return }
        var first = lab(background)
        var last = lab(foreground)
        if !harmonious && last.x < first.x { swap(&first, &last) }
        let red = lab(colors[1]), green = lab(colors[2]), yellow = lab(colors[3])
        let blue = lab(colors[4]), magenta = lab(colors[5]), cyan = lab(colors[6])
        var index = 16
        for r in 0..<6 {
            let fraction = Float(r) / 5
            let lowRed = interpolate(first, red, fraction)
            let highRed = interpolate(green, yellow, fraction)
            let lowBlue = interpolate(blue, magenta, fraction)
            let highBlue = interpolate(cyan, last, fraction)
            for g in 0..<6 {
                let lower = interpolate(lowRed, highRed, Float(g) / 5)
                let upper = interpolate(lowBlue, highBlue, Float(g) / 5)
                for b in 0..<6 {
                    if mask[index >> 6] & (1 << (index & 63)) == 0 {
                        colors[index] = rgb(interpolate(lower, upper, Float(b) / 5))
                    }
                    index += 1
                }
            }
        }
        for step in 1...24 {
            if mask[index >> 6] & (1 << (index & 63)) == 0 {
                colors[index] = rgb(interpolate(first, last, Float(step) / 25))
            }
            index += 1
        }
    }

    private static func interpolate(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ fraction: Float) -> SIMD3<Float> {
        a + fraction * (b - a)
    }

    // D65 sRGB and CIELAB. Keep the Float operation order of existing themes,
    // including the separate integer and fractional parts of the sRGB exponent.
    private static let linear = (0..<256).map { byte -> Float in
        let c = Float(byte) / 255
        guard c > 0.04045 else { return c / 12.92 }
        let x = (c + 0.055) / 1.055
        return (x * x) * expf((Float(2.4) - 2) * logf(x))
    }

    static func lab(_ color: UInt32) -> SIMD3<Float> {
        let r = linear[Int(color & 255)], g = linear[Int((color >> 8) & 255)], b = linear[Int((color >> 16) & 255)]
        let x = transform((r * 0.4124564 + g * 0.3575761 + b * 0.1804375) / 0.95047)
        let y = transform(r * 0.2126729 + g * 0.7151522 + b * 0.0721750)
        let z = transform((r * 0.0193339 + g * 0.1191920 + b * 0.9503041) / 1.08883)
        return SIMD3(116 * y - 16, 500 * (x - y), 200 * (y - z))
    }

    private static func transform(_ v: Float) -> Float {
        v > 0.008856 ? Float(cbrt(Double(v))) : 7.787 * v + 16 / 116
    }

    private static func inverse(_ v: Float) -> Float {
        let cube = v * v * v
        return cube > 0.008856 ? cube : (v - 16 / 116) / 7.787
    }

    static func rgb(_ lab: SIMD3<Float>) -> UInt32 {
        let fy = (lab.x + 16) / 116
        let x = inverse(lab.y / 500 + fy) * 0.95047
        let y = inverse(fy)
        let z = inverse(fy - lab.z / 200) * 1.08883
        let red = channel(x * 3.2404542 - y * 1.5371385 - z * 0.4985314)
        let green = channel(-x * 0.9692660 + y * 1.8760108 + z * 0.0415560)
        let blue = channel(x * 0.0556434 - y * 0.2040259 + z * 1.0572252)
        return red | green << 8 | blue << 16
    }

    private static func channel(_ v: Float) -> UInt32 {
        let srgb = v > 0.0031308 ? 1.055 * expf((1 / 2.4) * logf(v)) - 0.055 : 12.92 * v
        return UInt32(min(1, max(0, srgb)) * 255 + 0.5)
    }
}
