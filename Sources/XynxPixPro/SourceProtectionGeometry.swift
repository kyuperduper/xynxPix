// Shared source-coordinate artwork protection. No detection or RGB bit-depth dependency.
import CoreGraphics
import Foundation

enum ManualProtectionShape: String, Codable, CaseIterable, Sendable {
    case rectangle, ellipse, brush
}

/// A region in the upright source raster, before output crop or rotation.
struct ManualProtectionRegion: Identifiable, Codable, Equatable, Sendable {
    static let limit = 32
    static let minimumSide = 0.005
    static let maximumStrokePoints = 256
    static let radiusRange: ClosedRange<Double> = 0.0025...0.20
    static let featherRange: ClosedRange<Double> = 0...0.60

    private struct Point: Codable, Equatable, Sendable {
        let x: Double
        let y: Double
    }

    let id: UUID
    let shape: ManualProtectionShape
    let feather: Double
    let radius: Double
    private let points: [Point]
    private let x: Double, y: Double, width: Double, height: Double

    /// Exact core box for shapes; conservative bounds only for a brush.
    var unitRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    var stroke: [CGPoint] { points.map { CGPoint(x: $0.x, y: $0.y) } }

    init?(id: UUID = UUID(), unitRect: CGRect, shape: ManualProtectionShape = .rectangle,
          feather: Double = 0.15) {
        let x = Double(unitRect.origin.x), y = Double(unitRect.origin.y)
        let width = Double(unitRect.size.width), height = Double(unitRect.size.height)
        guard shape != .brush, Self.featherRange.contains(feather),
              [x, y, width, height].allSatisfy({ $0.isFinite }),
              x >= 0, y >= 0, width >= Self.minimumSide, height >= Self.minimumSide,
              x + width <= 1, y + height <= 1 else { return nil }
        self.id = id
        self.shape = shape
        self.feather = feather
        self.radius = 0
        self.points = []
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// Brush radius is a fraction of the original raster's shorter side.
    init?(id: UUID = UUID(), stroke: [CGPoint], radius: Double, feather: Double = 0.15) {
        guard !stroke.isEmpty, stroke.count <= Self.maximumStrokePoints,
              Self.radiusRange.contains(radius), Self.featherRange.contains(feather) else { return nil }
        let points = stroke.map { Point(x: Double($0.x), y: Double($0.y)) }
        guard points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { return nil }
        let left = max(0, (points.map(\.x).min() ?? 0) - radius)
        let top = max(0, (points.map(\.y).min() ?? 0) - radius)
        let right = min(1, (points.map(\.x).max() ?? 0) + radius)
        let bottom = min(1, (points.map(\.y).max() ?? 0) + radius)
        self.id = id
        self.shape = .brush
        self.radius = radius
        self.feather = feather
        self.points = points
        self.x = left
        self.y = top
        self.width = right - left
        self.height = bottom - top
    }

    private enum CodingKeys: String, CodingKey { case id, x, y, width, height, shape, feather, points, radius }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // A pre-shape checkpoint was always a 15%-feather rectangle.
        let shape = values.contains(.shape) ? try values.decode(ManualProtectionShape.self, forKey: .shape) : .rectangle
        let feather = values.contains(.feather) ? try values.decode(Double.self, forKey: .feather) : 0.15
        let id = try values.decode(UUID.self, forKey: .id)
        let invalid = DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                         debugDescription: "Invalid manual source protection geometry"))
        let decoded: Self?
        if shape == .brush {
            // A mixed or partial shape record must never become a different mask.
            guard !values.contains(.x), !values.contains(.y),
                  !values.contains(.width), !values.contains(.height) else { throw invalid }
            var encoded = try values.nestedUnkeyedContainer(forKey: .points)
            if let count = encoded.count, count > Self.maximumStrokePoints { throw invalid }
            var stroke: [CGPoint] = []
            while !encoded.isAtEnd {
                guard stroke.count < Self.maximumStrokePoints else { throw invalid }
                let point = try encoded.decode(Point.self)
                stroke.append(CGPoint(x: point.x, y: point.y))
            }
            let radius = try values.decode(Double.self, forKey: .radius)
            decoded = Self(id: id, stroke: stroke, radius: radius, feather: feather)
        } else {
            guard !values.contains(.points), !values.contains(.radius) else { throw invalid }
            let rect = CGRect(x: try values.decode(Double.self, forKey: .x),
                              y: try values.decode(Double.self, forKey: .y),
                              width: try values.decode(Double.self, forKey: .width),
                              height: try values.decode(Double.self, forKey: .height))
            decoded = Self(id: id, unitRect: rect, shape: shape, feather: feather)
        }
        guard let decoded else { throw invalid }
        self = decoded
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        if shape != .rectangle { try values.encode(shape, forKey: .shape) }
        if feather != 0.15 { try values.encode(feather, forKey: .feather) }
        if shape == .brush {
            try values.encode(points, forKey: .points)
            try values.encode(radius, forKey: .radius)
        } else {
            try values.encode(x, forKey: .x)
            try values.encode(y, forKey: .y)
            try values.encode(width, forKey: .width)
            try values.encode(height, forKey: .height)
        }
    }
}

