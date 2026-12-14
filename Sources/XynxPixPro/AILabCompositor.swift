// AI Lab Compositor Engine (`AI 배경 혼합` 전용 로컬 엔진):
//   - Subject cutout mask extraction + interactive foreground/background brush editing
//   - Subject transform (offset, scale, flipH, flipV, subject crop)
//   - 20 procedural studio, interior, outdoor, wedding, kids & seasonal backdrops
//   - Custom user background image store + persistent AI Lab scene presets
//   - Local GPU-free CoreGraphics + per-pixel lighting/color harmonization,
//     edge decontamination, feathering, and subtle studio contact shadow (0 credits, 100% offline).

import Foundation
import CoreGraphics
import ImageIO

enum AILabCutoutMode: String, CaseIterable, Identifiable, Codable {
    case subjectOnly       = "피사체만"
    case subjectForeground = "피사체 + 전경"
    case keepOriginal      = "원본 유지"
    var id: String { rawValue }
}

enum AILabCategory: String, CaseIterable, Identifiable, Codable {
    case all      = "전체"
    case featured = "추천"
    case studio   = "스튜디오"
    case indoor   = "실내"
    case outdoor  = "실외"
    case portrait = "인물 사진"
    case wedding  = "웨딩"
    case kids     = "어린이"
    case maternity = "임산부"
    case seasonal = "계절·테마"
    var id: String { rawValue }
}

struct AILabSubjectTransform: Codable, Equatable {
    var offsetX: Double = 0       // -0.6..0.6 normalized canvas shift
    var offsetY: Double = 0
    var scale: Double = 1.0       // 0.35..1.85
    var flipH: Bool = false
    var flipV: Bool = false
    var cropTop: Double = 0       // 0..0.45
    var cropBottom: Double = 0
    var cropLeft: Double = 0
    var cropRight: Double = 0

    var isIdentity: Bool {
        abs(offsetX) < 1e-4 && abs(offsetY) < 1e-4 && abs(scale - 1.0) < 1e-4 &&
        !flipH && !flipV && cropTop < 1e-4 && cropBottom < 1e-4 && cropLeft < 1e-4 && cropRight < 1e-4
    }
}

struct AILabScene: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var categories: [AILabCategory]
    var isCustom: Bool = false
    var customFileName: String? = nil
    // Ambient harmonization color hint (r, g, b in 0..1) and key light direction (-1 left, 0 top, +1 right)
    var ambientR: Double = 0.5
    var ambientG: Double = 0.5
    var ambientB: Double = 0.5
    var lightDir: Double = 0.0
    var warmth: Double = 0.0
}

struct AILabScenePreset: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var sceneID: String?
    var cutoutMode: AILabCutoutMode
    var transform: AILabSubjectTransform
    var harmonizeStrength: Double
    var edgeFeather: Double
    var shadowStrength: Double
}

/// Editable 256×256 alpha matte for AI Lab `마스크 편집하기` brush strokes.
struct AILabEditableMask {
    var width: Int
    var height: Int
    var alpha: [Float]          // 0..1, row-major top-left
    var originalAlpha: [Float]

    init(from seg: SegmentationMask?, mode: AILabCutoutMode, size: Int = 256) {
        self.width = size
        self.height = size
        var buf = [Float](repeating: 1.0, count: size * size)
        if mode != .keepOriginal, let seg, seg.width > 0, seg.height > 0 {
            let expandBias: Float = (mode == .subjectForeground) ? 0.14 : 0.0
            for y in 0..<size {
                let v = (Double(y) + 0.5) / Double(size)
                for x in 0..<size {
                    let u = (Double(x) + 0.5) / Double(size)
                    let p = seg.sample(seg.person, u: u, v: v)
                    let h = seg.sample(seg.hair, u: u, v: v)
                    let raw = max(p, h * 0.96) + expandBias
                    // Clean smooth matte threshold
                    let t = max(0, min(1, (raw - 0.28) / 0.42))
                    buf[y * size + x] = t * t * (3 - 2 * t)
                }
            }
        }
        self.alpha = buf
        self.originalAlpha = buf
        if mode != .keepOriginal, seg != nil {
            self.removeSmallIslands(minAreaFraction: 0.015)
            self.originalAlpha = self.alpha
        }
    }

    /// Remove tiny detached segmentation specks outside the main subject(s)
    /// while preserving multi-person subjects (>= minAreaFraction of canvas).
    mutating func removeSmallIslands(minAreaFraction: Double = 0.015) {
        let total = width * height
        guard total > 0 else { return }
        let minPixels = max(12, Int(Double(total) * minAreaFraction))
        var visited = [UInt8](repeating: 0, count: total)
        var queue = [Int]()
        queue.reserveCapacity(1024)
        var component = [Int]()
        component.reserveCapacity(1024)

        for start in 0..<total {
            if visited[start] != 0 || alpha[start] <= 0.12 { continue }
            queue.removeAll(keepingCapacity: true)
            component.removeAll(keepingCapacity: true)
            visited[start] = 1
            queue.append(start)
            var head = 0
            while head < queue.count {
                let cur = queue[head]; head += 1
                component.append(cur)
                let x = cur % width, y = cur / width
                if x > 0 {
                    let n = cur - 1
                    if visited[n] == 0 && alpha[n] > 0.12 { visited[n] = 1; queue.append(n) }
                }
                if x + 1 < width {
                    let n = cur + 1
                    if visited[n] == 0 && alpha[n] > 0.12 { visited[n] = 1; queue.append(n) }
                }
                if y > 0 {
                    let n = cur - width
                    if visited[n] == 0 && alpha[n] > 0.12 { visited[n] = 1; queue.append(n) }
                }
                if y + 1 < height {
                    let n = cur + width
                    if visited[n] == 0 && alpha[n] > 0.12 { visited[n] = 1; queue.append(n) }
                }
            }
            if component.count < minPixels {
                for idx in component { alpha[idx] = 0 }
            }
        }
    }

