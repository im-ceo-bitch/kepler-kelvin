#if os(iOS)
  import SwiftUI
  import UIKit
  import ImageIO
  public struct ComposerExtraAction {
    public let id: String
    public let icon: String
    public let title: String
    public let run: () -> Void
    public init(id: String, icon: String, title: String, run: @escaping () -> Void) {
      self.id = id; self.icon = icon; self.title = title; self.run = run
    }
  }
  public struct ComposerConfiguration {
    public var extraActions: [ComposerExtraAction] = []
    /// Host-owned local actions. Omit when unavailable in the active context.
    public var onDocuments: (() -> Void)?
    public var onNewTaskDraft: (() -> Void)?
    /// A boolean only. The host need not inspect the pending files to hold a route.
    public var onAttachmentActivityChanged: ((Bool) -> Void)?
    /// Already localized. Shares the reason presented by the host for disabled Send.
    public var submissionHint: String?
    /// Keep the Stop control in place until the current cancellation finishes.
    public var isStopping = false
    public var localize: (String) -> String = { $0 }
    public var placeholder = "Отправить сообщение"
    public var modelPrefix = "6.2"
    public var accent = Color(red: 0, green: 0.64, blue: 0.95)
    /// Separate foreground shade for thin glyphs, dictation and text on light/dark backgrounds.
    public var accentInk: Color?
    var foregroundAccent: Color { accentInk ?? accent }
    public var lightSurface = Color(white: 0.94)
    public var darkSurface = Color(white: 0.12)
    public var useLiquidGlass = true
    /// Stable text-chat dock with an attachment sheet. Requires showModel to be false; supports native dictation.
    public var useStableChatDock = false
    public var showCamera = true
    public var showPhotos = true
    public var showFiles = true
    public var showPlugins = true
    public var showPassword = false
    public var hasProtectedAttachment = false
    public var passwordTitle = "Password"
    public var showMicrophone = true
    public var showModel = true
    public var builtInCamera = false
    public var compactCamera = false
    public var builtInRecording = false
    /// Set false to route the microphone to the host's existing onVoice callback.
    public var builtInDictation = true
    public var dictationLocale = Locale.current
    /// Change on conversation/edited-message switch to cancel a stale voice session.
    public var dictationContextID: String? = nil
    /// Prefer on-device recognition. Explicit opt-in to Apple server recognition if unavailable locally.
    public var allowsNetworkDictation = false
    /// Optional visual-only signal for host ambience; never includes speech or transcript.
    public var onDictationActivity: (Bool, Double) -> Void = { _, _ in }
    public var dictationPreviewMaxHeight: CGFloat = 220
    public var dictationTitle = "Голосовой ввод"
    public var dictationRevealTitle = "Показать текст диктовки"
    public var dictationHideTitle = "Скрыть текст диктовки"
    public var dictationFinishTitle = "Завершить диктовку"
    public var dictationWaitingTitle = "Распознавание речи…"
    public var clearOnSend = true
    public var dismissKeyboardOnSend = true
    public var haptics = true
    /// Let the host coordinate its feedback generators across the whole app.
    public var onSoftImpact: (() -> Void)?
    public var onSelectionChanged: (() -> Void)?
    public var reportsTransitionFrames = false
    public var privateInput = false
    /// Explicit host opt-in for ordinary chat text only. Never enable for secret values.
    public var allowPrivateTextSuggestions = false
    /// Explicit host opt-in for in-memory, on-device Speech in ordinary private chat.
    /// Network recognition is always prohibited when privateInput is true.
    public var allowPrivateOnDeviceDictation = false
    public var secureEntry = false
    public var inlineAttachmentMenu = false
    /// Opt-in anchored glass attachment panel for a hosted stable chat dock.
    public var compactAttachmentMenu = false
    public var inputLocked = false
    public var microphoneSymbol = "mic"
    /// Use a discrete system menu for named providers instead of a continuous reasoning slider.
    public var useSystemModelMenu = false
    public var sendForeground = Color.white
    public var importLimits = ComposerImportLimits()
    public var response: Double = 0.38
    public var damping: Double = 0.90
    public var thumbnailSize: CGFloat = 120
    public var maxTextHeight: CGFloat = 120
    public var cameraTitle = "Камера"
    public var photoTitle = "Фото"
    public var fileTitle = "Файлы"
    public var pluginTitle = "Плагины"
    public var closeTitle = "Закрыть"
    public var voiceTitle = "Голосовой ввод"
    public var sendSymbol = "arrow.up"
    public var sendTitle = "Отправить"
    public var stopTitle = "Остановить"
    public var attachmentTitle = "Вложения"
    public init() {}
  }
  public struct ComposerAttachment: Identifiable {
    public let id: UUID
    public var name: String
    public var data: Data { didSet { preview = Self.thumbnail(data) } }
    public private(set) var preview: UIImage?
    public var image: UIImage? { UIImage(data: data) }
    public init(id: UUID = UUID(), name: String, data: Data) {
      self.id = id
      self.name = name
      self.data = data
      self.preview = Self.thumbnail(data)
    }
    // The import flow uses this initializer after decoding on a worker.
    init(id: UUID = UUID(), name: String, data: Data, preparedPreview: UIImage?) {
      self.id = id; self.name = name; self.data = data; self.preview = preparedPreview
    }
    private static func thumbnail(_ data: Data) -> UIImage? { thumbnailCG(data).map { UIImage(cgImage: $0) } }
    static func thumbnailCG(_ data: Data) -> CGImage? {
      guard
        !data.isEmpty, data.count <= 50 * 1024 * 1024,
        let source = CGImageSourceCreateWithData(
          data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
        width > 0, height > 0, width <= 32768, height <= 32768, width <= 120_000_000 / height,
        let cg = CGImageSourceCreateThumbnailAtIndex(
          source, 0,
          [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480, kCGImageSourceShouldCacheImmediately: true,
          ] as CFDictionary)
      else { return nil }
      return cg
    }
  }
  public struct ComposerSubmission {
    public let text: String
    public let attachments: [ComposerAttachment]
    public let model: Int
    public init(text: String, attachments: [ComposerAttachment], model: Int) {
      self.text = text
      self.attachments = attachments
      self.model = model
    }
  }
#endif
