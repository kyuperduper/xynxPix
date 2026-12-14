// Colour space and file metadata helpers.
//
// The renderer works on 8-bit RGBA. Before this file every decode drew into
// DeviceRGB, which clipped wide-gamut photos (iPhone HEIC, Display P3) and wrote
// files with no colour profile. Now each photo keeps one explicit working space:
// Display P3 when the source is wide gamut, sRGB otherwise. Every decode, resize
// and render result is tagged with it, so ImageIO embeds the matching profile on
// export. Export also carries the source file's EXIF/TIFF/GPS/IPTC over.

import Foundation
import CoreGraphics
import ImageIO

enum ColorManagement {
    static let sRGB: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    static let displayP3: CGColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? sRGB

    /// 8-bit working space for a photo: Display P3 for wide-gamut RGB sources,
    /// sRGB for everything else (sRGB, untagged, grey, CMYK).
    static func workingSpace(for image: CGImage) -> CGColorSpace {
        guard let cs = image.colorSpace, cs.model == .rgb else { return sRGB }
        return cs.isWideGamutRGB ? displayP3 : sRGB
    }

    /// Short label for status lines.
    static func label(for space: CGColorSpace) -> String {
        (space.name as String?) == (CGColorSpace.displayP3 as String) ? "Display P3" : "sRGB"
    }
}

enum ImageMetadata {
    /// EXIF/TIFF/GPS/IPTC properties of the photo at `url`, prepared for a
    /// re-encoded copy: orientation is 1 (pixels are already upright) and the
    /// EXIF pixel size matches the exported image. Returns an empty dictionary
    /// when the file is gone or has no metadata.
    static func exportProperties(from url: URL?, width: Int, height: Int) -> [CFString: Any] {
        var out: [CFString: Any] = [:]
        guard let url,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let meta = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        else { return out }

        let carried: [CFString] = [
            kCGImagePropertyExifDictionary,
            kCGImagePropertyExifAuxDictionary,
            kCGImagePropertyTIFFDictionary,
            kCGImagePropertyGPSDictionary,
            kCGImagePropertyIPTCDictionary,
        ]
        for key in carried {
            if let dict = meta[key] as? [CFString: Any], !dict.isEmpty { out[key] = dict }
        }
        if var tiff = out[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            out[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = out[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = width
            exif[kCGImagePropertyExifPixelYDimension] = height
            exif.removeValue(forKey: kCGImagePropertyExifMakerNote)
            out[kCGImagePropertyExifDictionary] = exif
        }
        out[kCGImagePropertyOrientation] = 1
        return out
    }
}
