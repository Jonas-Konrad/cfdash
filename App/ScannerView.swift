// SPDX-License-Identifier: AGPL-3.0-or-later
import AVFoundation
import SwiftUI
import Vision

struct ScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    func makeUIViewController(context: Context) -> ScannerController {
        let c = ScannerController()
        c.onCode = onCode
        return c
    }
    func updateUIViewController(_ controller: ScannerController, context: Context) {}
}

/// Camera with autofocus and automatic lens change (macro). Zoom with two fingers or the buttons,
/// tap to focus at that point.
final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "cfdash.camera")
    private var preview: AVCaptureVideoPreviewLayer?
    private var camera: AVCaptureDevice?
    private var last = ""
    /// Zoom factor of the device that equals "1x" in the Camera app (the ultra-wide lens counts as 0.5x).
    private var base: CGFloat = 1
    private var pinchStart: CGFloat = 1

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
            DispatchQueue.main.async { ok ? self?.setUp() : self?.showDenied() }
        }
    }

    private func setUp() {
        // Multi-lens cameras first: only they switch to the macro lens by themselves.
        let types: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera]
        let output = AVCaptureMetadataOutput()
        guard let camera = types.lazy.compactMap({ AVCaptureDevice.default($0, for: .video, position: .back) }).first,
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input), session.canAddOutput(output) else { return showDenied() }
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        session.commitConfiguration()
        self.camera = camera
        if camera.constituentDevices.first?.deviceType == .builtInUltraWideCamera,
           let wide = camera.virtualDeviceSwitchOverVideoZoomFactors.first {
            base = CGFloat(truncating: wide)
        }
        focus(at: CGPoint(x: 0.5, y: 0.5))
        setZoom(base * 1.5)

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        preview = layer
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        addZoomButtons()
        queue.async { [session] in session.startRunning() }
    }

    private func addZoomButtons() {
        let stack = UIStackView(arrangedSubviews: [1, 2, 3, 5].map { factor in
            var style = UIButton.Configuration.gray()
            style.title = "\(factor)x"
            style.cornerStyle = .capsule
            style.baseForegroundColor = .white
            style.baseBackgroundColor = UIColor.black.withAlphaComponent(0.55)
            return UIButton(configuration: style, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.setZoom(self.base * CGFloat(factor))
            })
        })
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 28),
            stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    private func configure(_ change: (AVCaptureDevice) -> Void) {
        guard let camera, (try? camera.lockForConfiguration()) != nil else { return }
        change(camera)
        camera.unlockForConfiguration()
    }

    private func setZoom(_ factor: CGFloat) {
        configure { c in
            let top = min(c.maxAvailableVideoZoomFactor, base * 8)
            c.videoZoomFactor = max(c.minAvailableVideoZoomFactor, min(factor, top))
        }
    }

    /// Track focus continuously so it does not get stuck when moving closer.
    private func focus(at point: CGPoint) {
        configure { c in
            if c.isFocusPointOfInterestSupported { c.focusPointOfInterest = point }
            if c.isFocusModeSupported(.continuousAutoFocus) { c.focusMode = .continuousAutoFocus }
            if c.isExposurePointOfInterestSupported { c.exposurePointOfInterest = point }
            if c.isExposureModeSupported(.continuousAutoExposure) { c.exposureMode = .continuousAutoExposure }
        }
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        if g.state == .began { pinchStart = camera?.videoZoomFactor ?? 1 }
        if g.state == .changed { setZoom(pinchStart * g.scale) }
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard let preview else { return }
        focus(at: preview.captureDevicePointConverted(fromLayerPoint: g.location(in: view)))
    }

    private func showDenied() {
        let label = UILabel()
        label.text = tr("No access to the camera.\nPlease allow it in the iPhone settings under CFDash.")
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .white
        label.frame = view.bounds.insetBy(dx: 24, dy: 0)
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(label)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        queue.async { [session] in if session.isRunning { session.stopRunning() } }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, text != last else { return }
        last = text
        onCode?(text)
    }
}

/// Reads QR codes from a photo in case direct scanning fails.
enum PhotoQR {
    static func read(_ data: Data) async -> [String] {
        await Task.detached {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try? VNImageRequestHandler(data: data).perform([request])
            return (request.results ?? []).compactMap(\.payloadStringValue)
        }.value
    }
}
