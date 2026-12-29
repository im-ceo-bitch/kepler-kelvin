import Foundation

/// Local files and protected cards may be saved without a caption. The
/// validator and the send handler must see the exact same, untrimmed draft.
struct ComposerDraftContent {
  enum Buffer: Hashable {
    case chat, caption, protectedCard

    // Keep typing out of the old buffer during a delayed first transfer.
    // Further files belong to the same caption and need not block typing.
    func holdsEditor(attachmentActive: Bool) -> Bool {
      self == .chat && attachmentActive
    }
  }

  let text: String
  let hasFiles: Bool
  let hasProtectedCard: Bool

  var buffer: Buffer {
    hasProtectedCard ? .protectedCard : hasFiles ? .caption : .chat
  }

  func removingDiscardsCaption(fileCount: Int) -> Bool {
    buffer == .caption && fileCount == 1 && !text.isEmpty
  }

  var hasSubmission: Bool {
    hasFiles || hasProtectedCard ||
      text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
  }

  func validated<Value>(when available: Bool, make: (String) -> Value,
                        canSubmit: (Value) -> Bool) -> Value? {
    guard available, hasSubmission else { return nil }
    let submission = make(text)
    return canSubmit(submission) ? submission : nil
  }
}

extension ComposerActivationGate {
  /// Stop occupies the same position during cancellation. Do not run the
  /// send validator on a new draft while the previous reply is stopping.
  static func primaryEnabled(generating: Bool, stopping: Bool, ready: @autoclosure () -> Bool) -> Bool {
    generating ? !stopping : ready()
  }
}

/// UIKit selections use UTF-16 offsets. Keep an in-progress selection when
/// speech appends to the draft. A new draft and a caret at the end follow
/// the incoming end. Never hand UIKit half of a grapheme cluster.
enum ComposerDraftSelection {
  static func afterReplacement(old: String, new: String, selection: NSRange) -> NSRange {
    let end = new.utf16.count
    guard selection.location >= 0, selection.location != NSNotFound,
          selection.location < old.utf16.count, selection.length >= 0 else {
      return NSRange(location: end, length: 0)
    }
    let text = new as NSString
    let start = min(end, selection.location)
    let length = min(end - start, selection.length)
    if length > 0 {
      return text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: length))
    }
    guard start < end else { return NSRange(location: end, length: 0) }
    return NSRange(location: text.rangeOfComposedCharacterSequence(at: start).location, length: 0)
  }
}

/// A sheet can close before the system prompt disappears. Keep only a
/// request for focus, scoped to the editor that actually had it.
struct ComposerPickerReturn<Context: Equatable> {
  private var context: Context?

  mutating func record(_ current: Context, wasFocused: Bool) {
    context = wasFocused ? current : nil
  }

  mutating func cancel() { context = nil }

  mutating func consume(in current: Context, allowed: Bool, active: Bool, covered: Bool) -> Bool {
    guard let expected = context else { return false }
    guard allowed, current == expected else { cancel(); return false }
    guard active && !covered else { return false }
    cancel()
    return true
  }
}

extension ComposerImportLimits {
  /// Read only what's left of the batch budget, even before creating a preview.
  func bytesAvailable<S: Sequence>(after itemSizes: S, absoluteLimit: Int) -> Int where S.Element == Int {
    guard absoluteLimit > 0, maxCount > 0, maxItemBytes > 0, maxTotalBytes > 0 else { return 0 }
    var count = 0, bytes = maxTotalBytes
    for size in itemSizes {
      guard size >= 0, size <= bytes, count < maxCount else { return 0 }
      count += 1
      bytes -= size
    }
    return count < maxCount ? min(absoluteLimit, maxItemBytes, bytes) : 0
  }
}
