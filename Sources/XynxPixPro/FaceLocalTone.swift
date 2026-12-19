#if canImport(Metal)
import CoreGraphics
import Foundation

/// Only a small, color-preserving tonal adjustment. Neither value moves any pixel.
struct FaceLocalTone: Equatable {
    static let lightRange = -20...20
    static let shadowRange = -25...25
    static let zero = Self()
    var light = 0
    var shadow = 0
    var isValid: Bool { Self.lightRange.contains(light) && Self.shadowRange.contains(shadow) }
    var isZero: Bool { light == 0 && shadow == 0 }
}

/// A photo-local visual anchor. The checkpoint is separately bound to the original
/// file hash; these values additionally detect changes in detector layout or ordering.
private struct FaceToneAnchor: Codable, Equatable {
    let detector: String
    let x: Int
    let y: Int
    let width: Int
    let height: Int

    init?(rect: CGRect, detector: String) {
        guard !detector.isEmpty, detector != "none", detector.utf8.count <= 128,
              [rect.minX, rect.minY, rect.width, rect.height].allSatisfy({ $0.isFinite }),
              rect.minX >= 0, rect.minY >= 0, rect.width > 0, rect.height > 0,
              rect.maxX <= 1.000001, rect.maxY <= 1.000001 else { return nil }
        self.detector = detector
        x = Int((rect.minX * 1_000_000).rounded())
        y = Int((rect.minY * 1_000_000).rounded())
        width = Int((rect.width * 1_000_000).rounded())
        height = Int((rect.height * 1_000_000).rounded())
        guard isValid else { return nil }
    }

    var isValid: Bool {
        !detector.isEmpty && detector != "none" && detector.utf8.count <= 128 &&
        (0...1_000_000).contains(x) && (0...1_000_000).contains(y) &&
        (1...1_000_000).contains(width) && (1...1_000_000).contains(height) &&
        x + width <= 1_000_001 && y + height <= 1_000_001
    }
}

struct FaceToneEdits: Equatable, Codable {
    private struct Entry: Codable, Equatable {
        let slot: Int
        let anchor: FaceToneAnchor
        let light: Int
        let shadow: Int
        var tone: FaceLocalTone { FaceLocalTone(light: light, shadow: shadow) }
        var isValid: Bool {
            (0..<DetectConfig.maxFaces).contains(slot) && anchor.isValid && tone.isValid && !tone.isZero
        }
    }

    enum PlacementIssue: LocalizedError {
        case face, overlap

        var errorDescription: String? {
            switch self {
            case .face: return "이 얼굴의 원본 위치를 안전하게 확인할 수 없습니다."
            case .overlap: return "이 얼굴과 옆 얼굴의 감지 영역이 겹쳐 개별 톤을 적용하지 않습니다."
            }
        }
    }

    struct Patch {
        let slot: Int
        let area: CGRect
        let tone: FaceLocalTone
    }

    private var entries: [Entry] = []

