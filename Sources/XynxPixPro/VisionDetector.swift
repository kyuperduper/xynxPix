// Native face + person detection via Apple Vision (no third-party deps).
//
// Why Vision: Evoto's own detector (dunnite/ORT) is blocked, and MediaPipe
// Tasks Vision has no clean macOS SwiftPM build. Vision ships with macOS and
// provides both face landmarks and person segmentation. Its 76-point face
// constellation is remapped onto the MediaPipe Face Mesh index groups that
// Warp/MaskShapes read (eyes/brows/lips/nose/oval + key singles), so the whole
// warp + mask pipeline runs unchanged. Person segmentation feeds the background
// effects (blur/dim/clean) that need a scene mask.
//
// The remap is approximate (Vision gives no forehead contour, fewer points),
// but it places every group on the REAL face, so retouch/warp track the subject
// instead of the fixed synthetic oval.

#if canImport(Vision)
import Foundation
import CoreGraphics
import ImageIO
import Vision
import CoreVideo

struct VisionDetector: PortraitDetecting {
    var maxFaces = DetectConfig.maxFaces

    // MARK: Faces

    func detectFaces(_ image: CGImage) throws -> [DetectedFace] {
        let req = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try handler.perform([req])
        guard let obs = req.results, !obs.isEmpty else { return [] }
        let faces = obs.prefix(maxFaces).compactMap { Self.buildFace($0) }
        return Detection.sortedByArea(faces)
    }

    func detectPose(_ image: CGImage) throws -> PoseResult? { nil }

    // MARK: Person segmentation

    func segment(_ image: CGImage) throws -> SegmentationMask? {
        guard #available(macOS 12.0, iOS 15.0, *) else { return nil }
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .accurate   // full-res-ish mask: crisp hair/shoulder edges
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try handler.perform([req])
        guard let result = req.results?.first else { return nil }
        return Self.maskFromPixelBuffer(result.pixelBuffer)
    }

    // MARK: - Vision face → MediaPipe-478 remap

