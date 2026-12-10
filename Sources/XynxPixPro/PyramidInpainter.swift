// Coarse-to-Fine Multi-Scale Pyramid PatchMatch Inpainter.
//
// Equivalent reimplementation of a pyramid patch-propagation blemish inpainter:
//   calCutSize → pyramidInit → pyramidFillFirstLayer →
//   (pyramidPyrUp → pyramidFill: propagation + randomFill + calDist + pyramidInpaint7_7)
//   → lastLayerRescale (feathered blend back to full image).
//
// Used for both manual spot-healing clicks and automatic large-blemish removal
// inside the detected skin mask. Pure Swift, zero external dependencies.
// License boundary: classic PatchMatch pyramid algorithm reimplementation only.

import Foundation

/// One user-placed spot-healing target in normalized image coordinates (0..1).
struct HealSpot: Equatable {
    var x: Double
    var y: Double
    var radius: Double   // normalized to max(width, height), e.g. 0.015
}

enum PyramidInpainter {
    struct Rect {
        var x: Int, y: Int, w: Int, h: Int
    }

    private struct Level {
        var w: Int
        var h: Int
        var rgb: [Float]     // w * h * 3 in [0, 1]
        var mask: [UInt8]    // w * h (1 = hole to fill, 0 = valid donor)
    }

    // MARK: - Public entry points

    /// Inpaint manual circular HealSpots into an RGBA8 image (top-left origin).
    static func inpaintSpots(rgba: [UInt8], width: Int, height: Int,
                             spots: [HealSpot], strength: Double = 1.0) -> [UInt8] {
        guard !spots.isEmpty, width > 8, height > 8, strength > 0.001 else { return rgba }
        var mask = [UInt8](repeating: 0, count: width * height)
        let refDim = Double(max(width, height))
        var anyMarked = false
        for s in spots {
            let cx = s.x * Double(width)
            let cy = s.y * Double(height)
            let rad = max(3.0, s.radius * refDim)
            let r2 = rad * rad
            let x0 = max(0, Int(floor(cx - rad)))
            let x1 = min(width - 1, Int(ceil(cx + rad)))
            let y0 = max(0, Int(floor(cy - rad)))
            let y1 = min(height - 1, Int(ceil(cy + rad)))
            for y in y0...y1 {
                let dy = Double(y) - cy
                for x in x0...x1 {
                    let dx = Double(x) - cx
                    if dx * dx + dy * dy <= r2 {
                        mask[y * width + x] = 255
                        anyMarked = true
                    }
                }
            }
        }
        guard anyMarked else { return rgba }
        return inpaint(rgba: rgba, width: width, height: height, mask: mask, strength: strength)
    }