enum SourceProtectionGeometry {
    struct Region: Codable, Equatable, Sendable {
        let inner: CGRect
        let outer: CGRect
        var shape: ManualProtectionShape = .rectangle
        var brush: ManualProtectionRegion? = nil
    }

    static func valid(_ regions: [Region]) -> Bool {
        guard regions.count <= 64 else { return false }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        var brushIDs = Set<UUID>()
        return regions.allSatisfy { region in
            let boxes = [region.inner, region.outer]
            guard boxes.allSatisfy({ r in
                !r.isNull && !r.isInfinite && [r.minX, r.minY, r.maxX, r.maxY].allSatisfy {
                    $0.isFinite && (-2...3).contains($0)
                } && r.width > 0 && r.height > 0
            }), region.inner.intersects(unit), region.outer.contains(region.inner) else { return false }
            if region.shape == .brush {
                guard let brush = region.brush, brushIDs.insert(brush.id).inserted else { return false }
                return Self.region(brush) == region
            }
            return region.brush == nil
        }
    }

    static func region(_ manual: ManualProtectionRegion) -> Region? {
        let inner = manual.unitRect
        if manual.shape == .brush {
            guard !manual.stroke.isEmpty, manual.stroke.count <= ManualProtectionRegion.maximumStrokePoints,
                  ManualProtectionRegion.radiusRange.contains(manual.radius),
                  ManualProtectionRegion.featherRange.contains(manual.feather) else { return nil }
            let fade = manual.radius * 2 * manual.feather
            return Region(inner: inner, outer: inner.insetBy(dx: -fade, dy: -fade), shape: .brush, brush: manual)
        }
        guard ManualProtectionRegion(id: manual.id, unitRect: inner, shape: manual.shape,
                                     feather: manual.feather) != nil else { return nil }
        let outer = inner.insetBy(dx: -inner.width * manual.feather, dy: -inner.height * manual.feather)
        return Region(inner: inner, outer: outer, shape: manual.shape)
    }

    /// A segment is rasterized only on nearby rows and columns. The centerline
    /// uses true pixel distance, so one source-relative radius stays circular.
    private struct BrushSegment {
        let ax: Double, ay: Double, dx: Double, dy: Double
        let radius: Double, outer: Double, lengthSquared: Double
        let firstRow: Int, endRow: Int

        init(from a: CGPoint, to b: CGPoint, radius: Double, outer: Double, width: Int, height: Int) {
            let ax = Double(a.x) * Double(width), ay = Double(a.y) * Double(height)
            let bx = Double(b.x) * Double(width), by = Double(b.y) * Double(height)
            let dx = bx - ax, dy = by - ay
            self.ax = ax
            self.ay = ay
            self.dx = dx
            self.dy = dy
            self.radius = radius
            self.outer = outer
            self.lengthSquared = dx * dx + dy * dy
            self.firstRow = max(0, Int(floor(min(ay, by) - outer)))
            self.endRow = min(height, Int(ceil(max(ay, by) + outer)))
        }

        /// Restrict candidate columns by clipping the line to the row +/- the
        /// outside radius. Unlike an axis-aligned segment box, diagonal strokes
        /// don't visit a large empty rectangle.
        func columns(at y: Double, width: Int) -> Range<Int>? {
            let t0: Double, t1: Double
            if dy == 0 {
                guard abs(y - ay) <= outer else { return nil }
                t0 = 0
                t1 = 1
            } else {
                let low = (y - outer - ay) / dy, high = (y + outer - ay) / dy
                t0 = max(0, min(low, high))
                t1 = min(1, max(low, high))
                guard t0 <= t1 else { return nil }
            }
            let x0 = ax + t0 * dx, x1 = ax + t1 * dx
            let left = max(0, Int(floor(min(x0, x1) - outer)))
            let right = min(width, Int(ceil(max(x0, x1) + outer)))
            return left < right ? left..<right : nil
        }

        func distanceSquared(x: Double, y: Double) -> Double {
            let ox = x - ax, oy = y - ay
            let t = lengthSquared == 0 ? 0 : max(0, min(1, (ox * dx + oy * dy) / lengthSquared))
            let rx = ox - t * dx, ry = oy - t * dy
            return rx * rx + ry * ry
        }
    }

