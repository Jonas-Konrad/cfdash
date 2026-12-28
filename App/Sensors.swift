// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreMotion
import Foundation

/// Feeds the lean angle from gyroscope and GPS and stores it for the display.
final class LeanHub: @unchecked Sendable {
    private let motion = CMMotionManager()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var meter = LeanMeter()
    private var last: Fix?

    init() { queue.maxConcurrentOperationCount = 1 }

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 0.1
        motion.startDeviceMotionUpdates(to: queue) { [weak self] m, _ in
            guard let self, let m else { return }
            // Rotation about the vertical: the part of the rotation rate along gravity, clockwise seen from above.
            let g = m.gravity, r = m.rotationRate
            let rate = (r.x * g.x + r.y * g.y + r.z * g.z) * 180 / .pi
            let value = self.lock.withLock { () -> Double in
                self.meter.motion(rate: rate, dt: 0.1, at: Date().timeIntervalSinceReferenceDate)
                return self.meter.value
            }
            DashHub.shared.update { $0.lean = value; $0.leanSensor = true }
        }
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
        DashHub.shared.update { $0.lean = 0; $0.leanSensor = false }
    }

    func add(_ f: Fix) {
        let value = lock.withLock { () -> Double in
            var rate = 0.0, dt = 0.0
            if let l = last, f.time > l.time {
                dt = f.time.timeIntervalSince(l.time)
                if l.course >= 0, f.course >= 0, f.accuracy < 40 { rate = Geo.turn(l.course, f.course) / dt }
            }
            last = f
            meter.gps(speed: f.speed, turnRate: rate, dt: dt, at: Date().timeIntervalSinceReferenceDate)
            return meter.value
        }
        DashHub.shared.update { $0.lean = value }
    }

    func takePeaks() -> (left: Double, right: Double) { lock.withLock { meter.takePeaks() } }
}
