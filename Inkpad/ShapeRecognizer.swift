import CoreGraphics
import Foundation

/// A clean shape recognized from a hand-drawn stroke, in page coordinates.
enum RecognizedShape: Equatable {
    case line(CGPoint, CGPoint)
    case arrow(tail: CGPoint, tip: CGPoint, headLength: CGFloat)
    /// `angle` is the rotation of the `radii.width` axis, in radians.
    case ellipse(center: CGPoint, radii: CGSize, angle: CGFloat)
    /// A closed triangle or rectangle; vertices in drawing order.
    case polygon([CGPoint])

    static let arrowHeadAngle: CGFloat = .pi / 6

    /// Dense points tracing the shape as one continuous path. Corners are repeated so a
    /// B-spline stroke path (PencilKit) keeps them sharp.
    func tracePoints(spacing: CGFloat = 2) -> [CGPoint] {
        switch self {
        case .line(let a, let b):
            return ShapeRecognizer.densify([a, b], corners: false, spacing: spacing)
        case .arrow(let tail, let tip, let headLength):
            let back = atan2(tail.y - tip.y, tail.x - tip.x)
            let left = CGPoint(x: tip.x + headLength * cos(back + Self.arrowHeadAngle), y: tip.y + headLength * sin(back + Self.arrowHeadAngle))
            let right = CGPoint(x: tip.x + headLength * cos(back - Self.arrowHeadAngle), y: tip.y + headLength * sin(back - Self.arrowHeadAngle))
            return ShapeRecognizer.densify([tail, tip, left, tip, right], corners: true, spacing: spacing)
        case .polygon(let vertices):
            guard let first = vertices.first else { return [] }
            return ShapeRecognizer.densify(vertices + [first], corners: true, spacing: spacing)
        case .ellipse(let center, let radii, let angle):
            let perimeter = CGFloat.pi * (3 * (radii.width + radii.height) - sqrt((3 * radii.width + radii.height) * (radii.width + 3 * radii.height)))
            let count = max(48, Int((perimeter / spacing).rounded(.up)))
            let c = cos(angle), s = sin(angle)
            // Overlap the start slightly so the closing seam is invisible.
            return (0...(count + 2)).map { i in
                let t = CGFloat(i) / CGFloat(count) * 2 * .pi
                let x = radii.width * cos(t), y = radii.height * sin(t)
                return CGPoint(x: center.x + x * c - y * s, y: center.y + x * s + y * c)
            }
        }
    }
}

enum ShapeRecognizer {
    /// Ignore marks smaller than this (dots, punctuation).
    static let minimumSize: CGFloat = 16
    private static let sampleCount = 128
    private static let lineSnapTolerance: CGFloat = 6 * .pi / 180
    private static let axisSnapTolerance: CGFloat = 8 * .pi / 180

    static func recognize(_ raw: [CGPoint]) -> RecognizedShape? {
        let points = deduplicated(raw)
        guard points.count >= 2 else { return nil }
        let diag = diagonal(points)
        guard diag >= minimumSize else { return nil }
        let samples = resample(points, count: sampleCount)
        if let loop = closedLoop(samples, diag: diag) {
            return closedShape(resample(loop, count: sampleCount))
        }
        return arrow(samples) ?? line(samples)
    }

    // MARK: Open shapes

    private static func line(_ samples: [CGPoint]) -> RecognizedShape? {
        guard let a = samples.first, let b = samples.last else { return nil }
        let chord = distance(a, b)
        guard chord >= minimumSize else { return nil }
        // Reject strokes that double back beyond either end (out-and-back marks).
        let along = samples.map { ($0.x - a.x) * (b.x - a.x) / chord + ($0.y - a.y) * (b.y - a.y) / chord }
        guard (along.min() ?? 0) >= -chord * 0.08, (along.max() ?? 0) <= chord * 1.08 else { return nil }
        let deviation = samples.map { distanceToSegment($0, a, b) }.max() ?? 0
        guard deviation <= max(chord * 0.06, 3) else { return nil }
        return .line(a, snappedEnd(from: a, to: b))
    }

