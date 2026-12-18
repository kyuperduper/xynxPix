// Exercise the original-file check, Apple RAW path, protected uint16 merge,
// exact crop, ICC and production staged TIFF delivery. Only use scoped fixtures.
import CoreGraphics
import Foundation

@main enum RAW16ProtectedSmoke {
    enum Failure: Error { case invariant(String) }

    static func main() throws {
        guard CommandLine.arguments.count == 4 else { throw Failure.invariant("input RAW, output directory, group|camera") }
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let dest = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let group = CommandLine.arguments[3] == "group"
        let capture = try LocalProjectStore.captureSourceWithData(source)
        guard let decoded = try RAWPhotoDevelopment.developIfRAW(capture.data, named: source) else {
            throw Failure.invariant("original RAW not decoded")
        }
        var ref = capture.reference
        ref.rawDevelopment = decoded.recipe
        let raw = try LocalProjectStore.readVerifiedSource(ref)
        let item = SafeDelivery.Source(id: UUID(), fileName: source.lastPathComponent, originalURL: source)
        let grade = ["exposure": 17.0, "contrast": -12, "temperature": 14, "saturation": -23]
        // A rectangle (same shape as a detector region), a manual ellipse,
        // and a curved brush; first two intentionally overlap at their feather.
        let rect = try area(CGRect(x: 0.17, y: 0.27, width: 0.30, height: 0.31), as: .rectangle, feather: 0.22)
        let ellipse = try area(CGRect(x: 0.42, y: 0.30, width: 0.22, height: 0.26), as: .ellipse, feather: 0.27)
        guard let brush = ManualProtectionRegion(stroke: [.init(x: 0.71, y: 0.70), .init(x: 0.79, y: 0.58),
                                                            .init(x: 0.87, y: 0.68)], radius: 0.035, feather: 0.3),
              let stroke = SourceProtectionGeometry.region(brush) else { throw Failure.invariant("brush source geometry") }
        let masks = [rect, ellipse, stroke]
        var crop = CropTransform()
        crop.quarterTurns = 1; crop.flipH = true
        crop.cropX = 0.125; crop.cropY = 0.125; crop.cropW = 0.625; crop.cropH = 0.75

        func export(_ suffix: String, grade: [String: Double], masks: [SourceProtectionGeometry.Region] = [],
                    crop: CropTransform = .init()) throws {
            let plan = try NativeRawTIFF.plan(approvedCount: 1, batch: false, recipe: decoded.recipe, globals: grade,
                                              carriesOtherEdits: false, crop: crop, protection: masks)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let contents = try encoder.encode(plan)
            guard try JSONDecoder().decode(NativeRawTIFF.Plan.self, from: contents) == plan else {
                throw Failure.invariant("canonical receipt plan round-trip")
            }
            let start = Date()
            let frame = try autoreleasepool { try RAWPhotoDevelopment.renderTIFF(raw, plan: plan) }
            let entry = try SafeDelivery.plan(sources: [item], destination: dest, suffix: suffix, fileExtension: "tiff")[0]
            var proof: SafeDelivery.Fingerprint?
            _ = try SafeDelivery.write(frame, to: entry, type: "public.tiff", quality: 1) { hash in
                try LocalProjectStore.verifySource(ref)
                proof = hash
            }
            guard frame.bitsPerComponent == 16, let proof,
                  try SafeDelivery.evidence(for: entry, expected: proof) == .verified else {
                throw Failure.invariant("published output failed checks")
            }
            print("\(suffix): \(frame.width)x\(frame.height) RGB16, verified; \(String(format: "%0.3f", Date().timeIntervalSince(start))) seconds")
        }

        if group {
            // Four independently rendered files are compared pixel-for-pixel
            // with libtiff. No embedded previews or source camera assumptions.
            try export("-reference", grade: [:])
            try export("-outside", grade: grade)
            try export("-protected", grade: grade, masks: masks)
            try export("-crop", grade: grade, masks: masks, crop: crop)
            try export("-reference-crop", grade: [:], crop: crop)
            var unsafelyRotated = crop
            unsafelyRotated.rotationDegrees = 1
            do {
                _ = try NativeRawTIFF.plan(approvedCount: 1, batch: false, recipe: decoded.recipe,
                                           globals: grade, carriesOtherEdits: false, crop: unsafelyRotated, protection: masks)
                throw Failure.invariant("fine interpolation was accepted")
            } catch NativeRawTIFF.Issue.crop {}
        } else {
            try export("-protected", grade: grade, masks: masks, crop: crop)
        }
    }

    static func area(_ rect: CGRect, as shape: ManualProtectionShape, feather: Double) throws -> SourceProtectionGeometry.Region {
        guard let box = ManualProtectionRegion(unitRect: rect, shape: shape, feather: feather),
              let region = SourceProtectionGeometry.region(box) else { throw Failure.invariant("manual geometry") }
        return region
    }
}
