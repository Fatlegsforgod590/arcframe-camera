import Foundation
import UIKit

struct RemoteCameraSettings {
    let expLock: Bool
    let iso: Float
    let shutterDenom: Double
    let wbLock: Bool
    let wbKelvin: Float
    let torchOn: Bool
    let res1080p: Bool
    let lensPref: String
}

/// Streams live JPEG frames and syncs 2-way state with ArcFrame Studio's embedded server.py bridge.
/// Works seamlessly with https://<PC_IP>:8766 (accepting ArcFrame's local self-signed cert) and cloud tunnel URLs.
final class BridgeClient: NSObject, ObservableObject, URLSessionDelegate, @unchecked Sendable {
    @Published var isConnected: Bool = false
    @Published var statusText: String = "Disconnected"
    @Published var frameCount: Int = 0
    @Published var activeFrame: Int = 1
    @Published var pushFps: Double = 0.0
    @Published var onionImage: UIImage? = nil
    @Published var onionOpacity: Double = 0.0
    @Published var onionEnabled: Bool = false

    /// Called on main queue when PC updates Focus Lock / Focus Distance / Zoom
    var onRemoteCameraCommand: ((Bool, Float, CGFloat) -> Void)?
    /// Called on main queue when PC updates Exposure / ISO / Shutter / WB / Torch / Lens / Resolution
    var onRemoteSettingsCommand: ((RemoteCameraSettings) -> Void)?