    mutating func reset() {
        alpha = originalAlpha
    }

    /// Paint a circular soft brush stroke (erase = false restores subject, erase = true removes).
    mutating func paint(nx: Double, ny: Double, radius: Double, hardness: Double = 0.55, erase: Bool) {
        let cx = nx * Double(width)
        let cy = ny * Double(height)
        let rPx = max(2.0, radius * Double(max(width, height)))
        let r2 = rPx * rPx
        let x0 = max(0, Int(floor(cx - rPx)))
        let x1 = min(width - 1, Int(ceil(cx + rPx)))
        let y0 = max(0, Int(floor(cy - rPx)))
        let y1 = min(height - 1, Int(ceil(cy + rPx)))
        let hard = max(0.05, min(0.95, hardness))
        let target: Float = erase ? 0.0 : 1.0

        for y in y0...y1 {
            let dy = Double(y) + 0.5 - cy
            for x in x0...x1 {
                let dx = Double(x) + 0.5 - cx
                let d2 = dx * dx + dy * dy
                if d2 > r2 { continue }
                let norm = sqrt(d2) / rPx
                let falloff: Double
                if norm <= hard { falloff = 1.0 }
                else {
                    let t = (1.0 - norm) / max(1e-4, 1.0 - hard)
                    falloff = t * t * (3.0 - 2.0 * t)
                }
                let idx = y * width + x
                let cur = alpha[idx]
                let w = Float(falloff * 0.85)
                alpha[idx] = cur + (target - cur) * w
            }
        }
    }

    /// Quick subject refine: tighten soft edges and remove isolated faint background fringe.
    mutating func quickRefine() {
        for i in 0..<alpha.count {
            let v = alpha[i]
            let t = max(0, min(1, (v - 0.36) / 0.30))
            alpha[i] = t * t * (3 - 2 * t)
        }
        removeSmallIslands(minAreaFraction: 0.015)
    }

    /// Bilinear sample at normalized (u, v) in 0..1.
    func sample(u: Double, v: Double) -> Float {
        let fx = max(0, min(Double(width - 1), u * Double(width) - 0.5))
        let fy = max(0, min(Double(height - 1), v * Double(height) - 0.5))
        let x0 = Int(fx), y0 = Int(fy)
        let x1 = min(width - 1, x0 + 1), y1 = min(height - 1, y0 + 1)
        let tx = Float(fx - Double(x0)), ty = Float(fy - Double(y0))
        let a00 = alpha[y0 * width + x0], a10 = alpha[y0 * width + x1]
        let a01 = alpha[y1 * width + x0], a11 = alpha[y1 * width + x1]
        let top = a00 + (a10 - a00) * tx
        let bot = a01 + (a11 - a01) * tx
        return top + (bot - top) * ty
    }

    /// Tight bounding box of non-zero subject pixels in normalized 0..1 coordinates.
    func subjectBounds() -> CGRect {
        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                if alpha[y * width + x] > 0.35 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else {
            return CGRect(x: 0.1, y: 0.08, width: 0.8, height: 0.84)
        }
        return CGRect(
            x: Double(minX) / Double(width),
            y: Double(minY) / Double(height),
            width: Double(maxX - minX + 1) / Double(width),
            height: Double(maxY - minY + 1) / Double(height))
    }
}

enum AILabCompositor {

    // MARK: - 20 Built-In Categorized Scenes

