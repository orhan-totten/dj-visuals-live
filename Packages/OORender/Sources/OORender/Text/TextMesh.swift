import CoreGraphics
import CoreText
import Foundation
import simd

/// Solid 3D lettering: a line of text in any installed font, extruded from the font's own outlines.
/// Pure CPU work; build it off the render thread and hand the result to `ObjectMesh`.
public struct TextMesh: Sendable {
    public var positions: [SIMD3<Float>]
    public var normals: [SIMD3<Float>]
    public var indices: [UInt32]
    /// Size of the lettering in font units (the extrusion included in `depth`).
    public var width: Float
    public var height: Float
    public var depth: Float

    /// The largest half-extents after `ObjectMesh` centres the model and divides by its bounding radius:
    /// use them to frame the text so it fills its box without clipping.
    public var normalizedHalfExtents: SIMD2<Float> {
        let half = SIMD3(width, height, depth) / 2
        let radius = max(simd_length(half), .leastNonzeroMagnitude)
        return SIMD2(half.x, half.y) / radius
    }

    public static let maximumCharacters = 80

    /// `thickness` is the extrusion as a fraction of the font size (0.05…1). Returns nil for blank lines,
    /// unknown fonts that fall back to nothing drawable, or lines with no outlines (emoji bitmaps).
    public static func make(line: String, fontName: String, thickness: Float = 0.3, fontSize: CGFloat = 100) -> TextMesh? {
        let text = String(line.prefix(maximumCharacters))
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let font = CTFontCreateWithName(fontName as CFString, fontSize, nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ])
        let ctLine = CTLineCreateWithAttributedString(attributed)
        let depth = Float(fontSize) * min(1, max(0.05, thickness))
        let tolerance = Double(fontSize) * 0.004
        var builder = Builder(front: depth / 2, back: -depth / 2, tolerance: tolerance)

        for run in (CTLineGetGlyphRuns(ctLine) as? [CTRun]) ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let runFont = attributes[kCTFontAttributeName as String].map { $0 as! CTFont } ?? font
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var origins = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &origins)
            for (glyph, origin) in zip(glyphs, origins) {
                var transform = CGAffineTransform(translationX: origin.x, y: origin.y)
                guard let path = CTFontCreatePathForGlyph(runFont, glyph, &transform) else { continue }
                builder.addGlyph(Outline.contours(of: path, tolerance: tolerance))
            }
        }
        guard !builder.indices.isEmpty else { return nil }
        let low = builder.low, high = builder.high
        return TextMesh(positions: builder.positions, normals: builder.normals, indices: builder.indices,
                        width: high.x - low.x, height: high.y - low.y, depth: depth)
    }

    private struct Builder {
        let front: Float
        let back: Float
        let tolerance: Double
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        var low = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var high = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)

        mutating func addGlyph(_ contours: [[SIMD2<Double>]]) {
            guard !contours.isEmpty else { return }
            for (a, b, c) in Outline.caps(contours) {
                emit([point(a, front), point(b, front), point(c, front)], normal: SIMD3(0, 0, 1))
                emit([point(a, back), point(c, back), point(b, back)], normal: SIMD3(0, 0, -1))
            }
            for contour in contours { addWalls(contour, glyph: contours) }
        }

        /// Side walls, only where the edge separates filled from empty under the font's non-zero rule (so the
        /// overlap of two outlines grows no inner wall). Gentle bends share a normal so curves look round.
        private mutating func addWalls(_ contour: [SIMD2<Double>], glyph: [[SIMD2<Double>]]) {
            let count = contour.count
            guard count >= 3 else { return }
            let probe = tolerance * 0.5
            // Each edge's outward normal, or nil when both sides are filled or both empty.
            let edges: [SIMD3<Float>?] = (0..<count).map { i in
                let a = contour[i], b = contour[(i + 1) % count]
                let d = b - a
                let length = simd_length(d)
                guard length > 0 else { return nil }
                let right = SIMD2(d.y, -d.x) / length
                let middle = (a + b) / 2
                let filledRight = Outline.winding(middle + right * probe, glyph) != 0
                let filledLeft = Outline.winding(middle - right * probe, glyph) != 0
                guard filledRight != filledLeft else { return nil }
                let out = filledRight ? -right : right
                return SIMD3(Float(out.x), Float(out.y), 0)
            }
            let smoothing = Float(cos(35 * Double.pi / 180))
            let shared: [SIMD3<Float>?] = (0..<count).map { i in
                guard let before = edges[(i + count - 1) % count], let after = edges[i] else { return nil }
                return simd_dot(before, after) >= smoothing ? simd_normalize(before + after) : nil
            }
            for i in 0..<count {
                guard let normal = edges[i] else { continue }
                var a = contour[i], b = contour[(i + 1) % count]
                var na = shared[i] ?? normal, nb = shared[(i + 1) % count] ?? normal
                // Wind each wall quad so its face points the same way as its normal.
                let d = b - a
                if Double(normal.x) * d.y - Double(normal.y) * d.x < 0 {
                    swap(&a, &b)
                    swap(&na, &nb)
                }
                let af = point(a, front), ab = point(a, back), bf = point(b, front), bb = point(b, back)
                emit([af, bb, bf], normals: [na, nb, nb])
                emit([af, ab, bb], normals: [na, na, nb])
            }
        }

        private mutating func point(_ p: SIMD2<Double>, _ z: Float) -> SIMD3<Float> {
            let v = SIMD2(Float(p.x), Float(p.y))
            low = simd_min(low, v)
            high = simd_max(high, v)
            return SIMD3(v, z)
        }

        private mutating func emit(_ points: [SIMD3<Float>], normal: SIMD3<Float>) {
            emit(points, normals: [normal, normal, normal])
        }

        private mutating func emit(_ points: [SIMD3<Float>], normals: [SIMD3<Float>]) {
            for (point, normal) in zip(points, normals) {
                indices.append(UInt32(positions.count))
                positions.append(point)
                self.normals.append(normal)
            }
        }
    }
}

