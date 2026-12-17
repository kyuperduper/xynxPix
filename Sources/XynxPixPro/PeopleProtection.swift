// Photo-local visual controls, not recognition or a promise about undetected faces.
#if canImport(Metal)
import CoreGraphics
import Foundation

/// A user-marked rectangle in the upright source raster, before output crop or rotation.
struct ManualProtectionRegion: Identifiable, Codable, Equatable, Sendable {
    static let limit = 32
    static let minimumSide = 0.005

    let id: UUID
    private let x: Double, y: Double, width: Double, height: Double
    var unitRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    init?(id: UUID = UUID(), unitRect: CGRect) {
        let x = Double(unitRect.origin.x), y = Double(unitRect.origin.y)
        let width = Double(unitRect.size.width), height = Double(unitRect.size.height)
        guard [x, y, width, height].allSatisfy({ $0.isFinite }),
              x >= 0, y >= 0, width >= Self.minimumSide, height >= Self.minimumSide,
              x + width <= 1, y + height <= 1 else { return nil }
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    private enum CodingKeys: String, CodingKey { case id, x, y, width, height }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let id = try values.decode(UUID.self, forKey: .id)
        let rect = CGRect(x: try values.decode(Double.self, forKey: .x),
                          y: try values.decode(Double.self, forKey: .y),
                          width: try values.decode(Double.self, forKey: .width),
                          height: try values.decode(Double.self, forKey: .height))
        guard let safe = Self(id: id, unitRect: rect) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                     debugDescription: "Invalid manual source protection rectangle"))
        }
        self = safe
    }
}

enum PeopleProtection {
    struct Region {
        let inner: CGRect
        let outer: CGRect
    }

    static func canProtect(_ index: Int, in cache: FaceROICache) -> Bool {
        region(index, in: cache) != nil
    }

    static func region(_ index: Int, in cache: FaceROICache) -> Region? {
        guard cache.faces.indices.contains(index) else { return nil }
        let points = cache.faces[index].landmarks
        guard points.count >= DetectConfig.faceMinLandmarks else { return nil }
        var left = 1.0, top = 1.0, right = 0.0, bottom = 0.0
        for p in points {
            guard p.x.isFinite, p.y.isFinite else { return nil }
            left = min(left, max(0, min(1, p.x)))
            right = max(right, max(0, min(1, p.x)))
            top = min(top, max(0, min(1, p.y)))
            bottom = max(bottom, max(0, min(1, p.y)))
        }
        let width = right - left, height = bottom - top
        guard width > 0.001, height > 0.001 else { return nil }
        // Full source coverage on the mesh, with extra room for ears, forehead and chin.
        // The fade is outside that region, not through the face itself.
        let inner = CGRect(x: left - width * 0.16, y: top - height * 0.25,
                           width: width * 1.32, height: height * 1.43)
        let outer = inner.insetBy(dx: -width * 0.15, dy: -height * 0.15)
        return Region(inner: inner, outer: outer)
    }

    static func region(_ manual: ManualProtectionRegion) -> Region? {
        guard let valid = ManualProtectionRegion(id: manual.id, unitRect: manual.unitRect) else { return nil }
        let inner = valid.unitRect
        // Full source pixels inside the rectangle. Fade only outside, clipped
        // by the raster at the photo edge, exactly like a detected region.
        let outer = inner.insetBy(dx: -inner.width * 0.15, dy: -inner.height * 0.15)
        return Region(inner: inner, outer: outer)
    }

