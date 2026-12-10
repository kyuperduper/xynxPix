// `xynxpix-pro render <in> <out> [--key value ...]` — run the equivalent
// reimplementation pipeline on an image file and save the result. Uses the
// CPU NullDetector (no MediaPipe in the CLI build), so face-driven warp/masks
// are inert here; the global grade, background, studio light, vignette and
// grain all apply. The iOS/macOS app target supplies MediaPipeDetector for the
// full face pipeline.

#if canImport(Metal)
import Foundation
import CoreGraphics
import ImageIO

enum RenderCommand {
    /// Global grade keys accepted as --flags (same names as the web UI).
    static let globalKeys = [
        "exposure", "contrast", "highlights", "shadows", "temperature", "tint",
        "saturation", "clarity", "vignette", "grain",
        "bgBlur", "bgDim", "bgClean", "studioLight", "studioDir", "clothesSmooth",
        "glow", "lensBlur", "bodySkinSmooth", "hairGlossGlobal", "studioBlendMode",
        "pyramidBlemish",
    ]

    static func run(_ args: [String]) -> Int32 {
        guard args.count >= 2 else {
            fputs("usage: xynxpix-pro render <in> <out> [--exposure N] [--grain N] ...\n", stderr)
            return 2
        }
        let inPath = args[0], outPath = args[1]

        var globals: [String: Double] = [:]
        var i = 2
        while i < args.count {
            let a = args[i]
            guard a.hasPrefix("--"), i + 1 < args.count, let v = Double(args[i + 1]) else {
                fputs("bad flag near: \(a)\n", stderr); return 2
            }
            let key = String(a.dropFirst(2))
            guard globalKeys.contains(key) else { fputs("unknown flag: \(a)\n", stderr); return 2 }
            globals[key] = v
            i += 2
        }

        guard let image = loadImage(inPath) else {
            fputs("cannot read image: \(inPath)\n", stderr); return 1
        }
        do {
            let pipeline = try Pipeline()
            var params = PipelineParams()
            params.globals = globals
            params.pyramidBlemish = globals["pyramidBlemish"] ?? 0
            // Detector selection (debug envs):
            //   XYNX_ONNX       — MediaPipe models via ONNX Runtime (478 mesh + multiclass seg)
            //   XYNX_VISION     — real Apple Vision face + person segmentation
            //   XYNX_SYNTH_FACE — one synthetic centered face (no detection)
            //   (neither)       — NullDetector (global grade only)
            let env = ProcessInfo.processInfo.environment
            var detector: PortraitDetecting = NullDetector()
            #if canImport(ORTShim)
            if env["XYNX_ONNX"] != nil {
                do { detector = try OnnxDetector() }
                catch { fputs("onnx detector init failed: \(error)\n", stderr); return 1 }
            }
            #endif
            #if canImport(Vision)
            if detector is NullDetector, env["XYNX_VISION"] != nil { detector = VisionDetector() }
            #endif
            if detector is NullDetector, env["XYNX_SYNTH_FACE"] != nil {
                detector = SyntheticDetector()
            }
            if !(detector is NullDetector) {
                // XYNX_FACE_WARP / XYNX_FACE_RETOUCH = "key=v,key=v" override the demo set.
                func parse(_ s: String?) -> [String: Double]? {
                    guard let s else { return nil }
                    var d: [String: Double] = [:]
                    for kv in s.split(separator: ",") {
                        let p = kv.split(separator: "=")
                        if p.count == 2, let v = Double(p[1]) { d[String(p[0])] = v }
                    }
                    return d
                }
                params.facesWarp = [parse(env["XYNX_FACE_WARP"])
                    ?? ["jawline": 40, "eyeSize": 30, "smile": 25]]
                params.facesRetouch = [parse(env["XYNX_FACE_RETOUCH"])
                    ?? ["skinSmooth": 60, "blemishRemove": 50, "teethWhite": 40, "lipMakeup": 60]]
            }
            let out = try pipeline.process(image, detector: detector, params: params)
            guard saveImage(out, outPath) else {
                fputs("cannot write image: \(outPath)\n", stderr); return 1
            }
            print("rendered \(image.width)x\(image.height) -> \(outPath)")
            return 0
        } catch {
            fputs("render failed: \(error)\n", stderr)
            return 1
        }
    }

    static func loadImage(_ path: String) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func saveImage(_ image: CGImage, _ path: String) -> Bool {
        let lower = path.lowercased()
        let type = (lower.hasSuffix("jpg") || lower.hasSuffix("jpeg")) ? "public.jpeg" : "public.png"
        guard let dest = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: path) as CFURL, type as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }
}

/// Debug detector: one synthetic frontal face (478 landmarks on a rough oval).
/// Not anatomically exact — it exercises the mask + face-retouch path when no
/// MediaPipe detector is present (CLI). Enabled by XYNX_SYNTH_FACE.
struct SyntheticDetector: PortraitDetecting {
    func detectFaces(_ image: CGImage) throws -> [DetectedFace] {
        var raw = [(x: Double, y: Double, z: Double)](repeating: (0.5, 0.46, 0), count: 478)
        func set(_ i: Int, _ x: Double, _ y: Double) { if i < raw.count { raw[i] = (x, y, 0) } }
        func ellipse(_ idx: [Int], _ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, _ start: Double = -.pi / 2) {
            for (k, i) in idx.enumerated() {
                let a = start + 2 * Double.pi * Double(k) / Double(max(1, idx.count))
                set(i, cx + rx * cos(a), cy + ry * sin(a))
            }
        }
        ellipse(Warp.LM.FACE_OVAL, 0.5, 0.46, 0.17, 0.23)
        ellipse(Warp.LM.LEFT_EYE, 0.42, 0.42, 0.035, 0.018)
        ellipse(Warp.LM.RIGHT_EYE, 0.58, 0.42, 0.035, 0.018)
        for (k, i) in Warp.LM.LEFT_BROW.enumerated() { set(i, 0.37 + 0.09 * Double(k) / 9, 0.37) }
        for (k, i) in Warp.LM.RIGHT_BROW.enumerated() { set(i, 0.54 + 0.09 * Double(k) / 9, 0.37) }
        ellipse(Warp.LM.LIPS_OUTER, 0.5, 0.62, 0.06, 0.03)
        ellipse(Warp.LM.LIPS_INNER, 0.5, 0.62, 0.045, 0.018)
        let singles: [(Int, Double, Double)] = [
            (234, 0.33, 0.46), (454, 0.67, 0.46), (10, 0.5, 0.23), (152, 0.5, 0.69),
            (33, 0.385, 0.42), (133, 0.455, 0.42), (263, 0.545, 0.42), (362, 0.615, 0.42),
            (13, 0.5, 0.605), (14, 0.5, 0.635), (78, 0.44, 0.62), (308, 0.56, 0.62),
            (129, 0.46, 0.52), (358, 0.54, 0.52), (61, 0.43, 0.62), (291, 0.57, 0.62),
            (168, 0.5, 0.40), (6, 0.5, 0.42), (144, 0.42, 0.45), (373, 0.58, 0.45),
            (50, 0.40, 0.55), (280, 0.60, 0.55),
        ]
        for (i, x, y) in singles { set(i, x, y) }
        return Detection.makeFace(raw).map { [$0] } ?? []
    }
    func detectPose(_ image: CGImage) throws -> PoseResult? { nil }
    func segment(_ image: CGImage) throws -> SegmentationMask? { nil }
}
#endif
