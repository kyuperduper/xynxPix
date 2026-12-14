// Non-destructive Crop, Rotate, Flip, AI Eye-Level Auto-Straighten,
// and ID / Passport Portrait Framing engine for XynxPixPro.

import Foundation
import CoreGraphics

enum CropAspect: String, CaseIterable, Identifiable, Codable {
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

struct CropTransform: Equatable, Codable {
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

    /// Compute exact roll angle (in degrees, clamped -20..20) to level the primary face's eye line.
    static func autoEyeLevelAngle(faces: [DetectedFace], imageWidth: Int, imageHeight: Int) -> Double {
        guard let primary = faces.first, primary.landmarks.count >= 400 else { return 0 }
        let m = Warp.faceMetrics(primary.landmarks)
        let w = Double(max(1, imageWidth)), h = Double(max(1, imageHeight))
        // Ensure left/right are ordered by image X
        let pL = m.eyeL.x <= m.eyeR.x ? m.eyeL : m.eyeR
        let pR = m.eyeL.x <= m.eyeR.x ? m.eyeR : m.eyeL
        let dx = (pR.x - pL.x) * w
        let dy = (pR.y - pL.y) * h
        guard abs(dx) > 1e-3 else { return 0 }
        // Positive dy means right eye is lower on screen -> rotate CCW (negative degrees) to level
        let deg = -atan2(dy, dx) * 180.0 / .pi
        return min(20.0, max(-20.0, deg))
    }

    /// Auto-center crop box on the primary face (ideal headroom for portrait or ID/passport).
    mutating func autoFramePortrait(faces: [DetectedFace], imageWidth: Int, imageHeight: Int, headshot: Bool) {
        guard let primary = faces.first, primary.landmarks.count >= 400,
              imageWidth > 0, imageHeight > 0 else {
            applyCenteredAspect(aspect, imageWidth: imageWidth, imageHeight: imageHeight)
            return
        }
        let bb = Warp.bbox(primary.landmarks)
        let w = Double(imageWidth), h = Double(imageHeight)
        let targetR = aspect.ratio ?? (w / h)
        let faceH = max(0.06, bb.h)
        // Headshot (ID / passport): face occupies ~42% of frame height; standard portrait: ~28%
        let desiredCropH = min(1.0, max(0.25, faceH / (headshot ? 0.42 : 0.30)))
        var desiredCropW = desiredCropH * targetR * (h / w)
        var finalH = desiredCropH
        if desiredCropW > 1.0 {
            desiredCropW = 1.0
            finalH = min(1.0, (w / targetR) / h)
        }
        let fcx = (bb.x0 + bb.x1) * 0.5
        // Place eyes (~y0 + 0.35*faceH) around 38% from top of cropped frame
        let eyeY = bb.y0 + faceH * 0.35
        let cy0 = eyeY - finalH * (headshot ? 0.40 : 0.35)
        cropW = max(0.1, min(1.0, desiredCropW))
        cropH = max(0.1, min(1.0, finalH))
        cropX = max(0.0, min(1.0 - cropW, fcx - cropW * 0.5))
        cropY = max(0.0, min(1.0 - cropH, cy0))
    }

    /// Apply rotation, flip, and normalized crop to a CGImage (high quality, zero distortion).
    static func apply(_ image: CGImage, transform t: CropTransform) -> CGImage {
        if t.isIdentity { return image }
        var cur = image

        // 1. Quarter turns (exact lossless 90-deg steps via Presets.orientImage)
        let q = ((t.quarterTurns % 4) + 4) % 4
        if q == 1 { cur = Presets.orientImage(cur, orientation: 6) }
        else if q == 2 { cur = Presets.orientImage(cur, orientation: 3) }
        else if q == 3 { cur = Presets.orientImage(cur, orientation: 8) }

        // 2. Flip H / V
        if t.flipH { cur = Presets.orientImage(cur, orientation: 2) }
        if t.flipV { cur = Presets.orientImage(cur, orientation: 4) }

        // 3. Fine straighten rotation with automatic inscribed zoom (eliminates black corner triangles)
        if abs(t.rotationDegrees) >= 0.05 {
            let w = cur.width, h = cur.height
            let rad = t.rotationDegrees * .pi / 180.0
            let absCos = abs(cos(rad)), absSin = abs(sin(rad))
            let fw = Double(w), fh = Double(h)
            // Inscribed scale factor so rotated image fills 100% of frame with no black wedges
            let scaleX = (fw * absCos + fh * absSin) / max(1.0, fw)
            let scaleY = (fw * absSin + fh * absCos) / max(1.0, fh)
            let fillScale = max(scaleX, scaleY)
            let cs = ColorManagement.workingSpace(for: cur)
            if let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.interpolationQuality = .high
                ctx.translateBy(x: CGFloat(fw * 0.5), y: CGFloat(fh * 0.5))
                ctx.scaleBy(x: CGFloat(fillScale), y: CGFloat(fillScale))
                // Negative angle in CG (y-up) matches visual clockwise positive degrees
                ctx.rotate(by: CGFloat(-rad))
                ctx.draw(cur, in: CGRect(x: -fw * 0.5, y: -fh * 0.5, width: fw, height: fh))
                if let rotated = ctx.makeImage() { cur = rotated }
            }
        }

        // 4. Normalized crop rect (top-left origin -> CGImage.cropping uses top-left origin!)
        if t.cropX > 0.001 || t.cropY > 0.001 || t.cropW < 0.999 || t.cropH < 0.999 {
            let cw = Double(cur.width), ch = Double(cur.height)
            let rx = max(0, min(cur.width - 1, Int((t.cropX * cw).rounded())))
            let ry = max(0, min(cur.height - 1, Int((t.cropY * ch).rounded())))
            let rw = max(4, min(cur.width - rx, Int((t.cropW * cw).rounded())))
            let rh = max(4, min(cur.height - ry, Int((t.cropH * ch).rounded())))
            if let cropped = cur.cropping(to: CGRect(x: rx, y: ry, width: rw, height: rh)) {
                cur = cropped
            }
        }
        return cur
    }
}
