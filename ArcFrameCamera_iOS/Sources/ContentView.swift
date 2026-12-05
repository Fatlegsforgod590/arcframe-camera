import AVFoundation
import SwiftUI

struct ContentView: View {
    @StateObject private var cam = CameraController()
    @StateObject private var bridge = BridgeClient()

    @AppStorage("arcframe_pc_address") private var pcAddress: String = "192.168.1.100"
    @State private var showQRScanner: Bool = false
    @State private var showControls: Bool = true
    @State private var showGrid: Bool = true
    @State private var showOnion: Bool = true
    @State private var shutterFlash: Bool = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Live Native Camera Viewfinder
            if cam.isAuthorized {
                CameraPreviewView(session: cam.session)
                    .ignoresSafeArea()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 48))
                        .foregroundColor(.orange)
                    Text(cam.errorMessage ?? "Requesting Camera Access...")
                        .multilineTextAlignment(.center)
                        .foregroundColor(.secondary)
                        .padding(.horizontal)
                }
            }

            // Live Onion Skin Ghost from ArcFrame Studio PC
            if showOnion, bridge.onionEnabled, let onion = bridge.onionImage {
                Image(uiImage: onion)
                    .resizable()
                    .scaledToFit()
                    .opacity(bridge.onionOpacity)
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
            }

            // Rule-of-Thirds + Center Crosshair Overlay
            if showGrid {
                RuleOfThirdsOverlay()
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
            }

            // Shutter Flash Feedback
            if shutterFlash {
                Color.white.opacity(0.65)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            // HUD Overlay (Top Connection Bar + Bottom Manual Controls + Shutter)
            VStack(spacing: 0) {
                topBar
                Spacer()
                if showControls {
                    manualControlsDrawer
                }
                bottomShutterBar
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            cam.onJPEGFrame = { [weak bridge] data, w, h in
                bridge?.pushFrame(jpegData: data, width: w, height: h)
            }
            bridge.onRemoteCameraCommand = { [weak cam] fLock, fDist, zoom in
                cam?.setFocus(locked: fLock, position: fDist)
                cam?.setZoom(zoom)
            }
            bridge.onRemoteSettingsCommand = { [weak cam] rs in
                cam?.selectLens(kind: rs.lensPref)
                cam?.setResolution(is1080p: rs.res1080p)
                cam?.setExposure(locked: rs.expLock, iso: rs.iso, shutterDenom: rs.shutterDenom)
                cam?.setWhiteBalance(locked: rs.wbLock, kelvin: rs.wbKelvin)
                cam?.setTorch(rs.torchOn)
            }
            cam.checkPermissionsAndStart()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            bridge.disconnect(notifyPC: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            cam.updateOrientation()
        }
        .sheet(isPresented: $showQRScanner) {
            QRScannerSheet { scannedURL in
                pcAddress = scannedURL
                bridge.connect(to: scannedURL)
            }
        }
    }

    // MARK: - Top Connection Bar
    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(bridge.isConnected ? Color.green : Color.red)
                    .frame(width: 9, height: 9)
                Text("ARCFRAME CAM")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundColor(.orange)
            }

            TextField("PC IP (e.g. 192.168.1.42)", text: $pcAddress)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .frame(maxWidth: 230)
                .disabled(bridge.isConnected)

            Button {
                showQRScanner = true
            } label: {
                Label("QR", systemImage: "qrcode.viewfinder")
                    .font(.caption.bold())
            }
            .buttonStyle(.bordered)
            .tint(.orange)

            if bridge.isConnected {
                Button("Disconnect") {
                    bridge.disconnect(notifyPC: true)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .font(.caption.bold())
            } else {
                Button("Connect") {
                    bridge.connect(to: pcAddress)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .font(.caption.bold())
            }

            Spacer()

            Text(bridge.isConnected ? "\(bridge.statusText) • \(String(format: "%.0f", bridge.pushFps))fps" : bridge.statusText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.black.opacity(0.72))
    }

    // MARK: - Hardware Manual Controls Drawer
    private var manualControlsDrawer: some View {
        VStack(spacing: 8) {
            // Quick Anti-Flicker Lock Row + Lens + Torch + Resolution
            HStack(spacing: 8) {
                Button {
                    if cam.focusLocked && cam.exposureLocked && cam.wbLocked {
                        cam.unlockAll()
                    } else {
                        cam.lockAllForStopMotion()
                    }
                } label: {
                    Label(
                        (cam.focusLocked && cam.exposureLocked && cam.wbLocked) ? "ALL LOCKED" : "LOCK ALL (AF/AE/WB)",
                        systemImage: (cam.focusLocked && cam.exposureLocked && cam.wbLocked) ? "lock.fill" : "lock.open"
                    )
                    .font(.caption.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint((cam.focusLocked && cam.exposureLocked && cam.wbLocked) ? .green : .orange)

                // Lens switcher
                if cam.availableLenses.count > 1 {
                    Menu {
                        ForEach(cam.availableLenses, id: \.uniqueID) { dev in
                            Button(dev.localizedName) {
                                cam.switchLens(dev)
                            }
                        }
                    } label: {
                        Label("Lens", systemImage: "camera.aperture")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }

                Button(cam.resolution1080p ? "1080p" : "720p") {
                    cam.toggleResolution()
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .font(.caption.bold())

                Button {
                    cam.toggleTorch()
                } label: {
                    Image(systemName: cam.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                }
                .buttonStyle(.bordered)
                .tint(cam.torchOn ? .yellow : .white)

                Button {
                    showGrid.toggle()
                } label: {
                    Image(systemName: "grid")
                }
                .buttonStyle(.bordered)
                .tint(showGrid ? .orange : .white)

                Button {
                    showOnion.toggle()
                } label: {
                    Image(systemName: "square.on.square")
                }
                .buttonStyle(.bordered)
                .tint(showOnion ? .orange : .white)

                Spacer()
            }

            // 1. Hardware Focus Lock + Lens Position
            HStack(spacing: 8) {
                Button(cam.focusLocked ? "MF LOCKED" : "AF AUTO") {
                    cam.setFocus(locked: !cam.focusLocked, position: cam.lensPosition)
                }
                .buttonStyle(.bordered)
                .tint(cam.focusLocked ? .orange : .gray)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .frame(width: 96)

                Slider(
                    value: Binding(
                        get: { Double(cam.lensPosition) },
                        set: { cam.setFocus(locked: true, position: Float($0)) }
                    ),
                    in: 0.0...1.0
                )
                .tint(.orange)

                Text(String(format: "Focus %.0f%%", cam.lensPosition * 100))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 82, alignment: .trailing)
            }

            // 2. Hardware Manual Exposure (ISO + Shutter)
            HStack(spacing: 8) {
                Button(cam.exposureLocked ? "AE LOCKED" : "AE AUTO") {
                    cam.setExposure(locked: !cam.exposureLocked, iso: cam.isoValue, shutterDenom: cam.shutterDenom)
                }
                .buttonStyle(.bordered)
                .tint(cam.exposureLocked ? .orange : .gray)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .frame(width: 96)

                Slider(
                    value: Binding(
                        get: { Double(cam.isoValue) },
                        set: { cam.setExposure(locked: true, iso: Float($0), shutterDenom: cam.shutterDenom) }
                    ),
                    in: Double(cam.minISO)...Double(max(cam.minISO + 10, cam.maxISO))
                )
                .tint(.orange)

                Text("ISO \(Int(cam.isoValue))")
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 68, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: { cam.shutterDenom },
                        set: { cam.setExposure(locked: true, iso: cam.isoValue, shutterDenom: $0) }
                    ),
                    in: 15...500
                )
                .tint(.orange)
                .frame(maxWidth: 160)

                Text("1/\(Int(cam.shutterDenom))s")
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 58, alignment: .trailing)
            }

            // 3. Hardware White Balance (Kelvin) + Optical/Digital Zoom
            HStack(spacing: 8) {
                Button(cam.wbLocked ? "WB LOCKED" : "WB AUTO") {
                    cam.setWhiteBalance(locked: !cam.wbLocked, kelvin: cam.kelvin)
                }
                .buttonStyle(.bordered)
                .tint(cam.wbLocked ? .orange : .gray)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .frame(width: 96)

                Slider(
                    value: Binding(
                        get: { Double(cam.kelvin) },
                        set: { cam.setWhiteBalance(locked: true, kelvin: Float($0)) }
                    ),
                    in: 2500...8500
                )
                .tint(.orange)

                Text("\(Int(cam.kelvin))K")
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 58, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: { Double(cam.zoomFactor) },
                        set: { cam.setZoom(CGFloat($0)) }
                    ),
                    in: 1.0...Double(max(1.5, cam.maxZoom))
                )
                .tint(.orange)
                .frame(maxWidth: 160)

                Text(String(format: "%.1fx", cam.zoomFactor))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 48, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.black.opacity(0.72))
    }

    // MARK: - Bottom Shutter Bar
    private var bottomShutterBar: some View {
        HStack {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { showControls.toggle() }
            } label: {
                Label(showControls ? "Hide Controls" : "Manual Controls", systemImage: "slider.horizontal.3")
                    .font(.caption.bold())
            }
            .buttonStyle(.bordered)
            .tint(.white)

            Spacer()

            // Big Stop-Motion Remote Shutter Button
            Button {
                shutterFlash = true
                bridge.triggerRemoteShutter()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    shutterFlash = false
                }
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(Color.white).frame(width: 14, height: 14)
                    Text("SHOOT FRAME #\(bridge.activeFrame)")
                        .font(.system(size: 15, weight: .heavy, design: .monospaced))
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(bridge.isConnected ? Color.red : Color.gray.opacity(0.5))
                .foregroundColor(.white)
                .clipShape(Capsule())
            }
            .disabled(!bridge.isConnected)

            Spacer()

            Text("Total: \(bridge.frameCount)f")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(.orange)
                .frame(width: 110, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.black.opacity(0.82))
    }
}

private struct RuleOfThirdsOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Path { p in
                p.move(to: CGPoint(x: w / 3, y: 0)); p.addLine(to: CGPoint(x: w / 3, y: h))
                p.move(to: CGPoint(x: 2 * w / 3, y: 0)); p.addLine(to: CGPoint(x: 2 * w / 3, y: h))
                p.move(to: CGPoint(x: 0, y: h / 3)); p.addLine(to: CGPoint(x: w, y: h / 3))
                p.move(to: CGPoint(x: 0, y: 2 * h / 3)); p.addLine(to: CGPoint(x: w, y: 2 * h / 3))
                // Center crosshair
                p.move(to: CGPoint(x: w / 2 - 14, y: h / 2)); p.addLine(to: CGPoint(x: w / 2 + 14, y: h / 2))
                p.move(to: CGPoint(x: w / 2, y: h / 2 - 14)); p.addLine(to: CGPoint(x: w / 2, y: h / 2 + 14))
            }
            .stroke(Color.white.opacity(0.28), lineWidth: 1)
        }
    }
}
