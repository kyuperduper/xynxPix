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
            let captured = try LocalProjectStore.captureSourceWithData(source)
            guard let baseline = try RAWPhotoDevelopment.developIfRAW(captured.data, named: source) else {
                throw Failure.expected("recognized synthetic DNG")
            }
            var pinned = captured.reference
            pinned.rawDevelopment = baseline.recipe
            let checkpoint = try JSONEncoder().encode(pinned)
            let restored = try JSONDecoder().decode(LocalProjectStore.SourceReference.self, from: checkpoint)
            let bytes = try LocalProjectStore.readVerifiedSource(restored)
            try check(restored.rawDevelopment == baseline.recipe && bytes == captured.data,
                      name + " reopened source recipe and SHA-256")
            _ = try NativeRawTIFF.plan(approvedCount: 1, batch: false, recipe: baseline.recipe, globals: [:], carriesOtherEdits: false)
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
            let globals: [String: Double] = [
                "exposure": 7, "contrast": -18, "temperature": 12, "tint": -7,
                "saturation": -24, "highlights": -34, "shadows": 14, "whites": -7, "blacks": 9
            ]
            let editedPlan = try NativeRawTIFF.plan(approvedCount: 1, batch: false, recipe: baseline.recipe,
                                                   globals: globals, carriesOtherEdits: false)
            let edited = try RAWPhotoDevelopment.renderTIFF(bytes, recipe: editedPlan.recipe, grade: editedPlan.grade)
            let editedEntry = try SafeDelivery.plan(sources: [item], destination: output, suffix: "-edited-rgb16",
                                                    fileExtension: "tiff", reservingOriginalURLs: [source])[0]
            var editedIntent: SafeDelivery.Fingerprint?
            let editedURL = try SafeDelivery.write(edited, to: editedEntry, type: "public.tiff", quality: 1) { hash in
                try check(try SafeDelivery.evidence(for: editedEntry, expected: hash) == .absent,
                          "edited TIFF lookup is empty before exclusive publish")
                try LocalProjectStore.verifySource(restored)
                editedIntent = hash
            }
            guard let editedIntent else { throw Failure.expected("missing edited receipt evidence") }
            let reopened = try SafeDelivery.resumeEntry(source: item, destination: output,
                identity: editedEntry.destinationIdentity, name: editedEntry.fixedName, ext: "tiff")
            try check(try SafeDelivery.evidence(for: reopened, expected: editedIntent) == .verified,
                      "edited TIFF receipt is verifiable on reopen")
            try rejects("overwriting approved edited TIFF") {
                _ = try SafeDelivery.write(edited, to: reopened, type: "public.tiff", quality: 1)
            }
            try check(edited.bitsPerComponent == 16 && edited.width == width && edited.height == height,
                      name + " edited output remains native 16-bit")
            try check(try Data(contentsOf: editedURL) != Data(contentsOf: entry.outputURL), "actual pixel edit, not baseline fallback")
            try check(try Data(contentsOf: source) == bytes, "original untouched through edited delivery")
            if name == "bayer-ramp" {
                try rejects("unapproved source") { _ = try NativeRawTIFF.plan(approvedCount: 0, batch: false, recipe: baseline.recipe, globals: [:], carriesOtherEdits: false) }
                try rejects("batch even with one approved photo") { _ = try NativeRawTIFF.plan(approvedCount: 1, batch: true, recipe: baseline.recipe, globals: [:], carriesOtherEdits: false) }
                try rejects("spatial edit or protection") { _ = try NativeRawTIFF.plan(approvedCount: 1, batch: false, recipe: baseline.recipe, globals: [:], carriesOtherEdits: true) }
                try rejects("unsupported nonzero effect mixed with valid edits") {
                    _ = try NativeRawTIFF.plan(approvedCount: 1, batch: false, recipe: baseline.recipe,
                                               globals: ["exposure": 8, "clarity": 1], carriesOtherEdits: false)
                }
                try rejects("nonfinite or out-of-range grade") {
                    _ = try NativeRawTIFF.plan(approvedCount: 1, batch: false, recipe: baseline.recipe,
                                               globals: ["contrast": .infinity, "tint": 101], carriesOtherEdits: false)
                }
                try rejects("an explicitly resized RAW delivery") {
                    _ = try NativeRawTIFF.plan(approvedCount: 1, batch: false, recipe: baseline.recipe,
                                               globals: globals, carriesOtherEdits: false, resolution: 1600)
                }
                let zero = try NativeRawTIFF.plan(approvedCount: 1, batch: false, recipe: baseline.recipe,
                                                  globals: ["clarity": 0, "exposure": 0], carriesOtherEdits: false)
                try check(zero.grade == .identity, "reset sliders restore exact no-edit mode")
                try rejects("missing RAW recipe") { _ = try NativeRawTIFF.plan(approvedCount: 1, batch: false, recipe: nil, globals: [:], carriesOtherEdits: false) }
                let tooLarge = RAWPhotoDevelopment.Recipe(schema: 1, identifierHint: baseline.recipe.identifierHint,
                    decoder: baseline.recipe.decoder, orientation: 1, width: 8000, height: 6000)
                try rejects("unsupported dimensions") { _ = try NativeRawTIFF.plan(approvedCount: 1, batch: false, recipe: tooLarge, globals: [:], carriesOtherEdits: false) }
                let syntheticCopy = output.appendingPathComponent("changed-copy.dng")
                try bytes.write(to: syntheticCopy, options: .withoutOverwriting)
                var copyReference = try LocalProjectStore.captureSource(syntheticCopy)
                copyReference.rawDevelopment = baseline.recipe
                var changed = bytes
                changed[changed.count - 1] ^= 1
                try changed.write(to: syntheticCopy, options: .atomic)
                try rejects("same-sized changed RAW at the same path") {
                    _ = try LocalProjectStore.readVerifiedSource(copyReference)
                }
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
