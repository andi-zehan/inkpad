// Run with: swiftc -module-cache-path /private/tmp/inkpad-swift-module-cache Inkpad/ShapeRecognizer.swift Tests/ShapeRecognizerHarness.swift -o /private/tmp/inkpad-shape-recognizer-check && /private/tmp/inkpad-shape-recognizer-check
import CoreGraphics
import Foundation

func expect(_ condition: Bool, _ message: String) {
    guard condition else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

/// Deterministic wobble so the harness is repeatable.
struct Wobble {
    var seed: UInt64
    mutating func next(_ amplitude: CGFloat) -> CGFloat {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return (CGFloat(seed >> 33) / CGFloat(1 << 31) * 2 - 1) * amplitude
    }
}

func stroke(_ vertices: [CGPoint], spacing: CGFloat = 3, noise: CGFloat = 1.5, seed: UInt64 = 7) -> [CGPoint] {
    var wobble = Wobble(seed: seed)
    var result: [CGPoint] = []
    for (a, b) in zip(vertices, vertices.dropFirst()) {
        let steps = max(1, Int(hypot(b.x - a.x, b.y - a.y) / spacing))
        for i in 0..<steps {
            let t = CGFloat(i) / CGFloat(steps)
            result.append(CGPoint(x: a.x + (b.x - a.x) * t + wobble.next(noise), y: a.y + (b.y - a.y) * t + wobble.next(noise)))
        }
    }
    let last = vertices.last!
    // The pen rests at the end for a second: a tight cluster of samples.
    for _ in 0..<60 { result.append(CGPoint(x: last.x + wobble.next(0.8), y: last.y + wobble.next(0.8))) }
    return result
}

func ellipseStroke(center: CGPoint, rx: CGFloat, ry: CGFloat, angle: CGFloat, sweep: CGFloat = 2.08 * .pi, noise: CGFloat = 2) -> [CGPoint] {
    var wobble = Wobble(seed: 11)
    let count = 160
    let points = (0...count).map { i -> CGPoint in
        let t = CGFloat(i) / CGFloat(count) * sweep
        let x = rx * cos(t) + wobble.next(noise), y = ry * sin(t) + wobble.next(noise)
        return CGPoint(x: center.x + x * cos(angle) - y * sin(angle), y: center.y + x * sin(angle) + y * cos(angle))
    }
    return stroke(points, spacing: 1000, noise: 0)
}

func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat) -> Bool { abs(a - b) <= tolerance }
func near(_ a: CGPoint, _ b: CGPoint, _ tolerance: CGFloat) -> Bool { hypot(a.x - b.x, a.y - b.y) <= tolerance }

