// Shared crop and source geometry for standard and lossless orthogonal output.
import Foundation
import CoreGraphics

enum CropAspect: String, CaseIterable, Identifiable, Codable, Sendable {
    case original = "원본"
    case square   = "1:1"
    case ratio3x4 = "3:4"
    case ratio4x5 = "4:5"
    case ratio2x3 = "2:3"
    case ratio16x9 = "16:9"
    case idPhoto  = "증명사진"
    case passport = "여권(3.5:4.5)"
    var id: String { rawValue }

    /// Target width / height ratio (nil = keep source aspect).
    var ratio: Double? {
        switch self {
        case .original:  return nil
        case .square:    return 1.0
        case .ratio3x4:  return 3.0 / 4.0
        case .ratio4x5:  return 4.0 / 5.0
        case .ratio2x3:  return 2.0 / 3.0
        case .ratio16x9: return 16.0 / 9.0
        case .idPhoto:   return 3.0 / 4.0
        case .passport:  return 3.5 / 4.5
        }
    }

    var isHeadshotPreset: Bool {
        self == .idPhoto || self == .passport
    }
}

struct CropTransform: Equatable, Codable, Sendable {
    var aspect: CropAspect = .original
    var rotationDegrees: Double = 0      // fine straighten (-45..45)
    var quarterTurns: Int = 0            // 0..3 clockwise 90-degree turns
    var flipH: Bool = false
    var flipV: Bool = false
    /// Normalized crop rectangle (x, y, w, h in 0..1, top-left origin) applied AFTER rotation/flip.
    var cropX: Double = 0
    var cropY: Double = 0
    var cropW: Double = 1
    var cropH: Double = 1

    var isIdentity: Bool {
        aspect == .original &&
        abs(rotationDegrees) < 0.05 &&
        (quarterTurns % 4) == 0 &&
        !flipH && !flipV &&
        cropX <= 0.001 && cropY <= 0.001 && cropW >= 0.999 && cropH >= 0.999
    }

    mutating func reset() {
        self = CropTransform()
    }

    mutating func applyCenteredAspect(_ newAspect: CropAspect, imageWidth: Int, imageHeight: Int) {
        aspect = newAspect
        guard let targetR = newAspect.ratio, imageWidth > 0, imageHeight > 0 else {
            cropX = 0; cropY = 0; cropW = 1; cropH = 1
            return
        }
        let swap = (abs(quarterTurns) % 2) == 1
        let w = Double(swap ? imageHeight : imageWidth)
        let h = Double(swap ? imageWidth : imageHeight)
        let curR = w / max(1.0, h)
        if curR > targetR {
            let nw = targetR / curR
            cropW = nw; cropH = 1.0
            cropX = (1.0 - nw) * 0.5; cropY = 0
        } else {
            let nh = curR / targetR
            cropW = 1.0; cropH = nh
            cropX = 0; cropY = (1.0 - nh) * 0.5
        }
    }

    struct PixelRect: Equatable, Sendable {
        let x, y, width, height: Int
    }

    var hasCrop: Bool { cropX > 0.001 || cropY > 0.001 || cropW < 0.999 || cropH < 0.999 }
    var normalizedQuarterTurns: Int { (quarterTurns % 4 + 4) % 4 }

    func pixelRect(width: Int, height: Int) -> PixelRect? {
        guard width > 0, height > 0 else { return nil }
        if !hasCrop { return PixelRect(x: 0, y: 0, width: width, height: height) }
        guard let x = Int(exactly: (cropX * Double(width)).rounded()),
              let y = Int(exactly: (cropY * Double(height)).rounded()),
              let w = Int(exactly: (cropW * Double(width)).rounded()),
              let h = Int(exactly: (cropH * Double(height)).rounded()) else { return nil }
        let rx = max(0, min(width - 1, x))
        let ry = max(0, min(height - 1, y))
        return PixelRect(x: rx, y: ry, width: max(4, min(width - rx, w)), height: max(4, min(height - ry, h)))
    }

    /// RAW16 does not silently interpolate pixels across a protected boundary.
    func rawPixelRect(width: Int, height: Int) -> PixelRect? {
        guard rotationDegrees.isFinite, abs(rotationDegrees) < 0.05,
              (0...1).contains(cropX), (0...1).contains(cropY),
              cropW > 0, cropH > 0, cropX + cropW <= 1.000000001, cropY + cropH <= 1.000000001 else { return nil }
        let swapped = (normalizedQuarterTurns % 2) != 0
        let w = swapped ? height : width, h = swapped ? width : height
        guard let rect = pixelRect(width: w, height: h),
              rect.width <= w - rect.x, rect.height <= h - rect.y else { return nil }
        return rect
    }
}