    /// Automatically detect prominent blemishes inside the skin mask and return
    /// a binary hole mask (0 or 255) at (width × height) for pyramid inpainting.
    static func detectAutoBlemishMask(rgba: [UInt8], width: Int, height: Int,
                                      skinMaskRGBA: [UInt8], maskSize: Int,
                                      sensitivity: Double) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height)
        let sens = max(0, min(1, sensitivity))
        guard sens > 0.05, width > 16, height > 16, maskSize > 0 else { return out }

        // Downscale luma + red-excess to ~256px max side for fast local-mean comparison
        let scale = min(1.0, 256.0 / Double(max(width, height)))
        let sw = max(16, Int((Double(width) * scale).rounded()))
        let sh = max(16, Int((Double(height) * scale).rounded()))
        var lum = [Float](repeating: 0, count: sw * sh)
        var redEx = [Float](repeating: 0, count: sw * sh)
        var skin = [Float](repeating: 0, count: sw * sh)

        for y in 0..<sh {
            let sy = min(height - 1, y * height / sh)
            let my = min(maskSize - 1, y * maskSize / sh)
            for x in 0..<sw {
                let sx = min(width - 1, x * width / sw)
                let mx = min(maskSize - 1, x * maskSize / sw)
                let si = (sy * width + sx) * 4
                let r = Float(rgba[si]) / 255
                let g = Float(rgba[si + 1]) / 255
                let b = Float(rgba[si + 2]) / 255
                let idx = y * sw + x
                lum[idx] = 0.2126 * r + 0.7152 * g + 0.0722 * b
                redEx[idx] = max(0, r - 0.5 * (g + b))
                skin[idx] = Float(skinMaskRGBA[(my * maskSize + mx) * 4]) / 255
            }
        }

        // Local 9x9 box average of luma and redExcess
        let lumAvg = boxBlur(lum, w: sw, h: sh, radius: 4)
        let redAvg = boxBlur(redEx, w: sw, h: sh, radius: 4)

        // Threshold drops as sensitivity increases; only mark isolated outliers deep in skin
        let darkThresh = Float(0.115 - 0.055 * sens)
        let redThresh  = Float(0.085 - 0.040 * sens)
        var smallMask = [UInt8](repeating: 0, count: sw * sh)
        var marked = 0
        for y in 2..<(sh - 2) {
            for x in 2..<(sw - 2) {
                let i = y * sw + x
                guard skin[i] > 0.65 else { continue }
                let dDark = lumAvg[i] - lum[i]
                let dRed = redEx[i] - redAvg[i]
                if dDark > darkThresh || (dRed > redThresh && dDark > darkThresh * 0.35) {
                    // Reject strong structural edges by checking opposite neighbors agree
                    let hGrad = abs(lum[i - 2] - lum[i + 2])
                    let vGrad = abs(lum[i - 2 * sw] - lum[i + 2 * sw])
                    if max(hGrad, vGrad) < 0.14 {
                        smallMask[i] = 1
                        marked += 1
                    }
                }
            }
        }
        // Guard against over-masking (>8% of face area would look unnatural)
        if marked == 0 || marked > (sw * sh) / 12 { return out }

        // Dilate 1px on smallMask and upsample to full resolution
        var dilated = smallMask
        for y in 1..<(sh - 1) {
            for x in 1..<(sw - 1) {
                if smallMask[y * sw + x] != 0 {
                    for dy in -1...1 {
                        for dx in -1...1 {
                            dilated[(y + dy) * sw + (x + dx)] = 1
                        }
                    }
                }
            }
        }
        for y in 0..<height {
            let sy = min(sh - 1, y * sh / height)
            for x in 0..<width {
                let sx = min(sw - 1, x * sw / width)
                if dilated[sy * sw + sx] != 0 {
                    out[y * width + x] = 255
                }
            }
        }
        return out
    }

    /// Core Coarse-to-Fine Pyramid PatchMatch Inpainting over a binary mask (>0 = fill).
    static func inpaint(rgba: [UInt8], width: Int, height: Int,
                        mask: [UInt8], strength: Double = 1.0) -> [UInt8] {
        guard width > 8, height > 8, rgba.count >= width * height * 4,
              mask.count >= width * height else { return rgba }
        let str = max(0, min(1, strength))
        guard str > 0.001 else { return rgba }

        // 1. CalCutSize: tight padded ROI around masked pixels
        guard let roi = calCutSize(mask: mask, width: width, height: height, padMin: 28) else {
            return rgba
        }

        // Extract ROI into base level
        var baseRGB = [Float](repeating: 0, count: roi.w * roi.h * 3)
        var baseMask = [UInt8](repeating: 0, count: roi.w * roi.h)
        var validCount = 0
        for y in 0..<roi.h {
            let sy = roi.y + y
            for x in 0..<roi.w {
                let sx = roi.x + x
                let si = (sy * width + sx) * 4
                let di = (y * roi.w + x) * 3
                baseRGB[di]     = Float(rgba[si]) / 255
                baseRGB[di + 1] = Float(rgba[si + 1]) / 255
                baseRGB[di + 2] = Float(rgba[si + 2]) / 255
                let isHole: UInt8 = mask[sy * width + sx] > 127 ? 1 : 0
                baseMask[y * roi.w + x] = isHole
                if isHole == 0 { validCount += 1 }
            }
        }
        // Need valid donor skin pixels around the hole
        guard validCount >= 64 else { return rgba }

        // 2. PyramidInit: build coarse-to-fine pyramid down to minDim ~ 32px
        var pyramid = pyramidInit(base: Level(w: roi.w, h: roi.h, rgb: baseRGB, mask: baseMask))

        // 3. PyramidFillFirstLayer: seed coarsest hole pixels via boundary diffusion
        let topIdx = pyramid.count - 1
        pyramidFillFirstLayer(&pyramid[topIdx])

        // 4. Coarse-to-Fine PatchMatch (PyramidPyrUp + PyramidFill + PyramidInpaint7_7)
        var rng = XorShift32(seed: 0x51a7_9b23 ^ UInt32(roi.w &* 73 + roi.h &* 19))
        var nnfX = [Int32]()
        var nnfY = [Int32]()

        for lvl in stride(from: topIdx, through: 0, by: -1) {
            if lvl == topIdx {
                (nnfX, nnfY) = initRandomNNF(level: pyramid[lvl], rng: &rng)
            } else {
                let prev = pyramid[lvl + 1]
                (nnfX, nnfY) = pyramidPyrUp(
                    prevLevel: prev, prevX: nnfX, prevY: nnfY,
                    curLevel: &pyramid[lvl], rng: &rng)
            }
            let iters = (lvl == 0) ? 2 : (lvl == topIdx ? 4 : 3)
            pyramidFill(level: &pyramid[lvl], nnfX: &nnfX, nnfY: &nnfY,
                        iterations: iters, rng: &rng)
        }

        // 5. LastLayerRescale: feathered blend of filled ROI back into full RGBA
        return lastLayerRescale(
            rgba: rgba, width: width, height: height,
            roi: roi, filledRGB: pyramid[0].rgb, holeMask: baseMask, strength: Float(str))
    }

    // MARK: - Stage 1: CalCutSize

    static func calCutSize(mask: [UInt8], width: Int, height: Int, padMin: Int = 24) -> Rect? {
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                if mask[row + x] > 127 {
                    if x < minX { minX = x }
                    if y < minY { minY = y }
                    if x > maxX { maxX = x }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let span = max(maxX - minX + 1, maxY - minY + 1)
        let pad = max(padMin, min(96, span / 2 + 16))
        let x0 = max(0, minX - pad)
        let y0 = max(0, minY - pad)
        let x1 = min(width - 1, maxX + pad)
        let y1 = min(height - 1, maxY + pad)
        return Rect(x: x0, y: y0, w: x1 - x0 + 1, h: y1 - y0 + 1)
    }

    // MARK: - Stage 2: PyramidInit

    private static func pyramidInit(base: Level) -> [Level] {
        var levels = [base]
        while true {
            let cur = levels.last!
            if min(cur.w, cur.h) <= 32 || levels.count >= 5 { break }
            let nw = max(16, (cur.w + 1) / 2)
            let nh = max(16, (cur.h + 1) / 2)
            var nRGB = [Float](repeating: 0, count: nw * nh * 3)
            var nMask = [UInt8](repeating: 0, count: nw * nh)
            for y in 0..<nh {
                let sy0 = min(cur.h - 1, y * 2)
                let sy1 = min(cur.h - 1, sy0 + 1)
                for x in 0..<nw {
                    let sx0 = min(cur.w - 1, x * 2)
                    let sx1 = min(cur.w - 1, sx0 + 1)
                    let coords = [(sx0, sy0), (sx1, sy0), (sx0, sy1), (sx1, sy1)]
                    var r: Float = 0, g: Float = 0, b: Float = 0
                    var valid: Float = 0
                    var allHole = true
                    for (cx, cy) in coords {
                        let idx = cy * cur.w + cx
                        if cur.mask[idx] == 0 {
                            allHole = false
                            r += cur.rgb[idx * 3]
                            g += cur.rgb[idx * 3 + 1]
                            b += cur.rgb[idx * 3 + 2]
                            valid += 1
                        }
                    }
                    let di = y * nw + x
                    if valid > 0 {
                        nRGB[di * 3]     = r / valid
                        nRGB[di * 3 + 1] = g / valid
                        nRGB[di * 3 + 2] = b / valid
                        nMask[di] = 0
                    } else {
                        let idx = sy0 * cur.w + sx0
                        nRGB[di * 3]     = cur.rgb[idx * 3]
                        nRGB[di * 3 + 1] = cur.rgb[idx * 3 + 1]
                        nRGB[di * 3 + 2] = cur.rgb[idx * 3 + 2]
                        nMask[di] = allHole ? 1 : 0
                    }
                }
            }
            levels.append(Level(w: nw, h: nh, rgb: nRGB, mask: nMask))
        }
        return levels
    }

    // MARK: - Stage 3: PyramidFillFirstLayer (boundary diffusion seed)

    private static func pyramidFillFirstLayer(_ lvl: inout Level) {
        let w = lvl.w, h = lvl.h
        var known = lvl.mask.map { $0 == 0 }
        var remaining = known.reduce(0) { $0 + ($1 ? 0 : 1) }
        var pass = 0
        while remaining > 0 && pass < max(w, h) {
            pass += 1
            var nextKnown = known
            var nextRGB = lvl.rgb
            var filled = 0
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    if known[i] { continue }
                    var r: Float = 0, g: Float = 0, b: Float = 0, cnt: Float = 0
                    for dy in -1...1 {
                        let ny = y + dy
                        if ny < 0 || ny >= h { continue }
                        for dx in -1...1 {
                            let nx = x + dx
                            if nx < 0 || nx >= w { continue }
                            let ni = ny * w + nx
                            if known[ni] {
                                r += lvl.rgb[ni * 3]
                                g += lvl.rgb[ni * 3 + 1]
                                b += lvl.rgb[ni * 3 + 2]
                                cnt += 1
                            }
                        }
                    }
                    if cnt > 0 {
                        nextRGB[i * 3]     = r / cnt
                        nextRGB[i * 3 + 1] = g / cnt
                        nextRGB[i * 3 + 2] = b / cnt
                        nextKnown[i] = true
                        filled += 1
                    }
                }
            }
            lvl.rgb = nextRGB
            known = nextKnown
            remaining -= filled
            if filled == 0 { break }
        }
    }

    // MARK: - Stage 4: PyramidPyrUp & PyramidFill (PatchMatch 7×7)

    private static let patchRadius = 3   // 7×7 patch

    /// Mark pixels whose entire 7×7 neighborhood is valid donor skin.
    private static func buildDonorValidMap(_ lvl: Level) -> ([UInt8], [Int]) {
        let w = lvl.w, h = lvl.h, r = patchRadius
        var valid = [UInt8](repeating: 0, count: w * h)
        var list: [Int] = []
        list.reserveCapacity(w * h)
        if w <= r * 2 || h <= r * 2 { return (valid, list) }
        for y in r..<(h - r) {
            for x in r..<(w - r) {
                var ok = true
                outer: for dy in -r...r {
                    let row = (y + dy) * w
                    for dx in -r...r {
                        if lvl.mask[row + x + dx] != 0 { ok = false; break outer }
                    }
                }
                if ok {
                    let idx = y * w + x
                    valid[idx] = 1
                    list.append(idx)
                }
            }
        }
        // Fallback: if hole is huge, relax to single-pixel valid donors
        if list.isEmpty {
            for y in r..<(h - r) {
                for x in r..<(w - r) {
                    let idx = y * w + x
                    if lvl.mask[idx] == 0 {
                        valid[idx] = 1
                        list.append(idx)
                    }
                }
            }
        }
        return (valid, list)
    }

    private static func initRandomNNF(level: Level, rng: inout XorShift32) -> ([Int32], [Int32]) {
        let w = level.w, h = level.h
        var nx = [Int32](repeating: 0, count: w * h)
        var ny = [Int32](repeating: 0, count: w * h)
        let (_, donors) = buildDonorValidMap(level)
        guard !donors.isEmpty else { return (nx, ny) }
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                if level.mask[i] == 0 {
                    nx[i] = Int32(x); ny[i] = Int32(y)
                } else {
                    let d = donors[Int(rng.next() % UInt32(donors.count))]
                    nx[i] = Int32(d % w); ny[i] = Int32(d / w)
                }
            }
        }
        return (nx, ny)
    }

    private static func pyramidPyrUp(prevLevel: Level, prevX: [Int32], prevY: [Int32],
                                     curLevel: inout Level, rng: inout XorShift32) -> ([Int32], [Int32]) {
        let cw = curLevel.w, ch = curLevel.h
        let pw = prevLevel.w, ph = prevLevel.h
        let (donorValid, donors) = buildDonorValidMap(curLevel)
        var nx = [Int32](repeating: 0, count: cw * ch)
        var ny = [Int32](repeating: 0, count: cw * ch)

        for y in 0..<ch {
            let py = min(ph - 1, y / 2)
            for x in 0..<cw {
                let px = min(pw - 1, x / 2)
                let ci = y * cw + x
                if curLevel.mask[ci] == 0 {
                    nx[ci] = Int32(x); ny[ci] = Int32(y)
                    continue
                }
                // Upsample seed pixel colour from coarser level
                let pi = py * pw + px
                curLevel.rgb[ci * 3]     = prevLevel.rgb[pi * 3]
                curLevel.rgb[ci * 3 + 1] = prevLevel.rgb[pi * 3 + 1]
                curLevel.rgb[ci * 3 + 2] = prevLevel.rgb[pi * 3 + 2]

                // Upsample NNF offset
                let ux = max(patchRadius, min(cw - 1 - patchRadius, Int(prevX[pi]) * 2 + (x & 1)))
                let uy = max(patchRadius, min(ch - 1 - patchRadius, Int(prevY[pi]) * 2 + (y & 1)))
                if donorValid[uy * cw + ux] != 0 {
                    nx[ci] = Int32(ux); ny[ci] = Int32(uy)
                } else if !donors.isEmpty {
                    let d = donors[Int(rng.next() % UInt32(donors.count))]
                    nx[ci] = Int32(d % cw); ny[ci] = Int32(d / cw)
                }
            }
        }
        return (nx, ny)
    }

    /// Patch SSD distance between target center (tx, ty) and donor center (sx, sy).
    private static func calDist(_ lvl: Level, tx: Int, ty: Int, sx: Int, sy: Int) -> Float {
        let w = lvl.w, h = lvl.h, r = patchRadius
        var sum: Float = 0
        var count: Float = 0
        for dy in -r...r {
            let tty = ty + dy, ssy = sy + dy
            if tty < 0 || tty >= h || ssy < 0 || ssy >= h { continue }
            for dx in -r...r {
                let ttx = tx + dx, ssx = sx + dx
                if ttx < 0 || ttx >= w || ssx < 0 || ssx >= w { continue }
                let ti = (tty * w + ttx) * 3
                let si = (ssy * w + ssx) * 3
                let dr = lvl.rgb[ti]     - lvl.rgb[si]
                let dg = lvl.rgb[ti + 1] - lvl.rgb[si + 1]
                let db = lvl.rgb[ti + 2] - lvl.rgb[si + 2]
                // Give slightly higher weight to already-known boundary pixels
                let weight: Float = lvl.mask[tty * w + ttx] == 0 ? 1.5 : 1.0
                sum += (dr * dr + dg * dg + db * db) * weight
                count += weight
            }
        }
        return count > 0 ? (sum / count) : 1e6
    }

    private static func pyramidFill(level: inout Level, nnfX: inout [Int32], nnfY: inout [Int32],
                                    iterations: Int, rng: inout XorShift32) {
        let w = level.w, h = level.h, r = patchRadius
        let (donorValid, donors) = buildDonorValidMap(level)
        guard !donors.isEmpty, w > r * 2, h > r * 2 else { return }

        // Precompute hole bounding box within this level to skip untouched borders
        var xMin = w, yMin = h, xMax = -1, yMax = -1
        for y in 0..<h {
            for x in 0..<w {
                if level.mask[y * w + x] != 0 {
                    if x < xMin { xMin = x }; if y < yMin { yMin = y }
                    if x > xMax { xMax = x }; if y > yMax { yMax = y }
                }
            }
        }
        guard xMax >= xMin else { return }
        // Include a 1-patch collar around the hole for smooth boundary propagation
        let bx0 = max(r, xMin - r), by0 = max(r, yMin - r)
        let bx1 = min(w - 1 - r, xMax + r), by1 = min(h - 1 - r, yMax + r)
        guard bx1 >= bx0, by1 >= by0 else { return }

        var dist = [Float](repeating: 1e6, count: w * h)
        for y in by0...by1 {
            for x in bx0...bx1 {
                let i = y * w + x
                if level.mask[i] != 0 {
                    dist[i] = calDist(level, tx: x, ty: y, sx: Int(nnfX[i]), sy: Int(nnfY[i]))
                }
            }
        }

        let maxSearch = max(w, h) / 2
        for iter in 0..<iterations {
            let reverse = (iter & 1) == 1
            let ys = reverse ? Array(stride(from: by1, through: by0, by: -1)) : Array(by0...by1)
            let xs = reverse ? Array(stride(from: bx1, through: bx0, by: -1)) : Array(bx0...bx1)
            let step = reverse ? 1 : -1

            for y in ys {
                for x in xs {
                    let i = y * w + x
                    if level.mask[i] == 0 { continue }
                    var bestX = Int(nnfX[i])
                    var bestY = Int(nnfY[i])
                    var bestD = dist[i]

                    // Propagation from horizontal & vertical neighbors
                    let nx1 = x + step
                    if nx1 >= bx0 && nx1 <= bx1 {
                        let ni = y * w + nx1
                        let cx = Int(nnfX[ni]) - step
                        let cy = Int(nnfY[ni])
                        if cx >= r && cx < w - r && cy >= r && cy < h - r && donorValid[cy * w + cx] != 0 {
                            let d = calDist(level, tx: x, ty: y, sx: cx, sy: cy)
                            if d < bestD { bestD = d; bestX = cx; bestY = cy }
                        }
                    }
                    let ny1 = y + step
                    if ny1 >= by0 && ny1 <= by1 {
                        let ni = ny1 * w + x
                        let cx = Int(nnfX[ni])
                        let cy = Int(nnfY[ni]) - step
                        if cx >= r && cx < w - r && cy >= r && cy < h - r && donorValid[cy * w + cx] != 0 {
                            let d = calDist(level, tx: x, ty: y, sx: cx, sy: cy)
                            if d < bestD { bestD = d; bestX = cx; bestY = cy }
                        }
                    }

                    // RandomFill: exponentially decaying search window around best match
                    var rad = maxSearch
                    while rad >= 2 {
                        let loX = max(r, bestX - rad), hiX = min(w - 1 - r, bestX + rad)
                        let loY = max(r, bestY - rad), hiY = min(h - 1 - r, bestY + rad)
                        if hiX >= loX && hiY >= loY {
                            let cx = loX + Int(rng.next() % UInt32(hiX - loX + 1))
                            let cy = loY + Int(rng.next() % UInt32(hiY - loY + 1))
                            if donorValid[cy * w + cx] != 0 {
                                let d = calDist(level, tx: x, ty: y, sx: cx, sy: cy)
                                if d < bestD { bestD = d; bestX = cx; bestY = cy }
                            }
                        }
                        rad /= 2
                    }

                    nnfX[i] = Int32(bestX); nnfY[i] = Int32(bestY); dist[i] = bestD
                }
            }

            // PyramidInpaint7_7: patch-weighted pixel voting reconstruction
            pyramidInpaint7_7(level: &level, nnfX: nnfX, nnfY: nnfY, dist: dist,
                              bx0: bx0, by0: by0, bx1: bx1, by1: by1)
        }
    }

    private static func pyramidInpaint7_7(level: inout Level, nnfX: [Int32], nnfY: [Int32],
                                          dist: [Float], bx0: Int, by0: Int, bx1: Int, by1: Int) {
        let w = level.w, h = level.h, r = patchRadius
        var accR = [Float](repeating: 0, count: w * h)
        var accG = [Float](repeating: 0, count: w * h)
        var accB = [Float](repeating: 0, count: w * h)
        var accW = [Float](repeating: 0, count: w * h)

        for y in by0...by1 {
            for x in bx0...bx1 {
                let i = y * w + x
                if level.mask[i] == 0 { continue }
                let sx = Int(nnfX[i]), sy = Int(nnfY[i])
                let simW = 1.0 / (0.002 + dist[i] * 8.0)
                for dy in -r...r {
                    let ty = y + dy, ssy = sy + dy
                    if ty < 0 || ty >= h || ssy < 0 || ssy >= h { continue }
                    for dx in -r...r {
                        let tx = x + dx, ssx = sx + dx
                        if tx < 0 || tx >= w || ssx < 0 || ssx >= w { continue }
                        let ti = ty * w + tx
                        if level.mask[ti] == 0 { continue }
                        let si = (ssy * w + ssx) * 3
                        let spatialW: Float = 1.0 / Float(1 + dx * dx + dy * dy)
                        let wTot = simW * spatialW
                        accR[ti] += level.rgb[si]     * wTot
                        accG[ti] += level.rgb[si + 1] * wTot
                        accB[ti] += level.rgb[si + 2] * wTot
                        accW[ti] += wTot
                    }
                }
            }
        }
        for y in by0...by1 {
            for x in bx0...bx1 {
                let i = y * w + x
                if level.mask[i] != 0 && accW[i] > 1e-6 {
                    let inv = 1.0 / accW[i]
                    level.rgb[i * 3]     = min(1, max(0, accR[i] * inv))
                    level.rgb[i * 3 + 1] = min(1, max(0, accG[i] * inv))
                    level.rgb[i * 3 + 2] = min(1, max(0, accB[i] * inv))
                }
            }
        }
    }

    // MARK: - Stage 5: LastLayerRescale (feathered blend back into RGBA)

    private static func lastLayerRescale(rgba: [UInt8], width: Int, height: Int,
                                         roi: Rect, filledRGB: [Float],
                                         holeMask: [UInt8], strength: Float) -> [UInt8] {
        // Feather mask with a small 2px box blur so seam edges vanish smoothly
        let fMask = boxBlur(holeMask.map { Float($0) }, w: roi.w, h: roi.h, radius: 2)
        var out = rgba
        for y in 0..<roi.h {
            let sy = roi.y + y
            for x in 0..<roi.w {
                let ri = y * roi.w + x
                let a = min(1, max(0, fMask[ri])) * strength
                if a <= 0.001 { continue }
                let sx = roi.x + x
                let di = (sy * width + sx) * 4
                let r0 = Float(out[di]) / 255
                let g0 = Float(out[di + 1]) / 255
                let b0 = Float(out[di + 2]) / 255
                let r1 = filledRGB[ri * 3]
                let g1 = filledRGB[ri * 3 + 1]
                let b1 = filledRGB[ri * 3 + 2]
                out[di]     = UInt8(min(255, max(0, ((r0 + (r1 - r0) * a) * 255).rounded())))
                out[di + 1] = UInt8(min(255, max(0, ((g0 + (g1 - g0) * a) * 255).rounded())))
                out[di + 2] = UInt8(min(255, max(0, ((b0 + (b1 - b0) * a) * 255).rounded())))
            }
        }
        return out
    }

    // MARK: - Utilities

    private static func boxBlur(_ src: [Float], w: Int, h: Int, radius: Int) -> [Float] {
        guard radius > 0, w > 0, h > 0 else { return src }
        var tmp = [Float](repeating: 0, count: w * h)
        var out = [Float](repeating: 0, count: w * h)
        // Horizontal
        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                let x0 = max(0, x - radius), x1 = min(w - 1, x + radius)
                var sum: Float = 0
                for k in x0...x1 { sum += src[row + k] }
                tmp[row + x] = sum / Float(x1 - x0 + 1)
            }
        }
        // Vertical
        for y in 0..<h {
            let y0 = max(0, y - radius), y1 = min(h - 1, y + radius)
            let inv = 1.0 / Float(y1 - y0 + 1)
            for x in 0..<w {
                var sum: Float = 0
                for k in y0...y1 { sum += tmp[k * w + x] }
                out[y * w + x] = sum * inv
            }
        }
        return out
    }

    private struct XorShift32 {
        var state: UInt32
        init(seed: UInt32) { state = seed == 0 ? 0x12345678 : seed }
        mutating func next() -> UInt32 {
            var x = state
            x ^= x << 13
            x ^= x >> 17
            x ^= x << 5
            state = x
            return x
        }
    }
}
