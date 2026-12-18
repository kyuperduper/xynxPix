#if os(macOS)
import CoreGraphics
import Foundation

/// Keeps already developed uint16 samples unchanged in protected cores and
/// through integer-only source geometry. No CGContext or eight-bit downconvert.
enum RAW16Raster {
    private static let pixelBytes = 8

    private struct Raster {
        let image: CGImage
        let samples: CFData
        let bigEndian: Bool

        init(_ image: CGImage) throws {
            let format = image.bitmapInfo.intersection(.byteOrderMask)
            guard image.bitsPerComponent == 16, image.bitsPerPixel == 64,
                  !image.bitmapInfo.contains(.floatComponents),
                  image.colorSpace?.model == .rgb,
                  image.alphaInfo == .noneSkipLast || image.alphaInfo == .premultipliedLast,
                  format == .byteOrder16Little || format == .byteOrder16Big || format == .byteOrderDefault,
                  image.bytesPerRow >= image.width * RAW16Raster.pixelBytes,
                  let samples = image.dataProvider?.data,
                  CFDataGetLength(samples) >= image.height * image.bytesPerRow else {
                throw NativeRawTIFF.Issue.precision
            }
            self.image = image
            self.samples = samples
            bigEndian = format == .byteOrder16Big
        }

        func make(_ bytes: Data, width: Int, height: Int, stride: Int) throws -> CGImage {
            // RAW is opaque, so the last slot is padding when encoded to RGB TIFF.
            let flags = CGBitmapInfo(rawValue: (bigEndian ? CGBitmapInfo.byteOrder16Big : .byteOrder16Little).rawValue |
                                    CGImageAlphaInfo.noneSkipLast.rawValue)
            guard let profile = image.colorSpace, let provider = CGDataProvider(data: bytes as CFData),
                  let result = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
                                       bytesPerRow: stride, space: profile, bitmapInfo: flags, provider: provider,
                                       decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                throw NativeRawTIFF.Issue.precision
            }
            return result
        }

        func read(_ p: UnsafePointer<UInt8>, _ i: Int) -> UInt16 {
            let lo = UInt16(p[i + (bigEndian ? 1 : 0)])
            let hi = UInt16(p[i + (bigEndian ? 0 : 1)])
            return lo | (hi << 8)
        }

        func store(_ value: UInt16, _ p: UnsafeMutablePointer<UInt8>, _ i: Int) {
            p[i + (bigEndian ? 1 : 0)] = UInt8(truncatingIfNeeded: value)
            p[i + (bigEndian ? 0 : 1)] = UInt8(value >> 8)
        }
    }

    static func restore(_ masks: [SourceProtectionGeometry.Region], original: CGImage, edited: CGImage) throws -> CGImage {
        let source = try Raster(original)
        let dest = try Raster(edited)
        let w = edited.width, h = edited.height
        guard w == original.width, h == original.height, source.bigEndian == dest.bigEndian,
              original.colorSpace?.copyICCData() == edited.colorSpace?.copyICCData(),
              let originalPtr = CFDataGetBytePtr(source.samples) else { throw NativeRawTIFF.Issue.protection }
        var merged = dest.samples as Data
        try merged.withUnsafeMutableBytes { body in
            guard let b = body.bindMemory(to: UInt8.self).baseAddress else { throw NativeRawTIFF.Issue.protection }
            SourceProtectionGeometry.forEachSpan(regions: masks, width: w, height: h) { y, span, weights in
                let sRow = y * original.bytesPerRow, dRow = y * edited.bytesPerRow
                for x in span where weights[x] > 0 {
                    let weight = weights[x]
                    let a = sRow + x * pixelBytes, d = dRow + x * pixelBytes
                    if weight >= 1 {
                        UnsafeMutableRawPointer(b.advanced(by: d)).copyMemory(from: originalPtr.advanced(by: a), byteCount: pixelBytes)
                    } else {
                        for c in stride(from: 0, to: 6, by: 2) {
                            let value = Double(dest.read(b, d + c)) * (1 - weight) +
                                        Double(source.read(originalPtr, a + c)) * weight
                            dest.store(UInt16(value.rounded()), b, d + c)
                        }
                    }
                }
            }
        }
        return try dest.make(merged, width: w, height: h, stride: edited.bytesPerRow)
    }

    static func crop(_ image: CGImage, by transform: CropTransform) throws -> CGImage {
        if transform.isIdentity { return image }
        let w = image.width, h = image.height, q = transform.normalizedQuarterTurns
        let ow = q % 2 == 0 ? w : h, oh = q % 2 == 0 ? h : w
        guard let box = transform.rawPixelRect(width: w, height: h) else { throw NativeRawTIFF.Issue.crop }
        let source = try Raster(image)
        guard let ptr = CFDataGetBytePtr(source.samples) else { throw NativeRawTIFF.Issue.crop }

        let dstStride = box.width * pixelBytes
        var bytes = Data(count: dstStride * box.height)
        try bytes.withUnsafeMutableBytes { body in
            guard let dst = body.baseAddress else { throw NativeRawTIFF.Issue.crop }
            for y in 0..<box.height {
                let ty = transform.flipV ? oh - 1 - (y + box.y) : y + box.y
                if q == 0 && !transform.flipH {
                    dst.advanced(by: y * dstStride).copyMemory(
                        from: ptr.advanced(by: ty * image.bytesPerRow + box.x * pixelBytes), byteCount: dstStride)
                    continue
                }
                for x in 0..<box.width {
                    let tx = transform.flipH ? ow - 1 - (x + box.x) : x + box.x
                    let sx, sy: Int
                    switch q {
                    case 1: (sx, sy) = (ty, h - 1 - tx)
                    case 2: (sx, sy) = (w - 1 - tx, h - 1 - ty)
                    case 3: (sx, sy) = (w - 1 - ty, tx)
                    default: (sx, sy) = (tx, ty)
                    }
                    dst.advanced(by: y * dstStride + x * pixelBytes).copyMemory(
                        from: ptr.advanced(by: sy * image.bytesPerRow + sx * pixelBytes), byteCount: pixelBytes)
                }
            }
        }
        return try source.make(bytes, width: box.width, height: box.height, stride: dstStride)
    }
}
#endif
