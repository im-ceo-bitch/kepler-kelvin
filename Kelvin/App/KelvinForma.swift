import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Approved Forma F01, geometry in a 240 × 240 coordinate space.
struct FormaSilhouette: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 120, y: 25))
        p.addCurve(to: CGPoint(x: 211, y: 122), control1: CGPoint(x: 171, y: 25), control2: CGPoint(x: 211, y: 64))
        p.addCurve(to: CGPoint(x: 120, y: 215), control1: CGPoint(x: 211, y: 181), control2: CGPoint(x: 171, y: 215))
        p.addCurve(to: CGPoint(x: 29, y: 122), control1: CGPoint(x: 69, y: 215), control2: CGPoint(x: 29, y: 181))
        p.addCurve(to: CGPoint(x: 120, y: 25), control1: CGPoint(x: 29, y: 64), control2: CGPoint(x: 69, y: 25))
        p.closeSubpath()
        let size = min(rect.width, rect.height), scale = size / 240
        return p.applying(CGAffineTransform(scaleX: scale, y: scale))
            .applying(CGAffineTransform(translationX: rect.midX - size / 2, y: rect.midY - size / 2))
    }
}

enum FormaExpression: String, CaseIterable {
    case idle, listening, understanding, thinking, speaking, working, searching, excited, curious, confused, concerned, success, error, confirmation, sleep, offline
    // Base dimensions before approved 1.33 scaling; centers always 71 units apart.
    var eyes: (CGFloat, CGFloat, CGFloat, CGFloat) {
        switch self {
        case .idle: return (20,44,20,44)
        case .listening: return (26,51,26,51)
        case .understanding: return (25,23,25,23)
        case .thinking: return (16,30,16,30)
        case .speaking: return (22,43,22,43)
        case .working: return (18,32,18,32)
        case .searching: return (20,36,20,36)
        case .excited: return (30,58,30,58)
        case .curious: return (18,30,27,55)
        case .confused: return (26,13,19,38)
        case .concerned: return (25,17,25,17)
        case .success: return (32,12,32,12)
        case .error: return (25,9,25,9)
        case .confirmation: return (23,39,23,39)
        case .sleep: return (25,3,25,3)
        case .offline: return (11,11,11,11)
        }
    }
}

// Success uses a brief curved eye expression; the approved idle geometry is unchanged.
private struct FormaEye: Shape {
    var smile: CGFloat
    var animatableData: CGFloat { get { smile } set { smile = newValue } }
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        guard w > 0, h > 0 else { return Path() }
        if smile < 0.01 { return Capsule().path(in: rect) }
        let curve = min(1, max(0, smile))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + h * (0.5 + 0.35 * curve)))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + h * (0.5 + 0.35 * curve)), control: CGPoint(x: rect.midX, y: rect.minY - h * 0.55 * curve))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY + h * (0.5 + 0.35 * curve)), control: CGPoint(x: rect.midX, y: rect.minY + h * (0.05 + 0.4 * (1 - curve))))
        path.closeSubpath()
        return path
    }
}

struct KelvinPresence: View {
    private var formaBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
    var expression: FormaExpression = .idle
    var animated = true
    // Audio magnitude is a future UI contract; current app never fabricates audio.
    var audioLevel: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                paused: !animated || reduceMotion || scenePhase != .active || expression == .offline)) { timeline in
            let t = animated && !reduceMotion && scenePhase == .active ? timeline.date.timeIntervalSinceReferenceDate : 0
            GeometryReader { geo in
                let unit = min(geo.size.width, geo.size.height) / 240
                let eye = expression.eyes
                let moving = animated && !reduceMotion && scenePhase == .active
                let phase = t.truncatingRemainder(dividingBy: 6.4)
                let blink: CGFloat = moving && expression != .sleep && expression != .offline && phase > 6.0 && phase < 6.22 ? max(0.08, CGFloat(abs(phase - 6.11) / 0.11)) : 1
                let breath = moving && expression != .offline ? CGFloat(sin(t * (expression == .sleep ? 0.7 : 1.5))) * 0.018 : 0
                let voice = moving ? min(1, max(0, audioLevel)) * 0.045 : 0
                let lookX: CGFloat = expression == .thinking ? 9 : expression == .searching && moving ? CGFloat(sin(t * 1.5)) * 10 : 0
                let lookY: CGFloat = expression == .thinking ? -9 : expression == .sleep ? 9 : 0
                let tilt = moving && expression == .thinking ? sin(t * 1.2) * 3 : expression == .curious ? -5 : expression == .confused ? 5 : 0
                ZStack {
                    FormaSilhouette().fill(Color.primary)
                    Group {
                        FormaEye(smile: expression == .success ? 1 : 0).frame(width: eye.0 * 1.33 * unit, height: max(2, eye.1 * 1.33 * blink) * unit)
                            .rotationEffect(.degrees(expression == .concerned ? -17 : 0))
                            .offset(x: (-35.5 + lookX) * unit, y: (-5 + lookY) * unit)
                        FormaEye(smile: expression == .success ? 1 : 0).frame(width: eye.2 * 1.33 * unit, height: max(2, eye.3 * 1.33 * blink) * unit)
                            .rotationEffect(.degrees(expression == .concerned ? 17 : 0))
                            .offset(x: (35.5 + lookX) * unit, y: (-5 + lookY) * unit)
                    }.foregroundStyle(formaBackground)
                }
                .frame(width: 240 * unit, height: 240 * unit)
                .scaleEffect(x: 1 + breath + voice, y: 1 + breath - voice / 2)
                .rotationEffect(.degrees(tilt))
                .opacity(expression == .offline ? 0.35 : expression == .sleep ? 0.7 : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: expression)
        .accessibilityHidden(true) // State text is announced separately; no duplicate labels.
    }
}

#if DEBUG
struct FormaGallery_Previews: PreviewProvider {
    static var previews: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))]) {
                ForEach(FormaExpression.allCases, id: \.self) { expression in
                    VStack { KelvinPresence(expression: expression, animated: false).frame(width: 100); Text(expression.rawValue).font(.caption) }
                }
            }.padding()
        }.preferredColorScheme(.dark)
    }
}
#endif
