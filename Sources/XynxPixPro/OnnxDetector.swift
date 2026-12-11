// ONNX Runtime implementation of PortraitDetecting for macOS.
//
// Runs the same open MediaPipe models the web branch uses (face detector =
// BlazeFace short-range, face mesh = 478 landmarks, selfie_multiclass =
// 6-class segmentation), converted to ONNX. The MediaPipe graph that the
// iOS/web runtimes do internally — letterbox, SSD anchor decode, weighted NMS,
// rotated ROI crop, landmark mapping — is reimplemented here in Swift.
//
// License boundary: MediaPipe open models only; no Evoto binary. The math was
// validated numerically against onnxruntime before porting (see scratchpad
// faceref.py): 478 landmarks land on eyes/nose/lips/oval for both test photos.
#if canImport(ORTShim)
import Foundation
import CoreGraphics
#if canImport(Vision)
import Vision
#endif

final class OnnxDetector: PortraitDetecting, @unchecked Sendable {
    private let det: OrtSession        // face_detector  [1,128,128,3] -> reg[1,896,16], cls[1,896,1]
    private let mesh: OrtSession       // face_mesh      [1,256,256,3] -> [1,1,1,1434], score, ...
    private let seg: OrtSession        // selfie_multiclass [1,256,256,3] -> [1,256,256,6]
    private let faceParsing: OrtSession? // optional BiSeNet 19-class [1,3,512,512] -> [1,19,512,512]
    private let matting: OrtSession?     // optional MODNet [1,3,512,512] -> [1,1,512,512]
    private let anchors: [(cx: Float, cy: Float)]

    var hasFaceParsingModel: Bool { faceParsing != nil }
    var hasHighResMattingModel: Bool { matting != nil }

    /// - modelDir: folder holding face_detector.onnx / face_mesh.onnx /
    ///   selfie_multiclass.onnx (and optional face_parsing.onnx / portrait_matting.onnx).
    init(modelDir: String? = nil) throws {
        let dir = modelDir ?? OnnxDetector.defaultModelDir()
        det  = try OrtSession(modelPath: dir + "/face_detector.onnx")
        mesh = try OrtSession(modelPath: dir + "/face_mesh.onnx")
        seg  = try OrtSession(modelPath: dir + "/selfie_multiclass.onnx")
        let fpPath = dir + "/face_parsing.onnx"
        faceParsing = FileManager.default.fileExists(atPath: fpPath) ? (try? OrtSession(modelPath: fpPath)) : nil
        let matPath = dir + "/portrait_matting.onnx"
        matting = FileManager.default.fileExists(atPath: matPath) ? (try? OrtSession(modelPath: matPath)) : nil
        anchors = OnnxDetector.blazeAnchors()
    }

    /// Search order: $XYNX_MODEL_DIR, the app bundle's Resources/models, then
    /// ./Resources/models relative to the working directory (CLI).
    static func defaultModelDir() -> String {
        if let env = ProcessInfo.processInfo.environment["XYNX_MODEL_DIR"] { return env }
        if let res = Bundle.main.resourceURL?.appendingPathComponent("models").path,
           FileManager.default.fileExists(atPath: res + "/face_detector.onnx") {
            return res
        }
        return "Resources/models"
    }

    // MARK: PortraitDetecting

    func detectPose(_ image: CGImage) throws -> PoseResult? { nil }

    func detectFaces(_ image: CGImage) throws -> [DetectedFace] {
        guard let img = RGBAImage(image) else { return [] }
        var dets = try runDetector(img)
        #if canImport(Vision)
        // Supplement 128x128 BlazeFace with full-res Apple Vision face rectangles so
        // small / distant faces in large group photos (up to 32 people) are caught too.
        let visionExtras = detectVisionSupplement(image, existing: dets)
        if !visionExtras.isEmpty {
            dets = weightedNMS(dets + visionExtras, iouThresh: 0.35)
        }
        #endif
        var faces: [DetectedFace] = []
        for d in dets.prefix(DetectConfig.maxFaces) {
            if let f = try meshFace(img, det: d) { faces.append(f) }
        }
        return Detection.sortedByArea(faces)
    }

