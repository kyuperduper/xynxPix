// Auto face-part mask geometry, ported 1:1 from web/js/core/mask_shapes.js.
// Pure geometry in normalized image coordinates (x, y in [0, 1], y down); the
// rasterizer (MaskRasterizer.swift) turns these into the composite mask
// textures. Reuses the landmark helpers (LM indices, avg, dist, at) from Warp.
//
// License boundary: formula/parameter reimplementation only.

import Foundation

/// An axis-aligned ellipse region in normalized coordinates.
struct MaskEllipse { var x: Double, y: Double, rx: Double, ry: Double }

/// Anchor metrics for one face, used by the wrinkle / neck builders.
struct MaskMetrics { var cx: Double, w: Double, h: Double, eyeW: Double, mouthY: Double, chinY: Double }

struct WrinkleShapes {
    var nasolabial: [[LMPoint]] = []
    var eyeWrinkles: [MaskEllipse] = []
    var neckWrinkles: [MaskEllipse] = []
    var chinShadow: [MaskEllipse] = []
}

struct MakeupShapes {
    var lips: [LMPoint] = []
    var lipsInner: [LMPoint] = []
    var blush: [MaskEllipse] = []
    var eyelid: [[LMPoint]] = []
    var lash: [[LMPoint]] = []
}

struct DetailShapes {
    var strayRing: [LMPoint] = []
    var glasses: [MaskEllipse] = []
    var glassesBridge: [LMPoint] = []
}

/// All mask shapes for one face.
struct FaceShapes {
    var skin: [LMPoint] = []
    var neck: [LMPoint] = []
    var nasolabial: [[LMPoint]] = []
    var eyeWrinkles: [MaskEllipse] = []
    var neckWrinkles: [MaskEllipse] = []
    var chinShadow: [MaskEllipse] = []
    var holes: [[LMPoint]] = []
    var eyes: [[LMPoint]] = []
    var teeth: [LMPoint] = []
    var underEye: [MaskEllipse] = []
    var lips: [LMPoint] = []
    var blush: [MaskEllipse] = []
    var eyelid: [[LMPoint]] = []
    var lash: [[LMPoint]] = []
    var strayRing: [LMPoint] = []
    var glasses: [MaskEllipse] = []
    var glassesBridge: [LMPoint] = []
    var iris: [MaskEllipse] = []
    var hairSeam: [LMPoint] = []
    var tZone: [[LMPoint]] = []
    var stereoHighlight: [[LMPoint]] = []
    var stereoShadow: [[LMPoint]] = []
    var foreheadWrinkles: [MaskEllipse] = []
    var eyeBags: [MaskEllipse] = []
    var eyebrows: [[LMPoint]] = []
    var eyeLC: LMPoint = LMPoint(0.4, 0.4)
    var eyeRC: LMPoint = LMPoint(0.6, 0.4)
    var eyeW: Double = 0.05
}

enum MaskShapes {
    // MediaPipe Face Mesh upper-lid contours (outer corner → inner corner).
    static let LEFT_LID = [33, 246, 161, 160, 159, 158, 157, 173, 133]
    static let RIGHT_LID = [263, 466, 388, 387, 386, 385, 384, 398, 362]