    private static func buildFace(_ obs: VNFaceObservation) -> DetectedFace? {
        guard let lm = obs.landmarks else { return nil }
        let bb = obs.boundingBox   // normalized, origin bottom-left (y up)

        // A region's points are normalized to the face bounding box, y-up.
        // Convert to image-normalized coordinates with y DOWN (MediaPipe/pipeline).
        func pts(_ region: VNFaceLandmarkRegion2D?) -> [LMPoint] {
            guard let r = region, r.pointCount > 0 else { return [] }
            return r.normalizedPoints.map { p in
                let ix = Double(bb.origin.x) + Double(p.x) * Double(bb.size.width)
                let iyUp = Double(bb.origin.y) + Double(p.y) * Double(bb.size.height)
                return LMPoint(ix, 1.0 - iyUp)
            }
        }

        let contour = pts(lm.faceContour)
        let eyeImgLeft  = pts(lm.rightEye)        // subject right eye = image left
        let eyeImgRight = pts(lm.leftEye)         // subject left eye  = image right
        let browImgLeft  = pts(lm.rightEyebrow)
        let browImgRight = pts(lm.leftEyebrow)
        let outer = pts(lm.outerLips)
        let inner = pts(lm.innerLips)
        let noseOutline = pts(lm.nose)
        let noseCrest = pts(lm.noseCrest)

        // Face center (image y-down) seeds unread indices.
        let cx = Double(bb.midX)
        let cy = 1.0 - Double(bb.midY)
        var raw = [(x: Double, y: Double, z: Double)](repeating: (cx, cy, 0), count: 478)

        func set(_ i: Int, _ p: LMPoint) { if i >= 0 && i < raw.count { raw[i] = (p.x, p.y, 0) } }

        // Resample a polyline to n positions (closed loops wrap, open go end-to-end).
        func sample(_ src: [LMPoint], _ t: Double, closed: Bool) -> LMPoint {
            let m = Double(closed ? src.count : src.count - 1)
            let f = t * m
            var i0 = Int(f.rounded(.down))
            let frac = f - Double(i0)
            let i1 = closed ? (i0 + 1) % src.count : min(i0 + 1, src.count - 1)
            i0 = closed ? ((i0 % src.count) + src.count) % src.count : min(max(0, i0), src.count - 1)
            let a = src[i0], b = src[i1]
            return LMPoint(a.x + (b.x - a.x) * frac, a.y + (b.y - a.y) * frac)
        }
        func resample(_ src: [LMPoint], _ n: Int) -> [LMPoint] {
            guard src.count >= 2, n >= 2 else { return src }
            return (0..<n).map { sample(src, Double($0) / Double(n - 1), closed: false) }
        }
        func place(_ indices: [Int], _ src: [LMPoint], closed: Bool) {
            guard src.count >= 2, !indices.isEmpty else { return }
            let n = indices.count
            let denom = Double(closed ? n : max(1, n - 1))
            for (k, idx) in indices.enumerated() {
                set(idx, sample(src, Double(k) / denom, closed: closed))
            }
        }
        func ellipse(_ indices: [Int], cx: Double, cy: Double, rx: Double, ry: Double,
                     start: Double = -.pi / 2) {
            for (k, i) in indices.enumerated() {
                let a = start + 2 * Double.pi * Double(k) / Double(max(1, indices.count))
                set(i, LMPoint(cx + rx * cos(a), cy + ry * sin(a)))
            }
        }

        // Full-face oval. Vision's faceContour runs ear → chin → ear but has no
        // forehead, so the lower half follows the real jawline and only the
        // forehead is a half-ellipse closing the loop. (A bbox ellipse overshot
        // the chin and cheeks, so skin retouch spilled onto hands under the chin
        // and onto the background beside the face.)
        if let loop = Self.faceLoop(contour: contour, bb: bb) {
            for (k, i) in Warp.LM.FACE_OVAL.enumerated() {
                set(i, Self.sampleByLength(loop, Double(k) / Double(Warp.LM.FACE_OVAL.count)))
            }
            let mx = loop.reduce(0.0) { $0 + $1.x } / Double(loop.count)
            let my = loop.reduce(0.0) { $0 + $1.y } / Double(loop.count)
            for (k, i) in Warp.LM.TEMPLE.enumerated() {
                let p = Self.sampleByLength(loop, Double(k) / Double(Warp.LM.TEMPLE.count))
                set(i, LMPoint(mx + (p.x - mx) * 0.94, my + (p.y - my) * 0.90))
            }
        } else {
            let ovalCx = Double(bb.midX)
            let ovalCy = 1.0 - Double(bb.midY)
            let ovalRx = Double(bb.size.width) * 0.50
            let ovalRy = Double(bb.size.height) * 0.56
            ellipse(Warp.LM.FACE_OVAL, cx: ovalCx, cy: ovalCy, rx: ovalRx, ry: ovalRy)
            ellipse(Warp.LM.TEMPLE, cx: ovalCx, cy: ovalCy, rx: ovalRx * 0.96, ry: ovalRy * 0.9)
        }

        // Split a closed Vision loop into its upper and lower arcs between the
        // leftmost and rightmost points, each ordered left → right (y down, so
        // the arc with the smaller mean y is the upper one).
        func arcs(_ loop: [LMPoint]) -> (upper: [LMPoint], lower: [LMPoint])? {
            guard loop.count >= 4,
                  let lo = loop.indices.min(by: { loop[$0].x < loop[$1].x }),
                  let hi = loop.indices.max(by: { loop[$0].x < loop[$1].x }) else { return nil }
            func walk(_ step: Int) -> [LMPoint] {
                var out = [loop[lo]], i = lo
                while i != hi {
                    i = (i + step + loop.count) % loop.count
                    out.append(loop[i])
                }
                return out
            }
            let a = walk(1), b = walk(-1)
            let meanY = { (p: [LMPoint]) in p.reduce(0.0) { $0 + $1.y } / Double(p.count) }
            return meanY(a) < meanY(b) ? (a, b) : (b, a)
        }
        // Place an ordered index arc along an open path (endpoints included).
        func arc(_ indices: [Int], _ path: [LMPoint]) { place(indices, path, closed: false) }

        // Feature groups from real Vision regions, in MediaPipe index order so
        // the mask polygons (LIPS_OUTER/INNER, LEFT/RIGHT_LID) trace correctly.
        place(Warp.LM.JAW, contour, closed: false)

        // Eyes: image-left eye corners 33 (outer, left) → 133 (inner);
        // image-right eye 263 (outer, right) → 362 (inner).
        if let e = arcs(eyeImgLeft) {
            arc([33, 7, 163, 144, 145, 153, 154, 155, 133], e.lower)
            arc([33, 246, 161, 160, 159, 158, 157, 173, 133], e.upper)
        }
        if let e = arcs(eyeImgRight) {
            arc([263, 249, 390, 373, 374, 380, 381, 382, 362], e.lower.reversed())
            arc([263, 466, 388, 387, 386, 385, 384, 398, 362], e.upper.reversed())
        }

        // Lips: outer/inner, upper/lower arcs, corners 61/291 (outer), 78/308 (inner).
        if let o = arcs(outer) {
            arc([61, 146, 91, 181, 84, 17, 314, 405, 321, 375, 291], o.lower)
            arc([61, 185, 40, 39, 37, 0, 267, 269, 270, 409, 291], o.upper)
        }
        if let i = arcs(inner) {
            arc([78, 95, 88, 178, 87, 14, 317, 402, 318, 324, 308], i.lower)
            arc([78, 191, 80, 81, 82, 13, 312, 311, 310, 415, 308], i.upper)
        } else if let o = arcs(outer) {
            // no inner contour (closed mouth): collapse onto the outer midline
            let mid = zip(o.upper.isEmpty ? [] : resample(o.upper, 11),
                          o.lower.isEmpty ? [] : resample(o.lower, 11))
                .map { LMPoint(($0.x + $1.x) / 2, ($0.y + $1.y) / 2) }
            arc([78, 95, 88, 178, 87, 14, 317, 402, 318, 324, 308], mid)
            arc([78, 191, 80, 81, 82, 13, 312, 311, 310, 415, 308], mid)
        }

        // Brows: Vision gives a centre line; build upper/lower edges around it.
        // MediaPipe order: upper edge outer→inner, lower edge inner→outer.
        let browT = Double(bb.size.width) * 0.018
        func brow(_ line: [LMPoint], upper: [Int], lower: [Int], outerIsLeft: Bool) {
            guard line.count >= 2 else { return }
            var c = line.sorted { $0.x < $1.x }
            if !outerIsLeft { c.reverse() }                    // outer → inner
            let up = c.map { LMPoint($0.x, $0.y - browT) }
            let dn = c.map { LMPoint($0.x, $0.y + browT) }
            arc(upper, up)
            arc(lower, Array(dn.reversed()))                   // inner → outer
        }
        brow(browImgLeft, upper: [70, 63, 105, 66, 107], lower: [55, 65, 52, 53, 46], outerIsLeft: true)
        brow(browImgRight, upper: [300, 293, 334, 296, 336], lower: [285, 295, 282, 283, 276], outerIsLeft: false)

        place(Warp.LM.NOSE_BRIDGE, noseCrest, closed: false)
        place(Warp.LM.NOSE_ALAR, noseOutline, closed: false)

        // Key singles that faceMetrics / mask metrics read directly.
        if let l = contour.min(by: { $0.x < $1.x }) { set(234, l) }
        if let r = contour.max(by: { $0.x < $1.x }) { set(454, r) }
        if let chin = contour.max(by: { $0.y < $1.y }) { set(152, chin) }
        // (eye corners 33/133/263/362, mouth corners 61/291/78/308 and lip
        //  centres 13/14 are set by the arcs above.)
        if let top = noseCrest.min(by: { $0.y < $1.y }) { set(168, top); set(6, top) }
        if let tip = noseCrest.max(by: { $0.y < $1.y }) { set(1, tip); set(4, tip) }

        return Detection.makeFace(raw)
    }