    #if canImport(Vision)
    private func detectVisionSupplement(_ image: CGImage, existing: [FaceBox]) -> [FaceBox] {
        let req = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([req])
        } catch {
            return []
        }
        guard let obs = req.results, !obs.isEmpty else { return [] }
        var extras: [FaceBox] = []
        for o in obs {
            let bb = o.boundingBox // Vision: normalized bottom-left origin
            let w = Float(bb.width)
            let h = Float(bb.height)
            guard w > 0.008 && h > 0.008 else { continue }
            let cx = Float(bb.midX)
            let cy = Float(1.0 - bb.midY) // convert to top-left origin
            // Estimate horizontal eye line using roll angle if available
            let roll = o.roll?.doubleValue ?? 0
            let eyeDx = Float(cos(roll)) * w * 0.20
            let eyeDy = Float(sin(roll)) * w * 0.20
            let eyeY = cy - h * 0.14
            let kp0 = (cx - eyeDx, eyeY - eyeDy)
            let kp1 = (cx + eyeDx, eyeY + eyeDy)
            let cand = FaceBox(
                score: min(0.85, max(0.55, o.confidence)),
                cx: cx, cy: cy, w: w, h: h,
                kps: [kp0, kp1, (cx, cy), (cx, cy + h * 0.22), (cx - w * 0.45, eyeY), (cx + w * 0.45, eyeY)]
            )
            // Keep only faces not already covered by BlazeFace
            let overlaps = existing.contains { ex in
                let ax1 = ex.cx - ex.w/2, ay1 = ex.cy - ex.h/2, ax2 = ex.cx + ex.w/2, ay2 = ex.cy + ex.h/2
                let bx1 = cand.cx - cand.w/2, by1 = cand.cy - cand.h/2, bx2 = cand.cx + cand.w/2, by2 = cand.cy + cand.h/2
                let iw = max(0, min(ax2, bx2) - max(ax1, bx1))
                let ih = max(0, min(ay2, by2) - max(ay1, by1))
                let inter = iw * ih
                let ua = ex.w * ex.h + cand.w * cand.h - inter
                return ua > 0 && (inter / ua) > 0.30
            }
            if !overlaps { extras.append(cand) }
        }
        return extras
    }
    #endif

    func segment(_ image: CGImage) throws -> SegmentationMask? {
        guard let img = RGBAImage(image) else { return nil }
        let S = 256
        // bilinear resize whole image -> 256x256, range [0,1], NHWC
        var input = [Float](repeating: 0, count: S * S * 3)
        for y in 0..<S {
            let sy = (Double(y) + 0.5) / Double(S) * Double(img.h) - 0.5
            for x in 0..<S {
                let sx = (Double(x) + 0.5) / Double(S) * Double(img.w) - 0.5
                let (r, g, b) = img.bilinear(sx, sy)
                let o = (y * S + x) * 3
                input[o] = Float(r) / 255; input[o+1] = Float(g) / 255; input[o+2] = Float(b) / 255
            }
        }
        let out = try seg.run(input: input, shape: [1, S, S, 3], outCapacities: [S * S * 6])
        guard let probs = out.first, probs.count >= S * S * 6 else { return nil }
        var person = [Float](repeating: 0, count: S * S)
        var hair = [Float](repeating: 0, count: S * S)
        var clothes = [Float](repeating: 0, count: S * S)
        var bodySkin = [Float](repeating: 0, count: S * S)
        var faceSkin = [Float](repeating: 0, count: S * S)
        for i in 0..<(S * S) {
            let base = i * 6
            person[i] = 1 - probs[base + SegClass.background.rawValue]
            hair[i] = probs[base + SegClass.hair.rawValue]
            bodySkin[i] = probs[base + SegClass.bodySkin.rawValue]
            faceSkin[i] = probs[base + SegClass.faceSkin.rawValue]
            clothes[i] = probs[base + SegClass.clothes.rawValue]
        }

        // Optional high-resolution portrait matting (MODNet 512x512 NCHW [-1,1])
        if let mat = matting, let hiAlpha = try? runPortraitMatting(mat, img: img, size: 512) {
            let M = 512
            func up(_ src: [Float]) -> [Float] {
                var dst = [Float](repeating: 0, count: M * M)
                for y in 0..<M {
                    let sy = min(S - 1, y * S / M)
                    for x in 0..<M {
                        let sx = min(S - 1, x * S / M)
                        dst[y * M + x] = src[sy * S + sx]
                    }
                }
                return dst
            }
            return SegmentationMask(width: M, height: M, person: hiAlpha,
                                    hair: up(hair), clothes: up(clothes),
                                    bodySkin: up(bodySkin), faceSkin: up(faceSkin))
        }

        return SegmentationMask(width: S, height: S, person: person,
                                hair: hair, clothes: clothes,
                                bodySkin: bodySkin, faceSkin: faceSkin)
    }

    /// Optional CelebAMask-HQ 19-class BiSeNet face parsing per detected face ROI.
    func parseFaces(_ image: CGImage, faces: [DetectedFace]) throws -> [FaceParsingMask] {
        guard let fp = faceParsing, !faces.isEmpty, let img = RGBAImage(image) else { return [] }
        let S = 512
        let mean: (Float, Float, Float) = (0.485, 0.456, 0.406)
        let std:  (Float, Float, Float) = (0.229, 0.224, 0.225)
        var results: [FaceParsingMask] = []
        let W = Double(img.w), H = Double(img.h)

        for (fi, face) in faces.prefix(DetectConfig.maxFaces).enumerated() {
            let bb = Warp.bbox(face.landmarks)
            let cx = (bb.x0 + bb.x1) * 0.5
            let cy = (bb.y0 + bb.y1) * 0.5
            let spanPx = max(bb.w * W, bb.h * H) * 1.65
            let halfW = (spanPx * 0.5) / W
            let halfH = (spanPx * 0.5) / H
            let x0 = max(0, cx - halfW), x1 = min(1, cx + halfW)
            let y0 = max(0, cy - halfH), y1 = min(1, cy + halfH)
            guard x1 > x0 + 1e-3, y1 > y0 + 1e-3 else { continue }

            // NCHW [1, 3, 512, 512], ImageNet normalized
            var input = [Float](repeating: 0, count: 3 * S * S)
            let plane = S * S
            for v in 0..<S {
                let ny = y0 + (Double(v) + 0.5) / Double(S) * (y1 - y0)
                let sy = ny * H - 0.5
                for u in 0..<S {
                    let nx = x0 + (Double(u) + 0.5) / Double(S) * (x1 - x0)
                    let sx = nx * W - 0.5
                    let (r, g, b) = img.bilinear(sx, sy)
                    let idx = v * S + u
                    input[idx]             = (Float(r) / 255 - mean.0) / std.0
                    input[plane + idx]     = (Float(g) / 255 - mean.1) / std.1
                    input[2 * plane + idx] = (Float(b) / 255 - mean.2) / std.2
                }
            }
            let outs = try fp.run(input: input, shape: [1, 3, S, S], outCapacities: [19 * S * S])
            guard let logits = outs.first, logits.count >= 19 * S * S else { continue }
            var cls = [UInt8](repeating: 0, count: S * S)
            for idx in 0..<(S * S) {
                var bestC: UInt8 = 0
                var bestV = logits[idx]
                for c in 1..<19 {
                    let val = logits[c * plane + idx]
                    if val > bestV { bestV = val; bestC = UInt8(c) }
                }
                cls[idx] = bestC
            }
            results.append(FaceParsingMask(faceIndex: fi, x0: x0, y0: y0, x1: x1, y1: y1,
                                           size: S, classes: cls))
        }
        return results
    }

    private func runPortraitMatting(_ sess: OrtSession, img: RGBAImage, size S: Int) throws -> [Float]? {
        var input = [Float](repeating: 0, count: 3 * S * S)
        let plane = S * S
        for y in 0..<S {
            let sy = (Double(y) + 0.5) / Double(S) * Double(img.h) - 0.5
            for x in 0..<S {
                let sx = (Double(x) + 0.5) / Double(S) * Double(img.w) - 0.5
                let (r, g, b) = img.bilinear(sx, sy)
                let idx = y * S + x
                input[idx]             = Float(r) / 127.5 - 1
                input[plane + idx]     = Float(g) / 127.5 - 1
                input[2 * plane + idx] = Float(b) / 127.5 - 1
            }
        }
        let outs = try sess.run(input: input, shape: [1, 3, S, S], outCapacities: [S * S])
        guard let alpha = outs.first, alpha.count >= S * S else { return nil }
        return alpha.prefix(S * S).map { min(1, max(0, $0)) }
    }

    // MARK: - Face detector (BlazeFace short-range)

    private struct FaceBox { var score: Float; var cx, cy, w, h: Float; var kps: [(Float, Float)] }

    private func runDetector(_ img: RGBAImage) throws -> [FaceBox] {
        let N = 128
        let s = Double(N) / Double(max(img.w, img.h))
        let nw = Int((Double(img.w) * s).rounded()), nh = Int((Double(img.h) * s).rounded())
        let px = (N - nw) / 2, py = (N - nh) / 2
        // letterbox into N x N, range [-1,1], NHWC
        var input = [Float](repeating: -1, count: N * N * 3)   // padding = black -> -1
        for y in 0..<nh {
            let sy = (Double(y) + 0.5) / s - 0.5
            for x in 0..<nw {
                let sx = (Double(x) + 0.5) / s - 0.5
                let (r, g, b) = img.bilinear(sx, sy)
                let o = ((y + py) * N + (x + px)) * 3
                input[o] = Float(r) / 127.5 - 1; input[o+1] = Float(g) / 127.5 - 1; input[o+2] = Float(b) / 127.5 - 1
            }
        }
        let outs = try det.run(input: input, shape: [1, N, N, 3],
                               outCapacities: [896 * 16, 896])
        let reg = outs[0], cls = outs[1]
        var boxes: [FaceBox] = []
        for i in 0..<896 {
            let score = sigmoid(cls[i])
            if score <= 0.5 { continue }
            let (acx, acy) = anchors[i]
            let base = i * 16
            let xc = reg[base] / 128 + acx
            let yc = reg[base + 1] / 128 + acy
            let w = reg[base + 2] / 128
            let h = reg[base + 3] / 128
            var kps: [(Float, Float)] = []
            for j in 0..<6 {
                kps.append((reg[base + 4 + j*2] / 128 + acx, reg[base + 4 + j*2 + 1] / 128 + acy))
            }
            boxes.append(FaceBox(score: score, cx: xc, cy: yc, w: w, h: h, kps: kps))
        }
        boxes = weightedNMS(boxes, iouThresh: 0.3)
        // map letterbox-128-normalized -> original-image-normalized
        let W = Double(img.w), H = Double(img.h)
        func unlb(_ nx: Float, _ ny: Float) -> (Float, Float) {
            (Float((Double(nx) * 128 - Double(px)) / (W * s)),
             Float((Double(ny) * 128 - Double(py)) / (H * s)))
        }
        return boxes.map { b in
            let (cx, cy) = unlb(b.cx, b.cy)
            let wn = Float(Double(b.w) * 128 / (W * s))
            let hn = Float(Double(b.h) * 128 / (H * s))
            return FaceBox(score: b.score, cx: cx, cy: cy, w: wn, h: hn,
                           kps: b.kps.map { unlb($0.0, $0.1) })
        }
    }

    private func weightedNMS(_ boxes: [FaceBox], iouThresh: Float) -> [FaceBox] {
        var pool = boxes.sorted { $0.score > $1.score }
        var kept: [FaceBox] = []
        func iou(_ a: FaceBox, _ b: FaceBox) -> Float {
            let ax1 = a.cx - a.w/2, ay1 = a.cy - a.h/2, ax2 = a.cx + a.w/2, ay2 = a.cy + a.h/2
            let bx1 = b.cx - b.w/2, by1 = b.cy - b.h/2, bx2 = b.cx + b.w/2, by2 = b.cy + b.h/2
            let ix1 = max(ax1, bx1), iy1 = max(ay1, by1), ix2 = min(ax2, bx2), iy2 = min(ay2, by2)
            let iw = max(0, ix2 - ix1), ih = max(0, iy2 - iy1), inter = iw * ih
            let ua = (ax2-ax1)*(ay2-ay1) + (bx2-bx1)*(by2-by1) - inter
            return ua > 0 ? inter / ua : 0
        }
        while !pool.isEmpty {
            let b = pool.removeFirst()
            kept.append(b)
            pool.removeAll { iou(b, $0) >= iouThresh }
        }
        return kept
    }

    // MARK: - Face mesh (478) on a rotated ROI

    private func meshFace(_ img: RGBAImage, det d: FaceBox) throws -> DetectedFace? {
        let W = Double(img.w), H = Double(img.h)
        // rotation from right-eye (kp0) to left-eye (kp1), in pixel space
        let x0 = Double(d.kps[0].0) * W, y0 = Double(d.kps[0].1) * H
        let x1 = Double(d.kps[1].0) * W, y1 = Double(d.kps[1].1) * H
        let angle = atan2(y1 - y0, x1 - x0)
        let cosA = cos(angle), sinA = sin(angle)
        let longPx = max(Double(d.w) * W, Double(d.h) * H) * 1.5
        let ccx = Double(d.cx) * W, ccy = Double(d.cy) * H
        let S = 256
        var input = [Float](repeating: 0, count: S * S * 3)
        for v in 0..<S {
            let ly = ((Double(v) + 0.5) / Double(S) - 0.5) * longPx
            for u in 0..<S {
                let lx = ((Double(u) + 0.5) / Double(S) - 0.5) * longPx
                let sx = ccx + lx * cosA - ly * sinA
                let sy = ccy + lx * sinA + ly * cosA
                let (r, g, b) = img.bilinear(sx, sy)
                let o = (v * S + u) * 3
                input[o] = Float(r) / 255; input[o+1] = Float(g) / 255; input[o+2] = Float(b) / 255
            }
        }
        let outs = try mesh.run(input: input, shape: [1, S, S, 3],
                                outCapacities: [1434, 1, 2])
        guard let lm = outs.first, lm.count >= 1434 else { return nil }
        // map ROI-pixel (x,y in [0,256]) back to image-normalized
        var raw = [(x: Double, y: Double, z: Double)]()
        raw.reserveCapacity(478)
        for i in 0..<478 {
            let lx = (Double(lm[i*3]) / Double(S) - 0.5) * longPx
            let ly = (Double(lm[i*3 + 1]) / Double(S) - 0.5) * longPx
            let sx = ccx + lx * cosA - ly * sinA
            let sy = ccy + lx * sinA + ly * cosA
            raw.append((sx / W, sy / H, Double(lm[i*3 + 2])))
        }
        return Detection.makeFace(raw)
    }

    // MARK: - BlazeFace short-range SSD anchors (896)

    private static func blazeAnchors() -> [(cx: Float, cy: Float)] {
        let strides = [8, 16, 16, 16], numLayers = 4, inputSize = 128
        let off: Float = 0.5
        var out: [(Float, Float)] = []
        var lid = 0
        while lid < numLayers {
            var last = lid, reps = 0
            while last < numLayers && strides[last] == strides[lid] { last += 1; reps += 2 }
            let fm = inputSize / strides[lid]
            for y in 0..<fm {
                for x in 0..<fm {
                    for _ in 0..<reps {
                        out.append(((Float(x) + off) / Float(fm), (Float(y) + off) / Float(fm)))
                    }
                }
            }
            lid = last
        }
        return out
    }
}

