// Compile only with the production native RAW/writer sources. The separate
// TIFF reader in the acceptance instructions inspects the published bytes.
import CoreGraphics
import Foundation
import ImageIO

@main enum NativeRawTIFFSmoke {
    enum Failure: Error { case expected(String) }

    static func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try value() else { throw Failure.expected(label) }
        print("PASS \(label)")
    }

    static func rejects(_ label: String, _ run: () throws -> Void) throws {
        do { try run() } catch { print("PASS rejects \(label)"); return }
        throw Failure.expected("expected rejection: \(label)")
    }

    static func main() throws {
        guard CommandLine.arguments.count == 3 else { throw Failure.expected("fixture input and separate output directory") }
        let input = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)

        for (name, width, height) in [("bayer-ramp", 768, 512), ("bayer-portrait", 512, 768)] {
            let source = input.appendingPathComponent(name + ".dng")
            let bytes = try Data(contentsOf: source)
            guard let baseline = try RAWPhotoDevelopment.developIfRAW(bytes, named: source) else {
                throw Failure.expected("recognized synthetic DNG")
            }
            try NativeRawTIFF.validateSelection(approvedCount: 1, batch: false, recipe: baseline.recipe, carriesEdits: false)
            let rgb = try RAWPhotoDevelopment.renderTIFF(bytes, recipe: baseline.recipe)
            try check(rgb.width == width && rgb.height == height && rgb.bitsPerComponent == 16 &&
                      baseline.image.bitsPerComponent == 8, name + " true native geometry and distinct depth")
            let item = SafeDelivery.Source(id: UUID(), fileName: source.lastPathComponent, originalURL: source)
            guard let entry = try SafeDelivery.plan(sources: [item], destination: output, suffix: "-rgb16",
                                                   fileExtension: "tiff", reservingOriginalURLs: [source]).first else {
                throw Failure.expected("planned TIFF")
            }
            try rejects("8-bit raster as high precision") { _ = try SafeDelivery.write(baseline.image, to: entry, type: "public.tiff", quality: 1) }
            try rejects("source metadata in TIFF") { _ = try SafeDelivery.write(rgb, to: entry, type: "public.tiff", quality: 1, metadata: .original) }
            try check(try SafeDelivery.evidence(for: entry, expected: nil) == .absent, "no partial TIFF on rejection")
            var intent: SafeDelivery.Fingerprint?
            _ = try SafeDelivery.write(rgb, to: entry, type: "public.tiff", quality: 1) { hash in
                try check(try SafeDelivery.evidence(for: entry, expected: hash) == .absent, "hash before exclusive publish")
                intent = hash
            }
            guard let intent else { throw Failure.expected("missing recovery evidence") }
            try check(try SafeDelivery.evidence(for: entry, expected: intent) == .verified, "final bytes match hash")
            try rejects("overwriting an already written TIFF") { _ = try SafeDelivery.write(rgb, to: entry, type: "public.tiff", quality: 1) }
            try check(try Data(contentsOf: source) == bytes, "original untouched")
            if name == "bayer-ramp" {
                try rejects("unapproved source") { try NativeRawTIFF.validateSelection(approvedCount: 0, batch: false, recipe: baseline.recipe, carriesEdits: false) }
                try rejects("batch even with one approved photo") { try NativeRawTIFF.validateSelection(approvedCount: 1, batch: true, recipe: baseline.recipe, carriesEdits: false) }
                try rejects("edited photo") { try NativeRawTIFF.validateSelection(approvedCount: 1, batch: false, recipe: baseline.recipe, carriesEdits: true) }
                try rejects("missing RAW recipe") { try NativeRawTIFF.validateSelection(approvedCount: 1, batch: false, recipe: nil, carriesEdits: false) }
                let tooLarge = RAWPhotoDevelopment.Recipe(schema: 1, identifierHint: baseline.recipe.identifierHint,
                    decoder: baseline.recipe.decoder, orientation: 1, width: 8000, height: 6000)
                try rejects("unsupported dimensions") { try NativeRawTIFF.validateSelection(approvedCount: 1, batch: false, recipe: tooLarge, carriesEdits: false) }
                let malformed = try Data(contentsOf: input.appendingPathComponent("truncated-sensor.dng"))
                try rejects("damaged original, no embedded-preview fallback") { _ = try RAWPhotoDevelopment.renderTIFF(malformed, recipe: baseline.recipe) }

                // 8-bit control container used ONLY by the synthetic precision
                // comparison. Not an allowed production TIFF writer input.
                let control = output.appendingPathComponent("reference-8bit-only.tiff")
                guard let dest = CGImageDestinationCreateWithURL(control as CFURL, "public.tiff" as CFString, 1, nil) else {
                    throw Failure.expected("8-bit comparison control")
                }
                CGImageDestinationAddImage(dest, baseline.image, [
                    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]
                ] as CFDictionary)
                try check(CGImageDestinationFinalize(dest), "8-bit comparison control")

                let png = try SafeDelivery.plan(sources: [item], destination: output, suffix: "-existing-flow",
                                                fileExtension: "png")[0]
                let pngURL = try SafeDelivery.write(baseline.image, to: png, type: "public.png", quality: 1)
                let req = CGImageSourceCreateWithURL(pngURL as CFURL, nil)
                let decoded = req.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                try check(decoded?.bitsPerComponent == 8 && decoded?.width == width, "existing PNG path remains 8-bit")
            }
        }
    }
}
