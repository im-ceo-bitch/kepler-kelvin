import SwiftUI

struct KelvinSphere: View {
    var active = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            Canvas { context, size in
                let center = CGPoint(x: size.width/2, y: size.height/2)
                let t: Double = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000)
                let pulse: CGFloat = (active ? 0.035 : 0.015) * CGFloat(sin(t * 1.5))
                let r: CGFloat = min(size.width, size.height) * 0.36 * (1 + pulse)
                for i in 0..<52 {
                    var path = Path()
                    let phase: Double = Double(i) * .pi / 26 + t * 0.10
                    for k in 0...100 {
                        let u: Double = Double(k) * 2 * .pi / 100
                        let x: CGFloat = r * CGFloat(0.84 * cos(u) + 0.15 * cos(2*u + phase))
                        let y: CGFloat = r * CGFloat(0.48 * sin(u) + 0.15 * sin(2*u + phase))
                        let a: CGFloat = CGFloat(phase + 0.35 * sin(u + t * 0.13))
                        let point = CGPoint(x: center.x + x*cos(a) - y*sin(a), y: center.y + x*sin(a) + y*cos(a))
                        if k == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    path.closeSubpath()
                    context.stroke(path, with: .color(.primary.opacity(0.12 + Double(i)/210)), lineWidth: 0.65)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct KelvinIcon: View {
    let name: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 21, weight: .medium))
                .frame(width: 48, height: 48)
                .background(.thinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct KelvinSection<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(title).font(.system(size: 38, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(subtitle).foregroundStyle(.secondary)
                content
            }.frame(maxWidth: 620, alignment: .leading).padding(24).frame(maxWidth: .infinity)
        }
    }
}

struct KelvinRow: View {
    let title: String
    let subtitle: String
    let icon: String
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title3).frame(width: 32)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
    }
}
