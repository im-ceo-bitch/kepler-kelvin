import XCTest

@testable import NativeComposerKit

final class MotionTests: XCTestCase {
  func testPassDockHasStableInsetsAndClearsLongDraftImmediately() {
    func layout(_ width: CGFloat, portrait: Bool, empty: Bool, line: CGFloat = 21) -> ComposerDockLayout {
      ComposerDockLayout(width: width, compactHeight: !portrait, expanded: true, secure: false,
        menu: true, microphone: true, limit: 120, measuredHeight: 120,
        lineHeight: line, empty: empty, thumbnail: 120)
    }
    for width: CGFloat in [320, 375, 390, 430, 768] {
      let long = layout(width, portrait: true, empty: false)
      let sent = layout(width, portrait: true, empty: true)
      XCTAssertEqual(long.height, 168)
      XCTAssertEqual(sent.height, 84)
      XCTAssertEqual(sent.leading, long.leading)
      XCTAssertEqual(sent.trailing, long.trailing)
      XCTAssertEqual(layout(width, portrait: true, empty: true, line: 53.2).editorHeight, 62)
    }
    for width: CGFloat in [440, 568, 667, 844] {
      let landscape = layout(width, portrait: false, empty: false)
      XCTAssertEqual(landscape.height, 64)
      XCTAssertEqual(landscape.stripSize, 48)
      XCTAssertEqual(landscape.trailing, 96)
      XCTAssertGreaterThanOrEqual(width - 32 - landscape.leading - landscape.trailing, 260)
      XCTAssertEqual(layout(width, portrait: false, empty: true).trailing, landscape.trailing)
    }
  }

  func testDockedKeyboardIgnoresFloatingUndockedAndSafeAreaFrames() {
    let window = CGRect(x: 0, y: 0, width: 390, height: 844)
    XCTAssertTrue(ComposerKeyboardGeometry.isDocked(CGRect(x: 0, y: 506, width: 390, height: 338), in: window))
    XCTAssertTrue(ComposerKeyboardGeometry.isDocked(CGRect(x: 0, y: 780, width: 390, height: 338), in: window))
    XCTAssertFalse(ComposerKeyboardGeometry.isDocked(CGRect(x: 0, y: 810, width: 390, height: 34), in: window))
    XCTAssertFalse(ComposerKeyboardGeometry.isDocked(CGRect(x: 0, y: 250, width: 390, height: 300), in: window))
    XCTAssertFalse(ComposerKeyboardGeometry.isDocked(CGRect(x: 120, y: 506, width: 240, height: 338), in: window))
    XCTAssertFalse(ComposerKeyboardGeometry.isDocked(CGRect(x: 0, y: 844, width: 390, height: 338), in: window))
  }

  func testEditorNeverClipsAccessibleLine() {
    let measure = ComposerEditorMetrics(fittingHeight: 38, lineHeight: 53.5, limit: 40)
    XCTAssertEqual(measure.height, 62)
    XCTAssertFalse(measure.scrolling)
    let long = ComposerEditorMetrics(fittingHeight: 190, lineHeight: 53.5, limit: 40)
    XCTAssertEqual(long.height, measure.height)
    XCTAssertTrue(long.scrolling)
  }

  func testEditorScrollThresholdAndShrink() {
    let sequence: [CGFloat] = [0, 32, 51.2, 119.9, 120, 120.2, 148, 300, 54, 0]
    let measurements = sequence.map { ComposerEditorMetrics(fittingHeight: $0, lineHeight: 21, limit: 120) }
    XCTAssertEqual(measurements.map(\.height), [32, 32, 52, 120, 120, 120, 120, 120, 54, 32])
    XCTAssertEqual(measurements.map(\.scrolling), [false, false, false, false, false, false, true, true, false, false])
    XCTAssertEqual(ComposerEditorMetrics(fittingHeight: .infinity, lineHeight: .nan, limit: .nan).height, 32)
  }