    private static func arrow(_ samples: [CGPoint]) -> RecognizedShape? {
        let diag = diagonal(samples)
        let v = simplify(samples, epsilon: diag * 0.05)
        guard v.count >= 3 else { return nil }
        let lengths = zip(v, v.dropFirst()).map { distance($0, $1) }
        guard let k = lengths.indices.max(by: { lengths[$0] < lengths[$1] }) else { return nil }
        let shaft = lengths[k]
        let tail: CGPoint, tip: CGPoint, head: ArraySlice<CGPoint>
        if k == 0 { tail = v[0]; tip = v[1]; head = v[2...] }
        else if k == lengths.count - 1 { tail = v[v.count - 1]; tip = v[v.count - 2]; head = v[..<(v.count - 2)] }
        else { return nil }
        guard shaft >= minimumSize * 1.5, head.allSatisfy({ distance($0, tip) <= shaft * 0.6 }) else { return nil }
        let back = CGPoint(x: tail.x - tip.x, y: tail.y - tip.y)
        let barbs = head.filter { p in
            let d = distance(p, tip)
            guard d >= shaft * 0.08 else { return false }
            let angle = angleBetween(back, CGPoint(x: p.x - tip.x, y: p.y - tip.y))
            return angle >= 12 * .pi / 180 && angle <= 75 * .pi / 180
        }
        guard let longest = barbs.map({ distance($0, tip) }).max() else { return nil }
        let headLength = min(max(longest, 8), shaft * 0.4)
        return .arrow(tail: tail, tip: snappedEnd(from: tail, to: tip), headLength: headLength)
    }

    /// Keeps `start` and the length; rotates `end` onto the nearest multiple of 45° when close.
    private static func snappedEnd(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let step = CGFloat.pi / 4
        let snapped = (angle / step).rounded() * step
        guard abs(angle - snapped) <= lineSnapTolerance else { return end }
        let length = distance(start, end)
        return CGPoint(x: start.x + length * cos(snapped), y: start.y + length * sin(snapped))
    }

    // MARK: Closed shapes

    /// Returns the samples up to the point where the stroke comes back to its start
    /// (trimming any overshoot), or nil when the stroke does not close.
    private static func closedLoop(_ samples: [CGPoint], diag: CGFloat) -> [CGPoint]? {
        guard let start = samples.first, samples.count >= 8 else { return nil }
        let from = Int(Double(samples.count) * 0.6)
        guard let end = (from..<samples.count).min(by: { distance(samples[$0], start) < distance(samples[$1], start) }),
              distance(samples[end], start) <= max(diag * 0.2, 10) else { return nil }
        let loop = Array(samples[...end])
        guard pathLength(loop) >= diag * 1.8 else { return nil }
        return loop
    }

    private static func closedShape(_ loop: [CGPoint]) -> RecognizedShape? {
        let diag = diagonal(loop)
        var candidates: [(shape: RecognizedShape, error: CGFloat)] = []
        if let polygon = polygon(loop, diag: diag) { candidates.append(polygon) }
        if let ellipse = ellipse(loop) { candidates.append(ellipse) }
        let best = candidates.min { $0.error < $1.error }
        guard let best, best.error <= diag * 0.045 else { return nil }
        return best.shape
    }

    private static func polygon(_ loop: [CGPoint], diag: CGFloat) -> (shape: RecognizedShape, error: CGFloat)? {
        var corners = simplifyClosed(loop, epsilon: diag * 0.06)
        // Drop near-straight vertices and corners that sit almost on top of each other.
        var changed = true
        while changed && corners.count > 3 {
            changed = false
            for i in corners.indices {
                let prev = corners[(i + corners.count - 1) % corners.count], next = corners[(i + 1) % corners.count]
                let interior = angleBetween(CGPoint(x: prev.x - corners[i].x, y: prev.y - corners[i].y),
                                            CGPoint(x: next.x - corners[i].x, y: next.y - corners[i].y))
                if interior > 150 * .pi / 180 || distance(prev, corners[i]) < diag * 0.08 {
                    corners.remove(at: i)
                    changed = true
                    break
                }
            }
        }
        let shape: [CGPoint]
        switch corners.count {
        case 3: shape = corners
        case 4:
            guard let rect = rectangle(corners) else { return nil }
            shape = rect
        default: return nil
        }
        return (.polygon(shape), meanDistance(loop, toPolygon: shape))
    }

