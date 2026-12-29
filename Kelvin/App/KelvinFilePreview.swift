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
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }
    private static var occupied = false
    private static var queue: [Waiter] = []

    static func acquire() async throws {
        try Task.checkCancellation()
        guard occupied else { occupied = true; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                queue.append(Waiter(id: id, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor in
                guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
                queue.remove(at: index).continuation.resume(throwing: CancellationError())
            }
        }
    }

    static func release() {
        if queue.isEmpty { occupied = false }
        else { queue.removeFirst().continuation.resume() }
    }
}

// Short-lived decoded thumbnails, never files or ciphertext. A key cannot be
// reused across a workspace/authorization epoch. Explicit security events clear
// the cache, so fast scroll/revisit does not repeatedly decrypt the same photo.
@MainActor final class KelvinThumbnailCache {
    static let shared = KelvinThumbnailCache()
    private let images = NSCache<NSString, UIImage>()
    private init() { images.countLimit = 24; images.totalCostLimit = 20 * 1024 * 1024 }
    func image(_ key: String) -> UIImage? { images.object(forKey: key as NSString) }
    func insert(_ image: UIImage, key: String) {
        guard let cg = image.cgImage else { return }
        let cost = cg.bytesPerRow.multipliedReportingOverflow(by: cg.height)
        guard !cost.overflow, cost.partialValue > 0, cost.partialValue <= 6 * 1024 * 1024 else { return }
        images.setObject(image, forKey: key as NSString, cost: cost.partialValue)
    }
    func clear() { images.removeAllObjects() }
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
    var presentationWidth: CGFloat? = nil
    var presentationHeight: CGFloat? = nil
    private var width: CGFloat { presentationWidth ?? size }
    private var height: CGFloat { presentationHeight ?? size }
    private var corner: CGFloat { fitImage ? 13 : size * 0.25 }
    // Preview decoding reads the encrypted container and its JSON envelope,
    // so keep the automatic thumbnail budget well below the file-open limit.
    private static let thumbnailMaximumBytes = 8 * 1024 * 1024
    @Environment(\.scenePhase) private var phase
    @State private var thumbnail: UIImage?
    @State private var thumbnailToken: UUID?
    @State private var loadedKey: String?
    @State private var generation = UUID()
    private var identity: KelvinFileIdentity { .init(name: document.title, mediaType: document.mediaType) }
    private var token: UUID? { state.workspace == workspace && state.vaultAuthorized && !state.sessionExpired ? state.vaultAuthorizationEpoch : nil }
    private var permits: Bool {
        phase == .active && token != nil && thumbnailRequested &&
        document.byteCount > 0 && document.byteCount <= Self.thumbnailMaximumBytes
    }
    private var previewKey: String {
        [workspace.uuidString, token?.uuidString ?? "-", document.id.uuidString,
         String(document.byteCount), document.mediaType, String(previewPixels)].joined(separator: "|")
    }
    var body: some View {
        Group {
            if permits, let thumbnail = (thumbnailToken == token && loadedKey == previewKey ? thumbnail : nil) ?? KelvinThumbnailCache.shared.image(previewKey) {
                Image(uiImage: thumbnail).resizable().aspectRatio(contentMode: fitImage ? .fit : .fill).frame(width: width, height: height).clipped()
                    .overlay(alignment: .bottomTrailing) {
                        if identity.kind == .videos { Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(.white).shadow(radius: 3).padding(4) }
                    }.clipShape(RoundedRectangle(cornerRadius: corner))
            } else {
                KelvinFileIcon(identity: identity, size: min(64, min(width, height)))
                    .frame(width: width, height: height)
            }
        }.frame(width: width, height: height).privacySensitive()
            .task(id: previewKey + "|" + String(describing: phase) + "|" + String(thumbnailRequested)) {
                clear(); guard permits, identity.isVisual, let authorization = state.kelvinDocumentAuthorizationToken(workspace: workspace) else { return }
                let attempt = generation, key = previewKey
                if let cached = KelvinThumbnailCache.shared.image(key) {
                    thumbnail = cached; thumbnailToken = authorization; loadedKey = key; return
                }
                do {
                    try await KelvinThumbnailLane.acquire()
                    defer { KelvinThumbnailLane.release() }
                    try Task.checkCancellation()
                    guard permits, token == authorization, generation == attempt else { return }
                    if let cached = KelvinThumbnailCache.shared.image(key) {
                        thumbnail = cached; thumbnailToken = authorization; loadedKey = key; return
                    }
                    let record = try await state.loadPassDocument(document.id, workspace: workspace, maximumBytes: Self.thumbnailMaximumBytes)
                    try Task.checkCancellation()
                    guard permits, token == authorization, generation == attempt else { return }
                    let decoded: CGImage?
                    if identity.kind == .photos {
                        decoded = try await KelvinBackground.run(priority: .utility) { [bytes = record.bytes, pixels = previewPixels] in KelvinThumbnailDecoder.photo(bytes, pixels: pixels) }
                    } else { decoded = try await KelvinThumbnailDecoder.video(record.bytes, name: record.title, pixels: previewPixels) }
                    try Task.checkCancellation()
                    guard permits, state.kelvinDocumentAuthorizationToken(workspace: workspace) == authorization, generation == attempt, let decoded else { return }
                    let image = UIImage(cgImage: decoded)
                    KelvinThumbnailCache.shared.insert(image, key: key)
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { thumbnail = image; thumbnailToken = authorization; loadedKey = key }
                } catch { /* Icon remains visible on cancellation, lock, unsupported codec or damaged file. */ }
            }
            .onChange(of: phase) { _, value in if value != .active { clear(); KelvinThumbnailCache.shared.clear() } }
            .onChange(of: token) { _, value in if value != thumbnailToken { clear(); KelvinThumbnailCache.shared.clear() } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in clear(); KelvinThumbnailCache.shared.clear() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in clear(); KelvinThumbnailCache.shared.clear() }
            .onDisappear { clear() }
    }
    private func clear() { generation = UUID(); thumbnail = nil; thumbnailToken = nil; loadedKey = nil }
}
