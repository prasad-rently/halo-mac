import AppKit
import Vision

/// Reading text and QR codes from a picture, shared by the screen and Wi-Fi actions.
enum ScreenReading {
    /// Lets the user drag over part of the screen. Returns nil if they cancel.
    static func captureSelection() async -> CGImage? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("halo-selection-\(UUID().uuidString).png")
        // Halo's own scratch file: removed outright, like the drive-speed scratch file.
        defer { unlink(url.path) }
        _ = await Task.detached {
            ShellReader.run("/usr/sbin/screencapture", ["-i", "-x", url.path], timeout: 120)
        }.value
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0,
                                               [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func qrStrings(in image: CGImage) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    static func text(in image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }
}