    static let builtInScenes: [AILabScene] = [
        AILabScene(id: "sunset_beach", name: "황금빛 노을 해변",
                   categories: [.featured, .outdoor, .portrait, .wedding],
                   ambientR: 0.95, ambientG: 0.68, ambientB: 0.44, lightDir: 0.35, warmth: 0.35),
        AILabScene(id: "minimal_interior", name: "밝은 미니멀 인테리어",
                   categories: [.featured, .indoor, .portrait, .studio],
                   ambientR: 0.90, ambientG: 0.88, ambientB: 0.84, lightDir: -0.45, warmth: 0.06),
        AILabScene(id: "white_studio", name: "퓨어 화이트 스튜디오",
                   categories: [.featured, .studio, .portrait],
                   ambientR: 0.96, ambientG: 0.96, ambientB: 0.97, lightDir: 0.0, warmth: -0.02),
        AILabScene(id: "gray_cyclorama", name: "그레이 시클로라마",
                   categories: [.featured, .studio, .portrait],
                   ambientR: 0.56, ambientG: 0.57, ambientB: 0.60, lightDir: 0.0, warmth: -0.04),
        AILabScene(id: "flower_meadow", name: "꽃밭 파스텔 보케",
                   categories: [.featured, .outdoor, .kids, .wedding],
                   ambientR: 0.84, ambientG: 0.82, ambientB: 0.72, lightDir: 0.2, warmth: 0.16),
        AILabScene(id: "warm_linen", name: "웜 베이지 캔버스",
                   categories: [.featured, .studio, .portrait, .maternity],
                   ambientR: 0.86, ambientG: 0.78, ambientB: 0.68, lightDir: -0.25, warmth: 0.18),
        AILabScene(id: "id_skyblue", name: "증명 스카이블루",
                   categories: [.studio, .portrait],
                   ambientR: 0.76, ambientG: 0.86, ambientB: 0.95, lightDir: 0.0, warmth: -0.08),
        AILabScene(id: "dark_cinema", name: "다크 시네마 스튜디오",
                   categories: [.studio, .portrait],
                   ambientR: 0.22, ambientG: 0.25, ambientB: 0.32, lightDir: -0.5, warmth: -0.10),
        AILabScene(id: "pastel_pink_studio", name: "파스텔 핑크 스튜디오",
                   categories: [.studio, .kids, .maternity],
                   ambientR: 0.95, ambientG: 0.83, ambientB: 0.86, lightDir: 0.0, warmth: 0.10),
        AILabScene(id: "sunlit_garden", name: "로맨틱 햇살 정원",
                   categories: [.outdoor, .wedding, .portrait],
                   ambientR: 0.78, ambientG: 0.84, ambientB: 0.66, lightDir: 0.4, warmth: 0.15),
        AILabScene(id: "silk_drape", name: "실크 화이트 드레이프",
                   categories: [.wedding, .maternity, .studio],
                   ambientR: 0.95, ambientG: 0.92, ambientB: 0.88, lightDir: 0.25, warmth: 0.12),
        AILabScene(id: "golden_backlight", name: "골든 역광 스튜디오",
                   categories: [.maternity, .wedding, .portrait],
                   ambientR: 0.94, ambientG: 0.74, ambientB: 0.48, lightDir: 0.0, warmth: 0.38),
        AILabScene(id: "modern_arch", name: "모던 아치 홀",
                   categories: [.indoor, .wedding, .portrait],
                   ambientR: 0.88, ambientG: 0.83, ambientB: 0.77, lightDir: -0.4, warmth: 0.10),
        AILabScene(id: "warm_cafe", name: "우드 카페 웜 라이트",
                   categories: [.indoor, .portrait],
                   ambientR: 0.74, ambientG: 0.58, ambientB: 0.44, lightDir: 0.35, warmth: 0.26),
        AILabScene(id: "city_bluehour", name: "도심 블루아워 보케",
                   categories: [.outdoor, .portrait],
                   ambientR: 0.32, ambientG: 0.44, ambientB: 0.68, lightDir: 0.3, warmth: -0.22),
        AILabScene(id: "school_classic", name: "스쿨 클래식 블루",
                   categories: [.studio, .kids],
                   ambientR: 0.46, ambientG: 0.56, ambientB: 0.70, lightDir: 0.0, warmth: -0.10),
        AILabScene(id: "christmas_bokeh", name: "크리스마스 트리 보케",
                   categories: [.seasonal, .kids, .indoor],
                   ambientR: 0.72, ambientG: 0.54, ambientB: 0.36, lightDir: 0.0, warmth: 0.28),
        AILabScene(id: "winter_snow", name: "겨울 설경 스노우",
                   categories: [.seasonal, .outdoor, .kids],
                   ambientR: 0.82, ambientG: 0.89, ambientB: 0.96, lightDir: -0.2, warmth: -0.16),
        AILabScene(id: "autumn_foliage", name: "가을 단풍 보케",
                   categories: [.seasonal, .outdoor, .portrait],
                   ambientR: 0.86, ambientG: 0.54, ambientB: 0.34, lightDir: 0.3, warmth: 0.30),
        AILabScene(id: "spring_blossom", name: "봄 벚꽃 파스텔",
                   categories: [.seasonal, .outdoor, .wedding],
                   ambientR: 0.94, ambientG: 0.84, ambientB: 0.88, lightDir: 0.2, warmth: 0.12),
    ]

    // MARK: - Procedural Scene Backdrop Renderer (High-Res & Thumbnail)

    private static var bgThumbCache: [String: CGImage] = [:]
    private static let bgLock = NSLock()

    static func sceneThumbnail(for scene: AILabScene, customDir: URL? = nil) -> CGImage? {
        bgLock.lock()
        if let hit = bgThumbCache[scene.id] {
            bgLock.unlock()
            return hit
        }
        bgLock.unlock()
        let img = renderBackdrop(scene: scene, width: 180, height: 220, customDir: customDir)
        if let img {
            bgLock.lock()
            bgThumbCache[scene.id] = img
            bgLock.unlock()
        }
        return img
    }