/// Glyph outlines as polygons, and a small ear-clipping triangulator that handles holes (o, e, a, B…).
enum Outline {
    struct Shape {
        var outer: [SIMD2<Double>]
        var holes: [[SIMD2<Double>]]
    }

    /// Flattens a glyph path into closed polygons, dropping repeated points.
    static func contours(of path: CGPath, tolerance: Double) -> [[SIMD2<Double>]] {
        var contours: [[SIMD2<Double>]] = []
        var current: [SIMD2<Double>] = []
        var start = SIMD2<Double>.zero
        func add(_ p: SIMD2<Double>) {
            if let last = current.last, simd_distance(last, p) <= tolerance { return }
            current.append(p)
        }
        func finish() {
            if let first = current.first, let last = current.last, current.count > 1,
               simd_distance(first, last) <= tolerance { current.removeLast() }
            current = simplified(current, tolerance: tolerance)
            if current.count >= 3, abs(signedArea(current)) > tolerance * tolerance { contours.append(current) }
            current = []
        }
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            let points = element.points
            func p(_ i: Int) -> SIMD2<Double> { SIMD2(Double(points[i].x), Double(points[i].y)) }
            switch element.type {
            case .moveToPoint:
                finish()
                start = p(0)
                add(start)
            case .addLineToPoint:
                add(p(0))
            case .addQuadCurveToPoint:
                let from = current.last ?? start, control = p(0), to = p(1)
                let steps = 6
                for step in 1...steps {
                    let t = Double(step) / Double(steps), u = 1 - t
                    add(from * (u * u) + control * (2 * u * t) + to * (t * t))
                }
            case .addCurveToPoint:
                let from = current.last ?? start, c1 = p(0), c2 = p(1), to = p(2)
                let steps = 8
                for step in 1...steps {
                    let t = Double(step) / Double(steps), u = 1 - t
                    add(from * (u * u * u) + c1 * (3 * u * u * t) + c2 * (3 * u * t * t) + to * (t * t * t))
                }
            case .closeSubpath:
                finish()
            @unknown default:
                break
            }
        }
        finish()
        return contours
    }

    /// Removes points that sit on a straight line between their neighbours.
    static func simplified(_ points: [SIMD2<Double>], tolerance: Double) -> [SIMD2<Double>] {
        guard points.count > 3 else { return points }
        var result: [SIMD2<Double>] = []
        for i in points.indices {
            let previous = result.last ?? points[(i + points.count - 1) % points.count]
            let next = points[(i + 1) % points.count]
            let chord = next - previous
            let length = simd_length(chord)
            let offset = length > 0 ? abs(cross(chord, points[i] - previous)) / length : 0
            if offset > tolerance * 0.25 { result.append(points[i]) }
        }
        return result.count >= 3 ? result : points
    }

    /// Groups contours into filled shapes with their holes. The contour with the largest area is certainly an
    /// outline, so its winding tells outlines from holes, whichever convention the font uses (TrueType or CFF).
    static func shapes(from contours: [[SIMD2<Double>]]) -> [Shape] {
        guard let largest = contours.max(by: { abs(signedArea($0)) < abs(signedArea($1)) }) else { return [] }
        let outerSign = signedArea(largest) > 0
        var shapes: [Shape] = []
        var holes: [[SIMD2<Double>]] = []
        for contour in contours {
            if (signedArea(contour) > 0) == outerSign {
                shapes.append(Shape(outer: signedArea(contour) > 0 ? contour : contour.reversed(), holes: []))
            } else {
                holes.append(signedArea(contour) < 0 ? contour : contour.reversed())
            }
        }
        for hole in holes {
            // The smallest outline around a hole owns it (the counter of an "o" inside an "@", say).
            let owners = shapes.indices.filter { contains(shapes[$0].outer, hole[0]) }
            guard let owner = owners.min(by: { abs(signedArea(shapes[$0].outer)) < abs(signedArea(shapes[$1].outer)) })
            else {
                // Inside no outline: a filled piece the font happens to wind the other way.
                shapes.append(Shape(outer: hole.reversed(), holes: []))
                continue
            }
            shapes[owner].holes.append(hole)
        }
        return shapes
    }

    static func triangulate(_ shape: Shape) -> [(SIMD2<Double>, SIMD2<Double>, SIMD2<Double>)] {
        earClip(bridged(shape))
    }

    typealias Triangle = (SIMD2<Double>, SIMD2<Double>, SIMD2<Double>)

    /// The filled area of a glyph as counter-clockwise triangles. Well-formed outlines (separate shapes with
    /// holes fully inside them) are ear-clipped into a few clean triangles; outlines that overlap or cross,
    /// as some display faces draw them, are cut exactly by the non-zero rule into horizontal slabs instead.
    static func caps(_ contours: [[SIMD2<Double>]]) -> [Triangle] {
        let shapes = shapes(from: contours)
        let tidy = !hasCrossings(contours) && shapes.allSatisfy { shape in
            shape.holes.allSatisfy { hole in hole.allSatisfy { contains(shape.outer, $0) } }
        } && !overlappingOuters(shapes)
        return tidy ? shapes.flatMap(triangulate) : slabs(contours)
    }

    /// Non-zero winding number of the glyph around p.
    static func winding(_ p: SIMD2<Double>, _ contours: [[SIMD2<Double>]]) -> Int {
        var total = 0
        for contour in contours {
            for i in contour.indices {
                let a = contour[i], b = contour[(i + 1) % contour.count]
                if a.y <= p.y {
                    if b.y > p.y, cross(b - a, p - a) > 0 { total += 1 }
                } else if b.y <= p.y, cross(b - a, p - a) < 0 {
                    total -= 1
                }
            }
        }
        return total
    }

    /// Exact non-zero fill as trapezoids between every vertex height and every crossing height.
    static func slabs(_ contours: [[SIMD2<Double>]]) -> [Triangle] {
        struct Edge { let a: SIMD2<Double>, b: SIMD2<Double>, up: Int }
        var edges: [Edge] = []
        for contour in contours {
            for i in contour.indices {
                let a = contour[i], b = contour[(i + 1) % contour.count]
                if a.y == b.y { continue }
                edges.append(a.y < b.y ? Edge(a: a, b: b, up: 1) : Edge(a: b, b: a, up: -1))
            }
        }
        var heights = Set(contours.joined().map(\.y))
        for i in edges.indices {
            for j in edges.indices where j > i {
                if let y = crossingHeight(edges[i].a, edges[i].b, edges[j].a, edges[j].b) { heights.insert(y) }
            }
        }
        let levels = heights.sorted()
        var triangles: [Triangle] = []
        for (y0, y1) in zip(levels, levels.dropFirst()) where y1 - y0 > 1e-9 {
            let middle = (y0 + y1) / 2
            func x(_ e: Edge, _ y: Double) -> Double { e.a.x + (e.b.x - e.a.x) * (y - e.a.y) / (e.b.y - e.a.y) }
            let active = edges.filter { $0.a.y < middle && $0.b.y > middle }.sorted { x($0, middle) < x($1, middle) }
            var count = 0
            var start: Edge?
            for edge in active {
                let before = count
                count += edge.up
                if before == 0, count != 0 { start = edge }
                if before != 0, count == 0, let left = start {
                    let p0 = SIMD2(x(left, y0), y0), p1 = SIMD2(x(edge, y0), y0)
                    let p2 = SIMD2(x(edge, y1), y1), p3 = SIMD2(x(left, y1), y1)
                    if p1.x - p0.x > 1e-9 { triangles.append((p0, p1, p2)) }
                    if p2.x - p3.x > 1e-9 { triangles.append((p0, p2, p3)) }
                    start = nil
                }
            }
        }
        return triangles
    }

    private static func crossingHeight(_ p: SIMD2<Double>, _ q: SIMD2<Double>,
                                       _ r: SIMD2<Double>, _ s: SIMD2<Double>) -> Double? {
        let d = q - p, e = s - r
        let denominator = cross(d, e)
        guard abs(denominator) > 1e-12 else { return nil }
        let t = cross(r - p, e) / denominator, u = cross(r - p, d) / denominator
        guard t > 1e-9, t < 1 - 1e-9, u > 1e-9, u < 1 - 1e-9 else { return nil }
        return p.y + t * d.y
    }

    private static func hasCrossings(_ contours: [[SIMD2<Double>]]) -> Bool {
        let segments = contours.flatMap { c in c.indices.map { (c[$0], c[($0 + 1) % c.count]) } }
        for i in segments.indices {
            for j in segments.indices where j > i {
                if crossingHeight(segments[i].0, segments[i].1, segments[j].0, segments[j].1) != nil { return true }
            }
        }
        return false
    }

    /// Two outlines where one sits inside the other (rather than as a hole) also need the exact path.
    private static func overlappingOuters(_ shapes: [Shape]) -> Bool {
        for i in shapes.indices {
            for j in shapes.indices where j != i {
                if contains(shapes[j].outer, shapes[i].outer[0]) { return true }
            }
        }
        return false
    }

    /// Joins each hole to the outline with a zero-width cut, turning the shape into one simple polygon.
    static func bridged(_ shape: Shape) -> [SIMD2<Double>] {
        var polygon = shape.outer
        let holes = shape.holes.sorted { ($0.map(\.x).max() ?? 0) > ($1.map(\.x).max() ?? 0) }
        for (number, hole) in holes.enumerated() {
            guard let m = hole.indices.max(by: { hole[$0].x < hole[$1].x }) else { continue }
            let point = hole[m]
            let others = holes[(number + 1)...]
            // The nearest outline vertex the hole's rightmost point can see without crossing any edge.
            let candidates = polygon.indices.sorted { simd_distance(polygon[$0], point) < simd_distance(polygon[$1], point) }
            let visible = candidates.first { index in
                let target = polygon[index]
                return !crossesAny(point, target, polygon) && !others.contains { crossesAny(point, target, $0) }
                    && !crossesAny(point, target, hole)
            } ?? candidates.first
            guard let found = visible else { continue }
            // An earlier cut may have doubled this vertex: join the copy whose corner opens towards the hole.
            let copies = polygon.indices.filter { polygon[$0] == polygon[found] }
            let v = copies.first { index in
                let n = polygon.count
                return opensTowards(polygon[(index + n - 1) % n], polygon[index], polygon[(index + 1) % n], point)
            } ?? found
            let loop = Array(hole[m...]) + Array(hole[..<m]) + [point]
            polygon = Array(polygon[...v]) + loop + Array(polygon[v...])
        }
        return polygon
    }

    /// Ear clipping of a counter-clockwise polygon. Always terminates: if no clean ear is found
    /// (a malformed outline), it clips the most convex corner instead.
    static func earClip(_ input: [SIMD2<Double>]) -> [(SIMD2<Double>, SIMD2<Double>, SIMD2<Double>)] {
        var polygon = input
        var triangles: [(SIMD2<Double>, SIMD2<Double>, SIMD2<Double>)] = []
        triangles.reserveCapacity(max(0, polygon.count - 2))
        var i = 0
        var misses = 0
        while polygon.count > 3 {
            let n = polygon.count
            let a = polygon[(i + n - 1) % n], b = polygon[i % n], c = polygon[(i + 1) % n]
            // A straight-through or doubled-back corner (bridge cuts make these) encloses nothing: drop it.
            let span = max(simd_length_squared(b - a), simd_length_squared(c - b), 1e-12)
            if abs(cross(b - a, c - b)) <= span * 1e-9 {
                polygon.remove(at: i % n)
                misses = 0
                i = max(0, (i % n) - 1)
                continue
            }
            if isEar(a, b, c, in: polygon, at: i % n) {
                triangles.append((a, b, c))
                polygon.remove(at: i % n)
                misses = 0
                i = max(0, (i % n) - 1)
                continue
            }
            i += 1
            misses += 1
            if misses > n {
                var best = 0
                var bestTurn = -Double.greatestFiniteMagnitude
                for j in 0..<n {
                    let turn = cross(polygon[j] - polygon[(j + n - 1) % n], polygon[(j + 1) % n] - polygon[j])
                    if turn > bestTurn { bestTurn = turn; best = j }
                }
                if bestTurn > 0 {
                    triangles.append((polygon[(best + n - 1) % n], polygon[best], polygon[(best + 1) % n]))
                }
                polygon.remove(at: best)
                misses = 0
                i = 0
            }
        }
        if polygon.count == 3, cross(polygon[1] - polygon[0], polygon[2] - polygon[1]) > 0 {
            triangles.append((polygon[0], polygon[1], polygon[2]))
        }
        return triangles
    }

    private static func isEar(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>,
                              in polygon: [SIMD2<Double>], at index: Int) -> Bool {
        guard cross(b - a, c - b) > 0 else { return false }
        let n = polygon.count
        for j in 0..<n where j != index && j != (index + n - 1) % n && j != (index + 1) % n {
            let p = polygon[j]
            // Bridge cuts repeat vertices; a copy of a corner does not block the ear.
            if p == a || p == b || p == c { continue }
            // Only a reflex corner can poke into an ear of a simple polygon.
            let before = polygon[(j + n - 1) % n], after = polygon[(j + 1) % n]
            if cross(p - before, after - p) > 0 { continue }
            if inTriangle(p, a, b, c) { return false }
        }
        return true
    }

    /// True when p lies inside the corner a→v→b of a counter-clockwise polygon.
    private static func opensTowards(_ a: SIMD2<Double>, _ v: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) -> Bool {
        let left1 = cross(v - a, p - v) > 0, left2 = cross(b - v, p - v) > 0
        return cross(v - a, b - v) >= 0 ? left1 && left2 : left1 || left2
    }

    static func signedArea(_ points: [SIMD2<Double>]) -> Double {
        var sum = 0.0
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum / 2
    }

    static func contains(_ polygon: [SIMD2<Double>], _ p: SIMD2<Double>) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    private static func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.y - a.y * b.x }

    private static func inTriangle(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Bool {
        cross(b - a, p - a) >= 0 && cross(c - b, p - b) >= 0 && cross(a - c, p - c) >= 0
    }

    /// True when segment p–q properly crosses an edge of the polygon (touching at an end is allowed).
    private static func crossesAny(_ p: SIMD2<Double>, _ q: SIMD2<Double>, _ polygon: [SIMD2<Double>]) -> Bool {
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            if a == p || a == q || b == p || b == q { continue }
            let d1 = cross(q - p, a - p), d2 = cross(q - p, b - p)
            let d3 = cross(b - a, p - a), d4 = cross(b - a, q - a)
            if ((d1 > 0) != (d2 > 0)) && ((d3 > 0) != (d4 > 0)) { return true }
        }
        return false
    }
}
