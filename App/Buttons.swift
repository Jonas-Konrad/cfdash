// SPDX-License-Identifier: AGPL-3.0-or-later
import AVFoundation
import MediaPlayer
import UIKit

/// Handlebar buttons: the display sends ▲ and ▼ to the iPhone as Bluetooth volume changes. CFDash only listens,
/// Spotify keeps playing. Two short presses of ▲ or ▼ switch the page, three of ▲ can add a fuel stop, then the old volume is restored.
/// How the display reports the buttons was first described by the motolink-cfmoto project.
@MainActor
final class Buttons: ObservableObject {
    struct Event: Identifiable { let id = UUID(); var time = Date(); var text: String }

    @Published private(set) var events: [Event] = []
    var onStep: ((Int) -> Void)?
    /// Triple press of ▲, only if switched on in the settings.
    var onFuel: (() -> Void)?
    private var triple: Bool { UserDefaults.standard.bool(forKey: "fuelPress") }
    private(set) var active = false
    private var player: AVAudioPlayer?
    private var watch: NSKeyValueObservation?
    private var presses = Presses()
    private var last: Float = 0
    private var restoring: Float?
    private var slider: MPVolumeView?
    private var interruption: NSObjectProtocol?

    func start() {
        guard !active else { return }
        active = true
        resume()
        let s = AVAudioSession.sharedInstance()
        last = s.outputVolume
        watch = s.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let v = change.newValue else { return }
            Task { @MainActor in self?.changed(v) }
        }
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: s, queue: .main) { [weak self] n in
            guard n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.ended.rawValue else { return }
            MainActor.assumeIsolated { self?.resume() }
        }
        logLine("[BUTTONS] handlebar buttons active")
    }

    func stop() {
        guard active else { return }
        active = false
        watch = nil
        if let i = interruption { NotificationCenter.default.removeObserver(i) }
        interruption = nil
        player?.stop()
        player = nil
        slider?.removeFromSuperview()
        slider = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Also call this after an announcement or a phone call: iOS reports volume only while the audio session is active.
    func resume() {
        guard active else { return }
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playback, mode: .default, options: .mixWithOthers)
            try s.setActive(true)
            if player == nil {
                player = try AVAudioPlayer(data: Self.silence)
                player?.numberOfLoops = -1
                player?.volume = 0
            }
            player?.play()
        } catch { logLine("[BUTTONS] !! \(error.localizedDescription)") }
    }

    private func changed(_ v: Float) {
        defer { last = v }
        if let r = restoring, abs(v - r) < 0.02 { restoring = nil; return }
        guard abs(v - last) > 0.001 else { return }
        presses.change(from: last, to: v, at: Date().timeIntervalSinceReferenceDate)
        note(v > last ? tr("▲ louder") : tr("▼ quieter"))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Presses.window * 0.8))
            self?.settle()
        }
    }

    private func settle() {
        guard active, let p = presses.settle(at: Date().timeIntervalSinceReferenceDate) else { return }
        if p.count == 3 {
            guard p.up, triple else { return }
            note(tr("▲▲▲ fuel station"))
            set(p.volume)
            onFuel?()
            return
        }
        note(p.up ? tr("▲▲ next page") : tr("▼▼ previous page"))
        set(p.volume)
        onStep?(p.up ? 1 : -1)
    }

    private func note(_ t: String) {
        logLine("[BUTTONS] \(t)")
        events = Array(([Event(text: t)] + events).prefix(8))
    }

    /// There is no public function to set the volume, but the slider of MPVolumeView can do it.
    private func set(_ v: Float) {
        if slider == nil {
            let m = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))
            m.alpha = 0.01
            m.isAccessibilityElement = false
            m.accessibilityElementsHidden = true
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first?.addSubview(m)
            slider = m
        }
        restoring = v
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            (self?.slider?.subviews.compactMap { $0 as? UISlider }.first)?.value = v
        }
    }

    /// One second of silence as WAV, 8 kHz, 16 bit, mono.
    private static let silence: Data = {
        var d = Data("RIFF".utf8)
        func n<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        n(UInt32(16_036)); d += Data("WAVEfmt ".utf8); n(UInt32(16)); n(UInt16(1)); n(UInt16(1)); n(UInt32(8000)); n(UInt32(16_000)); n(UInt16(2)); n(UInt16(16))
        d += Data("data".utf8); n(UInt32(16_000)); d += Data(count: 16_000)
        return d
    }()
}