  func testDismissedPickerAndDuplicateResultsCannotAttach() {
    var session = ComposerPickerSession()
    session.begin(.files)
    let first = session.id
    session.invalidate()
    XCTAssertFalse(session.consume(.files, id: first))
    session.begin(.files)
    let second = session.id
    XCTAssertFalse(session.consume(.files, id: first))
    XCTAssertFalse(session.consume(.photos, id: second))
    XCTAssertTrue(session.consume(.files, id: second))
    XCTAssertFalse(session.consume(.files, id: second))
    session.begin(.camera)
    let camera = session.id
    session.begin(.photos)
    XCTAssertFalse(session.consume(.camera, id: camera))
    let photos = session.id
    XCTAssertTrue(session.consume(.photos, id: photos))
  }

  func testClamp() {
    XCTAssertEqual(ComposerMotion.clamp(-1), 0)
    XCTAssertEqual(ComposerMotion.clamp(2), 1)
  }
  func testPhase() {
    XCTAssertEqual(ComposerMotion.phase(0.5, from: 0, to: 1), 0.5)
    XCTAssertEqual(ComposerMotion.phase(0, from: 0.2, to: 0.8), 0)
    XCTAssertEqual(ComposerMotion.phase(1, from: 0.2, to: 0.8), 1)
  }
  func testSnap() {
    XCTAssertEqual(ComposerMotion.snap(0.8, count: 3), 2)
    XCTAssertEqual(ComposerMotion.snap(0.4, count: 3), 1)
    XCTAssertEqual(ComposerMotion.snap(1, count: 0), 0)
  }
  func testHeight() {
    XCTAssertEqual(ComposerMotion.height(expanded: false, text: 20, attachments: false), 44)
    XCTAssertEqual(ComposerMotion.height(expanded: true, text: 300, attachments: true), 296)
  }
}

