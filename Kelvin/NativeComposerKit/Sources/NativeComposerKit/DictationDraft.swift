import Foundation

/// A recognition result replaces the previous hypothesis; it is never appended twice.
public struct ComposerDictationDraft: Equatable, Sendable {
  public let original: String
  public private(set) var hypothesis = ""
  public private(set) var stable = ""
  public private(set) var changing = ""
  public init(original: String) { self.original = original }
  public mutating func update(_ result: String) {
    let next = result.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !next.isEmpty, next != hypothesis else { return }
    // Highlight the last changed word(s), rather than painting the entire transcript.
    let old = hypothesis.split(whereSeparator: \.isWhitespace)
    let new = next.split(whereSeparator: \.isWhitespace)
    let common = zip(old, new).prefix(while: { $0.0 == $0.1 }).count
    let stableCount = min(common, max(0, new.count - 1))
    // Preserve punctuation, original whitespace and Unicode from the recognizer.
    var end = next.startIndex
    for _ in 0..<stableCount {
      while end < next.endIndex && next[end].isWhitespace { end = next.index(after: end) }
      while end < next.endIndex && !next[end].isWhitespace { end = next.index(after: end) }
    }
    while end < next.endIndex && next[end].isWhitespace { end = next.index(after: end) }
    stable = String(next[..<end])
    changing = String(next[end...])
    hypothesis = next
  }
  public var prefix: String {
    guard !original.isEmpty, !hypothesis.isEmpty else { return original }
    return original.last?.isWhitespace == true ? original : original + " "
  }
  public var text: String { prefix + hypothesis }
  public var stableText: String { prefix + stable }
  public var hasSpeech: Bool { !hypothesis.isEmpty }
}
