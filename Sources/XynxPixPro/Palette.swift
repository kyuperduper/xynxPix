// Makeup colour palettes, ported from web/js/core/palette.js. Index order is
// the stored lipColor / blushTone parameter. Pure (no Metal), so it compiles
// everywhere; the renderer reads metalPalette() as the Pal buffer.

import Foundation

enum Palette {
    static let lipNames = ["로즈", "코랄", "레드", "베리", "누드", "플럼"]
    static let lipHex = ["c2566b", "e0705a", "bf2a3c", "8e2b52", "c98f7e", "6f2f52"]
    static let blushNames = ["피치", "로즈", "핑크", "애프리콧"]
    static let blushHex = ["e8a07f", "d97f92", "e79bb3", "e6b183"]
    static let studioDirections = ["정면", "좌측", "우측"]

    /// Parse "rrggbb" into normalized rgb.
    static func rgb(_ hex: String) -> SIMD3<Double> {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        func byte(_ i: Int) -> Double {
            let s = h.index(h.startIndex, offsetBy: i)
            let e = h.index(s, offsetBy: 2)
            return Double(UInt8(h[s..<e], radix: 16) ?? 0) / 255
        }
        return SIMD3(byte(0), byte(2), byte(4))
    }

    static func lipColor(_ index: Int) -> SIMD3<Double> { rgb(lipHex[max(0, min(lipHex.count - 1, index))]) }
    static func blushTone(_ index: Int) -> SIMD3<Double> { rgb(blushHex[max(0, min(blushHex.count - 1, index))]) }

    /// 40 floats for the MSL `Pal` buffer: lip[6] then blush[4], each rgba
    /// (rgb in xyz, w unused), matching float4 lip[6] / float4 blush[4].
    static func metalPalette() -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(40)
        for hex in lipHex {
            let c = rgb(hex); out += [Float(c.x), Float(c.y), Float(c.z), 0]
        }
        for hex in blushHex {
            let c = rgb(hex); out += [Float(c.x), Float(c.y), Float(c.z), 0]
        }
        return out
    }
}