    /// Blend once using the maximum source weight for overlapping regions. Both buffers
    /// are the same top-left RGBA8 working-space raster. This is before output crop/rotation.
    static func restore(regions: [Region], from original: [UInt8], into output: inout [UInt8],
                        width: Int, height: Int) {
        guard !regions.isEmpty else { return }
        let w = Double(width), h = Double(height)
        func ramp(_ position: Double, start: Double, end endPoint: Double) -> Double {
            let t = max(0, min(1, (position - start) / (endPoint - start)))
            return t * t * (3 - 2 * t)
        }
        var weights = [Double](repeating: 0, count: width)
        let lowerRow = max(0, Int(floor((regions.map { $0.outer.minY }.min() ?? 0) * h)))
        let upperRow = min(height, Int(ceil((regions.map { $0.outer.maxY }.max() ?? 0) * h)))
        guard lowerRow < upperRow else { return }
        for y in lowerRow..<upperRow {
            let v = (Double(y) + 0.5) / h
            var start = width, end = 0
            for r in regions where v > r.outer.minY && v < r.outer.maxY {
                let left = max(0, Int(floor(r.outer.minX * w)))
                let right = min(width, Int(ceil(r.outer.maxX * w)))
                guard left < right else { continue }
                start = min(start, left)
                end = max(end, right)
                let vertical = min(ramp(v, start: r.outer.minY, end: r.inner.minY),
                                   ramp(v, start: r.outer.maxY, end: r.inner.maxY))
                for x in left..<right {
                    let u = (Double(x) + 0.5) / w
                    let side = min(ramp(u, start: r.outer.minX, end: r.inner.minX),
                                   ramp(u, start: r.outer.maxX, end: r.inner.maxX))
                    weights[x] = max(weights[x], vertical * side)
                }
            }
            guard start < end else { continue }
            for x in start..<end {
                let weight = weights[x]
                weights[x] = 0
                guard weight > 0 else { continue }
                let i = 4 * (y * width + x)
                for c in 0..<4 {
                    if weight >= 1 {
                        output[i+c] = original[i+c]
                    } else {
                        let value = Double(output[i+c]) * (1 - weight) + Double(original[i+c]) * weight
                        output[i+c] = UInt8(value.rounded())
                    }
                }
            }
        }
    }

    static func effectiveParams(_ requested: PipelineParams) -> PipelineParams {
        var p = requested
        if requested.identitySafe {
            // Tight allowlist so later makeup/body/warp filters cannot silently become
            // part of this profile. Whole-photo brightness/contrast may still change.
            let globalCaps: [String: Double] = ["exposure": 18, "contrast": 16,
                                                 "highlights": 22, "shadows": 22,
                                                 "whites": 12, "blacks": 12]
            p.globals = p.globals.reduce(into: [:]) { result, setting in
                if let cap = globalCaps[setting.key], setting.value.isFinite {
                    result[setting.key] = min(cap, max(-cap, setting.value))
                }
            }
            let portraitCaps: [String: Double] = ["skinSmooth": 18, "greaseRemove": 12, "redEyeRemove": 30]
            p.facesRetouch = p.facesRetouch.map { face in
                face.reduce(into: [:]) { result, setting in
                    if let cap = portraitCaps[setting.key], setting.value.isFinite {
                        result[setting.key] = min(cap, max(0, setting.value))
                    }
                }
            }
            p.facesWarp = []
            p.healSpots = []
            p.pyramidBlemish = 0
            p.bgImage = nil
        }
        if !requested.protectedFaceIndices.isEmpty || !requested.manualProtectionRegions.isEmpty {
            // Mesh displacement and whole-subject mattes cannot safely be attributed
            // to one person. Don't run them on this photo while protection is active.
            p.facesWarp = []
            p.bgImage = nil
            p.pyramidBlemish = 0
            for k in ["bgReplaceMode", "bgBlur", "bgDim", "bgClean", "studioLight", "glow",
                      "lensBlur", "hairGlossGlobal", "hairSmooth", "grayHairRemove",
                      "bodySkinSmooth", "clothesSmooth", "clothesLint", "clothesMoire", "handVeins"] {
                p.globals.removeValue(forKey: k)
            }
            for i in requested.protectedFaceIndices where p.facesRetouch.indices.contains(i) {
                p.facesRetouch[i] = [:]
            }
            // Unless attribution is known per pixel, keep per-face hair gloss off as well.
            for i in p.facesRetouch.indices {
                p.facesRetouch[i].removeValue(forKey: "hairGloss")
                p.facesRetouch[i].removeValue(forKey: "hairSeam")
            }
        }
        return p
    }
}
#endif
