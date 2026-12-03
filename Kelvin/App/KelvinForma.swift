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
    var bodyColor: Color? = nil
    var characterShape: String? = nil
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
                    if let characterShape { KelvinCharacterSilhouette(name: characterShape).fill(bodyColor ?? Color.primary) }
                    else { FormaSilhouette().fill(bodyColor ?? Color.primary) }
                    Group {
                        FormaEye(smile: expression == .success ? 1 : 0).frame(width: eye.0 * 1.33 * unit, height: max(2, eye.1 * 1.33 * blink) * unit)
                            .rotationEffect(.degrees(expression == .concerned ? -17 : 0))
                            .offset(x: (-35.5 + lookX) * unit, y: (-5 + lookY) * unit)
                        FormaEye(smile: expression == .success ? 1 : 0).frame(width: eye.2 * 1.33 * unit, height: max(2, eye.3 * 1.33 * blink) * unit)
                            .rotationEffect(.degrees(expression == .concerned ? 17 : 0))
                            .offset(x: (35.5 + lookX) * unit, y: (-5 + lookY) * unit)
                    }.foregroundStyle(bodyColor == nil ? formaBackground : Color.white)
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

// Native SDF contour port of characters/src/grokbot.js (MIT, Danny Wang, 2026).
// The upstream license is retained in docs/licenses/Kelvin-Characters-MIT.txt.
// Sampling is cached once per shape; each animation frame reuses its contour.
private struct KelvinCharacterSilhouette: Shape {
    let name: String
    private typealias SDF = (Double, Double) -> Double
    private static func circle(_ cx: Double, _ cy: Double, _ r: Double) -> SDF { { x, y in hypot(x-cx,y-cy)-r } }
    private static func rotate(_ f: @escaping SDF, _ angle: Double) -> SDF { let c = cos(-angle * .pi/180), s = sin(-angle * .pi/180); return { x,y in f(x*c-y*s,x*s+y*c) } }
    private static func union(_ k: Double, _ fs: [SDF]) -> SDF { { x,y in fs.dropFirst().reduce(fs[0](x,y)) { a,f in let b=f(x,y), h=max(k-abs(a-b),0)/k; return min(a,b)-h*h*k*0.25 } } }
    private static func segment(_ ax: Double,_ ay: Double,_ bx: Double,_ by: Double,_ r: Double) -> SDF { { x,y in let px=x-ax, py=y-ay, dx=bx-ax, dy=by-ay; let h=min(1,max(0,(px*dx+py*dy)/(dx*dx+dy*dy))); return hypot(px-dx*h,py-dy*h)-r } }
    private static func polygon(_ n: Int,_ rotation: Double,_ rounding: Double) -> SDF {
        let pts: [(Double,Double)] = (0..<n).map { i in let a=(rotation-90)*Double.pi/180+Double(i)*2*Double.pi/Double(n); return (cos(a)*(1-rounding),sin(a)*(1-rounding)) }
        return { x,y in var d=Double.infinity, sign=1.0; for i in 0..<n { let a=pts[i], b=pts[(i+n-1)%n], ex=b.0-a.0, ey=b.1-a.1, wx=x-a.0, wy=y-a.1; let t=min(1,max(0,(wx*ex+wy*ey)/(ex*ex+ey*ey))); d=min(d,pow(wx-ex*t,2)+pow(wy-ey*t,2)); let c1=y>=a.1, c2=y<b.1, c3=ex*wy>ey*wx; if (c1 && c2 && c3) || (!c1 && !c2 && !c3) { sign = -sign } }; return sign*sqrt(d)-rounding }
    }
    private static func capsule(_ r1: Double,_ r2: Double,_ h: Double) -> SDF { { px,py in let x=abs(px), y = -py, b=(r1-r2)/h, a=sqrt(1-b*b), k = -b*x+a*y; if k<0 { return hypot(x,y)-r1 }; if k>a*h { return hypot(x,y-h)-r2 }; return a*x+b*y-r1 } }
    private static let contours: [String: [CGPoint]] = {
        let fs: [String:SDF] = ["circle":circle(0,0,1), "blob":union(0.5,[circle(-0.3,0.15,0.65),circle(0.3,-0.1,0.62),circle(0.15,0.35,0.5)]), "pebble":rotate(capsule(0.66,0.36,0.5),-112), "squircle":polygon(4,45,0.42), "tablet":rotate(segment(-0.48,0,0.48,0,0.5),-16), "wedge":rotate(polygon(3,90,0.3),-8), "hex":rotate(polygon(6,0,0.26),8), "cloud":union(0.08,[circle(-0.5,0.12,0.42),circle(-0.08,-0.26,0.5),circle(0.44,-0.1,0.45),circle(0.36,0.36,0.4),circle(-0.12,0.36,0.42),circle(0,0,0.5)]), "teardrop":union(0.75,[circle(0.12,0.14,0.72),circle(-0.56,-0.62,0.12)])]
        return fs.mapValues { f in (0..<96).map { i in let a = -Double.pi/2+Double(i)*2*Double.pi/96, dx=cos(a),dy=sin(a); var t=0.0; while t<3 && f(dx*t,dy*t)<0 { t += 0.02 }; var lo=max(0,t-0.02),hi=t; for _ in 0..<14 { let mid=(lo+hi)/2; if f(dx*mid,dy*mid)<0 { lo=mid } else { hi=mid } }; let r=(lo+hi)/2; return CGPoint(x:dx*r,y:dy*r) } }
    }()
    func path(in rect: CGRect) -> Path {
        let alias = ["square":"squircle","triangle":"wedge","hexagon":"hex"][name] ?? name
        let points = Self.contours[alias] ?? Self.contours["circle"] ?? []
        let scale = min(rect.width,rect.height)*0.39
        var p=Path(); for (i,point) in points.enumerated() { let v=CGPoint(x:rect.midX+point.x*scale,y:rect.midY+point.y*scale); if i==0 { p.move(to:v) } else { p.addLine(to:v) } }; p.closeSubpath(); return p
    }
}
