// Landmark → deformation field → GPU mesh geometry, ported 1:1 from the web
// branch's web/js/core/warp.js so the native (Metal) renderer and the browser
// (WebGL2) renderer build the same warp from the same MediaPipe Face Mesh
// landmarks.
//
// Coordinates are normalized image coordinates: x, y in [0, 1], y grows down.
// License boundary: formula/parameter reimplementation only.

import Foundation

/// A normalized landmark point (x, y in [0, 1]).
struct LMPoint {
    var x: Double
    var y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// A gaussian-weighted translation (or radial scale when `scale != 0`).
struct Splat {
    var x: Double, y: Double
    var rx: Double, ry: Double
    var dx: Double, dy: Double
    var scale: Double
}

/// Deformation parameters: one flat set for every face, or one set per person
/// (largest face first). Values are slider units (-100..100), as in the web UI.
enum WarpParams {
    case uniform([String: Double])
    case perFace([[String: Double]])
}

/// A grid mesh with clip-space positions (x right, y up) and uv coordinates.
struct WarpMesh {
    var positions: [Float]   // vw*vh*2, clip space
    var uvs: [Float]         // vw*vh*2, texture space
    var indices: [UInt16]    // cols*rows*6
    var vertexCount: Int
    var triangleCount: Int
    var cols: Int
    var rows: Int
}

enum Warp {
    // MARK: - MediaPipe Face Mesh landmark indices (468 + 10 iris when refined)
    enum LM {
        static let FACE_OVAL = [10, 338, 297, 332, 284, 251, 389, 356, 454, 323, 361, 288, 397, 365,
            379, 378, 400, 377, 152, 148, 176, 149, 150, 136, 172, 58, 132, 93, 234, 127,
            162, 21, 54, 103, 67, 109]
        static let JAW = [58, 132, 93, 234, 127, 162, 172, 136, 150, 149, 176, 148, 377, 400, 378,
            379, 365, 397, 288, 361, 323, 454, 356, 389]
        static let CHEEK = [234, 454, 93, 323, 132, 361, 127, 356, 58, 288]
        static let CHIN = 152
        static let LEFT_EYE = [33, 7, 163, 144, 145, 153, 154, 155, 133, 173, 157, 158, 159, 160, 161, 246]
        static let RIGHT_EYE = [263, 249, 390, 373, 374, 380, 381, 382, 362, 398, 384, 385, 386, 387, 388, 466]
        static let LEFT_IRIS = [468, 469, 470, 471, 472]
        static let RIGHT_IRIS = [473, 474, 475, 476, 477]
        static let LEFT_BROW = [70, 63, 105, 66, 107, 55, 65, 52, 53, 46]
        static let RIGHT_BROW = [300, 293, 334, 296, 336, 285, 295, 282, 283, 276]
        static let LIPS_OUTER = [61, 146, 91, 181, 84, 17, 314, 405, 321, 375, 291, 308, 324, 318, 402,
            317, 14, 87, 178, 88, 95, 185, 40, 39, 37, 0, 267, 269, 270, 409, 415, 310,
            311, 312, 13, 82, 81, 80, 191, 78]
        static let LIPS_INNER = [78, 191, 80, 81, 82, 13, 312, 311, 310, 415, 308, 324, 318, 402, 317,
            14, 87, 178, 88, 95]
        static let MOUTH_CORNERS = [61, 291]
        static let NOSE_ALAR = [129, 358, 219, 439, 48, 278, 49, 279, 131, 360]
        static let NOSE_TIP = [1, 4, 5, 195, 197, 6]
        static let NOSE_BRIDGE = [168, 6, 197, 195, 5, 4, 1, 2, 98, 327]
        static let FOREHEAD = [10, 151, 9, 8, 168, 6, 197, 195, 5, 4, 1, 2, 97, 326, 327, 98, 165, 164,
            167, 393, 391, 322]
        static let TEMPLE = [21, 54, 103, 67, 109, 162, 251, 284, 332, 297, 338, 301]
    }