    /// Visit source weights once for both uint8 preview and RGB16 delivery.
    /// Coordinates are top-left, with pixel centers; overlaps use the maximum.
    static func forEachSpan(regions: [Region], width: Int, height: Int,
                            _ apply: (Int, Range<Int>, [Double]) -> Void) {
        guard !regions.isEmpty else { return }
        let w = Double(width), h = Double(height)
        let shortSide = Double(min(width, height))
        let shapes = regions.filter { $0.shape != .brush }
        var segments: [BrushSegment] = []
        for region in regions {
            guard let brush = region.brush else { continue }
            let path = brush.stroke
            guard let first = path.first else { continue }
            let radius = brush.radius * shortSide
            let outer = radius * (1 + 2 * brush.feather)
            if path.count == 1 {
                segments.append(BrushSegment(from: first, to: first, radius: radius, outer: outer, width: width, height: height))
            } else {
                for (a, b) in zip(path, path.dropFirst()) {
                    segments.append(BrushSegment(from: a, to: b, radius: radius, outer: outer, width: width, height: height))
                }
            }
        }
        segments.sort { $0.firstRow < $1.firstRow }
        var active: [BrushSegment] = []
        var nextSegment = 0
        func smooth(_ value: Double) -> Double {
            let t = max(0, min(1, value))
            return t * t * (3 - 2 * t)
        }
        func ramp(_ position: Double, start: Double, end endPoint: Double) -> Double {
            if start == endPoint { return 1 } // zero feather, inside checked by caller
            return smooth((position - start) / (endPoint - start))
        }
        var weights = [Double](repeating: 0, count: width)
        let lowerRow = max(0, Int(floor((regions.map { $0.outer.minY }.min() ?? 0) * h)))
        let upperRow = min(height, Int(ceil((regions.map { $0.outer.maxY }.max() ?? 0) * h)))
        guard lowerRow < upperRow else { return }
        for y in lowerRow..<upperRow {
            let pixelY = Double(y) + 0.5
            let v = pixelY / h
            var start = width, end = 0
            for r in shapes where v >= r.outer.minY && v <= r.outer.maxY {
                let left = max(0, Int(floor(r.outer.minX * w)))
                let right = min(width, Int(ceil(r.outer.maxX * w)))
                guard left < right else { continue }
                start = min(start, left)
                end = max(end, right)
                if r.shape == .ellipse {
                    let ry = Double(r.inner.height) / 2, rx = Double(r.inner.width) / 2
                    let dy = (v - Double(r.inner.midY)) / ry
                    let outerRadius = Double(r.outer.width) / Double(r.inner.width)
                    for x in left..<right where weights[x] < 1 {
                        let dx = ((Double(x) + 0.5) / w - Double(r.inner.midX)) / rx
                        let d2 = dx * dx + dy * dy
                        if d2 <= 1 {
                            weights[x] = 1
                        } else if d2 < outerRadius * outerRadius && outerRadius > 1 {
                            weights[x] = max(weights[x], smooth((outerRadius - sqrt(d2)) / (outerRadius - 1)))
                        }
                    }
                } else {
                    let vertical = min(ramp(v, start: r.outer.minY, end: r.inner.minY),
                                       ramp(v, start: r.outer.maxY, end: r.inner.maxY))
                    for x in left..<right {
                        let u = (Double(x) + 0.5) / w
                        guard u >= r.outer.minX, u <= r.outer.maxX else { continue }
                        let side = min(ramp(u, start: r.outer.minX, end: r.inner.minX),
                                       ramp(u, start: r.outer.maxX, end: r.inner.maxX))
                        weights[x] = max(weights[x], vertical * side)
                    }
                }
            }
            while nextSegment < segments.count && segments[nextSegment].firstRow <= y {
                active.append(segments[nextSegment])
                nextSegment += 1
            }
            active.removeAll { $0.endRow <= y }
            for segment in active {
                guard let columns = segment.columns(at: pixelY, width: width) else { continue }
                start = min(start, columns.lowerBound)
                end = max(end, columns.upperBound)
                let core2 = segment.radius * segment.radius
                let outer2 = segment.outer * segment.outer
                for x in columns where weights[x] < 1 {
                    let d2 = segment.distanceSquared(x: Double(x) + 0.5, y: pixelY)
                    if d2 <= core2 {
                        weights[x] = 1
                    } else if d2 < outer2 && segment.outer > segment.radius {
                        weights[x] = max(weights[x], smooth((segment.outer - sqrt(d2)) / (segment.outer - segment.radius)))
                    }
                }
            }
            guard start < end else { continue }
            apply(y, start..<end, weights)
            for x in start..<end { weights[x] = 0 }
        }
    }

}
