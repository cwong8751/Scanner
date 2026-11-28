//
//  CameraScannerView.swift
//  Scanner
//

import SwiftUI
import AVFoundation

// Barcode/QR scanner whose camera setup runs on a background queue. Configuring an
// AVCaptureSession on the main thread blocks the UI for as long as the camera takes to start.
struct CameraScannerView: UIViewRepresentable {
    // The camera preview always runs, but codes are only reported while this is true
    var scanning: Bool
    var codeTypes: [AVMetadataObject.ObjectType] = [
        .code128, .qr, .ean13, .ean8, .upce, .code39, .code93, .pdf417
    ]
    let onScan: (AVMetadataObject.ObjectType, String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(codeTypes: codeTypes, onScan: onScan)
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.videoGravity = .resizeAspectFill
        view.previewLayer.session = context.coordinator.session
        context.coordinator.start(statusView: view)
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        context.coordinator.onScan = onScan
        context.coordinator.scanning = scanning
    }

    static func dismantleUIView(_ uiView: PreviewView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        let messageLabel: UILabel = {
            let label = UILabel()
            label.numberOfLines = 0
            label.textAlignment = .center
            label.textColor = .secondaryLabel
            label.font = .preferredFont(forTextStyle: .callout)
            label.adjustsFontForContentSizeCategory = true
            label.isHidden = true
            return label
        }()

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = UIColor.black.withAlphaComponent(0.1)
            addSubview(messageLabel)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            messageLabel.frame = bounds.insetBy(dx: 16, dy: 16)
            if let connection = previewLayer.connection, connection.isVideoOrientationSupported,
               let orientation = window?.windowScene?.interfaceOrientation,
               let video = AVCaptureVideoOrientation(rawValue: orientation.rawValue) {
                connection.videoOrientation = video
            }
        }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let session = AVCaptureSession()
        var onScan: (AVMetadataObject.ObjectType, String) -> Void

        private let codeTypes: [AVMetadataObject.ObjectType]
        private let sessionQueue = DispatchQueue(label: "scanner.camera.session")
        var scanning = false
        private var lastCode: String?
        private var lastCodeTime = Date.distantPast

        init(codeTypes: [AVMetadataObject.ObjectType], onScan: @escaping (AVMetadataObject.ObjectType, String) -> Void) {
            self.codeTypes = codeTypes
            self.onScan = onScan
        }

        func start(statusView: PreviewView) {
            sessionQueue.async { [weak self, weak statusView] in
                guard let self = self else { return }
                switch AVCaptureDevice.authorizationStatus(for: .video) {
                case .authorized:
                    self.configureAndRun(statusView)
                case .notDetermined:
                    AVCaptureDevice.requestAccess(for: .video) { granted in
                        self.sessionQueue.async {
                            granted ? self.configureAndRun(statusView) : self.show(String(localized: "Camera access is needed to scan barcodes and take photos"), in: statusView)
                        }
                    }
                default:
                    self.show(String(localized: "Camera access is needed to scan barcodes and take photos"), in: statusView)
                }
            }
        }

        func stop() {
            sessionQueue.async { [session] in
                if session.isRunning { session.stopRunning() }
            }
        }

        private func configureAndRun(_ statusView: PreviewView?) {
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                show(String(localized: "Camera not available"), in: statusView)
                return
            }
            session.beginConfiguration()
            if session.canAddInput(input) { session.addInput(input) }
            let output = AVCaptureMetadataOutput()
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                output.metadataObjectTypes = codeTypes.filter { output.availableMetadataObjectTypes.contains($0) }
            }
            session.commitConfiguration()
            session.startRunning()
        }

        private func show(_ message: String, in view: PreviewView?) {
            DispatchQueue.main.async {
                view?.messageLabel.text = message
                view?.messageLabel.isHidden = false
            }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard scanning,
                  let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = object.stringValue else { return }
            // Same code in view is reported once, not on every frame
            if value == lastCode && Date().timeIntervalSince(lastCodeTime) < 2 {
                lastCodeTime = Date()
                return
            }
            lastCode = value
            lastCodeTime = Date()
            onScan(object.type, value)
        }
    }
}
