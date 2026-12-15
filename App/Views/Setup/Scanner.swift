@preconcurrency import AVFoundation
import SwiftUI
import UIKit

/// Reads codes off the main thread and hands back text.
struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    func makeUIViewController(context: Context) -> ScannerController { ScannerController(found: found) }
    func updateUIViewController(_ c: ScannerController, context: Context) {}
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let found: (String) -> Void
    private nonisolated(unsafe) let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "app.hermsight.scanner")
    private var preview: AVCaptureVideoPreviewLayer?
    private var last = ""
    init(found: @escaping (String) -> Void) {
        self.found = found
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidLoad() {
        super.viewDidLoad()
        guard let d = AVCaptureDevice.default(for: .video), let i = try? AVCaptureDeviceInput(device: d),
            session.canAddInput(i)
        else { return }
        session.addInput(i)
        let o = AVCaptureMetadataOutput()
        guard session.canAddOutput(o) else { return }
        session.addOutput(o)
        o.setMetadataObjectsDelegate(self, queue: .main)
        guard o.availableMetadataObjectTypes.contains(.qr) else { return }
        o.metadataObjectTypes = [.qr]
        let p = AVCaptureVideoPreviewLayer(session: session)
        p.videoGravity = .resizeAspectFill
        view.layer.addSublayer(p)
        preview = p
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillAppear(_ a: Bool) {
        super.viewWillAppear(a)
        queue.async { [session] in if !session.isRunning { session.startRunning() } }
    }

    override func viewDidDisappear(_ a: Bool) {
        super.viewDidDisappear(a)
        last = ""
        queue.async { [session] in if session.isRunning { session.stopRunning() } }
    }

    nonisolated func metadataOutput(
        _ o: AVCaptureMetadataOutput, didOutput m: [AVMetadataObject], from c: AVCaptureConnection
    ) {
        guard let s = (m.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        MainActor.assumeIsolated {
            if s != last {
                last = s
                found(s)
            }
        }
    }
}
