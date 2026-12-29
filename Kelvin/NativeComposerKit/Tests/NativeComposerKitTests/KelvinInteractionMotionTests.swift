import XCTest
@testable import NativeComposerKit

final class KelvinInteractionMotionTests: XCTestCase {
  func testReduceMotionDisablesEveryCustomTiming() {
    for role in KelvinInteractionMotion.allCases {
      XCTAssertNil(role.timing(reduced: true))
      XCTAssertNotNil(role.timing(reduced: false))
    }
  }

  func testCurvesAreFiniteAndBounded() throws {
    for role in KelvinInteractionMotion.allCases {
      switch try XCTUnwrap(role.timing(reduced: false)) {
      case let .spring(response, damping, blend):
        XCTAssertTrue(response > 0 && response <= 0.4)
        XCTAssertTrue(damping > 0 && damping <= 1)
        XCTAssertTrue(blend >= 0 && blend < response)
      case .easeInOut(let duration), .easeOut(let duration):
        XCTAssertTrue(duration > 0 && duration <= 0.3)
      }
    }
  }

  func testShortPressAndPanelPresentationHaveSeparateCurves() {
    XCTAssertEqual(KelvinInteractionMotion.press.timing(reduced: false),
                   .spring(response: 0.22, damping: 0.90, blend: 0.06))
    XCTAssertEqual(KelvinInteractionMotion.presentation.timing(reduced: false),
                   .spring(response: 0.38, damping: 0.90, blend: 0.10))
    XCTAssertNotEqual(KelvinInteractionMotion.insertion.timing(reduced: false),
                      KelvinInteractionMotion.removal.timing(reduced: false))
  }

  func testRepeatedActivationIsLocalToAnIntent() {
    var gate = ComposerActivationGate()
    XCTAssertTrue(gate.accept(.send, now: 10))
    XCTAssertFalse(gate.accept(.send, now: 10))
    XCTAssertFalse(gate.accept(.send, now: 10.09))
    XCTAssertTrue(gate.accept(.stop, now: 10.10))
    XCTAssertFalse(gate.accept(.stop, now: 10.11))
    XCTAssertTrue(gate.accept(.send, now: 10.12))
    XCTAssertFalse(gate.accept(.send, now: .nan))
    XCTAssertFalse(gate.accept(.send, now: .infinity))
    XCTAssertTrue(gate.accept(.send, now: 10.31))
    gate = ComposerActivationGate()
    XCTAssertTrue(gate.accept(.send, now: 10.32))
  }

  func testMirroredTrackEndpointsAndContinuousDrag() {
    for width: CGFloat in [280, 320, 375, 390, 430, 768] {
      let left = ComposerTrackGeometry(width: width, rightToLeft: false)
      let right = ComposerTrackGeometry(width: width, rightToLeft: true)
      XCTAssertEqual(left.position(at: -10), 0)
      XCTAssertEqual(right.position(at: -10), 1)
      XCTAssertEqual(left.position(at: width + 10), 1)
      XCTAssertEqual(right.position(at: width + 10), 0)
      XCTAssertEqual(left.position(at: width / 2), 0.5)
      XCTAssertEqual(right.position(at: width / 2), 0.5)
      for x in stride(from: CGFloat(33), through: width - 33, by: 4) {
        let position = left.position(at: x)
        XCTAssertEqual(position, right.position(at: width - x), accuracy: 0.0001)
        XCTAssertEqual(left.offset(fraction: position), x - 30, accuracy: 0.0001)
        XCTAssertEqual(right.offset(fraction: position), 30 - x, accuracy: 0.0001)
      }
    }
  }

  func testMalformedGeometryCannotPropagateANonFiniteOffset() {
    let track = ComposerTrackGeometry(width: .infinity, rightToLeft: false)
    XCTAssertEqual(track.travel, 1)
    XCTAssertEqual(track.position(at: .nan), 0)
    XCTAssertTrue(track.offset(fraction: .infinity).isFinite)
  }
}