    @inline(__always) static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        min(hi, max(lo, v))
    }

    /// Landmarks for a subset, missing ones skipped (mirrors JS `points`).
    static func pts(_ lm: [LMPoint], _ idx: [Int]) -> [LMPoint] {
        idx.compactMap { Warp.at(lm, $0) }
    }

    // MARK: - Polygon math

    /// Convex hull (Andrew monotone chain).
    static func convexHull(_ points: [LMPoint]) -> [LMPoint] {
        let sorted = points.filter { $0.x.isFinite && $0.y.isFinite }
            .sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        if sorted.count < 3 { return sorted }
        func cross(_ o: LMPoint, _ a: LMPoint, _ b: LMPoint) -> Double {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [LMPoint] = []
        for p in sorted {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
            lower.append(p)
        }
        var upper: [LMPoint] = []
        for p in sorted.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
            upper.append(p)
        }
        lower.removeLast()
        upper.removeLast()
        return lower + upper
    }

    static func polygonCentroid(_ poly: [LMPoint]) -> LMPoint {
        var x = 0.0, y = 0.0
        for p in poly { x += p.x; y += p.y }
        let n = Double(max(1, poly.count))
        return LMPoint(x / n, y / n)
    }

    /// Scale a polygon around its centroid.
    static func expandPolygon(_ poly: [LMPoint], _ factor: Double = 1) -> [LMPoint] {
        let c = polygonCentroid(poly)
        return poly.map { LMPoint(c.x + ($0.x - c.x) * factor, c.y + ($0.y - c.y) * factor) }
    }

    /// Signed area (positive = counter-clockwise in screen coordinates).
    static func signedArea(_ poly: [LMPoint]) -> Double {
        var a = 0.0
        for i in 0..<poly.count {
            let p = poly[i], q = poly[(i + 1) % poly.count]
            a += p.x * q.y - q.x * p.y
        }
        return a / 2
    }

    /// Outer ring + inner ring wound the other way, so a nonzero-winding fill
    /// leaves the centre empty.
    static func ringPolygon(_ outer: [LMPoint], _ inner: [LMPoint]) -> [LMPoint] {
        if outer.count < 3 { return [] }
        if inner.count < 3 { return outer }
        let same = signedArea(outer) * signedArea(inner) > 0
        return outer + (same ? Array(inner.reversed()) : inner)
    }

    static func mixPoint(_ a: LMPoint, _ b: LMPoint, _ t: Double) -> LMPoint {
        LMPoint(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
    }

    /// Even-spaced points along a quadratic bezier.
    static func quadraticPoints(_ a: LMPoint, _ control: LMPoint, _ b: LMPoint, _ steps: Int = 6) -> [LMPoint] {
        var out: [LMPoint] = []
        let n = max(2, steps)
        for i in 0...n {
            let t = Double(i) / Double(n)
            let u = 1 - t
            out.append(LMPoint(
                u * u * a.x + 2 * u * t * control.x + t * t * b.x,
                u * u * a.y + 2 * u * t * control.y + t * t * b.y))
        }
        return out
    }

    /// Closed band polygon around a polyline, per-point half width.
    static func polylineBand(_ points: [LMPoint], widths: [Double]) -> [LMPoint] {
        if points.isEmpty { return [] }
        func widthAt(_ i: Int) -> Double {
            let w = i < widths.count ? widths[i] : (widths.last ?? 0)
            return w == 0 ? 0.001 : w
        }
        var left: [LMPoint] = [], right: [LMPoint] = []
        for i in 0..<points.count {
            let prev = points[max(0, i - 1)]
            let next = points[min(points.count - 1, i + 1)]
            var tx = next.x - prev.x, ty = next.y - prev.y
            let len = (tx * tx + ty * ty).squareRoot()
            let l = len == 0 ? 1 : len
            tx /= l; ty /= l
            let nx = -ty, ny = tx
            let w = widthAt(i)
            left.append(LMPoint(points[i].x + nx * w, points[i].y + ny * w))
            right.append(LMPoint(points[i].x - nx * w, points[i].y - ny * w))
        }
        return left + right.reversed()
    }

    static func polylineBand(_ points: [LMPoint], width: Double) -> [LMPoint] {
        polylineBand(points, widths: [width == 0 ? 0.001 : width])
    }

    static func ellipseRegion(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> MaskEllipse {
        MaskEllipse(x: x, y: y, rx: max(0.002, rx), ry: max(0.002, ry))
    }

    // MARK: - Region builders

    /// Lower face contour extruded toward the neck.
    static func neckPolygon(_ lm: [LMPoint], _ m: MaskMetrics) -> [LMPoint] {
        let oval = pts(lm, Warp.LM.FACE_OVAL).filter { $0.y > m.mouthY - m.h * 0.04 }
        if oval.count < 2 { return [] }
        let contour = oval.sorted { $0.x < $1.x }
        let bottomY = min(0.995, m.chinY + m.h * 0.34)
        let bottom = contour.map { LMPoint(m.cx + ($0.x - m.cx) * 1.22, bottomY) }.reversed()
        return contour + bottom
    }

    static func buildWrinkleShapes(_ lm: [LMPoint], _ m: MaskMetrics) -> WrinkleShapes {
        var out = WrinkleShapes()
        let faceW = max(0.02, m.w)
        let faceH = max(0.02, m.h)
        let eyeW = max(0.01, m.eyeW)

        // nasolabial folds: alar wing → mouth corner, bowed outward
        for (alarIdx, mouthIdx) in [(129, 61), (358, 291)] {
            guard let alar = Warp.at(lm, alarIdx), let mouth = Warp.at(lm, mouthIdx) else { continue }
            let s = alar.x - m.cx
            let outward = s > 0 ? 1.0 : (s < 0 ? -1.0 : (alarIdx == 129 ? -1.0 : 1.0))
            let mid = mixPoint(alar, mouth, 0.5)
            let control = LMPoint(mid.x + outward * faceW * 0.075, mid.y + faceH * 0.012)
            let path = quadraticPoints(alar, control, mouth, 6)
            let widths = path.enumerated().map { (i, _) -> Double in
                let t = Double(i) / Double(path.count - 1)
                return faceW * 0.021 * (0.5 + 0.75 * sin(Double.pi * t))
            }
            out.nasolabial.append(polylineBand(path, widths: widths))
        }

        // crow's feet + under-eye fine lines + glabella
        if let eyeLC = Warp.at(lm, 33) {
            out.eyeWrinkles.append(ellipseRegion(eyeLC.x - eyeW * 1.05, eyeLC.y + eyeW * 0.10, eyeW * 0.85, eyeW * 0.80))
        }
        if let eyeRC = Warp.at(lm, 263) {
            out.eyeWrinkles.append(ellipseRegion(eyeRC.x + eyeW * 1.05, eyeRC.y + eyeW * 0.10, eyeW * 0.85, eyeW * 0.80))
        }
        for idx in [144, 373] {
            if let p = Warp.at(lm, idx) {
                out.eyeWrinkles.append(ellipseRegion(p.x, p.y + faceH * 0.022, eyeW * 0.46, faceH * 0.016))
            }
        }
        if let glabella = Warp.at(lm, 168) ?? Warp.at(lm, 6) {
            out.eyeWrinkles.append(ellipseRegion(glabella.x, glabella.y + faceH * 0.012, faceW * 0.055, faceH * 0.055))
        }

        // horizontal neck creases
        for k in 0..<3 {
            out.neckWrinkles.append(ellipseRegion(
                m.cx, m.chinY + faceH * (0.095 + Double(k) * 0.070),
                faceW * (0.34 + Double(k) * 0.07), faceH * 0.032))
        }

        out.chinShadow = [ellipseRegion(m.cx, m.chinY + faceH * 0.035, faceW * 0.30, faceH * 0.050)]
        return out
    }

    static func buildMakeupShapes(_ lm: [LMPoint], eyeLC: LMPoint, eyeRC: LMPoint,
                                  eyeW: Double, faceW: Double, lips: [LMPoint]) -> MakeupShapes {
        var out = MakeupShapes()
        let w = max(0.01, eyeW)
        let left = eyeLC, right = eyeRC
        let width = max(0.02, faceW)
        let outer = lips

        out.lips = outer.count >= 3 ? expandPolygon(outer, 1.03) : []
        out.lipsInner = pts(lm, Warp.LM.LIPS_INNER)

        let cx: Double
        if let p234 = Warp.at(lm, 234), let p454 = Warp.at(lm, 454) {
            cx = (p234.x + p454.x) / 2
        } else {
            cx = (left.x + right.x) / 2
        }
        let eyeY = (left.y + right.y) / 2
        out.blush = [
            ellipseRegion(cx - width * 0.27, eyeY + w * 1.15, w * 0.85, w * 0.62),
            ellipseRegion(cx + width * 0.27, eyeY + w * 1.15, w * 0.85, w * 0.62),
        ]

        for indices in [LEFT_LID, RIGHT_LID] {
            let lid = pts(lm, indices)
            if lid.count < 3 { continue }
            let band = lid.map { LMPoint($0.x, $0.y - w * 0.52) }
            let widths = band.enumerated().map { (i, _) -> Double in
                w * (0.30 + 0.15 * sin((Double.pi * Double(i)) / Double(max(1, band.count - 1))))
            }
            out.eyelid.append(polylineBand(band, widths: widths))
            let line = lid.map { LMPoint($0.x, $0.y - w * 0.02) }
            out.lash.append(polylineBand(line, width: w * 0.055))
        }
        return out
    }

    static func buildDetailShapes(_ lm: [LMPoint], oval: [LMPoint], eyeLC: LMPoint,
                                  eyeRC: LMPoint, eyeW: Double) -> DetailShapes {
        var out = DetailShapes()
        let face = oval.isEmpty ? pts(lm, Warp.LM.FACE_OVAL) : oval
        let w = max(0.01, eyeW)
        let left = eyeLC, right = eyeRC

        out.strayRing = face.count >= 3
            ? ringPolygon(expandPolygon(face, 1.36), expandPolygon(face, 1.035)) : []
        out.glasses = [
            ellipseRegion(left.x, left.y - w * 0.08, w * 1.75, w * 1.45),
            ellipseRegion(right.x, right.y - w * 0.08, w * 1.75, w * 1.45),
        ]
        if let p133 = Warp.at(lm, 133), let p362 = Warp.at(lm, 362) {
            out.glassesBridge = polylineBand([p133, mixPoint(p133, p362, 0.5), p362], width: w * 0.20)
        }
        return out
    }

    /// Build the mask shapes for one face (lm: 468/478 normalized landmarks).
    static func buildMaskShapes(_ lm: [LMPoint]) -> FaceShapes {
        var out = FaceShapes()
        let oval = pts(lm, Warp.LM.FACE_OVAL)
        let eyeL = pts(lm, Warp.LM.LEFT_EYE)
        let eyeR = pts(lm, Warp.LM.RIGHT_EYE)
        let browL = pts(lm, Warp.LM.LEFT_BROW)
        let browR = pts(lm, Warp.LM.RIGHT_BROW)
        let lips = pts(lm, Warp.LM.LIPS_OUTER)
        let lipsInner = pts(lm, Warp.LM.LIPS_INNER)

        let p234 = Warp.at(lm, 234) ?? LMPoint(0.35, 0.5)
        let p454 = Warp.at(lm, 454) ?? LMPoint(0.65, 0.5)
        let faceW = max(0.02, Warp.dist(p234, p454))

        let eyeLC = Warp.avg(lm, Warp.LM.LEFT_EYE)
        let eyeRC = Warp.avg(lm, Warp.LM.RIGHT_EYE)
        let eyeW = max(0.01, Warp.dist(Warp.at(lm, 33) ?? eyeLC, Warp.at(lm, 133) ?? eyeLC))

        // mouth openness gates the teeth mask
        let innerH = Warp.dist(Warp.at(lm, 13) ?? LMPoint(0, 0), Warp.at(lm, 14) ?? LMPoint(0, 0))
        let innerW = max(0.01, Warp.dist(Warp.at(lm, 78) ?? LMPoint(0, 0), Warp.at(lm, 308) ?? LMPoint(0, 0)))
        let mouthOpen = innerH / innerW > 0.14

        let cxMid = (p234.x + p454.x) / 2
        let mouthY = Warp.avg(lm, Warp.LM.MOUTH_CORNERS).y
        let chinY = (Warp.at(lm, Warp.LM.CHIN) ?? LMPoint(0.5, 0.75)).y
        let faceH = max(0.05, Warp.dist(Warp.at(lm, 10) ?? LMPoint(0.5, 0.25), Warp.at(lm, Warp.LM.CHIN) ?? LMPoint(0.5, 0.75)))
        let metrics = MaskMetrics(cx: cxMid, w: faceW, h: faceH, eyeW: eyeW, mouthY: mouthY, chinY: chinY)

        out.neck = neckPolygon(lm, metrics)
        let wrinkle = buildWrinkleShapes(lm, metrics)
        out.skin = expandPolygon(oval, 1.04)
        out.nasolabial = wrinkle.nasolabial
        out.eyeWrinkles = wrinkle.eyeWrinkles
        out.neckWrinkles = wrinkle.neckWrinkles
        out.chinShadow = wrinkle.chinShadow
        out.holes = [
            expandPolygon(eyeL, 1.35),
            expandPolygon(eyeR, 1.35),
            expandPolygon(convexHull(browL), 1.55),
            expandPolygon(convexHull(browR), 1.55),
            expandPolygon(lips, 1.08),
        ].filter { $0.count >= 3 }
        out.eyes = [expandPolygon(eyeL, 1.12), expandPolygon(eyeR, 1.12)].filter { $0.count >= 3 }
        out.teeth = mouthOpen ? expandPolygon(lipsInner, 0.92) : []
        out.underEye = [
            MaskEllipse(x: eyeLC.x, y: eyeLC.y + eyeW * 0.62, rx: eyeW * 0.46, ry: eyeW * 0.26),
            MaskEllipse(x: eyeRC.x, y: eyeRC.y + eyeW * 0.62, rx: eyeW * 0.46, ry: eyeW * 0.26),
        ]

        let makeup = buildMakeupShapes(lm, eyeLC: eyeLC, eyeRC: eyeRC, eyeW: eyeW, faceW: faceW, lips: lips)
        let detail = buildDetailShapes(lm, oval: oval, eyeLC: eyeLC, eyeRC: eyeRC, eyeW: eyeW)
        out.lips = makeup.lips
        out.blush = makeup.blush
        out.eyelid = makeup.eyelid
        out.lash = makeup.lash
        out.strayRing = detail.strayRing
        out.glasses = detail.glasses
        out.glassesBridge = detail.glassesBridge
        out.eyeLC = eyeLC
        out.eyeRC = eyeRC
        out.eyeW = eyeW

        // --- Iris ellipses (refined 468..477 when present, fallback to eye centers) ---
        func irisEllipse(_ indices: [Int], fallbackCenter: LMPoint) -> MaskEllipse {
            if let c = Warp.at(lm, indices[0]) {
                var rSum = 0.0, cnt = 0.0
                for idx in indices.dropFirst() {
                    if let p = Warp.at(lm, idx) { rSum += Warp.dist(c, p); cnt += 1 }
                }
                let rad = cnt > 0 ? max(eyeW * 0.16, rSum / cnt) : eyeW * 0.26
                return ellipseRegion(c.x, c.y, rad, rad)
            }
            return ellipseRegion(fallbackCenter.x, fallbackCenter.y, eyeW * 0.25, eyeW * 0.25)
        }
        out.iris = [
            irisEllipse(Warp.LM.LEFT_IRIS, fallbackCenter: eyeLC),
            irisEllipse(Warp.LM.RIGHT_IRIS, fallbackCenter: eyeRC),
        ]

        // --- Crown hair parting strip (above forehead landmark 10) ---
        if let top = Warp.at(lm, 10) {
            let p0 = LMPoint(top.x, max(0.005, top.y - faceH * 0.03))
            let p1 = LMPoint(top.x, max(0.005, top.y - faceH * 0.26))
            out.hairSeam = polylineBand([p0, mixPoint(p0, p1, 0.5), p1], width: faceW * 0.045)
        }

        // --- T-zone (forehead + nose bridge) for Grease specular weighting ---
        if let fh = Warp.at(lm, 10), let gl = Warp.at(lm, 168), let tip = Warp.at(lm, 4) {
            let bridge = polylineBand([gl, mixPoint(gl, tip, 0.5), tip], width: faceW * 0.075)
            let browBand = polylineBand(
                [LMPoint(cxMid - faceW * 0.26, fh.y + faceH * 0.10),
                 LMPoint(cxMid, fh.y + faceH * 0.08),
                 LMPoint(cxMid + faceW * 0.26, fh.y + faceH * 0.10)],
                width: faceH * 0.075)
            out.tZone = [bridge, browBand]
        }

        // --- FaceStereo 3D guides: center highlights + lateral contour shadows ---
        if let gl = Warp.at(lm, 168), let tip = Warp.at(lm, 4), let fh = Warp.at(lm, 10), let ch = Warp.at(lm, Warp.LM.CHIN) {
            // Highlight: nose bridge, forehead center, chin tip
            out.stereoHighlight.append(polylineBand([gl, mixPoint(gl, tip, 0.5), tip], width: faceW * 0.042))
            let fhC = LMPoint(cxMid, fh.y + faceH * 0.10)
            out.stereoHighlight.append(polylineBand([LMPoint(fhC.x - faceW * 0.11, fhC.y), fhC, LMPoint(fhC.x + faceW * 0.11, fhC.y)], width: faceH * 0.055))
            out.stereoHighlight.append(polylineBand([LMPoint(ch.x - faceW * 0.06, ch.y - faceH * 0.05), LMPoint(ch.x + faceW * 0.06, ch.y - faceH * 0.05)], width: faceH * 0.035))

            // Shadow: left/right nose sides + under-cheekbone hollows
            let noseOff = faceW * 0.068
            out.stereoShadow.append(polylineBand([LMPoint(gl.x - noseOff, gl.y + faceH * 0.02), LMPoint(tip.x - noseOff, tip.y - faceH * 0.01)], width: faceW * 0.032))
            out.stereoShadow.append(polylineBand([LMPoint(gl.x + noseOff, gl.y + faceH * 0.02), LMPoint(tip.x + noseOff, tip.y - faceH * 0.01)], width: faceW * 0.032))
            let cheekY = (eyeLC.y + mouthY) * 0.52
            out.stereoShadow.append(polylineBand([LMPoint(p234.x + faceW * 0.04, cheekY - faceH * 0.03), LMPoint(p234.x + faceW * 0.16, cheekY + faceH * 0.08)], width: faceW * 0.055))
            out.stereoShadow.append(polylineBand([LMPoint(p454.x - faceW * 0.04, cheekY - faceH * 0.03), LMPoint(p454.x - faceW * 0.16, cheekY + faceH * 0.08)], width: faceW * 0.055))
        }

        // --- Forehead & glabella horizontal wrinkle region (packed in makeup.a) ---
        if let fh = Warp.at(lm, 10), let gl = Warp.at(lm, 168) {
            out.foreheadWrinkles.append(ellipseRegion(cxMid, fh.y + faceH * 0.11, faceW * 0.30, faceH * 0.085))
            out.foreheadWrinkles.append(ellipseRegion(gl.x, gl.y - faceH * 0.01, faceW * 0.065, faceH * 0.045))
        }

        // --- Lower-lid eye-bag puff zone below aegyo-sal (packed in stereo.a) ---
        for idx in [145, 374] {
            if let p = Warp.at(lm, idx) {
                out.eyeBags.append(ellipseRegion(p.x, p.y + faceH * 0.045, eyeW * 0.62, faceH * 0.028))
            }
        }

        // --- Eyebrow polygons (packed in index.g for eyebrow enrichment) ---
        let browLPoly = expandPolygon(convexHull(browL), 1.12)
        let browRPoly = expandPolygon(convexHull(browR), 1.12)
        if browLPoly.count >= 3 { out.eyebrows.append(browLPoly) }
        if browRPoly.count >= 3 { out.eyebrows.append(browRPoly) }
        return out
    }
}
