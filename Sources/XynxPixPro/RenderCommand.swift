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
            let out = try pipeline.process(image, params: params)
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
#endif