extension KelvinInteractionMotionTests {
  func testCameraDenialWaitsForActiveSceneAndAlertDismissal() {
    let id = UUID()
    var request = ComposerCameraRequest(id: id, context: "first", restoreFocus: true)
    request.resolve(id: id, failure: "unavailable")
    XCTAssertEqual(request.advance(context: "first", allowed: true, active: false, obstructed: false), .wait)
    XCTAssertEqual(request.advance(context: "first", allowed: true, active: true, obstructed: false), .alert("unavailable"))
    XCTAssertEqual(request.advance(context: "first", allowed: true, active: true, obstructed: true), .wait)
    XCTAssertEqual(request.advance(context: "first", allowed: true, active: false, obstructed: false), .wait)
    XCTAssertEqual(request.advance(context: "first", allowed: true, active: true, obstructed: false), .refocus)
    XCTAssertEqual(request.advance(context: "first", allowed: true, active: true, obstructed: false), .wait)
  }

  func testCameraNeverStealsFocusOrOpensAcrossContextChanges() {
    let id = UUID()
    var request = ComposerCameraRequest(id: id, context: 1, restoreFocus: false)
    request.resolve(id: id, failure: "denied")
    XCTAssertEqual(request.advance(context: 1, allowed: true, active: true, obstructed: false), .alert("denied"))
    XCTAssertEqual(request.advance(context: 1, allowed: true, active: true, obstructed: false), .discard)
    for next in [1, 2] {
      var changed = ComposerCameraRequest(id: id, context: 1, restoreFocus: true)
      changed.resolve(id: id, failure: nil)
      XCTAssertEqual(changed.advance(context: next, allowed: next != 1, active: true, obstructed: false), .discard)
      XCTAssertEqual(changed.advance(context: 1, allowed: true, active: true, obstructed: false), .wait)
    }
  }

  func testCameraSwipeDismissalRejectsLatePhotoAndStaleDismissal() {
    var picker = ComposerPickerSession()
    picker.begin(.camera)
    let old = picker.id
    var request = ComposerCameraRequest(id: old, context: 1, restoreFocus: true)
    request.resolve(id: old, failure: nil)
    XCTAssertEqual(request.advance(context: 1, allowed: true, active: false, obstructed: false), .wait)
    XCTAssertEqual(request.advance(context: 1, allowed: true, active: true, obstructed: false), .present)
    XCTAssertTrue(picker.consume(.camera, id: old))
    request.end(id: old)
    XCTAssertFalse(picker.consume(.camera, id: old))
    XCTAssertEqual(request.advance(context: 1, allowed: true, active: true, obstructed: false), .wait)
    request.didDismiss(id: old)
    XCTAssertEqual(request.advance(context: 1, allowed: true, active: true, obstructed: false), .refocus)
    picker.begin(.camera)
    var next = ComposerCameraRequest(id: picker.id, context: 1, restoreFocus: true)
    next.resolve(id: old, failure: nil)
    XCTAssertEqual(next.step, .requesting)
    next.resolve(id: picker.id, failure: nil)
    XCTAssertEqual(next.advance(context: 1, allowed: true, active: true, obstructed: false), .present)
    next.end(id: old)
    next.didDismiss(id: old)
    XCTAssertEqual(next.step, .presenting)
    XCTAssertFalse(picker.consume(.camera, id: old))
    XCTAssertTrue(picker.consume(.camera, id: next.id))
  }
}

extension KelvinInteractionMotionTests {
  func testNewKeyboardShowSupersedesOldHideCompletions() {
    var transition = ComposerKeyboardTransition()
    XCTAssertTrue(transition.mayReconcileHiddenFrame)
    transition.willShow(docked: true)
    XCTAssertFalse(transition.mayReconcileHiddenFrame)
    transition.willHide()
    XCTAssertTrue(transition.mayReconcileHiddenFrame)
    transition.willShow(docked: true)
    XCTAssertFalse(transition.mayReconcileHiddenFrame)
    transition.didShow()
    XCTAssertTrue(transition.mayReconcileHiddenFrame)
    transition.willShow(docked: false)
    XCTAssertTrue(transition.mayReconcileHiddenFrame)
  }
}
