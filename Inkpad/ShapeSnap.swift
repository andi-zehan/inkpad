import PencilKit
import UIKit

/// What the pen drew up to the moment it rested, in page (canvas content) coordinates.
struct ShapeHoldSample {
    var points: [CGPoint]
    var force: CGFloat
    var azimuth: CGFloat
    var altitude: CGFloat
}

/// Watches Pencil strokes on the canvas without interfering with PencilKit. When the pen
/// rests in place for `holdDuration`, it reports the stroke so far; if `onHold` returns
/// true the stroke was replaced and this recognizer stops watching the touch.
final class ShapeHoldGestureRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var holdDuration: TimeInterval = 1
    /// How far the pen may drift while still counting as resting.
    var holdTolerance: CGFloat = 4
    var isActive: () -> Bool = { true }
    var onHold: ((ShapeHoldSample) -> Bool)?

    private weak var trackedTouch: UITouch?
    private var points: [CGPoint] = []
    private var forces: [CGFloat] = []
    private var azimuth: CGFloat = 0
    private var altitude: CGFloat = .pi / 2
    private var anchor: CGPoint = .zero
    private var lastMove: TimeInterval = 0
    private var holdTask: Task<Void, Never>?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard trackedTouch == nil, let touch = touches.first, isActive() else {
            if trackedTouch == nil { state = .failed }
            return
        }
        trackedTouch = touch
        record(touch, event: event)
        anchor = points.last ?? .zero
        lastMove = touch.timestamp
        holdTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled else { return }
                if CACurrentMediaTime() - self.lastMove >= self.holdDuration { self.fire(); return }
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        record(touch, event: event)
        if let last = points.last, hypot(last.x - anchor.x, last.y - anchor.y) > holdTolerance {
            anchor = last
            lastMove = touch.timestamp
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches) }

    override func reset() {
        super.reset()
        holdTask?.cancel()
        holdTask = nil
        trackedTouch = nil
        points.removeAll(keepingCapacity: true)
        forces.removeAll(keepingCapacity: true)
    }

    private func finish(_ touches: Set<UITouch>) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        state = .failed
    }

    private func record(_ touch: UITouch, event: UIEvent) {
        for sample in event.coalescedTouches(for: touch) ?? [touch] {
            points.append(sample.location(in: view))
            forces.append(sample.force)
        }
        azimuth = touch.azimuthAngle(in: view)
        altitude = touch.altitudeAngle
    }

    private func fire() {
        guard trackedTouch != nil, isActive() else { return }
        let sortedForces = forces.sorted()
        let force = sortedForces.isEmpty ? 1 : sortedForces[sortedForces.count / 2]
        let sample = ShapeHoldSample(points: points, force: force, azimuth: azimuth, altitude: altitude)
        // Stop watching once a shape was placed so lifting the pen does nothing more.
        if onHold?(sample) == true { state = .failed }
    }
}