    static func renderBackdrop(scene: AILabScene, width: Int, height: Int, customDir: URL? = nil) -> CGImage? {
        if scene.isCustom, let fn = scene.customFileName {
            let dir = customDir ?? customBackgroundDir()
            let url = dir.appendingPathComponent(fn)
            if let loaded = Presets.loadOrientedImage(url: url) {
                return coverCrop(loaded, width: width, height: height)
            }
        }
        let w = max(8, width), h = max(8, height)
        let cs = ColorManagement.sRGB
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let fw = CGFloat(w), fh = CGFloat(h)
        func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: cs, components: [r, g, b, a])!
        }
        func linearGrad(_ stops: [(CGFloat, CGColor)], start: CGPoint, end: CGPoint) {
            let colors = stops.map { $0.1 } as CFArray
            let locs = stops.map { $0.0 }
            if let g = CGGradient(colorsSpace: cs, colors: colors, locations: locs) {
                ctx.drawLinearGradient(g, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        }
        func radialGlow(cx: CGFloat, cy: CGFloat, r: CGFloat, color: CGColor, edge: CGColor) {
            if let g = CGGradient(colorsSpace: cs, colors: [color, edge] as CFArray, locations: [0, 1]) {
                ctx.drawRadialGradient(g, startCenter: CGPoint(x: cx, y: cy), startRadius: 0,
                                       endCenter: CGPoint(x: cx, y: cy), endRadius: r, options: [])
            }
        }
        func bokehOrbs(seed: UInt64, count: Int, palette: [(CGFloat, CGFloat, CGFloat)],
                       yMin: CGFloat = 0.05, yMax: CGFloat = 0.95, alpha: CGFloat = 0.34, maxR: CGFloat = 0.14) {
            var s = seed
            func rnd() -> CGFloat {
                s = s &* 6364136223846793005 &+ 1442695040888963407
                return CGFloat((s >> 33) & 0x7FFFFFFF) / CGFloat(0x7FFFFFFF)
            }
            for _ in 0..<count {
                let x = rnd() * fw
                let y = (yMin + rnd() * (yMax - yMin)) * fh
                let r = (0.025 + rnd() * maxR) * min(fw, fh)
                let c = palette[Int(rnd() * CGFloat(palette.count)) % palette.count]
                let a = alpha * (0.45 + 0.55 * rnd())
                radialGlow(cx: x, cy: y, r: r, color: rgba(c.0, c.1, c.2, a), edge: rgba(c.0, c.1, c.2, 0))
            }
        }

        // CoreGraphics uses y=0 at bottom, y=fh at top
        switch scene.id {
        case "sunset_beach":
            linearGrad([
                (0.00, rgba(0.28, 0.24, 0.30)),
                (0.32, rgba(0.68, 0.44, 0.34)),
                (0.46, rgba(0.98, 0.72, 0.42)),
                (0.70, rgba(0.95, 0.58, 0.46)),
                (1.00, rgba(0.45, 0.44, 0.64)),
            ], start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: fh))
            radialGlow(cx: fw * 0.62, cy: fh * 0.52, r: min(fw, fh) * 0.55,
                       color: rgba(1.0, 0.92, 0.68, 0.85), edge: rgba(1.0, 0.70, 0.38, 0))
            bokehOrbs(seed: 101, count: 22, palette: [(1.0, 0.86, 0.55), (1.0, 0.72, 0.48)], yMin: 0.05, yMax: 0.45, alpha: 0.30, maxR: 0.08)

        case "minimal_interior":
            linearGrad([
                (0.0, rgba(0.76, 0.73, 0.68)),
                (0.28, rgba(0.86, 0.84, 0.80)),
                (1.0, rgba(0.95, 0.94, 0.91)),
            ], start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: fh))
            // Soft diagonal window sunlight shafts
            ctx.saveGState()
            ctx.setFillColor(rgba(1.0, 0.98, 0.92, 0.32))
            for k in 0..<3 {
                let x0 = fw * (0.05 + CGFloat(k) * 0.24)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: x0, y: fh))
                ctx.addLine(to: CGPoint(x: x0 + fw * 0.14, y: fh))
                ctx.addLine(to: CGPoint(x: x0 + fw * 0.34, y: fh * 0.15))
                ctx.addLine(to: CGPoint(x: x0 + fw * 0.18, y: fh * 0.15))
                ctx.closePath()
                ctx.fillPath()
            }
            ctx.restoreGState()
            radialGlow(cx: fw * 0.22, cy: fh * 0.80, r: fw * 0.85, color: rgba(1, 0.99, 0.96, 0.55), edge: rgba(1, 1, 1, 0))

        case "white_studio":
            linearGrad([(0, rgba(0.87, 0.88, 0.90)), (0.30, rgba(0.95, 0.96, 0.97)), (1, rgba(0.99, 0.99, 1.0))],
                       start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: fh))
            radialGlow(cx: fw * 0.5, cy: fh * 0.65, r: max(fw, fh) * 0.72, color: rgba(1, 1, 1, 0.75), edge: rgba(0.86, 0.88, 0.91, 0))

        case "gray_cyclorama":
            linearGrad([(0, rgba(0.24, 0.25, 0.28)), (1, rgba(0.36, 0.38, 0.42))], start: .zero, end: CGPoint(x: 0, y: fh))
            radialGlow(cx: fw * 0.5, cy: fh * 0.60, r: max(fw, fh) * 0.68, color: rgba(0.66, 0.68, 0.72, 0.88), edge: rgba(0.18, 0.19, 0.22, 0))

        case "flower_meadow":
            linearGrad([
                (0.0, rgba(0.34, 0.46, 0.28)),
                (0.45, rgba(0.54, 0.66, 0.42)),
                (0.75, rgba(0.84, 0.86, 0.78)),
                (1.0, rgba(0.92, 0.94, 0.96)),
            ], start: .zero, end: CGPoint(x: 0, y: fh))
            bokehOrbs(seed: 202, count: 44,
                      palette: [(0.98, 0.86, 0.42), (0.94, 0.68, 0.80), (0.82, 0.72, 0.96), (0.98, 0.96, 0.88)],
                      yMin: 0.05, yMax: 0.72, alpha: 0.52, maxR: 0.10)

        case "warm_linen":
            linearGrad([(0, rgba(0.68, 0.58, 0.48)), (1, rgba(0.88, 0.81, 0.72))], start: .zero, end: CGPoint(x: 0, y: fh))
            radialGlow(cx: fw * 0.44, cy: fh * 0.64, r: max(fw, fh) * 0.70, color: rgba(0.96, 0.90, 0.82, 0.78), edge: rgba(0.60, 0.50, 0.40, 0))
            bokehOrbs(seed: 303, count: 16, palette: [(0.96, 0.91, 0.84), (0.76, 0.66, 0.56)], alpha: 0.16, maxR: 0.22)

        case "id_skyblue":
            linearGrad([(0, rgba(0.74, 0.85, 0.95)), (1, rgba(0.85, 0.92, 0.98))], start: .zero, end: CGPoint(x: 0, y: fh))
            radialGlow(cx: fw * 0.5, cy: fh * 0.62, r: max(fw, fh) * 0.65, color: rgba(0.90, 0.95, 1.0, 0.55), edge: rgba(0.72, 0.84, 0.95, 0))

        case "dark_cinema":
            linearGrad([(0, rgba(0.06, 0.07, 0.10)), (1, rgba(0.14, 0.16, 0.22))], start: .zero, end: CGPoint(x: 0, y: fh))
            radialGlow(cx: fw * 0.38, cy: fh * 0.66, r: max(fw, fh) * 0.64, color: rgba(0.32, 0.38, 0.48, 0.72), edge: rgba(0.05, 0.06, 0.09, 0))

        case "pastel_pink_studio":
            linearGrad([(0, rgba(0.86, 0.70, 0.74)), (1, rgba(0.98, 0.88, 0.90))], start: .zero, end: CGPoint(x: 0, y: fh))
            radialGlow(cx: fw * 0.5, cy: fh * 0.65, r: max(fw, fh) * 0.65, color: rgba(1.0, 0.93, 0.94, 0.70), edge: rgba(0.88, 0.72, 0.76, 0))

        case "sunlit_garden":
            linearGrad([(0, rgba(0.22, 0.36, 0.22)), (0.55, rgba(0.42, 0.56, 0.34)), (1, rgba(0.82, 0.88, 0.74))],
                       start: .zero, end: CGPoint(x: 0, y: fh))
            radialGlow(cx: fw * 0.74, cy: fh * 0.84, r: max(fw, fh) * 0.62, color: rgba(1.0, 0.96, 0.78, 0.75), edge: rgba(1, 0.96, 0.78, 0))
            bokehOrbs(seed: 404, count: 36, palette: [(0.98, 0.94, 0.72), (0.62, 0.78, 0.48), (1.0, 1.0, 0.90)], alpha: 0.42, maxR: 0.13)

        case "silk_drape":
            linearGrad([(0, rgba(0.82, 0.78, 0.73)), (0.5, rgba(0.94, 0.91, 0.87)), (1, rgba(0.99, 0.98, 0.95))],
                       start: CGPoint(x: 0, y: 0), end: CGPoint(x: fw, y: fh))
            bokehOrbs(seed: 505, count: 14, palette: [(1.0, 0.99, 0.96), (0.86, 0.81, 0.76)], alpha: 0.36, maxR: 0.34)

        case "golden_backlight":
            linearGrad([(0, rgba(0.32, 0.20, 0.14)), (0.5, rgba(0.68, 0.44, 0.24)), (1, rgba(0.95, 0.74, 0.44))],
                       start: .zero, end: CGPoint(x: 0, y: fh))
            radialGlow(cx: fw * 0.5, cy: fh * 0.60, r: max(fw, fh) * 0.68, color: rgba(1.0, 0.92, 0.68, 0.92), edge: rgba(0.68, 0.40, 0.18, 0))
            bokehOrbs(seed: 606, count: 24, palette: [(1.0, 0.88, 0.58), (1.0, 0.72, 0.38)], alpha: 0.32, maxR: 0.12)

        case "modern_arch":
            linearGrad([(0, rgba(0.70, 0.64, 0.58)), (1, rgba(0.88, 0.84, 0.79))], start: .zero, end: CGPoint(x: 0, y: fh))
            // Soft architectural arch silhouette
            ctx.saveGState()
            let archW = fw * 0.56, archX = (fw - archW) * 0.5
            ctx.setFillColor(rgba(0.96, 0.93, 0.89, 0.72))
            ctx.addPath(CGPath(roundedRect: CGRect(x: archX, y: 0, width: archW, height: fh * 0.84),
                               cornerWidth: archW * 0.5, cornerHeight: archW * 0.5, transform: nil))
            ctx.fillPath()
            ctx.restoreGState()
            radialGlow(cx: fw * 0.35, cy: fh * 0.72, r: fw * 0.75, color: rgba(1, 0.97, 0.92, 0.48), edge: rgba(1, 1, 1, 0))

        case "warm_cafe":
            linearGrad([(0, rgba(0.20, 0.14, 0.10)), (0.55, rgba(0.38, 0.26, 0.18)), (1, rgba(0.26, 0.18, 0.13))],
                       start: .zero, end: CGPoint(x: 0, y: fh))
            bokehOrbs(seed: 707, count: 32, palette: [(1.0, 0.82, 0.48), (0.96, 0.66, 0.34), (1.0, 0.94, 0.76)], alpha: 0.46, maxR: 0.12)

        case "city_bluehour":
            linearGrad([(0, rgba(0.08, 0.12, 0.22)), (0.55, rgba(0.16, 0.26, 0.44)), (1, rgba(0.24, 0.38, 0.58))],
                       start: .zero, end: CGPoint(x: 0, y: fh))
            bokehOrbs(seed: 808, count: 40,
                      palette: [(1.0, 0.82, 0.44), (0.48, 0.82, 1.0), (1.0, 0.56, 0.48), (0.95, 0.95, 1.0)],
                      yMin: 0.08, yMax: 0.78, alpha: 0.44, maxR: 0.09)

        case "school_classic":
            linearGrad([(0, rgba(0.24, 0.32, 0.44)), (1, rgba(0.42, 0.54, 0.68))], start: .zero, end: CGPoint(x: 0, y: fh))
            radialGlow(cx: fw * 0.5, cy: fh * 0.60, r: max(fw, fh) * 0.64, color: rgba(0.58, 0.70, 0.84, 0.78), edge: rgba(0.20, 0.28, 0.38, 0))
            bokehOrbs(seed: 909, count: 22, palette: [(0.64, 0.76, 0.88), (0.30, 0.40, 0.54)], alpha: 0.22, maxR: 0.22)

        case "christmas_bokeh":
            linearGrad([(0, rgba(0.12, 0.18, 0.14)), (0.55, rgba(0.18, 0.26, 0.18)), (1, rgba(0.28, 0.20, 0.16))],
                       start: .zero, end: CGPoint(x: 0, y: fh))
            bokehOrbs(seed: 1010, count: 48,
                      palette: [(1.0, 0.86, 0.44), (1.0, 0.95, 0.74), (0.92, 0.32, 0.28), (1.0, 0.74, 0.36)],
                      alpha: 0.55, maxR: 0.10)

        case "winter_snow":
            linearGrad([(0, rgba(0.68, 0.78, 0.88)), (0.55, rgba(0.84, 0.90, 0.96)), (1, rgba(0.92, 0.96, 1.0))],
                       start: .zero, end: CGPoint(x: 0, y: fh))
            bokehOrbs(seed: 1111, count: 42, palette: [(1.0, 1.0, 1.0), (0.86, 0.94, 1.0)], alpha: 0.58, maxR: 0.09)

        case "autumn_foliage":
            linearGrad([(0, rgba(0.36, 0.18, 0.10)), (0.55, rgba(0.72, 0.38, 0.18)), (1, rgba(0.92, 0.68, 0.36))],
                       start: .zero, end: CGPoint(x: 0, y: fh))
            bokehOrbs(seed: 1212, count: 40,
                      palette: [(0.98, 0.64, 0.24), (0.88, 0.32, 0.18), (1.0, 0.84, 0.42)],
                      alpha: 0.48, maxR: 0.12)

        default: // spring_blossom
            linearGrad([(0, rgba(0.86, 0.76, 0.82)), (0.55, rgba(0.95, 0.86, 0.90)), (1, rgba(0.84, 0.92, 0.98))],
                       start: .zero, end: CGPoint(x: 0, y: fh))
            bokehOrbs(seed: 1313, count: 42,
                      palette: [(1.0, 0.84, 0.90), (1.0, 0.95, 0.97), (0.96, 0.72, 0.82)],
                      alpha: 0.52, maxR: 0.11)
        }
        return ctx.makeImage()
    }

    // MARK: - Live Subject Cutout + Background Harmonization Compositor

    /// Composite the subject (with transform + editable mask) over either a transparency checkerboard
    /// (`scene == nil`) or the selected scene backdrop with edge feathering, color/lighting harmonization,
    /// and soft studio drop shadow.
    static func composite(
        source: CGImage,
        mask: AILabEditableMask,
        transform: AILabSubjectTransform,
        scene: AILabScene?,
        harmonizeStrength: Double = 45,
        edgeFeather: Double = 35,
        shadowStrength: Double = 28,
        outputMaxDim: Int = 960,
        customDir: URL? = nil
    ) -> CGImage? {
        let srcW = source.width, srcH = source.height
        let scaleDown = min(1.0, Double(outputMaxDim) / Double(max(srcW, srcH)))
        let outW = max(16, Int((Double(srcW) * scaleDown).rounded()))
        let outH = max(16, Int((Double(srcH) * scaleDown).rounded()))

        // Decode source at output dimensions for fast per-pixel compositing
        let space = ColorManagement.workingSpace(for: source)
        guard let srcRGBA = decodeScaledRGBA(source, width: outW, height: outH, space: space) else { return nil }

        // Background pixels: either scene backdrop or neutral transparency checkerboard
        let bgRGBA: [UInt8]
        if let scene, let bgImg = renderBackdrop(scene: scene, width: outW, height: outH, customDir: customDir),
           let decoded = decodeScaledRGBA(bgImg, width: outW, height: outH, space: space) {
            bgRGBA = decoded
        } else {
            bgRGBA = makeCheckerboardRGBA(width: outW, height: outH, cell: max(8, outW / 44))
        }

        let hasScene = (scene != nil)
        let harm = hasScene ? max(0, min(1, harmonizeStrength / 100.0)) : 0.0
        let feath = max(0, min(1, edgeFeather / 100.0))
        let shad = hasScene ? max(0, min(1, shadowStrength / 100.0)) : 0.0

        // Target ambient tint & luminance for local harmonization
        let ambR = scene?.ambientR ?? 0.5
        let ambG = scene?.ambientG ?? 0.5
        let ambB = scene?.ambientB ?? 0.5
        let ambLuma = 0.2126 * ambR + 0.7152 * ambG + 0.0722 * ambB
        let lightDir = scene?.lightDir ?? 0.0
        let warmth = scene?.warmth ?? 0.0

        // Precompute inverse transform parameters (centered at 0.5, 0.5)
        let invScale = 1.0 / max(0.25, transform.scale)
        let offX = transform.offsetX
        let offY = transform.offsetY
        let shOffX = -0.018 * (lightDir == 0 ? 0.35 : lightDir)
        let shOffY = 0.014

        // Alpha feather contrast range
        let loCut = Float(0.08 + 0.14 * (1.0 - feath))
        let hiCut = Float(0.72 + 0.22 * feath)
        let invCut = 1.0 / max(0.05, hiCut - loCut)

        var out = [UInt8](repeating: 255, count: outW * outH * 4)

        func mapToSourceUV(_ u: Double, _ v: Double) -> (Double, Double)? {
            var su = (u - 0.5 - offX) * invScale + 0.5
            var sv = (v - 0.5 - offY) * invScale + 0.5
            if transform.flipH { su = 1.0 - su }
            if transform.flipV { sv = 1.0 - sv }
            if su < transform.cropLeft || su > (1.0 - transform.cropRight) ||
               sv < transform.cropTop  || sv > (1.0 - transform.cropBottom) {
                return nil
            }
            if su < 0 || su > 1 || sv < 0 || sv > 1 { return nil }
            return (su, sv)
        }

        for y in 0..<outH {
            let v = (Double(y) + 0.5) / Double(outH)
            for x in 0..<outW {
                let u = (Double(x) + 0.5) / Double(outW)
                let idx = (y * outW + x) * 4

                var br = Double(bgRGBA[idx]) / 255.0
                var bg = Double(bgRGBA[idx + 1]) / 255.0
                var bb = Double(bgRGBA[idx + 2]) / 255.0

                // Subtle studio contact / drop shadow cast onto background
                if shad > 0.005 {
                    if let (shu, shv) = mapToSourceUV(u - shOffX, v - shOffY) {
                        let shA = Double(mask.sample(u: shu, v: shv))
                        if shA > 0.05 {
                            let darken = 1.0 - shA * shad * 0.34
                            br *= darken; bg *= darken; bb *= darken
                        }
                    }
                }

                guard let (su, sv) = mapToSourceUV(u, v) else {
                    out[idx]     = UInt8(max(0, min(255, Int((br * 255).rounded()))))
                    out[idx + 1] = UInt8(max(0, min(255, Int((bg * 255).rounded()))))
                    out[idx + 2] = UInt8(max(0, min(255, Int((bb * 255).rounded()))))
                    out[idx + 3] = 255
                    continue
                }

                let rawA = mask.sample(u: su, v: sv)
                let tA = max(0, min(1, (rawA - loCut) * invCut))
                let a = Double(tA * tA * (3 - 2 * tA))

                if a <= 0.002 {
                    out[idx]     = UInt8(max(0, min(255, Int((br * 255).rounded()))))
                    out[idx + 1] = UInt8(max(0, min(255, Int((bg * 255).rounded()))))
                    out[idx + 2] = UInt8(max(0, min(255, Int((bb * 255).rounded()))))
                    out[idx + 3] = 255
                    continue
                }

                // Bilinear sample source pixel at (su, sv)
                let sx = max(0, min(Double(outW - 1), su * Double(outW) - 0.5))
                let sy = max(0, min(Double(outH - 1), sv * Double(outH) - 0.5))
                let sx0 = Int(sx), sy0 = Int(sy)
                let sx1 = min(outW - 1, sx0 + 1), sy1 = min(outH - 1, sy0 + 1)
                let fx = sx - Double(sx0), fy = sy - Double(sy0)
                let i00 = (sy0 * outW + sx0) * 4, i10 = (sy0 * outW + sx1) * 4
                let i01 = (sy1 * outW + sx0) * 4, i11 = (sy1 * outW + sx1) * 4

                func bilerp(_ c: Int) -> Double {
                    let top = Double(srcRGBA[i00 + c]) * (1 - fx) + Double(srcRGBA[i10 + c]) * fx
                    let bot = Double(srcRGBA[i01 + c]) * (1 - fx) + Double(srcRGBA[i11 + c]) * fx
                    return (top * (1 - fy) + bot * fy) / 255.0
                }
                var fr = bilerp(0), fg = bilerp(1), fb = bilerp(2)

                // Local Color & Rim-Light Harmonization + Edge Decontamination
                if harm > 0.002 {
                    // Ambient color cast & mild exposure pull toward backdrop lighting
                    let expShift = (ambLuma - 0.52) * 0.18 * harm
                    let mul = 1.0 + expShift
                    fr = fr * mul + warmth * 0.055 * harm + (ambR - 0.5) * 0.065 * harm
                    fg = fg * mul + (ambG - 0.5) * 0.045 * harm
                    fb = fb * mul - warmth * 0.055 * harm + (ambB - 0.5) * 0.065 * harm

                    // Soft edge light wrap (simulates background backlight wrapping around hair & shoulders)
                    let edgeBand = a * (1.0 - a) * 4.0
                    let sideBias = 0.55 + 0.45 * max(0, min(1, 0.5 + lightDir * (u - 0.5) * 2.0))
                    let wrap = edgeBand * harm * 0.42 * sideBias
                    fr = fr * (1 - wrap) + br * wrap
                    fg = fg * (1 - wrap) + bg * wrap
                    fb = fb * (1 - wrap) + bb * wrap
                }

                let rr = max(0, min(1, br * (1 - a) + fr * a))
                let rg = max(0, min(1, bg * (1 - a) + fg * a))
                let rb = max(0, min(1, bb * (1 - a) + fb * a))
                out[idx]     = UInt8(Int((rr * 255).rounded()))
                out[idx + 1] = UInt8(Int((rg * 255).rounded()))
                out[idx + 2] = UInt8(Int((rb * 255).rounded()))
                out[idx + 3] = 255
            }
        }
        return try? Pipeline.rgbaToCG(out, width: outW, height: outH, colorSpace: space)
    }

    // MARK: - Persistence (Custom Backgrounds & AI Lab Scene Presets)

    private static var appSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("XynxPixPro", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func customBackgroundDir() -> URL {
        let dir = appSupportDir.appendingPathComponent("ailab_backgrounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func loadCustomScenes() -> [AILabScene] {
        let url = appSupportDir.appendingPathComponent("ailab_custom_scenes.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([AILabScene].self, from: data) else { return [] }
        return list
    }

    static func saveCustomScenes(_ list: [AILabScene]) {
        let url = appSupportDir.appendingPathComponent("ailab_custom_scenes.json")
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func importCustomBackground(from srcURL: URL) -> AILabScene? {
        guard let img = Presets.loadOrientedImage(url: srcURL) else { return nil }
        let id = "custom_bg_\(UUID().uuidString.prefix(8))"
        let fileName = "\(id).jpg"
        let dstURL = customBackgroundDir().appendingPathComponent(fileName)
        guard let dest = CGImageDestinationCreateWithURL(dstURL as CFURL, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.90] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }

        // Extract ambient RGB average from custom background for realistic local harmonization
        let small = decodeScaledRGBA(img, width: 32, height: 32) ?? []
        var sr = 0.0, sg = 0.0, sb = 0.0
        let n = small.count / 4
        if n > 0 {
            for i in 0..<n {
                sr += Double(small[i * 4]) / 255.0
                sg += Double(small[i * 4 + 1]) / 255.0
                sb += Double(small[i * 4 + 2]) / 255.0
            }
            sr /= Double(n); sg /= Double(n); sb /= Double(n)
        } else {
            sr = 0.5; sg = 0.5; sb = 0.5
        }
        let title = (srcURL.lastPathComponent as NSString).deletingPathExtension
        return AILabScene(
            id: id, name: title, categories: [.all], isCustom: true, customFileName: fileName,
            ambientR: sr, ambientG: sg, ambientB: sb, lightDir: 0, warmth: (sr - sb) * 0.5)
    }

    static func loadScenePresets() -> [AILabScenePreset] {
        let url = appSupportDir.appendingPathComponent("ailab_presets.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([AILabScenePreset].self, from: data) else { return [] }
        return list
    }

    static func saveScenePresets(_ list: [AILabScenePreset]) {
        let url = appSupportDir.appendingPathComponent("ailab_presets.json")
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - Helpers

    private static func decodeScaledRGBA(_ img: CGImage, width: Int, height: Int,
                                         space: CGColorSpace = ColorManagement.sRGB) -> [UInt8]? {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let cs = space
        guard let ctx = CGContext(
            data: &rgba, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
        return rgba
    }

    private static func coverCrop(_ img: CGImage, width: Int, height: Int) -> CGImage? {
        let cs = ColorManagement.workingSpace(for: img)
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        let ow = CGFloat(width), oh = CGFloat(height)
        let scale = max(ow / max(1, iw), oh / max(1, ih))
        let dw = iw * scale, dh = ih * scale
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: (ow - dw) * 0.5, y: (oh - dh) * 0.5, width: dw, height: dh))
        return ctx.makeImage()
    }

    private static func makeCheckerboardRGBA(width: Int, height: Int, cell: Int) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: width * height * 4)
        let c = max(4, cell)
        for y in 0..<height {
            let cy = y / c
            for x in 0..<width {
                let isLight = ((x / c) + cy) % 2 == 0
                let v: UInt8 = isLight ? 236 : 196
                let i = (y * width + x) * 4
                out[i] = v; out[i + 1] = v; out[i + 2] = v; out[i + 3] = 255
            }
        }
        return out
    }
}
