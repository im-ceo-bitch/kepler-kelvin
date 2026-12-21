import SwiftUI
import UIKit
import ImageIO
import AVFoundation
import UniformTypeIdentifiers

struct KelvinFileIcon: View {
    let identity: KelvinFileIdentity
    var size: CGFloat = 56
    var body: some View {
        let tint = KelvinDesign.adaptive(identity.light, identity.dark)
        VStack(spacing: 3) {
            Image(systemName: identity.symbol).font(.system(size: size * 0.36, weight: .medium))
            Text(verbatim: identity.format).font(.system(size: size * 0.17, weight: .semibold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.45)
        }.foregroundStyle(tint).frame(width: size, height: size)
            .background(KelvinDesign.background, in: RoundedRectangle(cornerRadius: size * 0.25))
            .accessibilityHidden(true)
    }
}

/// One decrypt/thumbnail operation at a time across visible rows, including cancelled rows.
/// No decrypted preview is written to disk or stored in a shared cache.
@MainActor private enum KelvinThumbnailLane {
    static var occupied = false
    static func acquire() async throws {
        while occupied { try await Task.sleep(for: .milliseconds(40)) }
        try Task.checkCancellation(); occupied = true
    }
}

/// Supplies the video decoder with byte ranges from memory, never a plaintext temp file.
private final class KelvinVideoMemoryLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let data: Data
    let type: String
    init(data: Data, type: String) { self.data = data; self.type = type }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let info = request.contentInformationRequest {
            info.contentType = type; info.contentLength = Int64(data.count); info.isByteRangeAccessSupported = true
        }
        if let range = request.dataRequest {
            let offset = max(range.requestedOffset, range.currentOffset)
            guard range.requestedOffset >= 0, offset >= range.requestedOffset, offset <= Int64(data.count), range.requestedLength >= 0 else {
                request.finishLoading(with: URLError(.cannotDecodeContentData)); return true
            }
            let remaining = data.count - Int(offset)
            let requested = range.requestsAllDataToEndOfResource ? remaining : min(remaining, max(0, range.requestedLength - Int(offset - range.requestedOffset)))
            if requested > 0 { range.respond(with: data.subdata(in: Int(offset)..<(Int(offset) + requested))) }
        }
        request.finishLoading(); return true
    }
}

/// Bound decoded image surfaces as well as compressed byte counts.
enum KelvinImageBudget {
    static func thumbnail(_ bytes: Data, pixels: Int) -> CGImage? {
        guard (1...4096).contains(pixels), !bytes.isEmpty, bytes.count <= VaultDocument.maximumBytes,
              let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0, width <= 32768, height <= 32768,
              width <= 120_000_000 / height else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

private enum KelvinThumbnailDecoder {
    static func photo(_ bytes: Data, pixels: Int) -> CGImage? {
        KelvinImageBudget.thumbnail(bytes, pixels: pixels)
    }
    static func video(_ bytes: Data, name: String, pixels: Int) async throws -> CGImage {
        let ext = (name as NSString).pathExtension.lowercased()
        guard let type = UTType(filenameExtension: ext), type.conforms(to: .movie),
              let url = URL(string: "kelvin-preview://local/video." + ext) else { throw URLError(.cannotDecodeContentData) }
        let loader = KelvinVideoMemoryLoader(data: bytes, type: type.identifier)
        let queue = DispatchQueue(label: "kelvin.video.preview")
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(loader, queue: queue)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: pixels, height: pixels)
        defer { generator.cancelAllCGImageGeneration(); withExtendedLifetime(loader) {} }
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            let result = try await generator.image(at: .zero)
            try Task.checkCancellation(); return result.image
        }, onCancel: { generator.cancelAllCGImageGeneration() })
    }
}

@MainActor struct KelvinFilePreview: View {
    @ObservedObject var state: AppState
    let workspace: UUID
    let document: VaultDocumentSummary
    var size: CGFloat = 56
    var previewPixels: Int = 320
    var fitImage = false
    var thumbnailRequested = true
    // Preview decoding reads the encrypted container and its JSON envelope,
    // so keep the automatic thumbnail budget well below the file-open limit.
    private static let thumbnailMaximumBytes = 8 * 1024 * 1024
    @Environment(\.scenePhase) private var phase
    @State private var thumbnail: UIImage?
    @State private var thumbnailToken: UUID?
    @State private var generation = UUID()
    private var identity: KelvinFileIdentity { .init(name: document.title, mediaType: document.mediaType) }
    private var token: UUID? { state.workspace == workspace && state.vaultAuthorized && !state.sessionExpired ? state.vaultAuthorizationEpoch : nil }
    private var permits: Bool {
        phase == .active && token != nil && thumbnailRequested &&
        document.byteCount > 0 && document.byteCount <= Self.thumbnailMaximumBytes
    }
    var body: some View {
        Group {
            if permits, thumbnailToken == token, let thumbnail {
                Image(uiImage: thumbnail).resizable().aspectRatio(contentMode: fitImage ? .fit : .fill).frame(width: size, height: size).clipped()
                    .overlay(alignment: .bottomTrailing) {
                        if identity.kind == .videos { Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(.white).shadow(radius: 3).padding(4) }
                    }.clipShape(RoundedRectangle(cornerRadius: size * 0.25))
            } else { KelvinFileIcon(identity: identity, size: size) }
        }.frame(width: size, height: size).privacySensitive()
            .task(id: "\(document.id)-\(document.title)-\(document.byteCount)-\(state.vaultDocumentGeneration)-\(String(describing: token))-\(phase)-\(previewPixels)-\(thumbnailRequested)") {
                clear(); guard permits, identity.isVisual, let authorization = state.kelvinDocumentAuthorizationToken(workspace: workspace) else { return }
                let attempt = generation
                do {
                    try await KelvinThumbnailLane.acquire()
                    defer { KelvinThumbnailLane.occupied = false }
                    guard permits, token == authorization, generation == attempt else { return }
                    let record = try await state.loadPassDocument(document.id, workspace: workspace, maximumBytes: Self.thumbnailMaximumBytes)
                    try Task.checkCancellation()
                    guard permits, token == authorization, generation == attempt else { return }
                    let decoded: CGImage?
                    if identity.kind == .photos {
                        decoded = try await KelvinBackground.run(priority: .utility) { [bytes = record.bytes, pixels = previewPixels] in KelvinThumbnailDecoder.photo(bytes, pixels: pixels) }
                    } else { decoded = try await KelvinThumbnailDecoder.video(record.bytes, name: record.title, pixels: previewPixels) }
                    try Task.checkCancellation()
                    guard permits, state.kelvinDocumentAuthorizationToken(workspace: workspace) == authorization, generation == attempt, let decoded else { return }
                    thumbnail = UIImage(cgImage: decoded); thumbnailToken = authorization
                } catch { /* Icon remains visible on cancellation, lock, unsupported codec or damaged file. */ }
            }
            .onChange(of: phase) { _, value in if value != .active { clear() } }
            .onChange(of: token) { _, value in if value == nil { clear() } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in clear() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in clear() }
            .onDisappear { clear() }
    }
    private func clear() { generation = UUID(); thumbnail = nil; thumbnailToken = nil }
}