private func sigmoid(_ x: Float) -> Float { 1 / (1 + exp(-max(-100, min(100, x)))) }

// MARK: - Minimal RGBA8 image for CPU sampling

private struct RGBAImage {
    let w: Int, h: Int
    let px: [UInt8]   // RGBA, row-major, top-down

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))   // row 0 = image top
        self.w = w; self.h = h; self.px = buf
    }

    /// Bilinear RGB at pixel (x, y), clamped to the edges.
    func bilinear(_ x: Double, _ y: Double) -> (Double, Double, Double) {
        let cx = min(max(x, 0), Double(w - 1)), cy = min(max(y, 0), Double(h - 1))
        let x0 = Int(cx), y0 = Int(cy)
        let x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
        let fx = cx - Double(x0), fy = cy - Double(y0)
        func at(_ xi: Int, _ yi: Int) -> (Double, Double, Double) {
            let o = (yi * w + xi) * 4
            return (Double(px[o]), Double(px[o+1]), Double(px[o+2]))
        }
        let a = at(x0, y0), b = at(x1, y0), c = at(x0, y1), d = at(x1, y1)
        func mix(_ p: Double, _ q: Double, _ t: Double) -> Double { p + (q - p) * t }
        return (
            mix(mix(a.0, b.0, fx), mix(c.0, d.0, fx), fy),
            mix(mix(a.1, b.1, fx), mix(c.1, d.1, fx), fy),
            mix(mix(a.2, b.2, fx), mix(c.2, d.2, fx), fy)
        )
    }
}
#endif