    private static func rectangle(_ corners: [CGPoint]) -> [CGPoint]? {
        for i in corners.indices {
            let prev = corners[(i + 3) % 4], next = corners[(i + 1) % 4]
            let interior = angleBetween(CGPoint(x: prev.x - corners[i].x, y: prev.y - corners[i].y),
                                        CGPoint(x: next.x - corners[i].x, y: next.y - corners[i].y))
            guard abs(interior - .pi / 2) <= 25 * .pi / 180 else { return nil }
        }
        // Average edge direction modulo 90°, via the 4θ trick.
        var sx: CGFloat = 0, sy: CGFloat = 0
        for i in corners.indices {
            let a = corners[i], b = corners[(i + 1) % 4]
            let theta = atan2(b.y - a.y, b.x - a.x)
            let weight = distance(a, b)
            sx += weight * cos(4 * theta); sy += weight * sin(4 * theta)
        }
        var angle = atan2(sy, sx) / 4
        if abs(angle) <= axisSnapTolerance { angle = 0 }
        let c = cos(angle), s = sin(angle)
        let local = corners.map { CGPoint(x: $0.x * c + $0.y * s, y: -$0.x * s + $0.y * c) }
        let xs = local.map(\.x).sorted(), ys = local.map(\.y).sorted()
        var minX = (xs[0] + xs[1]) / 2, maxX = (xs[2] + xs[3]) / 2
        var minY = (ys[0] + ys[1]) / 2, maxY = (ys[2] + ys[3]) / 2
        let w = maxX - minX, h = maxY - minY
        guard w >= minimumSize / 2, h >= minimumSize / 2 else { return nil }
        if abs(w - h) <= max(w, h) * 0.12 {
            let side = (w + h) / 2, cx = (minX + maxX) / 2, cy = (minY + maxY) / 2
            minX = cx - side / 2; maxX = cx + side / 2; minY = cy - side / 2; maxY = cy + side / 2
        }
        // Keep the drawing direction so the stroke starts near where the pen started.
        let box = [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY), CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY)]
            .map { CGPoint(x: $0.x * c - $0.y * s, y: $0.x * s + $0.y * c) }
        let startIndex = box.indices.min { distance(box[$0], corners[0]) < distance(box[$1], corners[0]) } ?? 0
        let rotated = Array(box[startIndex...] + box[..<startIndex])
        return signedArea(corners) * signedArea(rotated) >= 0 ? rotated : [rotated[0]] + rotated[1...].reversed()
    }

    private static func ellipse(_ loop: [CGPoint]) -> (shape: RecognizedShape, error: CGFloat)? {
        let n = CGFloat(loop.count)
        let center = CGPoint(x: loop.map(\.x).reduce(0, +) / n, y: loop.map(\.y).reduce(0, +) / n)
        var sxx: CGFloat = 0, syy: CGFloat = 0, sxy: CGFloat = 0
        for p in loop {
            let dx = p.x - center.x, dy = p.y - center.y
            sxx += dx * dx; syy += dy * dy; sxy += dx * dy
        }
        var angle = 0.5 * atan2(2 * sxy, sxx - syy)
        let local = { (angle: CGFloat) in
            loop.map { p -> CGPoint in
                let dx = p.x - center.x, dy = p.y - center.y
                return CGPoint(x: dx * cos(angle) + dy * sin(angle), y: -dx * sin(angle) + dy * cos(angle))
            }
        }
        // Least squares for x²/a² + y²/b² = 1, linear in 1/a² and 1/b².
        func radii(_ pts: [CGPoint]) -> CGSize? {
            var x4: CGFloat = 0, y4: CGFloat = 0, x2y2: CGFloat = 0, x2: CGFloat = 0, y2: CGFloat = 0
            for p in pts {
                let xx = p.x * p.x, yy = p.y * p.y
                x4 += xx * xx; y4 += yy * yy; x2y2 += xx * yy; x2 += xx; y2 += yy
            }
            let det = x4 * y4 - x2y2 * x2y2
            guard abs(det) > .ulpOfOne else { return nil }
            let a = (x2 * y4 - y2 * x2y2) / det, b = (x4 * y2 - x2y2 * x2) / det
            guard a > 0, b > 0 else { return nil }
            return CGSize(width: 1 / sqrt(a), height: 1 / sqrt(b))
        }
        guard var size = radii(local(angle)), min(size.width, size.height) >= minimumSize / 4 else { return nil }
        let pts = local(angle)
        let error = pts.map { p -> CGFloat in
            let r = sqrt(p.x * p.x / (size.width * size.width) + p.y * p.y / (size.height * size.height))
            return r > 0 ? abs(r - 1) * hypot(p.x, p.y) / r : 0
        }.reduce(0, +) / n

        if min(size.width, size.height) / max(size.width, size.height) >= 0.85 {
            let r = (size.width + size.height) / 2
            size = CGSize(width: r, height: r)
            angle = 0
        } else {
            let step = CGFloat.pi / 2
            let snapped = (angle / step).rounded() * step
            if abs(angle - snapped) <= axisSnapTolerance { angle = snapped }
        }
        return (.ellipse(center: center, radii: size, angle: angle), error)
    }

    // MARK: Geometry helpers

    static func densify(_ vertices: [CGPoint], corners: Bool, spacing: CGFloat) -> [CGPoint] {
        guard let first = vertices.first else { return [] }
        var result = corners ? [first, first, first] : [first]
        for (a, b) in zip(vertices, vertices.dropFirst()) {
            let steps = max(1, Int((distance(a, b) / spacing).rounded(.up)))
            for i in 1...steps {
                let t = CGFloat(i) / CGFloat(steps)
                result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
            if corners { result.append(b); result.append(b) }
        }
        return result
    }

    private static func deduplicated(_ points: [CGPoint]) -> [CGPoint] {
        var result: [CGPoint] = []
        for p in points where result.last.map({ distance($0, p) >= 0.5 }) ?? true { result.append(p) }
        return result
    }

    private static func resample(_ points: [CGPoint], count: Int) -> [CGPoint] {
        guard points.count >= 2, let first = points.first, let last = points.last else { return points }
        let step = pathLength(points) / CGFloat(count - 1)
        guard step > 0 else { return points }
        var result = [first]
        var carried: CGFloat = 0
        for (a, b) in zip(points, points.dropFirst()) {
            let segment = distance(a, b)
            guard segment > 0 else { continue }
            var t = step - carried
            while t <= segment && result.count < count - 1 {
                result.append(CGPoint(x: a.x + (b.x - a.x) * t / segment, y: a.y + (b.y - a.y) * t / segment))
                t += step
            }
            carried = segment - (t - step)
        }
        result.append(last)
        return result
    }

    /// Ramer–Douglas–Peucker for an open polyline.
    private static func simplify(_ points: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard points.count > 2, let first = points.first, let last = points.last else { return points }
        var index = 0, maxDistance: CGFloat = 0
        for i in 1..<(points.count - 1) {
            let d = distanceToSegment(points[i], first, last)
            if d > maxDistance { maxDistance = d; index = i }
        }
        guard maxDistance > epsilon else { return [first, last] }
        let left = simplify(Array(points[...index]), epsilon: epsilon)
        let right = simplify(Array(points[index...]), epsilon: epsilon)
        return left.dropLast() + right
    }

    /// RDP for a closed loop: split at the start and the point farthest from it.
    private static func simplifyClosed(_ loop: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard loop.count > 3, let start = loop.first else { return loop }
        guard let far = loop.indices.max(by: { distance(loop[$0], start) < distance(loop[$1], start) }) else { return loop }
        let first = simplify(Array(loop[...far]), epsilon: epsilon)
        let second = simplify(Array(loop[far...]) + [start], epsilon: epsilon)
        var corners = Array(first.dropLast()) + Array(second.dropLast())
        // The start point is an artificial split; drop it if it is not a real corner.
        if corners.count > 3 {
            let prev = corners[corners.count - 1], next = corners[1]
            if distanceToSegment(corners[0], prev, next) <= epsilon { corners.removeFirst() }
        }
        return corners
    }

    private static func meanDistance(_ points: [CGPoint], toPolygon polygon: [CGPoint]) -> CGFloat {
        let edges = polygon.indices.map { (polygon[$0], polygon[($0 + 1) % polygon.count]) }
        let total = points.reduce(CGFloat(0)) { sum, p in
            sum + (edges.map { distanceToSegment(p, $0.0, $0.1) }.min() ?? 0)
        }
        return total / CGFloat(max(points.count, 1))
    }

    private static func signedArea(_ polygon: [CGPoint]) -> CGFloat {
        polygon.indices.reduce(0) { sum, i in
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            return sum + a.x * b.y - b.x * a.y
        } / 2
    }

    private static func diagonal(_ points: [CGPoint]) -> CGFloat {
        let xs = points.map(\.x), ys = points.map(\.y)
        return hypot((xs.max() ?? 0) - (xs.min() ?? 0), (ys.max() ?? 0) - (ys.min() ?? 0))
    }

    private static func pathLength(_ points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }

    private static func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        let t = lengthSquared == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }

    private static func angleBetween(_ u: CGPoint, _ v: CGPoint) -> CGFloat {
        let lu = hypot(u.x, u.y), lv = hypot(v.x, v.y)
        guard lu > 0, lv > 0 else { return 0 }
        return acos(max(-1, min(1, (u.x * v.x + u.y * v.y) / (lu * lv))))
    }
}