    // MARK: - Helpers
    @inline(__always) static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        min(hi, max(lo, v))
    }

    /// Safe landmark access (out-of-range → nil), mirroring JS `lm[i]`.
    @inline(__always) static func at(_ lm: [LMPoint], _ i: Int) -> LMPoint? {
        (i >= 0 && i < lm.count) ? lm[i] : nil
    }

    static func dist(_ a: LMPoint, _ b: LMPoint) -> Double {
        (( a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }

    /// Mean point of a landmark subset (missing points skipped; empty → centre).
    static func avg(_ lm: [LMPoint], _ indices: [Int]) -> LMPoint {
        var sx = 0.0, sy = 0.0, n = 0
        for i in indices {
            if let p = at(lm, i) { sx += p.x; sy += p.y; n += 1 }
        }
        if n == 0 { return LMPoint(0.5, 0.5) }
        return LMPoint(sx / Double(n), sy / Double(n))
    }

    struct BBox { var x0, y0, x1, y1, w, h: Double }
    static func bbox(_ lm: [LMPoint]) -> BBox {
        var x0 = 1.0, y0 = 1.0, x1 = 0.0, y1 = 0.0
        for p in lm {
            if p.x < x0 { x0 = p.x }
            if p.y < y0 { y0 = p.y }
            if p.x > x1 { x1 = p.x }
            if p.y > y1 { y1 = p.y }
        }
        return BBox(x0: x0, y0: y0, x1: x1, y1: y1, w: x1 - x0, h: y1 - y0)
    }

    /// Anchor metrics used by every deformer.
    struct FaceMetrics {
        var cx, cy, w, h: Double
        var eyeL, eyeR: LMPoint
        var eyeSpan, eyeW: Double
        var browY, mouthY, chinY: Double
    }

    static func faceMetrics(_ lm: [LMPoint]) -> FaceMetrics {
        let left = at(lm, 234) ?? LMPoint(0.35, 0.5)
        let right = at(lm, 454) ?? LMPoint(0.65, 0.5)
        let top = at(lm, 10) ?? LMPoint(0.5, 0.2)
        let chin = at(lm, LM.CHIN) ?? LMPoint(0.5, 0.75)
        let cx = (left.x + right.x) / 2
        let eyeL = avg(lm, LM.LEFT_EYE)
        let eyeR = avg(lm, LM.RIGHT_EYE)
        let brow = avg(lm, LM.LEFT_BROW + LM.RIGHT_BROW)
        let mouth = avg(lm, LM.MOUTH_CORNERS)
        return FaceMetrics(
            cx: cx,
            cy: (top.y + chin.y) / 2,
            w: max(0.04, dist(left, right)),
            h: max(0.05, dist(top, chin)),
            eyeL: eyeL,
            eyeR: eyeR,
            eyeSpan: max(0.02, dist(eyeL, eyeR)),
            eyeW: max(0.01, dist(at(lm, 33) ?? eyeL, at(lm, 133) ?? eyeR)),
            browY: brow.y,
            mouthY: mouth.y,
            chinY: chin.y
        )
    }

    // MARK: - Splat builder

    /// Build the deformation splats for the enabled parameters.
    static func buildWarpSplats(_ faces: [[LMPoint]], params: WarpParams) -> [Splat] {
        var splats: [Splat] = []
        func push(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double,
                  _ dx: Double, _ dy: Double, _ scale: Double = 0) {
            if !x.isFinite || !y.isFinite { return }
            if abs(dx) < 1e-6 && abs(dy) < 1e-6 && abs(scale) < 1e-6 { return }
            splats.append(Splat(x: x, y: y, rx: max(0.004, rx), ry: max(0.004, ry),
                                dx: dx, dy: dy, scale: scale))
        }

        for faceIdx in 0..<faces.count {
            let lm = faces[faceIdx]
            if lm.count < 400 { continue }
            let pms: [String: Double]
            switch params {
            case .uniform(let u): pms = u
            case .perFace(let arr): pms = faceIdx < arr.count ? arr[faceIdx] : [:]
            }
            func p(_ key: String) -> Double { clamp((pms[key] ?? 0) / 100, -1, 1) }
            let m = faceMetrics(lm)

            // 1) jawline / V-line
            let jaw = p("jawline")
            if jaw > 0.005 {
                let rx = m.w * 0.13
                let ry = m.h * 0.085
                for i in LM.JAW {
                    guard let pt = at(lm, i) else { continue }
                    let lower = pt.y > m.mouthY
                    push(pt.x, pt.y, rx, ry,
                         (m.cx - pt.x) * 0.16 * jaw,
                         lower ? -m.h * 0.012 * jaw : 0)
                }
                if let chin = at(lm, LM.CHIN) {
                    push(chin.x, chin.y, m.w * 0.16, m.h * 0.10, 0, -m.h * 0.028 * jaw)
                }
            }

            // 2) face width / cheekbones
            let slim = p("faceWidth")
            if slim > 0.005 {
                let rx = m.w * 0.16
                let ry = m.h * 0.11
                for i in LM.CHEEK + LM.TEMPLE {
                    guard let pt = at(lm, i) else { continue }
                    push(pt.x, pt.y, rx, ry, (m.cx - pt.x) * 0.15 * slim, 0)
                }
            }

            // 3) eye size — one radial scale splat per eye
            let eyeAmt = p("eyeSize")
            if eyeAmt > 0.005 {
                for center in [m.eyeL, m.eyeR] {
                    let radius = m.w * 0.16
                    push(center.x, center.y, radius, radius * 0.85, 0, 0, 0.55 * eyeAmt)
                }
            }

            // 4) nose width
            let nose = p("noseWidth")
            if nose > 0.005 {
                let radius = max(0.012, m.w * 0.065)
                for i in LM.NOSE_ALAR {
                    guard let pt = at(lm, i) else { continue }
                    push(pt.x, pt.y, radius, radius, (m.cx - pt.x) * 0.30 * nose, 0)
                }
            }

            // 5) smile
            let smile = p("smile")
            if smile > 0.005 {
                let radius = m.w * 0.09
                for i in LM.MOUTH_CORNERS {
                    guard let pt = at(lm, i) else { continue }
                    let s = pt.x - m.cx
                    let outward = s > 0 ? 1.0 : (s < 0 ? -1.0 : 1.0)
                    push(pt.x, pt.y, radius, radius * 0.8,
                         outward * m.w * 0.045 * smile,
                         -m.h * 0.045 * smile)
                }
                for i in [50, 280] {
                    guard let pt = at(lm, i) else { continue }
                    push(pt.x, pt.y, radius, radius, 0, -m.h * 0.014 * smile)
                }
            }

            // 6) forehead ratio
            let forehead = p("forehead")
            if abs(forehead) > 0.005 {
                let radius = m.w * 0.15
                for i in LM.FOREHEAD {
                    guard let pt = at(lm, i) else { continue }
                    if pt.y > m.browY - m.h * 0.02 { continue }
                    push(pt.x, pt.y, radius, m.h * 0.10,
                         0, (pt.y - m.browY) * 0.30 * forehead)
                }
            }

            // 7) double chin
            let chinAmt = p("doubleChin")
            if chinAmt > 0.005 {
                push(m.cx, m.chinY + m.h * 0.105, m.w * 0.34, m.h * 0.155,
                     0, -m.h * 0.060 * chinAmt)
                push(m.cx, m.chinY + m.h * 0.018, m.w * 0.24, m.h * 0.075,
                     0, -m.h * 0.026 * chinAmt)
                for i in [148, 176, 377, 400, 172, 397] {
                    guard let pt = at(lm, i) else { continue }
                    push(pt.x, pt.y, m.w * 0.10, m.h * 0.075, 0, -m.h * 0.014 * chinAmt)
                }
                for side in [-1.0, 1.0] {
                    push(m.cx + side * m.w * 0.30, m.chinY + m.h * 0.09, m.w * 0.16, m.h * 0.12,
                         -side * m.w * 0.075 * chinAmt, -m.h * 0.008 * chinAmt)
                }
            }
        }
        return splats
    }

    // MARK: - Sampling & mesh

    /// Sum of gaussian splats at a sample point (normalized units).
    static func sampleDisplacement(_ splats: [Splat], _ x: Double, _ y: Double,
                                   maxShift: Double = 0.05) -> (Double, Double) {
        var dx = 0.0, dy = 0.0
        for s in splats {
            let nx = (x - s.x) / s.rx
            let ny = (y - s.y) / s.ry
            let d2 = nx * nx + ny * ny
            if d2 > 9 { continue }
            let w = exp(-1.6 * d2)
            if s.scale != 0 {
                dx += (x - s.x) * s.scale * w
                dy += (y - s.y) * s.scale * w
                continue
            }
            dx += s.dx * w
            dy += s.dy * w
        }
        return (clamp(dx, -maxShift, maxShift), clamp(dy, -maxShift, maxShift))
    }

    /// Build a grid mesh covering the image (+ margin) with displacement applied.
    static func buildWarpMesh(_ splats: [Splat] = [],
                              cols: Int = 72, rows: Int = 72, margin: Double = 0.02) -> WarpMesh {
        let c = max(2, cols)
        let r = max(2, rows)
        let vw = c + 1
        let vh = r + 1
        var positions = [Float](repeating: 0, count: vw * vh * 2)
        var uvs = [Float](repeating: 0, count: vw * vh * 2)
        let span = 1 + margin * 2
        let fadeW = 0.015

        for j in 0..<vh {
            let v = -margin + (span * Double(j)) / Double(r)
            for i in 0..<vw {
                let u = -margin + (span * Double(i)) / Double(c)
                var dx = 0.0, dy = 0.0
                let inImage = u > 0 && u < 1 && v > 0 && v < 1
                if !splats.isEmpty && inImage {
                    let (sx, sy) = sampleDisplacement(splats, u, v)
                    let fade = Retouch.smoothstep(0, fadeW, u) * Retouch.smoothstep(0, fadeW, 1 - u)
                        * Retouch.smoothstep(0, fadeW, v) * Retouch.smoothstep(0, fadeW, 1 - v)
                    dx = sx * fade
                    dy = sy * fade
                }
                let idx = (j * vw + i) * 2
                positions[idx] = Float((u + dx) * 2 - 1)
                positions[idx + 1] = Float((v + dy) * 2 - 1)
                uvs[idx] = Float(u)
                uvs[idx + 1] = Float(v)
            }
        }

        var indices = [UInt16](repeating: 0, count: c * r * 6)
        var k = 0
        for j in 0..<r {
            for i in 0..<c {
                let a = j * vw + i
                let b = a + 1
                let d = a + vw
                let e = d + 1
                indices[k] = UInt16(a); k += 1
                indices[k] = UInt16(d); k += 1
                indices[k] = UInt16(b); k += 1
                indices[k] = UInt16(b); k += 1
                indices[k] = UInt16(d); k += 1
                indices[k] = UInt16(e); k += 1
            }
        }
        return WarpMesh(positions: positions, uvs: uvs, indices: indices,
                        vertexCount: vw * vh, triangleCount: c * r * 2, cols: c, rows: r)
    }

    /// Max/mean |displacement| of a mesh vs. the identity grid.
    static func meshDisplacement(_ mesh: WarpMesh) -> (max: Double, mean: Double) {
        var maxd = 0.0, sum = 0.0
        let n = mesh.positions.count / 2
        var i = 0
        while i < mesh.positions.count {
            let x = Double(mesh.positions[i]) / 2 + 0.5
            let y = Double(mesh.positions[i + 1]) / 2 + 0.5
            let u = Double(mesh.uvs[i])
            let v = Double(mesh.uvs[i + 1])
            let d = ((x - u) * (x - u) + (y - v) * (y - v)).squareRoot()
            if d > maxd { maxd = d }
            sum += d
            i += 2
        }
        return (maxd, sum / Double(n))
    }
}
