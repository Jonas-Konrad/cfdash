// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox

/// Small queue of encoded frames. The bike requests them one by one.
final class FrameQueue {
    private let cond = NSCondition()
    private var items: [Data] = []
    private let capacity: Int

    init(capacity: Int) {
        self.capacity = capacity
    }

    /// Returns false if the queue was full (the frame is not added).
    func push(_ d: Data) -> Bool {
        cond.lock()
        defer { cond.unlock() }
        if items.count >= capacity { return false }
        items.append(d)
        cond.signal()
        return true
    }

    func pop(timeoutMs: Int) -> Data? {
        cond.lock()
        defer { cond.unlock() }
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while items.isEmpty {
            if !cond.wait(until: deadline) { break }
        }
        if items.isEmpty { return nil }
        return items.removeFirst()
    }

    func clear() {
        cond.lock()
        items.removeAll()
        cond.unlock()
    }
}

/// H.264 Baseline 3.1 encoder with Annex-B output (SPS/PPS before every key frame),
/// which is what the display's decoder accepts.
///
/// iOS invalidates the VideoToolbox session when the app switches between foreground and background.
/// On any failure the session is therefore recreated by itself (alternating between the hardware
/// and the software encoder) and the stream resumes at a key frame.
final class H264Encoder {
    let width: Int
    let height: Int
    let fps: Int
    private let bitrate: Int

    private let sessionLock = NSLock()
    private var session: VTCompressionSession?
    private var usingSoftware = false
    private var recreateCount = 0
    private var lastRecreate = Date.distantPast
    /// 0.9.5: since when the software encoder has been in use (to return to hardware).
    private var softwareSince: Date?
    private var lastFailure = Date.distantPast
    private var upgrading = false

    /// 0.9.5: time of the last switch between foreground and background. iOS invalidates the
    /// hardware encoder on that switch: those failures are normal and must not lead to the
    /// software encoder. Set by the app.
    private static let transitionLock = NSLock()
    private static var transitionAt = Date.distantPast
    static func noteAppTransition() {
        transitionLock.lock()
        transitionAt = Date()
        transitionLock.unlock()
    }
    private static func sinceTransition() -> TimeInterval {
        transitionLock.lock()
        defer { transitionLock.unlock() }
        return Date().timeIntervalSince(transitionAt)
    }

    private let queue = FrameQueue(capacity: 8)
    private let lock = NSLock()
    private var awaitKeyframe = true
    private var forceKeyframe = true
    private var frameIndex: Int64 = 0
    private var encodedCount = 0
    private var failureCount = 0
    private var keyframe: Data?

    var encodedFrames: Int {
        lock.lock()
        defer { lock.unlock() }
        return encodedCount
    }