    init() {}

    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }

    func tone(for slot: Int) -> FaceLocalTone {
        entries.first(where: { $0.slot == slot })?.tone ?? .zero
    }

    mutating func remove(_ slot: Int) { entries.removeAll { $0.slot == slot } }

    mutating func set(_ tone: FaceLocalTone, for slot: Int, in cache: FaceROICache) throws {
        guard (0..<DetectConfig.maxFaces).contains(slot), tone.isValid else { throw PlacementIssue.face }
        if tone.isZero { remove(slot); return }
        let (anchor, _) = try Self.placement(for: slot, in: cache, bounds: cache.faceBounds())
        remove(slot)
        entries.append(Entry(slot: slot, anchor: anchor, light: tone.light, shadow: tone.shadow))
        entries.sort { $0.slot < $1.slot }
    }

    static func area(for slot: Int, in cache: FaceROICache) throws -> CGRect {
        try placement(for: slot, in: cache, bounds: cache.faceBounds()).1
    }

    private static func placement(for slot: Int, in cache: FaceROICache, bounds: [CGRect]) throws -> (FaceToneAnchor, CGRect) {
        guard (0..<DetectConfig.maxFaces).contains(slot), bounds.indices.contains(slot),
              PeopleProtection.canProtect(slot, in: cache),
              let anchor = FaceToneAnchor(rect: bounds[slot], detector: cache.detectorName) else {
            throw PlacementIssue.face
        }
        let box = bounds[slot]
        // Soft ellipse stays inside the selected detection box. Reserve the
        // neighboring boxes in full instead of tinting pixels of ambiguous ownership.
        let area = box.insetBy(dx: box.width * 0.08, dy: box.height * 0.04)
        for other in bounds.indices where other != slot {
            guard FaceToneAnchor(rect: bounds[other], detector: cache.detectorName) != nil else {
                throw PlacementIssue.face
            }
            guard !area.intersects(bounds[other]) else { throw PlacementIssue.overlap }
        }
        return (anchor, area)
    }

    func resolved(in cache: FaceROICache) throws -> [Patch] {
        guard !entries.isEmpty else { return [] }
        let bounds = cache.faceBounds()
        return try entries.map { e in
            let (anchor, area) = try Self.placement(for: e.slot, in: cache, bounds: bounds)
            guard e.anchor == anchor else { throw PlacementIssue.face }
            return Patch(slot: e.slot, area: area, tone: e.tone)
        }
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        let invalid = DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                         debugDescription: "Invalid photo-local face tone"))
        if let count = c.count, count > DetectConfig.maxFaces { throw invalid }
        var seen: Set<Int> = []
        while !c.isAtEnd {
            guard entries.count < DetectConfig.maxFaces else { throw invalid }
            let e = try c.decode(Entry.self)
            guard e.isValid, seen.insert(e.slot).inserted else { throw invalid }
            entries.append(e)
        }
        entries.sort { $0.slot < $1.slot }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        for entry in entries { try c.encode(entry) }
    }

    /// The input/output share the upright original raster. Apply on the edited
    /// side only, and run before original protection, then crop/rotate once.
    /// `faceArea` limits the change to the face itself (skin, eyes, teeth and
    /// lips from the rasterised masks) so hair and background inside the oval
    /// keep their tone. Without masks the oval alone is used, as before.
    static func apply(_ patches: [Patch], into rgba: inout [UInt8], width: Int, height: Int, split: Float,
                      faceArea: MaskBitmaps? = nil) {
        guard !patches.isEmpty, width > 0, height > 0 else { return }
        let w = Double(width), h = Double(height)
        let splitX = Double(split)
        let area = faceArea.flatMap { bmp -> MaskBitmaps? in
            let n = bmp.size * bmp.size * 4
            return bmp.size > 0 && bmp.mask.count >= n && bmp.makeup.count >= n ? bmp : nil
        }
        func coverage(_ x: Int, _ y: Int) -> Double {
            guard let bmp = area else { return 1 }
            let s = bmp.size
            let mx = min(s - 1, x * s / width), my = min(s - 1, y * s / height)
            let i = 4 * (my * s + mx)
            let face = Int(bmp.mask[i]) + Int(bmp.mask[i + 1]) + Int(bmp.mask[i + 2]) + Int(bmp.makeup[i])
            return Double(min(255, face)) / 255
        }
        for p in patches {
            let oval = p.area
            let left = max(0, Int(floor(oval.minX * w)))
            let right = min(width, Int(ceil(oval.maxX * w)))
            let top = max(0, Int(floor(oval.minY * h)))
            let bottom = min(height, Int(ceil(oval.maxY * h)))
            guard left < right, top < bottom else { continue }
            let rx = oval.width / 2, ry = oval.height / 2
            let light = Double(p.tone.light) * 0.013
            let shadow = Double(p.tone.shadow) * 0.021
            for y in top..<bottom {
                let dy = ((Double(y) + 0.5) / h - oval.midY) / ry
                for x in left..<right {
                    let u = (Double(x) + 0.5) / w
                    guard u >= splitX else { continue }
                    let dx = (u - oval.midX) / rx
                    let d2 = dx * dx + dy * dy
                    guard d2 < 1 else { continue }
                    let ramp = min(1, (1 - sqrt(d2)) / 0.40)
                    let weight = ramp * ramp * (3 - 2 * ramp) * coverage(x, y)
                    guard weight > 0 else { continue }
                    let i = 4 * (y * width + x)
                    let alpha = Double(rgba[i + 3])
                    let peak = Double(max(rgba[i], max(rgba[i + 1], rgba[i + 2]))) / max(1, alpha)
                    guard alpha > 0, peak > 0, peak <= 1 else { continue }
                    let shoulder = 1 - peak
                    // Shared RGB scale preserves channel ratios. A shoulder
                    // keeps the underlying brightest and darkest pixels from clipping.
                    let delta = weight * (light + shadow * shoulder * shoulder) * peak * shoulder
                    let scale = max(0, min(1, peak + delta)) / peak
                    for c in 0..<3 {
                        rgba[i + c] = UInt8(min(alpha, (Double(rgba[i + c]) * scale).rounded()))
                    }
                }
            }
        }
    }
}
#endif
