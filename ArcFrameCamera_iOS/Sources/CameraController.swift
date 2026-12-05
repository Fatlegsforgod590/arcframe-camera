import AVFoundation
import CoreImage
import SwiftUI
import UIKit

/// Native AVFoundation Stop-Motion Camera Controller:
/// - True hardware Focus Lock + manual Lens Position (0.0 Macro .. 1.0 Infinity)
/// - True hardware Manual Exposure (ISO + Shutter Speed)
/// - True hardware Manual White Balance (Kelvin 2500K .. 8500K)
/// - Optical/Digital Zoom + Torch LED + Multi-lens selector
/// - Streams crisp JPEG frames directly to BridgeClient
final class CameraController: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()

    @Published var isAuthorized: Bool = false
    @Published var errorMessage: String? = nil

    // Hardware control states
    @Published var focusLocked: Bool = false
    @Published var lensPosition: Float = 0.5          // 0.0 (near) .. 1.0 (far)
    @Published var exposureLocked: Bool = false
    @Published var isoValue: Float = 100.0
    @Published var minISO: Float = 32.0
    @Published var maxISO: Float = 1600.0
    @Published var shutterDenom: Double = 60.0        // 1 / shutterDenom sec (e.g. 60 -> 1/60s)
    @Published var wbLocked: Bool = false
    @Published var kelvin: Float = 5000.0             // 2500K .. 8500K
    @Published var zoomFactor: CGFloat = 1.0
    @Published var maxZoom: CGFloat = 5.0
    @Published var torchOn: Bool = false
    @Published var resolution1080p: Bool = true
    @Published var availableLenses: [AVCaptureDevice] = []
    @Published var activeLensID: String = ""

    var onJPEGFrame: ((Data, Int, Int) -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.arkframe.camera.session")
    private let videoQueue = DispatchQueue(label: "com.arkframe.camera.video")
    private var currentDevice: AVCaptureDevice?
    private var currentInput: AVCaptureDeviceInput?
    private let videoOutput = AVCaptureVideoDataOutput()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var lastPushTime: CFAbsoluteTime = 0.0
    private let minPushInterval: CFAbsoluteTime = 1.0 / 20.0  // Smooth ~20fps Wi-Fi stream

    func checkPermissionsAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            DispatchQueue.main.async { self.isAuthorized = true }
            configureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    self.isAuthorized = granted
                    if !granted {
                        self.errorMessage = "Camera permission denied. Enable Camera in iPad/iPhone Settings."
                    }
                }
                if granted { self.configureSession() }
            }
        default:
            DispatchQueue.main.async {
                self.isAuthorized = false
                self.errorMessage = "Camera access denied. Enable Camera in Settings > Swift Playgrounds."
            }
        }
    }

    private func discoverLenses() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera,
            .builtInUltraWideCamera,
            .builtInTelephotoCamera
        ]
        let disc = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .back)
        var list = disc.devices
        if let front = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) {
            list.append(front)
        }
        return list
    }

    private func configureSession(preferredDevice: AVCaptureDevice? = nil) {
        sessionQueue.async {
            self.session.beginConfiguration()
            self.session.sessionPreset = self.resolution1080p ? .hd1920x1080 : .hd1280x720

            let lenses = self.discoverLenses()
            let device = preferredDevice
                ?? lenses.first
                ?? AVCaptureDevice.default(for: .video)

            guard let cam = device else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.errorMessage = "No camera hardware found on this device." }
                return
            }

            if let oldIn = self.currentInput {
                self.session.removeInput(oldIn)
            }

            do {
                let input = try AVCaptureDeviceInput(device: cam)
                if self.session.canAddInput(input) {
                    self.session.addInput(input)
                    self.currentInput = input
                    self.currentDevice = cam
                }
            } catch {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.errorMessage = "Camera input error: \(error.localizedDescription)" }
                return
            }

            if !self.session.outputs.contains(self.videoOutput) {
                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                self.videoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
                self.videoOutput.setSampleBufferDelegate(self, queue: self.videoQueue)
                if self.session.canAddOutput(self.videoOutput) {
                    self.session.addOutput(self.videoOutput)
                }
            }

            self.updateVideoOrientationLocked()
            self.session.commitConfiguration()

            let fmt = cam.activeFormat
            let minI = fmt.minISO
            let maxI = min(fmt.maxISO, 3200.0)
            let curISO = max(minI, min(maxI, cam.iso))
            let maxZ = min(cam.activeFormat.videoMaxZoomFactor, 8.0)

            DispatchQueue.main.async {
                self.availableLenses = lenses
                self.activeLensID = cam.uniqueID
                self.minISO = minI
                self.maxISO = maxI
                self.isoValue = curISO
                self.lensPosition = cam.lensPosition
                self.zoomFactor = 1.0
                self.maxZoom = max(1.0, maxZ)
                self.focusLocked = false
                self.exposureLocked = false
                self.wbLocked = false
                self.torchOn = false
                self.errorMessage = nil
            }

            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func switchLens(_ device: AVCaptureDevice) {
        configureSession(preferredDevice: device)
    }

    func selectLens(kind: String) {
        let target: AVCaptureDevice?
        switch kind.lowercased() {
        case "ultrawide":
            target = availableLenses.first { $0.position == .back && $0.deviceType == .builtInUltraWideCamera }
        case "telephoto":
            target = availableLenses.first { $0.position == .back && $0.deviceType == .builtInTelephotoCamera }
        case "front":
            target = availableLenses.first { $0.position == .front }
        default:
            target = availableLenses.first { $0.position == .back && $0.deviceType == .builtInWideAngleCamera }
        }
        if let dev = target, dev.uniqueID != activeLensID {
            configureSession(preferredDevice: dev)
        }
    }

    func toggleResolution() {
        setResolution(is1080p: !resolution1080p)
    }

    func setResolution(is1080p: Bool) {
        if resolution1080p == is1080p { return }
        resolution1080p = is1080p
        configureSession(preferredDevice: currentDevice)
    }

    func updateOrientation() {
        sessionQueue.async {
            self.updateVideoOrientationLocked()
        }
    }

    private func updateVideoOrientationLocked() {
        guard let conn = self.videoOutput.connection(with: .video), conn.isVideoOrientationSupported else { return }
        let devOri = UIDevice.current.orientation
        switch devOri {
        case .landscapeLeft:
            conn.videoOrientation = .landscapeRight
        case .landscapeRight:
            conn.videoOrientation = .landscapeLeft
        case .portraitUpsideDown:
            conn.videoOrientation = .portraitUpsideDown
        case .portrait:
            conn.videoOrientation = .portrait
        default:
            conn.videoOrientation = .landscapeRight
        }
    }

    // MARK: - Hardware Manual Focus Lock
    func setFocus(locked: Bool, position: Float? = nil) {
        sessionQueue.async {
            guard let dev = self.currentDevice else { return }
            do {
                try dev.lockForConfiguration()
                if locked {
                    let pos = max(0.0, min(1.0, position ?? dev.lensPosition))
                    if dev.isLockingFocusWithCustomLensPositionSupported {
                        dev.setFocusModeLocked(lensPosition: pos) { _ in }
                    } else if dev.isFocusModeSupported(.locked) {
                        dev.focusMode = .locked
                    }
                    DispatchQueue.main.async {
                        self.focusLocked = true
                        self.lensPosition = pos
                    }
                } else {
                    if dev.isFocusModeSupported(.continuousAutoFocus) {
                        dev.focusMode = .continuousAutoFocus
                    }
                    DispatchQueue.main.async { self.focusLocked = false }
                }
                dev.unlockForConfiguration()
            } catch {}
        }
    }

    // MARK: - Hardware Manual Exposure (ISO + Shutter)
    func setExposure(locked: Bool, iso: Float? = nil, shutterDenom: Double? = nil) {
        sessionQueue.async {
            guard let dev = self.currentDevice else { return }
            do {
                try dev.lockForConfiguration()
                if locked {
                    let fmt = dev.activeFormat
                    let targetISO = max(fmt.minISO, min(fmt.maxISO, iso ?? dev.iso))
                    let denom = max(4.0, min(2000.0, shutterDenom ?? self.shutterDenom))
                    var dur = CMTime(value: 1, timescale: CMTimeScale(denom))
                    if dur < fmt.minExposureDuration { dur = fmt.minExposureDuration }
                    if dur > fmt.maxExposureDuration { dur = fmt.maxExposureDuration }
                    if dev.isExposureModeSupported(.custom) {
                        dev.setExposureModeCustom(duration: dur, iso: targetISO) { _ in }
                    }
                    DispatchQueue.main.async {
                        self.exposureLocked = true
                        self.isoValue = targetISO
                        self.shutterDenom = denom
                    }
                } else {
                    if dev.isExposureModeSupported(.continuousAutoExposure) {
                        dev.exposureMode = .continuousAutoExposure
                    }
                    DispatchQueue.main.async { self.exposureLocked = false }
                }
                dev.unlockForConfiguration()
            } catch {}
        }
    }

    // MARK: - Hardware Manual White Balance (Kelvin)
    func setWhiteBalance(locked: Bool, kelvin: Float? = nil) {
        sessionQueue.async {
            guard let dev = self.currentDevice else { return }
            do {
                try dev.lockForConfiguration()
                if locked {
                    let k = max(2500.0, min(8500.0, kelvin ?? self.kelvin))
                    let tempTint = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: k, tint: 0.0)
                    var gains = dev.deviceWhiteBalanceGains(for: tempTint)
                    let maxG = dev.maxWhiteBalanceGain
                    gains.redGain = max(1.0, min(maxG, gains.redGain))
                    gains.greenGain = max(1.0, min(maxG, gains.greenGain))
                    gains.blueGain = max(1.0, min(maxG, gains.blueGain))
                    if dev.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                        dev.setWhiteBalanceModeLocked(with: gains) { _ in }
                    }
                    DispatchQueue.main.async {
                        self.wbLocked = true
                        self.kelvin = k
                    }
                } else {
                    if dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        dev.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                    DispatchQueue.main.async { self.wbLocked = false }
                }
                dev.unlockForConfiguration()
            } catch {}
        }
    }

    // MARK: - Hardware Zoom & Torch
    func setZoom(_ factor: CGFloat) {
        sessionQueue.async {
            guard let dev = self.currentDevice else { return }
            let clamped = max(1.0, min(min(dev.activeFormat.videoMaxZoomFactor, 8.0), factor))
            do {
                try dev.lockForConfiguration()
                dev.videoZoomFactor = clamped
                dev.unlockForConfiguration()
                DispatchQueue.main.async { self.zoomFactor = clamped }
            } catch {}
        }
    }

    func toggleTorch() {
        setTorch(!torchOn)
    }

    func setTorch(_ on: Bool) {
        sessionQueue.async {
            guard let dev = self.currentDevice, dev.hasTorch else { return }
            do {
                try dev.lockForConfiguration()
                dev.torchMode = on ? .on : .off
                dev.unlockForConfiguration()
                DispatchQueue.main.async { self.torchOn = on }
            } catch {}
        }
    }

    /// Lock Focus + Exposure + White Balance together in 1 tap (Stop-Motion Anti-Flicker Lock!)
    func lockAllForStopMotion() {
        setFocus(locked: true, position: lensPosition)
        setExposure(locked: true, iso: isoValue, shutterDenom: shutterDenom)
        setWhiteBalance(locked: true, kelvin: kelvin)
    }

    func unlockAll() {
        setFocus(locked: false)
        setExposure(locked: false)
        setWhiteBalance(locked: false)
    }

    // MARK: - Sample Buffer -> JPEG Stream
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let onFrame = onJPEGFrame else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if (now - lastPushTime) < minPushInterval { return }
        lastPushTime = now

        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)
        let ci = CIImage(cvPixelBuffer: pb)
        guard let cg = ciContext.createCGImage(ci, from: ci.extent) else { return }
        let ui = UIImage(cgImage: cg)
        guard let jpg = ui.jpegData(compressionQuality: 0.78) else { return }
        onFrame(jpg, w, h)
    }
}

/// Live AVCaptureVideoPreviewLayer wrapped for SwiftUI
struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.videoPreviewLayer.session = session
        v.videoPreviewLayer.videoGravity = .resizeAspect
        return v
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.updateOrientation()
    }

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var videoPreviewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateOrientation()
        }

        func updateOrientation() {
            guard let conn = videoPreviewLayer.connection, conn.isVideoOrientationSupported else { return }
            switch UIDevice.current.orientation {
            case .landscapeLeft: conn.videoOrientation = .landscapeRight
            case .landscapeRight: conn.videoOrientation = .landscapeLeft
            case .portraitUpsideDown: conn.videoOrientation = .portraitUpsideDown
            case .portrait: conn.videoOrientation = .portrait
            default: break
            }
        }
    }
}