    /// Closed face outline (image-normalized, y down) in MediaPipe FACE_OVAL
    /// order: starts at the forehead top and runs toward image-right, down the
    /// right jaw, across the chin and back up the left side.
    private static func faceLoop(contour: [LMPoint], bb: CGRect) -> [LMPoint]? {
        guard contour.count >= 5 else { return nil }
        // Jaw path from image-right end to image-left end.
        var jaw = contour
        if let f = jaw.first, let l = jaw.last, f.x < l.x { jaw.reverse() }
        guard let r = jaw.first, let l = jaw.last else { return nil }
        // Forehead half-ellipse from the left end, over the top, to the right end.
        let mx = (l.x + r.x) / 2, my = (l.y + r.y) / 2
        let rx = (r.x - l.x) / 2
        let top = (1.0 - Double(bb.maxY)) - Double(bb.size.height) * 0.12
        let ry = max(0.01, my - top)
        let n = 24
        var upper: [LMPoint] = []
        for k in 0...n {   // angle π (left) → 3π/2 (top) → 2π (right), y down
            let a = Double.pi + Double.pi * Double(k) / Double(n)
            upper.append(LMPoint(mx + rx * cos(a), my + ry * sin(a)))
        }
        // Start at the top point: second half of the upper arc, jaw, first half.
        let half = n / 2
        var loop = Array(upper[half...])          // top → right end
        loop += jaw.dropFirst()                   // right end → chin → left end
        loop += upper[1..<half]                   // left end → just before top
        return loop
    }

