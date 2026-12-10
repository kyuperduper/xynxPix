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
        req.qualityLevel = .balanced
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

        // Full-face oval (Vision has no forehead contour): synthesize from the
        // bounding box, extended slightly for forehead + chin.
        let ovalCx = Double(bb.midX)
        let ovalCy = 1.0 - Double(bb.midY)
        let ovalRx = Double(bb.size.width) * 0.52
        let ovalRy = Double(bb.size.height) * 0.60
        ellipse(Warp.LM.FACE_OVAL, cx: ovalCx, cy: ovalCy, rx: ovalRx, ry: ovalRy)
        ellipse(Warp.LM.TEMPLE, cx: ovalCx, cy: ovalCy, rx: ovalRx * 0.96, ry: ovalRy * 0.9)

        // Feature groups from real Vision regions.
        place(Warp.LM.JAW, contour, closed: false)
        place(Warp.LM.LEFT_EYE, eyeImgLeft, closed: true)
        place(Warp.LM.RIGHT_EYE, eyeImgRight, closed: true)
        place(Warp.LM.LEFT_BROW, browImgLeft, closed: false)
        place(Warp.LM.RIGHT_BROW, browImgRight, closed: false)
        place(Warp.LM.LIPS_OUTER, outer, closed: true)
        place(Warp.LM.LIPS_INNER, inner, closed: true)
        place(Warp.LM.NOSE_BRIDGE, noseCrest, closed: false)
        place(Warp.LM.NOSE_ALAR, noseOutline, closed: false)

        // Key singles that faceMetrics / mask metrics read directly.
        if let l = contour.min(by: { $0.x < $1.x }) { set(234, l) }
        if let r = contour.max(by: { $0.x < $1.x }) { set(454, r) }
        if let chin = contour.max(by: { $0.y < $1.y }) { set(152, chin) }
        if let o = eyeImgLeft.min(by: { $0.x < $1.x }) { set(33, o) }
        if let i = eyeImgLeft.max(by: { $0.x < $1.x }) { set(133, i) }
        if let i = eyeImgRight.min(by: { $0.x < $1.x }) { set(362, i) }
        if let o = eyeImgRight.max(by: { $0.x < $1.x }) { set(263, o) }
        if let l = outer.min(by: { $0.x < $1.x }) { set(61, l); set(78, l) }
        if let r = outer.max(by: { $0.x < $1.x }) { set(291, r); set(308, r) }
        if !inner.isEmpty {
            let mx = inner.reduce(0.0) { $0 + $1.x } / Double(inner.count)
            if let top = inner.min(by: { $0.y < $1.y }) { set(13, LMPoint(mx, top.y)) }
            if let bot = inner.max(by: { $0.y < $1.y }) { set(14, LMPoint(mx, bot.y)) }
        }
        if let top = noseCrest.min(by: { $0.y < $1.y }) { set(168, top); set(6, top) }
        if let tip = noseCrest.max(by: { $0.y < $1.y }) { set(1, tip); set(4, tip) }

        return Detection.makeFace(raw)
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
        let det = VisionDetector()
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
