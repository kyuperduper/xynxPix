// The native studio develops the *sensor data* of a recognized RAW original.
// Never silently substitute ImageIO's first (possibly embedded JPEG) image.
#if os(macOS)
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum RAWPhotoDevelopment {
    /// Describes the geometry and decoder only. Not an edit or identity record.
    struct Recipe: Codable, Equatable, Sendable {
        let schema: Int
        let identifierHint: String?
        let decoder: String
        let orientation: UInt32
        let width: Int
        let height: Int
    }

    enum Issue: LocalizedError {
        case unsupported, geometry, tooLarge, fileTooLarge, invalidRecipe, decoderUnavailable, render

        var errorDescription: String? {
            switch self {
            case .unsupported: return "이 Mac의 RAW 현상기가 이 파일을 열 수 없습니다. 손상, 카메라·파일 형식 지원 여부를 확인해 주세요."
            case .geometry: return "RAW의 전체 해상도 또는 방향을 확인할 수 없습니다. 미리보기로 대체하지 않았습니다."
            case .tooLarge: return "이 RAW의 크기가 지원 범위(최대 8천만 픽셀)를 넘습니다."
            case .fileTooLarge: return "512 MiB를 넘는 RAW 원본은 열 수 없습니다."
            case .invalidRecipe: return "저장된 RAW 현상 정보가 맞지 않습니다."
            case .decoderUnavailable: return "이전 작업에 사용한 RAW 현상기가 이 Mac에 없어 복구할 수 없습니다."
            case .render: return "RAW 원본을 현상하지 못했습니다. 내장 JPEG로 대체하지 않았습니다."
            }
        }
    }

    // Extensions are a safety signal even for damaged, not-yet-supported or
    // TIFF-container camera RAW that ImageIO does not identify as RAW.
    private static let rawExtensions: Set<String> = [
        "3fr","ari","arw","bay","cap","cr2","cr3","crw","dcr","dng","erf","fff",
        "iiq","k25","kdc","mdc","mef","mos","mrw","nef","nrw","orf","pef","pxn",
        "raf","raw","rwl","rw2","sr2","srf","srw","x3f"
    ]
    static let maximumBytes: Int64 = 512 * 1024 * 1024
    private static let maximumPixels = 80_000_000
    static let maximumTIFFPixels = 32_000_000
    private static let maximumSide = 16_384
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func hasRAWExtension(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return rawExtensions.contains(ext) || (UTType(filenameExtension: ext)?.conforms(to: .rawImage) ?? false)
    }

    /// nil means this is not a RAW candidate; a RAW candidate never falls back
    /// to generic raster decode when the dedicated decoder refuses it.
    static func developIfRAW(_ bytes: Data, named url: URL) throws -> (image: CGImage, recipe: Recipe)? {
        let source = CGImageSourceCreateWithData(bytes as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary)
        let mediaType = source.flatMap { CGImageSourceGetType($0) }.map { $0 as String }
        let declared = mediaType.flatMap { UTType($0) }
        let recognized = declared?.conforms(to: .rawImage) ?? false
        guard recognized || hasRAWExtension(url) else { return nil }
        // Skip coincidental file extensions on actual generic JPEG/PNG/HEIF,
        // but permit TIFF containers that CIRAWFilter itself identifies as RAW.
        if !recognized, let declared,
           declared.conforms(to: .jpeg) || declared.conforms(to: .png) ||
           declared.conforms(to: .heic) || declared.conforms(to: .gif) {
            throw Issue.unsupported
        }
        let extType = UTType(filenameExtension: url.pathExtension.lowercased())
        let hint = recognized ? mediaType : (extType?.conforms(to: .rawImage) == true ? extType?.identifier : nil)
        return try develop(bytes, hint: hint, recipe: nil)
    }

    static func restore(_ bytes: Data, recipe: Recipe) throws -> CGImage {
        try develop(bytes, hint: recipe.identifierHint, recipe: recipe).image
    }

    private static let preciseContext = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAf])

    // Apply the same pointwise equations as the Metal preview on *encoded*
    // Display P3 samples, but hold native RAW precision through the graph.
    // An unavailable kernel or conversion aborts — it never exports unedited.
    private static let gradeKernel = CIColorKernel(source: """
        \(StudioPointGrade.kernelFunctions(rgb: "vec3"))
        kernel vec4 originalGrade(__sample pixel, vec4 a, vec4 b, float blacks) {
            // No clamp before the grade: values above 1.0 from the developer
            // carry highlight detail that a negative exposure can bring back.
            vec3 rgb = studio_white_exposure(max(pixel.rgb, vec3(0.0)), a.x, a.y, a.z);
            rgb = studio_sat_contrast(rgb, a.w, b.x);
            rgb = studio_endpoints(rgb, b.y, b.z, b.w, blacks);
            return vec4(clamp(rgb, 0.0, 1.0), 1.0);
        }
        """)

    private static func apply(_ grade: StudioPointGrade.Sliders, to image: CIImage,
                              profile: CGColorSpace) throws -> CIImage {
        guard grade != .identity else { return image }
        let n = StudioPointGrade.normalized
        let a = CIVector(x: CGFloat(n(grade.temperature)), y: CGFloat(n(grade.tint)),
                         z: CGFloat(StudioPointGrade.exposureStops(grade.exposure)), w: CGFloat(n(grade.saturation)))
        let b = CIVector(x: CGFloat(n(grade.contrast)), y: CGFloat(n(grade.highlights)),
                         z: CGFloat(n(grade.shadows)), w: CGFloat(n(grade.whites)))
        guard let encoded = image.matchedFromWorkingSpace(to: profile),
              let output = gradeKernel?.apply(extent: image.extent, arguments: [encoded, a, b, n(grade.blacks)]),
              let result = output.matchedToWorkingSpace(from: profile), result.extent == image.extent else {
            throw NativeRawTIFF.Issue.grade
        }
        // Declare known opacity so ImageIO emits three RGB channels, not
        // a fourth identical alpha channel from the generic CI kernel.
        return result.settingAlphaOne(in: image.extent)
    }

    static func renderTIFF(_ bytes: Data, recipe: Recipe,
                           grade: StudioPointGrade.Sliders = .identity) throws -> CGImage {
        try renderTIFF(bytes, plan: .init(recipe: recipe, grade: grade, crop: CropTransform(), protection: []))
    }

    static func renderTIFF(_ bytes: Data, plan: NativeRawTIFF.Plan) throws -> CGImage {
        try plan.validate()
        let recipe = plan.recipe
        guard let profile = CGColorSpace(name: CGColorSpace.displayP3) else { throw NativeRawTIFF.Issue.precision }
        let frame = try decoded(bytes, hint: recipe.identifierHint, recipe: recipe)
        // A negative exposure is applied by the RAW developer itself, on sensor
        // data before its tone curve, so clipped-looking highlights come back.
        // Positive exposure stays in the shared point grade so mid-tones match
        // the 8-bit preview, which is developed once at exposure 0.
        let decoderStops = min(0, StudioPointGrade.exposureStops(plan.grade.exposure))
        let developed: (output: CIImage, recipe: Recipe)
        if decoderStops < 0 {
            developed = try decoded(bytes, hint: recipe.identifierHint, recipe: recipe, exposure: decoderStops)
        } else {
            developed = frame
        }
        let kernelGrade = decoderStops < 0 ? plan.grade.withExposure(0) : plan.grade
        func native16(_ image: CIImage) throws -> CGImage {
            guard let rgb = preciseContext.createCGImage(image, from: frame.output.extent, format: .RGBA16, colorSpace: profile),
                  rgb.bitsPerComponent == 16, rgb.width == recipe.width, rgb.height == recipe.height else {
                throw NativeRawTIFF.Issue.precision
            }
            return rgb
        }
        // Re-develop pinned sensor data; no 8-bit preview enters this path.
        // Do the same source-space restore as the ordinary renderer, but copy
        // protected core uint16 samples exactly. Apply geometry afterwards.
        let graded = try native16(apply(kernelGrade, to: developed.output, profile: profile))
        let protected: CGImage
        if !plan.protection.isEmpty && plan.grade != .identity {
            let unretouched = try native16(frame.output)
            protected = try RAW16Raster.restore(plan.protection, original: unretouched, edited: graded)
        } else {
            protected = graded
        }
        return try RAW16Raster.crop(protected, by: plan.crop)
    }

    static func supportsTIFFDimensions(_ recipe: Recipe) -> Bool {
        recipe.width > 0 && recipe.height > 0 && recipe.width <= maximumTIFFPixels / recipe.height
    }

    private static func develop(_ bytes: Data, hint: String?, recipe: Recipe?) throws -> (image: CGImage, recipe: Recipe) {
        let frame = try decoded(bytes, hint: hint, recipe: recipe)
        // The editor's regular preview and edited JPEG/PNG/HEIC output remain 8-bit.
        guard let raster = context.createCGImage(frame.output, from: frame.output.extent, format: .RGBA8,
                                                 colorSpace: ColorManagement.displayP3),
              raster.width == frame.recipe.width, raster.height == frame.recipe.height,
              raster.bitsPerComponent == 8 else { throw Issue.render }
        return (raster, frame.recipe)
    }

    private static func decoded(_ bytes: Data, hint: String?, recipe: Recipe?,
                                exposure: Float = 0) throws -> (output: CIImage, recipe: Recipe) {
        guard Int64(bytes.count) <= maximumBytes else { throw Issue.fileTooLarge }
        if let recipe {
            guard recipe.schema == 1, !recipe.decoder.isEmpty,
                  (1...8).contains(recipe.orientation),
                  (recipe.identifierHint?.utf8.count ?? 0) <= 128 else { throw Issue.invalidRecipe }
            try validateSize(width: recipe.width, height: recipe.height)
        }
        guard let filter = CIRAWFilter(imageData: bytes, identifierHint: hint),
              !filter.supportedDecoderVersions.isEmpty else {
            throw recipe == nil ? Issue.unsupported : Issue.decoderUnavailable
        }
        if let recipe {
            guard let decoder = filter.supportedDecoderVersions.first(where: { $0.rawValue == recipe.decoder }),
                  let orientation = CGImagePropertyOrientation(rawValue: recipe.orientation) else {
                throw Issue.decoderUnavailable
            }
            filter.decoderVersion = decoder
            filter.orientation = orientation
        }
        guard filter.supportedDecoderVersions.contains(filter.decoderVersion) else {
            throw recipe == nil ? Issue.unsupported : Issue.decoderUnavailable
        }
        filter.isDraftModeEnabled = false
        filter.scaleFactor = 1.0
        filter.exposure = exposure
        // Keep active-frame geometry stable for source-coordinate edits; lens
        // profiles and Lightroom recipes are explicitly outside this path.
        filter.isLensCorrectionEnabled = false
        filter.isGamutMappingEnabled = true

        let native = filter.nativeSize
        guard let nw = Int(exactly: native.width), let nh = Int(exactly: native.height),
              nw > 0, nh > 0 else { throw Issue.geometry }
        let swap = (5...8).contains(filter.orientation.rawValue)
        let w = swap ? nh : nw
        let h = swap ? nw : nh
        try validateSize(width: w, height: h)
        let resultRecipe = Recipe(schema: 1, identifierHint: hint, decoder: filter.decoderVersion.rawValue,
                                  orientation: filter.orientation.rawValue, width: w, height: h)
        if let recipe, recipe != resultRecipe { throw Issue.geometry }

        guard let output = filter.outputImage else { throw Issue.render }
        let extent = output.extent
        guard !extent.isNull, !extent.isInfinite, extent.origin.x.isFinite, extent.origin.y.isFinite,
              extent.width == CGFloat(w), extent.height == CGFloat(h) else { throw Issue.geometry }
        return (output, resultRecipe)
    }

    private static func validateSize(width: Int, height: Int) throws {
        guard width > 0, height > 0 else { throw Issue.geometry }
        guard width <= maximumSide, height <= maximumSide, width <= maximumPixels / height else {
            throw Issue.tooLarge
        }
    }
}
#endif