@main
enum ShapeRecognizerHarness {
    static func main() {
        // Lines
        guard case .line(let a, let b) = ShapeRecognizer.recognize(stroke([CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 160)])) else {
            return expect(false, "sloped stroke should be a line")
        }
        expect(near(a, CGPoint(x: 100, y: 100), 4) && near(b, CGPoint(x: 400, y: 160), 4), "line keeps its endpoints")
        guard case .line(_, let h) = ShapeRecognizer.recognize(stroke([CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 112)])) else {
            return expect(false, "near-horizontal stroke should be a line")
        }
        expect(near(h.y, 100, 2), "near-horizontal line snaps to horizontal, got \(h)")
        guard case .line(let d0, let d1) = ShapeRecognizer.recognize(stroke([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 290)])) else {
            return expect(false, "near-diagonal stroke should be a line")
        }
        expect(near(d1.x - d0.x, d1.y - d0.y, 1), "near-45° line snaps to 45°")
        let outAndBack = stroke([CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 100), CGPoint(x: 250, y: 102)])
        expect(ShapeRecognizer.recognize(outAndBack) == nil, "a stroke that doubles back is not a line")

        // Arrows: shaft first, then both barbs; and head drawn first.
        let tip = CGPoint(x: 400, y: 200)
        let arrowShaftFirst = stroke([CGPoint(x: 100, y: 200), tip, CGPoint(x: 360, y: 175), tip, CGPoint(x: 362, y: 228)])
        guard case .arrow(let tail, let arrowTip, let head) = ShapeRecognizer.recognize(arrowShaftFirst) else {
            return expect(false, "shaft-then-barbs stroke should be an arrow, got \(String(describing: ShapeRecognizer.recognize(arrowShaftFirst)))")
        }
        expect(near(tail, CGPoint(x: 100, y: 200), 4) && near(arrowTip, tip, 5), "arrow keeps tail and tip")
        expect(head > 30 && head < 70, "arrow head length follows the drawn barbs, got \(head)")
        let arrowHeadFirst = stroke([CGPoint(x: 210, y: 320), CGPoint(x: 250, y: 360), CGPoint(x: 290, y: 320), CGPoint(x: 250, y: 360), CGPoint(x: 250, y: 100)])
        guard case .arrow(let tail2, let tip2, _) = ShapeRecognizer.recognize(arrowHeadFirst) else {
            return expect(false, "barbs-then-shaft stroke should be an arrow, got \(String(describing: ShapeRecognizer.recognize(arrowHeadFirst)))")
        }
        expect(near(tail2, CGPoint(x: 250, y: 100), 5) && near(tip2, CGPoint(x: 250, y: 360), 6), "head-first arrow points at the head")
        let singleBarb = stroke([CGPoint(x: 100, y: 100), CGPoint(x: 350, y: 100), CGPoint(x: 315, y: 75)])
        guard case .arrow = ShapeRecognizer.recognize(singleBarb) else { return expect(false, "one barb is enough for an arrow") }

        // Rectangles
        let rect = stroke([CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 104), CGPoint(x: 398, y: 300), CGPoint(x: 102, y: 297), CGPoint(x: 100, y: 108), CGPoint(x: 130, y: 101)])
        guard case .polygon(let r) = ShapeRecognizer.recognize(rect) else {
            return expect(false, "box stroke should be a rectangle, got \(String(describing: ShapeRecognizer.recognize(rect)))")
        }
        expect(r.count == 4, "rectangle has four corners")
        expect(r.indices.allSatisfy { near(r[$0].x, r[($0 + 1) % 4].x, 0.5) || near(r[$0].y, r[($0 + 1) % 4].y, 0.5) }, "slightly tilted rectangle snaps upright: \(r)")
        let square = stroke([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 285), CGPoint(x: 100, y: 285), CGPoint(x: 100, y: 100)])
        guard case .polygon(let s) = ShapeRecognizer.recognize(square) else { return expect(false, "square stroke should be recognized") }
        let sides = s.indices.map { hypot(s[$0].x - s[($0 + 1) % 4].x, s[$0].y - s[($0 + 1) % 4].y) }
        expect(sides.allSatisfy { near($0, sides[0], 0.5) }, "near-square becomes an exact square: \(sides)")
        let angle: CGFloat = 30 * .pi / 180
        let rotate = { (p: CGPoint) in CGPoint(x: 300 + p.x * cos(angle) - p.y * sin(angle), y: 300 + p.x * sin(angle) + p.y * cos(angle)) }
        let rotated = stroke([CGPoint(x: -150, y: -60), CGPoint(x: 150, y: -60), CGPoint(x: 150, y: 60), CGPoint(x: -150, y: 60), CGPoint(x: -150, y: -60)].map(rotate))
        guard case .polygon(let rr) = ShapeRecognizer.recognize(rotated) else { return expect(false, "rotated rectangle should be recognized") }
        let edge = atan2(rr[1].y - rr[0].y, rr[1].x - rr[0].x)
        let edgeMod = (edge.truncatingRemainder(dividingBy: .pi / 2) + .pi / 2).truncatingRemainder(dividingBy: .pi / 2)
        expect(near(edgeMod, angle, 0.03), "rotated rectangle keeps its rotation, got \(edgeMod)")

        // Triangles
        let tri = stroke([CGPoint(x: 200, y: 100), CGPoint(x: 330, y: 320), CGPoint(x: 70, y: 318), CGPoint(x: 198, y: 104)])
        guard case .polygon(let t) = ShapeRecognizer.recognize(tri) else {
            return expect(false, "triangle stroke should be recognized, got \(String(describing: ShapeRecognizer.recognize(tri)))")
        }
        expect(t.count == 3, "triangle has three corners")

        // Ellipses and circles
        guard case .ellipse(let c, let radii, let ea) = ShapeRecognizer.recognize(ellipseStroke(center: CGPoint(x: 300, y: 300), rx: 100, ry: 96, angle: 0.4)) else {
            return expect(false, "round stroke should be an ellipse")
        }
        expect(near(c, CGPoint(x: 300, y: 300), 5) && radii.width == radii.height && ea == 0, "near-circle becomes a circle: \(c) \(radii)")
        expect(near(radii.width, 98, 5), "circle radius follows the stroke, got \(radii.width)")
        guard case .ellipse(_, let er, let eAngle) = ShapeRecognizer.recognize(ellipseStroke(center: CGPoint(x: 300, y: 300), rx: 160, ry: 70, angle: 0.5)) else {
            return expect(false, "oval stroke should be an ellipse")
        }
        expect(near(er.width, 160, 8) && near(er.height, 70, 6), "ellipse radii follow the stroke: \(er)")
        expect(near(eAngle, 0.5, 0.05), "ellipse keeps its rotation, got \(eAngle)")
        guard case .ellipse(_, _, let upright) = ShapeRecognizer.recognize(ellipseStroke(center: CGPoint(x: 300, y: 300), rx: 160, ry: 70, angle: 0.08)) else {
            return expect(false, "slightly tilted oval should be an ellipse")
        }
        expect(upright == 0, "slightly tilted ellipse snaps upright")
        guard case .ellipse = ShapeRecognizer.recognize(ellipseStroke(center: CGPoint(x: 300, y: 300), rx: 100, ry: 100, angle: 0, sweep: 1.93 * .pi)) else {
            return expect(false, "circle that stops short of closing should still be recognized")
        }

        // Things that are not shapes
        expect(ShapeRecognizer.recognize(stroke([CGPoint(x: 100, y: 100), CGPoint(x: 104, y: 103)])) == nil, "tiny marks are ignored")
        let scribble = stroke([CGPoint(x: 100, y: 100), CGPoint(x: 140, y: 180), CGPoint(x: 180, y: 90), CGPoint(x: 220, y: 190), CGPoint(x: 260, y: 95), CGPoint(x: 300, y: 185)])
        expect(ShapeRecognizer.recognize(scribble) == nil, "zigzag is not a shape, got \(String(describing: ShapeRecognizer.recognize(scribble)))")
        let curve = (0...60).map { i -> CGPoint in let t = CGFloat(i) / 60 * .pi; return CGPoint(x: 100 + 200 * t / .pi, y: 200 - 90 * sin(t)) }
        expect(ShapeRecognizer.recognize(stroke(curve, spacing: 1000, noise: 0)) == nil, "an arc is not a shape")
        let pentagon = (0...5).map { i -> CGPoint in let t = CGFloat(i) / 5 * 2 * .pi - .pi / 2; return CGPoint(x: 300 + 120 * cos(t), y: 300 + 120 * sin(t)) }
        let pentagonResult = ShapeRecognizer.recognize(stroke(pentagon))
        if case .polygon = pentagonResult { expect(false, "pentagon is not a triangle or rectangle") }

        // Trace points keep corners sharp and close the loop.
        let trace = RecognizedShape.polygon([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10)]).tracePoints()
        expect(trace.first == CGPoint(x: 0, y: 0) && trace.last == CGPoint(x: 0, y: 0), "polygon trace closes on its first corner")
        expect(trace.filter { $0 == CGPoint(x: 10, y: 0) }.count >= 3, "corners are repeated for a sharp B-spline corner")

        print("ShapeRecognizer checks passed")
    }
}
