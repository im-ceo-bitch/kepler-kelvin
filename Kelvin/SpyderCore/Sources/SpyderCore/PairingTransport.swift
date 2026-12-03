import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import PhotosUI
#if os(iOS)
import UIKit
import UniformTypeIdentifiers
#endif
#if os(iOS) && !targetEnvironment(macCatalyst) && canImport(VisionKit)
import VisionKit
import AVFoundation
#endif

/// UI transport only. The caller must verify the signed request/response and compare
/// the independently displayed confirmation code before any credential is installed.
public enum PersonalPairingTransport {
    public static func accepts(_ raw: String, prefix: String) -> Bool {
        guard prefix == "SPP1-REQ:" || prefix == "SPP1-RES:", raw.utf8.count <= 8192,
              raw.hasPrefix(prefix), let decoded = Data(base64Encoded: String(raw.dropFirst(prefix.count))),
              !decoded.isEmpty, decoded.count <= 6144 else { return false }
        return true
    }
    public static func decodePhoto(_ data: Data, prefix: String) -> String? {
        guard data.count <= 15_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2400, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return nil }
        let values = Set(detector.features(in: CIImage(cgImage: image)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }.filter { accepts($0, prefix: prefix) })
        return values.count == 1 ? values.first : nil
    }
}

public struct PersonalPairingCodeView: View {
    let code: String
    public init(code: String) { self.code = code }
    private func image() -> CGImage? {
        guard PersonalPairingTransport.accepts(code, prefix: "SPP1-REQ:") || PersonalPairingTransport.accepts(code, prefix: "SPP1-RES:") else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8); filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 5, y: 5))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
    public var body: some View {
        VStack(spacing: 8) {
            if let image = image() {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
                    .padding(16).background(Color.white).frame(maxWidth: 320).accessibilityLabel("Spyder pairing QR code")
            } else { Text("QR unavailable. Use the transfer code below.").font(.caption) }
            DisclosureGroup("Transfer code") { Text(code).font(.caption.monospaced()).textSelection(.enabled) }
            #if os(iOS)
            Button("Copy transfer code on this device") {
                UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: code]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
            }.buttonStyle(.bordered)
            #endif
        }
    }
}

public struct PersonalPairingImportView: View {
    let prefix: String
    let onCode: (String) -> Void
    @State private var item: PhotosPickerItem?
    @State private var failure = false
    @State private var scanning = false
    @State private var task: Task<Void, Never>?
    public init(prefix: String, onCode: @escaping (String) -> Void) { self.prefix = prefix; self.onCode = onCode }
    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            #if os(iOS) && !targetEnvironment(macCatalyst) && canImport(VisionKit)
            if DataScannerViewController.isSupported {
                Button("Scan pairing QR") {
                    Task { @MainActor in
                        let allowed = await AVCaptureDevice.requestAccess(for: .video)
                        if allowed && DataScannerViewController.isAvailable { scanning = true } else { failure = true }
                    }
                }.buttonStyle(.bordered)
                .sheet(isPresented: $scanning) {
                    VStack {
                        PersonalQRScanner(prefix: prefix, onCode: { value in scanning = false; failure = false; onCode(value) }, onFailure: { scanning = false; failure = true })
                        Button("Cancel") { scanning = false }.padding()
                    }
                }
            }
            #endif
            PhotosPicker(selection: $item, matching: .images) { Label("Read QR from photo", systemImage: "photo") }.buttonStyle(.bordered)
                .onChange(of: item) { _, selected in
                    task?.cancel(); guard let selected else { return }
                    task = Task { @MainActor in
                        let data = try? await selected.loadTransferable(type: Data.self)
                        guard !Task.isCancelled else { return }
                        let code = await Task.detached { data.flatMap { PersonalPairingTransport.decodePhoto($0, prefix: prefix) } }.value
                        guard !Task.isCancelled else { return }
                        if let code { failure = false; onCode(code) } else { failure = true }
                        item = nil
                    }
                }
            #if os(iOS)
            PasteButton(payloadType: String.self) { values in
                guard values.count == 1, let value = values.first, PersonalPairingTransport.accepts(value, prefix: prefix) else { failure = true; return }
                failure = false; onCode(value)
            }
            #endif
            if failure { Text("No valid pairing code found. You can enter the transfer code manually.").font(.caption).foregroundStyle(.secondary) }
        }.onDisappear { task?.cancel() }
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst) && canImport(VisionKit)
private struct PersonalQRScanner: UIViewControllerRepresentable {
    let prefix: String
    let onCode: (String) -> Void
    let onFailure: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .accurate, recognizesMultipleItems: true, isHighFrameRateTrackingEnabled: false, isPinchToZoomEnabled: true, isGuidanceEnabled: true, isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        Task { @MainActor in
            guard !context.coordinator.finished else { return }
            do { try controller.startScanning() } catch { context.coordinator.fail() }
        }
        return controller
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) { context.coordinator.parent = self }
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) { coordinator.finished = true; controller.stopScanning() }
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var parent: PersonalQRScanner
        var finished = false
        init(_ parent: PersonalQRScanner) { self.parent = parent }
        func fail() { guard !finished else { return }; finished = true; parent.onFailure() }
        func dataScanner(_ scanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            guard !finished, case .barcode(let barcode) = item, let code = barcode.payloadStringValue,
                  PersonalPairingTransport.accepts(code, prefix: parent.prefix) else { return }
            finished = true; scanner.stopScanning(); parent.onCode(code)
        }
        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) { fail() }
    }
}
#endif