    /// Point at fraction t (0..1) of a closed polyline's arc length.
    private static func sampleByLength(_ loop: [LMPoint], _ t: Double) -> LMPoint {
        let n = loop.count
        var seg = [Double](repeating: 0, count: n)
        var total = 0.0
        for i in 0..<n {
            let a = loop[i], b = loop[(i + 1) % n]
            seg[i] = ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot()
            total += seg[i]
        }
        var target = (t - t.rounded(.down)) * total
        for i in 0..<n {
            if target <= seg[i] || i == n - 1 {
                let a = loop[i], b = loop[(i + 1) % n]
                let f = seg[i] > 0 ? min(1, target / seg[i]) : 0
                return LMPoint(a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f)
            }
            target -= seg[i]
        }
        return loop[0]
    }

    // MARK: - Segmentation pixel buffer → SegmentationMask

    private static func maskFromPixelBuffer(_ pb: CVPixelBuffer) -> SegmentationMask? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        guard w > 0, h > 0, let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        var person = [Float](repeating: 0, count: w * h)
        if fmt == kCVPixelFormatType_OneComponent8 {
            let p = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<h {
                let row = y * rowBytes
                for x in 0..<w { person[y * w + x] = Float(p[row + x]) / 255.0 }
            }
        } else {
            let p = base.assumingMemoryBound(to: Float.self)
            let stride = rowBytes / MemoryLayout<Float>.size
            for y in 0..<h {
                for x in 0..<w { person[y * w + x] = max(0, min(1, p[y * stride + x])) }
            }
        }
        return SegmentationMask(width: w, height: h, person: person, hair: [], clothes: [])
    }
}

/// `xynxpix-pro detect <image>` — headless check that Vision face landmarks +
/// person segmentation actually resolve on an image (prints counts/coverage).
enum DetectCommand {
    static func run(_ args: [String]) -> Int32 {
        guard let path = args.first else { fputs("usage: detect <image>\n", stderr); return 2 }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            fputs("cannot read image: \(path)\n", stderr); return 1
        }
        let det: PortraitDetecting
        #if canImport(ORTShim)
        if ProcessInfo.processInfo.environment["XYNX_ONNX"] != nil {
            do { det = try OnnxDetector() }
            catch { fputs("onnx detector init failed: \(error)\n", stderr); return 1 }
        } else { det = VisionDetector() }
        #else
        det = VisionDetector()
        #endif
        do {
            let faces = try det.detectFaces(img)
            print("image \(img.width)x\(img.height)")
            print("faces \(faces.count)")
            for (i, f) in faces.enumerated() {
                print("  face[\(i)] landmarks=\(f.landmarks.count) "
                    + "bboxArea=\(String(format: "%.4f", f.bboxArea))")
            }
            if let s = try det.segment(img) {
                let on = s.person.reduce(0) { $0 + ($1 > 0.5 ? 1 : 0) }
                let pct = 100 * Double(on) / Double(max(1, s.person.count))
                print("segmentation \(s.width)x\(s.height) person=\(String(format: "%.1f%%", pct))")
            } else {
                print("segmentation none")
            }
            return 0
        } catch {
            fputs("detect failed: \(error)\n", stderr); return 1
        }
    }
}
#endif
