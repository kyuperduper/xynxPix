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

        var globals: [String: Double] {
            ["temperature": temperature, "tint": tint, "exposure": exposure, "saturation": saturation,
             "contrast": contrast, "highlights": highlights, "shadows": shadows,
             "whites": whites, "blacks": blacks]
        }

        /// The same grade with a different exposure (used when the RAW
        /// developer applies the exposure instead of the point grade).
        func withExposure(_ value: Double) -> Sliders {
            var values = globals
            values["exposure"] = value
            return Sliders(values) ?? self
        }
    }

    static func normalized(_ value: Double?) -> Float { Float((value ?? 0) / 100) }
    /// Slider 50 = +1 stop of linear light (2x photons), applied in
    /// `studio_white_exposure`; before Dec 2026 it doubled gamma-encoded values.
    static func exposureStops(_ value: Double?) -> Float { Float((value ?? 0) / 50) }

    /// These three stages remain separate so the main renderer can still apply
    /// dehaze/vibrance after exposure and spatial effects after the point grade.
    /// MSL and Core Image Kernel Language use different vector type names.
    static func kernelFunctions(rgb: String) -> String {
        """
        \(rgb) studio_to_linear(\(rgb) c) {
            c = max(c, \(rgb)(0.0));
            return mix(c / 12.92, pow((c + 0.055) / 1.055, \(rgb)(2.4)), step(\(rgb)(0.04045), c));
        }
        \(rgb) studio_to_encoded(\(rgb) c) {
            c = max(c, \(rgb)(0.0));
            return mix(c * 12.92, 1.055 * pow(c, \(rgb)(1.0 / 2.4)) - 0.055, step(\(rgb)(0.0031308), c));
        }
        // White balance and exposure act on linear light, as a camera would:
        // per-channel gains (normalised so a neutral grey keeps its brightness)
        // and a true power-of-two exposure. Black stays black, colours keep
        // their ratios, and values above 1.0 survive for highlight recovery.
        \(rgb) studio_white_exposure(\(rgb) col, float temp, float tint, float exposure) {
            \(rgb) lin = studio_to_linear(col);
            \(rgb) gain = \(rgb)(exp2(temp * 0.60 - tint * 0.18), exp2(tint * 0.35), exp2(-temp * 0.60 - tint * 0.18));
            gain = gain / dot(gain, \(rgb)(0.2126, 0.7152, 0.0722));
            return studio_to_encoded(lin * gain * exp2(exposure));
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