    var errorCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return failureCount
    }

    /// Last complete key frame. Used to repeat it if the encoder runs dry.
    var lastKeyframe: Data? {
        lock.lock()
        defer { lock.unlock() }
        return keyframe
    }

    var backend: String {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        if session == nil { return "none" }
        return usingSoftware ? "software" : "hardware"
    }

    init?(width: Int, height: Int, fps: Int, bitrate: Int) {
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrate = bitrate
        if !(openSession(software: false, quiet: false) || openSession(software: true, quiet: false)) {
            logLine("[VIDEO] no H.264 encoder available")
            return nil
        }
    }

    private func openSession(software: Bool, quiet: Bool) -> Bool {
        var spec: CFDictionary?
        if software {
            spec = [
                "EnableHardwareAcceleratedVideoEncoder": false,
                "RequireHardwareAcceleratedVideoEncoder": false,
            ] as CFDictionary
        }
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: spec,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard status == noErr, let s = created else {
            if !quiet {
                logLine("[VIDEO] could not create \(software ? "Software" : "Hardware") encoder (status \(status))")
            }
            return false
        }

        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_3_1)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrate))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 1))
        let prepared = VTCompressionSessionPrepareToEncodeFrames(s)
        if prepared != noErr {
            if !quiet {
                logLine("[VIDEO] \(software ? "Software" : "Hardware") encoder did not start (status \(prepared))")
            }
            VTCompressionSessionInvalidate(s)
            return false
        }

        var value: CFTypeRef?
        VTSessionCopyProperty(s, key: "UsingHardwareAcceleratedVideoEncoder" as CFString, allocator: kCFAllocatorDefault, valueOut: &value)
        let accelerated = (value as? Bool).map { $0 ? "ja" : "no" } ?? "?"

        sessionLock.lock()
        session = s
        usingSoftware = software
        softwareSince = software ? Date() : nil
        sessionLock.unlock()
        if !quiet {
            logLine("[VIDEO] H.264 encoder ready \(width)x\(height) @\(fps)fps \(bitrate / 1000)kbps · requested=\(software ? "software" : "hardware") · accelerated=\(accelerated)")
        }
        return true
    }

    /// The bike has just attached: empty the queue and make sure the first thing it receives
    /// is a complete key frame (SPS+PPS+IDR).
    func restartStream() {
        lock.lock()
        awaitKeyframe = true
        forceKeyframe = true
        lock.unlock()
        queue.clear()
    }

    /// The app came back to the front: if the software encoder was in use, return to
    /// hardware, which uses less battery.
    func preferHardware(quiet: Bool = false) {
        sessionLock.lock()
        let software = usingSoftware
        let old = session
        if software {
            session = nil
            // A simultaneous failure must not create another session at the same time.
            lastRecreate = Date()
        }
        sessionLock.unlock()
        guard software else { return }
        if let old = old { VTCompressionSessionInvalidate(old) }
        let hw = openSession(software: false, quiet: quiet)
        if !hw { _ = openSession(software: true, quiet: true) }
        if hw && quiet { logLine("[VIDEO] back to the hardware encoder (saves battery)") }
        restartStream()
    }

    /// 0.9.5: after a minute in software without failures, try to return to hardware
    /// (also with the app in the background: iOS allows it once the switch is done).
    private func maybeUpgrade() {
        sessionLock.lock()
        let due = usingSoftware && !upgrading
            && (softwareSince.map { Date().timeIntervalSince($0) > 60 } ?? false)
            && Date().timeIntervalSince(lastFailure) > 30
            && Self.sinceTransition() > 10
        if due { upgrading = true }
        sessionLock.unlock()
        guard due else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            self.preferHardware(quiet: true)
            self.sessionLock.lock()
            self.upgrading = false
            // If it failed, try again in another minute.
            if self.usingSoftware { self.softwareSince = Date() }
            self.sessionLock.unlock()
        }
    }

    func encode(_ pixelBuffer: CVPixelBuffer) {
        maybeUpgrade()
        sessionLock.lock()
        let current = session
        sessionLock.unlock()
        guard let s = current else {
            recover(reason: "no session", status: 0)
            return
        }

        lock.lock()
        let force = forceKeyframe
        forceKeyframe = false
        let index = frameIndex
        frameIndex += 1
        lock.unlock()

        var props: CFDictionary?
        if force {
            props = [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary
        }
        let pts = CMTime(value: index, timescale: Int32(fps))
        let status = VTCompressionSessionEncodeFrame(
            s,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: CMTime.invalid,
            frameProperties: props,
            infoFlagsOut: nil
        ) { [weak self] status, _, sample in
            guard let self = self else { return }
            if status != noErr {
                self.recover(reason: "output", status: status)
                return
            }
            if let sample = sample {
                self.handle(sample)
            }
        }
        if status != noErr {
            recover(reason: "input", status: status)
        }
    }

    /// Something failed (usually the app switched between foreground and background). Create another
    /// session, at most once per second.
    private func recover(reason: String, status: OSStatus) {
        lock.lock()
        failureCount += 1
        let failures = failureCount
        lock.unlock()
        if failures <= 6 || failures % 200 == 0 {
            logLine("[VIDEO] encoder failure (\(reason), status \(status)) · failure #\(failures)")
        }

        sessionLock.lock()
        lastFailure = Date()
        if Date().timeIntervalSince(lastRecreate) < 1.0 {
            sessionLock.unlock()
            return
        }
        let sincePrevious = Date().timeIntervalSince(lastRecreate)
        lastRecreate = Date()
        recreateCount += 1
        let attempt = recreateCount
        let old = session
        session = nil
        sessionLock.unlock()

        if let old = old { VTCompressionSessionInvalidate(old) }
        let verbose = attempt <= 6 || attempt % 30 == 0
        // 0.7.5: hardware first (uses less battery). Software first only if hardware
        // failed less than 10 s ago (repeated failures). It used to alternate, and after switching
        // to the background twice the whole trip stayed in software.
        // 0.9.5: failures right after switching to (or back from) the background do not count:
        // three switches in a row at the start used to leave a whole trip
        // in software.
        let expected = Self.sinceTransition() < 5
        let softwareFirst = attempt > 1 && sincePrevious < 10 && !expected
        let ok = openSession(software: softwareFirst, quiet: !verbose) || openSession(software: !softwareFirst, quiet: !verbose)
        if verbose {
            logLine("[VIDEO] encoder restart #\(attempt): \(ok ? "done" : "failed")")
        }
        if ok { restartStream() }
    }

    func nextFrame(timeoutMs: Int) -> Data? {
        return queue.pop(timeoutMs: timeoutMs)
    }

    func stop() {
        sessionLock.lock()
        let old = session
        session = nil
        // Prevents a late failure from recreating the session.
        lastRecreate = Date.distantFuture
        sessionLock.unlock()
        if let old = old {
            VTCompressionSessionInvalidate(old)
        }
        queue.clear()
    }

    private func handle(_ sample: CMSampleBuffer) {
        guard CMSampleBufferDataIsReady(sample) else { return }

        var isKey = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first,
           let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKey = !notSync
        }

        lock.lock()
        if awaitKeyframe && !isKey {
            lock.unlock()
            return
        }
        if isKey { awaitKeyframe = false }
        lock.unlock()

        let startCode: [UInt8] = [0, 0, 0, 1]
        var out = Data()

        if isKey, let format = CMSampleBufferGetFormatDescription(sample) {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: 0, parameterSetPointerOut: nil,
                parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
            )
            for i in 0..<count {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let st = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: i, parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                )
                if st == noErr, let p = pointer {
                    out.append(contentsOf: startCode)
                    out.append(p, count: size)
                }
            }
        }

        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let total = CMBlockBufferGetDataLength(block)
        if total <= 4 { return }
        var bytes = [UInt8](repeating: 0, count: total)
        let copied = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total, destination: &bytes)
        if copied != kCMBlockBufferNoErr { return }

        // AVCC (4-byte big-endian length per NAL) -> Annex-B (start code 00 00 00 01).
        var offset = 0
        while offset + 4 <= total {
            let nalLength = (Int(bytes[offset]) << 24) | (Int(bytes[offset + 1]) << 16)
                | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            if nalLength <= 0 || offset + nalLength > total { break }
            out.append(contentsOf: startCode)
            out.append(contentsOf: bytes[offset..<(offset + nalLength)])
            offset += nalLength
        }
        if out.isEmpty { return }

        lock.lock()
        encodedCount += 1
        if isKey { keyframe = out }
        lock.unlock()

        if !queue.push(out) {
            // The bike is slower than the encoder: drop the backlog and start again at a
            // key frame, so it never receives frames with lost references.
            restartStream()
        }
    }
}