    private var baseURLString: String = ""
    private var session: URLSession!
    private var disconnectSeq: Int = -1
    private var lastStateRev: Int = -1
    private var lastFocusSeq: Int = -1
    private var lastZoomSeq: Int = -1
    private var lastCamCtrlSeq: Int = -1
    private var inFlightPush: Bool = false
    private let pushLock = NSLock()
    private var fpsWindowStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var fpsCount: Int = 0
    private var pollTimer: Timer?

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4.0
        cfg.timeoutIntervalForResource = 6.0
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    /// Accept ArcFrame Studio's self-signed local LAN HTTPS certificate cleanly inside Swift Playgrounds.
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func normalizeBaseURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        if let r = s.range(of: "/cam") {
            s = String(s[..<r.lowerBound])
        }
        while s.hasSuffix("/") { s.removeLast() }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            if s.contains(":") {
                s = "https://" + s
            } else {
                s = "https://" + s + ":8766"
            }
        }
        return s
    }

    func connect(to rawAddress: String) {
        let norm = normalizeBaseURL(rawAddress)
        guard !norm.isEmpty else {
            DispatchQueue.main.async { self.statusText = "Enter PC IP or scan QR" }
            return
        }
        baseURLString = norm
        disconnectSeq = -1
        lastStateRev = -1
        DispatchQueue.main.async {
            self.isConnected = true
            self.statusText = "Connecting to \(norm)..."
            self.pollTimer?.invalidate()
            self.pollTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
                self?.pollPCState()
            }
        }
        pollPCState()
    }

    func disconnect(notifyPC: Bool = true) {
        let urlStr = baseURLString
        DispatchQueue.main.async {
            self.pollTimer?.invalidate()
            self.pollTimer = nil
            self.isConnected = false
            self.pushFps = 0.0
            self.statusText = "Disconnected"
            self.onionImage = nil
        }
        if notifyPC, !urlStr.isEmpty, let url = URL(string: "\(urlStr)/api/disconnect_camera") {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            session.dataTask(with: req).resume()
        }
    }

    func triggerRemoteShutter() {
        guard isConnected, let url = URL(string: "\(baseURLString)/api/remote_shutter") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        session.dataTask(with: req) { [weak self] _, _, err in
            if let err = err {
                DispatchQueue.main.async { self?.statusText = "Shutter err: \(err.localizedDescription)" }
            }
        }.resume()
    }

    func pushFrame(jpegData: Data, width: Int, height: Int) {
        guard isConnected, !baseURLString.isEmpty else { return }
        pushLock.lock()
        if inFlightPush {
            pushLock.unlock()
            return
        }
        inFlightPush = true
        let dseq = disconnectSeq
        pushLock.unlock()

        guard let url = URL(string: "\(baseURLString)/api/push_frame?w=\(width)&h=\(height)&dseq=\(dseq)") else {
            pushLock.lock(); inFlightPush = false; pushLock.unlock()
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.httpBody = jpegData

        session.dataTask(with: req) { [weak self] data, _, err in
            guard let self = self else { return }
            defer {
                self.pushLock.lock()
                self.inFlightPush = false
                self.pushLock.unlock()
            }
            if let err = err {
                DispatchQueue.main.async {
                    if self.isConnected {
                        self.statusText = "Link retrying: \(err.localizedDescription)"
                    }
                }
                return
            }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return
            }
            if let disc = obj["disconnected"] as? Bool, disc {
                self.disconnect(notifyPC: false)
                return
            }
            if let ds = obj["disconnect_seq"] as? Int {
                self.pushLock.lock()
                self.disconnectSeq = ds
                self.pushLock.unlock()
            }
            let fc = obj["frame_count"] as? Int ?? self.frameCount
            let af = obj["active_f"] as? Int ?? self.activeFrame
            let rev = obj["state_rev"] as? Int ?? self.lastStateRev

            self.fpsCount += 1
            let now = CFAbsoluteTimeGetCurrent()
            let dt = now - self.fpsWindowStart
            var newFps: Double? = nil
            if dt >= 1.0 {
                newFps = Double(self.fpsCount) / dt
                self.fpsCount = 0
                self.fpsWindowStart = now
            }

            DispatchQueue.main.async {
                self.frameCount = fc
                self.activeFrame = af
                if let f = newFps { self.pushFps = f }
                self.statusText = "LIVE • \(width)×\(height) • Cel #\(af) (\(fc)f)"
            }
            if rev != self.lastStateRev {
                self.pollPCState()
            }
        }.resume()
    }

    private func pollPCState() {
        guard isConnected, let url = URL(string: "\(baseURLString)/api/pc_state") else { return }
        session.dataTask(with: url) { [weak self] data, _, _ in
            guard let self = self,
                  let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

            let rev = obj["rev"] as? Int ?? 0
            if rev == self.lastStateRev { return }
            self.lastStateRev = rev

            let fc = obj["frameCount"] as? Int ?? self.frameCount
            let af = obj["activeF"] as? Int ?? self.activeFrame
            let oEn = obj["onionEnabled"] as? Bool ?? false
            let oOp = obj["onionOpacity"] as? Double ?? 0.42

            var decodedOnion: UIImage? = nil
            if oEn, let b64Url = obj["onionPrev"] as? String, !b64Url.isEmpty {
                let rawB64: String
                if let comma = b64Url.firstIndex(of: ",") {
                    rawB64 = String(b64Url[b64Url.index(after: comma)...])
                } else {
                    rawB64 = b64Url
                }
                if let imgData = Data(base64Encoded: rawB64) {
                    decodedOnion = UIImage(data: imgData)
                }
            }

            let fLock = obj["focusLock"] as? Bool ?? false
            let fDist = Float(obj["focusDist"] as? Double ?? 0.5)
            let fSeq = obj["focusSeq"] as? Int ?? 0
            let zVal = CGFloat(obj["camZoom"] as? Double ?? 1.0)
            let zSeq = obj["camZoomSeq"] as? Int ?? 0
            let ctrlSeq = obj["camCtrlSeq"] as? Int ?? -1

            let shouldSyncCam = (fSeq != self.lastFocusSeq || zSeq != self.lastZoomSeq)
            let shouldSyncCtrl = (ctrlSeq > 0 && ctrlSeq != self.lastCamCtrlSeq)
            self.lastFocusSeq = fSeq
            self.lastZoomSeq = zSeq
            if ctrlSeq >= 0 {
                self.lastCamCtrlSeq = ctrlSeq
            }

            var remoteSettings: RemoteCameraSettings? = nil
            if shouldSyncCtrl {
                remoteSettings = RemoteCameraSettings(
                    expLock: obj["expLock"] as? Bool ?? false,
                    iso: Float(obj["iso"] as? Double ?? 400.0),
                    shutterDenom: obj["shutterDenom"] as? Double ?? 30.0,
                    wbLock: obj["wbLock"] as? Bool ?? false,
                    wbKelvin: Float(obj["wbKelvin"] as? Double ?? 4800.0),
                    torchOn: obj["torchOn"] as? Bool ?? false,
                    res1080p: obj["res1080p"] as? Bool ?? true,
                    lensPref: obj["lensPref"] as? String ?? "wide"
                )
            }

            DispatchQueue.main.async {
                self.frameCount = fc
                self.activeFrame = af
                self.onionEnabled = oEn
                self.onionOpacity = oOp
                self.onionImage = decodedOnion
                if shouldSyncCam {
                    self.onRemoteCameraCommand?(fLock, fDist, zVal)
                }
                if let rs = remoteSettings {
                    self.onRemoteSettingsCommand?(rs)
                }
            }
        }.resume()
    }
}
