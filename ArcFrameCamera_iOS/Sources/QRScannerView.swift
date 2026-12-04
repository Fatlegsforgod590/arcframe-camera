import AVFoundation
import SwiftUI

/// Lightweight native QR Scanner to scan ArcFrame Studio's pairing QR code in 1 tap.
struct QRScannerSheet: View {
    var onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            QRScannerRepresentable { code in
                onScanned(code)
                dismiss()
            }
            .ignoresSafeArea()

            VStack {
                HStack {
                    Text("Scan ArcFrame Studio QR Code")
                        .font(.headline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.75))
                        .cornerRadius(10)
                    Spacer()
                    Button("Close") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                }
                .padding()
                Spacer()
                RoundedRectangle(cornerRadius: 16)
                    .stroke(Color.orange, lineWidth: 3)
                    .frame(width: 240, height: 240)
                Spacer()
            }
        }
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerVC {
        let vc = ScannerVC()
        vc.onCode = onCode
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerVC, context: Context) {}

    final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        private let session = AVCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?
        private var found = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let dev = AVCaptureDevice.default(for: .video),
                  let inp = try? AVCaptureDeviceInput(device: dev),
                  session.canAddInput(inp) else { return }
            session.addInput(inp)

            let out = AVCaptureMetadataOutput()
            if session.canAddOutput(out) {
                session.addOutput(out)
                out.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
                out.metadataObjectTypes = [.qr]
            }

            let pv = AVCaptureVideoPreviewLayer(session: session)
            pv.videoGravity = .resizeAspectFill
            pv.frame = view.bounds
            view.layer.addSublayer(pv)
            self.preview = pv

            DispatchQueue.global(qos: .userInitiated).async {
                self.session.startRunning()
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if session.isRunning { session.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !found,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let str = obj.stringValue, !str.isEmpty else { return }
            found = true
            session.stopRunning()
            onCode?(str)
        }
    }
}
