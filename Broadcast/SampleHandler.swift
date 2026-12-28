// SPDX-License-Identifier: AGPL-3.0-or-later
// Based on BertilM11/cfmoto-ios (AGPL-3.0-or-later).
import CoreImage
import CoreMedia
import ReplayKit
import UIKit

/// Broadcasts the iPhone screen to the display, for example a video.
/// iOS ends this when the iPhone locks, so the app's own picture continues afterwards.
final class SampleHandler: RPBroadcastSampleHandler {
    private let feed = Feed()
    private var link: BikeLink?
    private var beat: DispatchSourceTimer?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let link = BikeLink(role: "broadcast") { [feed] w, h, fps, sink in ScreenSource(width: w, height: h, fps: fps, feed: feed, sink: sink) }
        link.targetFps = 24
        link.bitrate = 3_500_000
        self.link = link
        Group.touch("cast")
        Group.post(.castStarted)
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now(), repeating: 2)
        t.setEventHandler { Group.touch("cast") }
        t.resume()
        beat = t
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // The app releases the ports only after this signal.
            for _ in 0..<8 {
                Thread.sleep(forTimeInterval: 1)
                if link.start(manualBikeIp: "") { return }
            }
            self?.finishBroadcastWithError(NSError(domain: "CFDash", code: 1, userInfo: [
                NSLocalizedDescriptionKey: tr("The display is not reachable. Please open CFDash and connect there first."),
                NSLocalizedFailureReasonErrorKey: tr("The display is not reachable. Please open CFDash and connect there first."),
            ]))
        }
    }

    override func broadcastFinished() {
        beat?.cancel()
        link?.stop()
        Group.store.set(LogBus.shared.recent(200).joined(separator: "\n"), forKey: "castLog")
        Group.store.removeObject(forKey: "cast")
        Group.post(.castEnded)
    }

    override func processSampleBuffer(_ sample: CMSampleBuffer, with type: RPSampleBufferType) {
        guard type == .video, let b = CMSampleBufferGetImageBuffer(sample) else { return }
        let n = CMGetAttachment(sample, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber
        feed.set(b, n.flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up)
    }
}

final class Feed: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: (CVPixelBuffer, CGImagePropertyOrientation)?
    func set(_ b: CVPixelBuffer, _ o: CGImagePropertyOrientation) { lock.withLock { latest = (b, o) } }
    var current: (CVPixelBuffer, CGImagePropertyOrientation)? { lock.withLock { latest } }
}

/// Scales the screen to fit the display. While riding, a notice can be shown instead.
final class ScreenSource: FrameSource {
    private let size: CGSize, fps: Int, feed: Feed
    private let sink: (CVPixelBuffer) -> Void
    private let queue = DispatchQueue(label: "cfdash.screen", qos: .userInteractive)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var shown: (buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation)?
    private var out: CVPixelBuffer?
    private var hidden = false, ticks = 0
    private lazy var notice = CIImage(cgImage: Self.text(tr("Hidden while riding"), size))

    init(width: Int, height: Int, fps: Int, feed: Feed, sink: @escaping (CVPixelBuffer) -> Void) {
        size = CGSize(width: width, height: height)
        self.fps = fps
        self.feed = feed
        self.sink = sink
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / Double(fps), leeway: .milliseconds(3))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        ticks += 1
        if ticks % fps == 1 {
            let speed = Group.fresh("speedAt", within: 5) ? Group.store.double(forKey: "speed") * 3.6 : 0
            let hide = Group.store.bool(forKey: "hideCastMoving") && speed > (hidden ? 3 : 8)
            if hide != hidden { hidden = hide; shown = nil; out = nil }
        }
        if hidden {
            if out == nil { out = render(notice) }
        } else if let (b, o) = feed.current, shown?.buffer !== b || shown?.orientation != o || out == nil {
            autoreleasepool {
                // ReplayKit reports the rotation the other way round than CoreImage.
                let turned: CGImagePropertyOrientation = o == .left ? .right : o == .right ? .left : o
                if let r = render(CIImage(cvPixelBuffer: b).oriented(turned)) { out = r; shown = (b, o) }
            }
        } else if out == nil {
            out = render(CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)))
        }
        if let out { sink(out) }
    }

    private func render(_ image: CIImage) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let made else { return nil }
        let e = image.extent, k = min(size.width / e.width, size.height / e.height), frame = CGRect(origin: .zero, size: size)
        let fit = CGAffineTransform(translationX: -e.midX, y: -e.midY).concatenating(CGAffineTransform(scaleX: k, y: k))
            .concatenating(CGAffineTransform(translationX: frame.midX, y: frame.midY))
        let black = CIImage(color: .black).cropped(to: frame)
        context.render(image.transformed(by: fit).composited(over: black), to: made, bounds: frame, colorSpace: space)
        return made
    }

    private static func text(_ s: String, _ size: CGSize) -> CGImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).image { c in
            UIColor.black.setFill()
            c.fill(CGRect(origin: .zero, size: size))
            let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 40, weight: .bold), .foregroundColor: UIColor.white]
            let w = (s as NSString).size(withAttributes: a)
            (s as NSString).draw(at: CGPoint(x: (size.width - w.width) / 2, y: (size.height - w.height) / 2), withAttributes: a)
        }.cgImage!
    }
}
