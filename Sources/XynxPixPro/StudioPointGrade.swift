import Foundation

/// Pointwise, SDR Display P3 grade shared by the standard Metal renderer and
/// original-sensor TIFF output. Values are in the studio's slider units.
enum StudioPointGrade {
    /// The spatial/portrait renderer is not a substitute for these equations.
    /// New controls are not automatically safe to deliver in RAW16.
    struct Sliders: Codable, Equatable, Sendable {
        static let keys: Set<String> = [
            "temperature", "tint", "exposure", "saturation", "contrast",
            "highlights", "shadows", "whites", "blacks"
        ]

        let temperature, tint, exposure, saturation, contrast, highlights, shadows, whites, blacks: Double

        init?(_ globals: [String: Double]) {
            guard globals.allSatisfy({ key, value in
                value.isFinite && (value == 0 || (Self.keys.contains(key) && (-100...100).contains(value)))
            }) else { return nil }
            temperature = globals["temperature"] ?? 0
            tint = globals["tint"] ?? 0
            exposure = globals["exposure"] ?? 0
            saturation = globals["saturation"] ?? 0
            contrast = globals["contrast"] ?? 0
            highlights = globals["highlights"] ?? 0
            shadows = globals["shadows"] ?? 0
            whites = globals["whites"] ?? 0
            blacks = globals["blacks"] ?? 0
        }

        var isValid: Bool {
            [temperature, tint, exposure, saturation, contrast, highlights, shadows, whites, blacks]
                .allSatisfy { (-100...100).contains($0) }
        }

        static let identity = Sliders([:])!
    }

    static func normalized(_ value: Double?) -> Float { Float((value ?? 0) / 100) }
    static func exposureStops(_ value: Double?) -> Float { Float((value ?? 0) / 50) }

    /// These three stages remain separate so the main renderer can still apply
    /// dehaze/vibrance after exposure and spatial effects after the point grade.
    /// MSL and Core Image Kernel Language use different vector type names.
    static func kernelFunctions(rgb: String) -> String {
        """
        \(rgb) studio_white_exposure(\(rgb) col, float temp, float tint, float exposure) {
            col.r += temp * 0.16;
            col.b -= temp * 0.16;
            col.g += tint * 0.10;
            col.r -= tint * 0.05;
            col.b -= tint * 0.05;
            return col * exp2(exposure);
        }
        \(rgb) studio_sat_contrast(\(rgb) col, float sat, float contrast) {
            float lg = dot(col, \(rgb)(0.2126, 0.7152, 0.0722));
            col = mix(\(rgb)(lg), col, clamp(1.0 + sat, 0.0, 2.0));
            return (col - 0.42) * (1.0 + contrast * 0.65) + 0.42;
        }
        \(rgb) studio_endpoints(\(rgb) col, float highlights, float shadows, float whites, float blacks) {
            float lg2 = dot(col, \(rgb)(0.2126, 0.7152, 0.0722));
            col += highlights * smoothstep(0.5, 1.0, lg2) * 0.28;
            col += shadows * (1.0 - smoothstep(0.0, 0.5, lg2)) * 0.22;
            col += whites * smoothstep(0.72, 1.0, lg2) * 0.24;
            col += blacks * (1.0 - smoothstep(0.0, 0.28, lg2)) * 0.20;
            return col;
        }
        """
    }
}
