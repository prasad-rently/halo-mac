import AppKit
import AVFoundation
import SwiftUI
import Vision

/// F-061. Join a network from its QR code: screen selection, clipboard image, file or camera.
enum WiFiJoinAction: ActionFeature {
    static var actions: [ActionItem] {
        [.native("wifi.join", "Join Wi-Fi from QR Code",
                 "Read a Wi-Fi code with the camera, from the screen or an image, then connect",
                 icon: "qrcode.viewfinder", color: "#00d4e8",
                 keywords: ["join wifi", "scan wifi", "wifi login", "connect qr"])]
    }

    static func run(_ id: String, _ context: ActionContext) async {
        ActionPanel.show("Join Wi-Fi") { WiFiJoinView() }
        context.finish(true, "✓ Opened the Wi-Fi scanner.")
    }

    /// The first Wi-Fi code among the decoded strings.
    static func credentials(in strings: [String]) -> WiFiCredentials? {
        strings.lazy.compactMap { WiFiCredentials(payload: $0) }.first
    }
}

private struct WiFiJoinView: View {
    @State private var found: WiFiCredentials?
    @State private var status = "Choose where the code is."
    @State private var joining = false
    @StateObject private var camera = QRCamera()

    var body: some View {
        VStack(spacing: 12) {
            if let found {
                Text("Join \"\(found.ssid)\"?").font(.headline)
                HStack {
                    Button("Join") { join(found) }.disabled(joining).keyboardShortcut(.defaultAction)
                    Button("Cancel") { self.found = nil; status = "Choose where the code is." }
                }
            } else {
                if camera.running {
                    CameraPreview(session: camera.session).frame(width: 320, height: 220)
                    Button("Stop camera") { camera.stop() }
                }
                HStack {
                    Button("Camera") { camera.start { handle($0) } }
                    Button("Screen area") {
                        Task { if let image = await ScreenReading.captureSelection() { handle(ScreenReading.qrStrings(in: image), final: true) } }
                    }
                    Button("Clipboard image") { read(NSImage(pasteboard: .general)) }
                    Button("Image file…") {
                        let open = NSOpenPanel()
                        open.allowedContentTypes = [.image]
                        if open.runModal() == .OK, let url = open.url { read(NSImage(contentsOf: url)) }
                    }
                }
            }
            Text(camera.problem ?? status).font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 420)
        .onDisappear { camera.stop() }
    }

    private func read(_ image: NSImage?) {
        guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            status = "No image there."; return
        }
        handle(ScreenReading.qrStrings(in: cg), final: true)
    }

    private func handle(_ strings: [String], final: Bool = false) {
        if let credentials = WiFiJoinAction.credentials(in: strings) {
            camera.stop()
            found = credentials
            status = ""
        } else if final {
            status = "No Wi-Fi code found."
        }
    }

    private func join(_ credentials: WiFiCredentials) {
        joining = true
        status = "Connecting…"
        Task {
            if let problem = await WiFiSupport.join(credentials) {
                ClipboardPrivacy.writeConcealed(credentials.password)
                status = "\(problem) The password is on the clipboard so you can join from the Wi-Fi menu."
            } else {
                status = "✓ Connected to \(credentials.ssid)."
            }
            joining = false
        }
    }
}

private final class QRCamera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    @Published var running = false
    @Published var problem: String?
    private let queue = DispatchQueue(label: "com.halo.mac.qr-camera")
    private var onCodes: (([String]) -> Void)?
    private var lastRead = Date.distantPast

    @MainActor func start(onCodes: @escaping ([String]) -> Void) {
        self.onCodes = onCodes
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                problem = "Camera access is off. Allow it in System Settings → Privacy & Security → Camera."
                return
            }
            if session.inputs.isEmpty {
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                    problem = "No camera found."
                    return
                }
                session.addInput(input)
                let output = AVCaptureVideoDataOutput()
                output.setSampleBufferDelegate(self, queue: queue)
                if session.canAddOutput(output) { session.addOutput(output) }
            }
            problem = nil
            running = true
            queue.async { self.session.startRunning() }
        }
    }

    @MainActor func stop() {
        running = false
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard Date().timeIntervalSince(lastRead) > 0.3,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastRead = Date()
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cvPixelBuffer: buffer).perform([request])
        let codes = (request.results ?? []).compactMap(\.payloadStringValue)
        if !codes.isEmpty { DispatchQueue.main.async { self.onCodes?(codes) } }
    }
}

private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