extension MotionTests {
  func testCompactGeometry() {
    let g = ComposerGeometry(
      width: 375, expansion: 0, textHeight: 32, attachmentHeight: 0, sendVisibility: 0)
    XCTAssertEqual(g.height, 46)
    XCTAssertEqual(g.inset, 20)
    XCTAssertEqual(g.radius, 23)
    XCTAssertEqual(g.plus.midY, g.mic.midY)
    XCTAssertGreaterThan(g.text.x, g.plus.x + g.plus.width)
  }
  func testExpandedGeometry() {
    let g = ComposerGeometry(
      width: 375, expansion: 1, textHeight: 32, attachmentHeight: 0, sendVisibility: 0)
    XCTAssertEqual(g.height, 92)
    XCTAssertEqual(g.inset, 8)
    XCTAssertEqual(g.text.y, 8)
    XCTAssertEqual(g.plus.y, 46)
    XCTAssertLessThan(g.text.y + g.text.height, g.plus.y)
  }
  func testAttachmentGeometry() {
    let g = ComposerGeometry(
      width: 375, expansion: 1, textHeight: 32, attachmentHeight: 136, sendVisibility: 1)
    XCTAssertEqual(g.height, 228)
    XCTAssertGreaterThanOrEqual(g.text.y, g.attachments.y + g.attachments.height)
    XCTAssertLessThanOrEqual(g.mic.x + g.mic.width, g.send.x)
  }
  func testMidpoint() {
    let a = ComposerGeometry(
      width: 375, expansion: 0, textHeight: 32, attachmentHeight: 0, sendVisibility: 0)
    let b = ComposerGeometry(
      width: 375, expansion: 1, textHeight: 32, attachmentHeight: 0, sendVisibility: 0)
    let m = ComposerGeometry(
      width: 375, expansion: 0.5, textHeight: 32, attachmentHeight: 0, sendVisibility: 0)
    XCTAssertEqual(m.height, (a.height + b.height) / 2)
    XCTAssertEqual(m.inset, (a.inset + b.inset) / 2)
    XCTAssertEqual(m.text.x, (a.text.x + b.text.x) / 2)
  }
  func testExpandedWidths() {
    for w in [280.0, 320, 375, 390, 430, 768] {
      let g = ComposerGeometry(
        width: w, expansion: 1, textHeight: 48, attachmentHeight: 0, sendVisibility: 1)
      XCTAssertGreaterThan(g.text.width, 0)
      XCTAssertLessThanOrEqual(g.send.x + g.send.width, w)
      XCTAssertLessThanOrEqual(g.model.x + g.model.width, g.mic.x + 1)
      XCTAssertGreaterThanOrEqual(g.mic.x, g.plus.x + g.plus.width)
    }
  }
  func testGeometryBounds() {
    let g = ComposerGeometry(
      width: 375, expansion: 2, textHeight: 500, attachmentHeight: 0, sendVisibility: 2)
    XCTAssertEqual(g.height, 300)
    XCTAssertEqual(g.text.height, 240)
    XCTAssertEqual(g.inset, 8)
  }
  func testNoMicrophone() {
    let a = ComposerGeometry(
      width: 375, expansion: 0, textHeight: 32, attachmentHeight: 0, sendVisibility: 0)
    let b = ComposerGeometry(
      width: 375, expansion: 0, textHeight: 32, attachmentHeight: 0, sendVisibility: 0,
      showMicrophone: false)
    XCTAssertGreaterThan(b.text.width, a.text.width)
  }
  func testImportLimits() {
    let l = ComposerImportLimits(maxCount: 3, maxItemBytes: 10, maxTotalBytes: 20)
    XCTAssertTrue(l.permits(itemBytes: 10, existingCount: 2, existingBytes: 10))
    XCTAssertFalse(l.permits(itemBytes: 11, existingCount: 0, existingBytes: 0))
    XCTAssertFalse(l.permits(itemBytes: 1, existingCount: 3, existingBytes: 0))
    XCTAssertFalse(l.permits(itemBytes: 2, existingCount: 2, existingBytes: 19))
    XCTAssertFalse(l.permits(itemBytes: -1, existingCount: 0, existingBytes: 0))
  }
  func testImportOverflow() {
    let l = ComposerImportLimits(maxCount: 10, maxItemBytes: Int.max, maxTotalBytes: Int.max)
    XCTAssertFalse(l.permits(itemBytes: Int.max, existingCount: 1, existingBytes: 1))
    XCTAssertTrue(l.permits(itemBytes: Int.max, existingCount: 0, existingBytes: 0))
  }
  func testImportInvalidConfiguration() {
    let l = ComposerImportLimits(maxCount: -1, maxItemBytes: -1, maxTotalBytes: -1)
    XCTAssertEqual(l.maxCount, 0)
    XCTAssertFalse(l.permits(itemBytes: 0, existingCount: 0, existingBytes: 0))
  }
  func testNonfiniteSnap() {
    XCTAssertEqual(ComposerMotion.snap(.nan, count: 3), 0)
    XCTAssertEqual(ComposerMotion.snap(.infinity, count: 3), 0)
  }
  func testExtremeMotionInputsAreFinite() {
    XCTAssertEqual(ComposerMotion.snap(1, count: Int.max), Int.max - 1)
    XCTAssertEqual(ComposerMotion.snap(1, count: Int.min), 0)
    let g = ComposerGeometry(width: .infinity, expansion: .nan, textHeight: .infinity, attachmentHeight: .nan, sendVisibility: .nan)
    XCTAssertTrue(g.height.isFinite)
    XCTAssertTrue(g.text.width.isFinite)
    XCTAssertTrue(g.attachments.height.isFinite)
  }
  func testSnapBoundaries() {
    XCTAssertEqual(ComposerMotion.snap(0.249, count: 3), 0)
    XCTAssertEqual(ComposerMotion.snap(0.25, count: 3), 1)
    XCTAssertEqual(ComposerMotion.snap(0.749, count: 3), 1)
    XCTAssertEqual(ComposerMotion.snap(0.75, count: 3), 2)
  }
}
extension MotionTests {
  func testRecordingPreservesAttachmentStrip() {
    let normal = ComposerGeometry(
      width: 375, expansion: 1, textHeight: 32, attachmentHeight: 136, sendVisibility: 1)
    let voice = ComposerGeometry(
      width: 375, expansion: 1, textHeight: 32, attachmentHeight: 136, sendVisibility: 1,
      recordingVisibility: 1)
    XCTAssertEqual(normal.attachments, voice.attachments)
    XCTAssertEqual(normal.height - voice.height, 32)
    XCTAssertGreaterThan(voice.plus.y, voice.attachments.y + voice.attachments.height)
  }
}
