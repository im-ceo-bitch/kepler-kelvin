import SwiftUI
import AppKit
import DesktopCore

private extension Color {
    init(agentHex: String) {
        let value = UInt32(agentHex.dropFirst(), radix:16) ?? 0xAAAAAA
        self.init(red:Double((value >> 16)&255)/255,green:Double((value >> 8)&255)/255,blue:Double(value&255)/255)
    }
}
struct Forma: View {
    let agent: Agent
    let online: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0/20.0, paused: reduceMotion || !online || !agent.animates)) { context in
            let active=online && agent.animates && !reduceMotion
            let t=active ? context.date.timeIntervalSinceReferenceDate : 0
            let breath=active ? sin(t*2.2)*0.025 : 0
            let phase=t.truncatingRemainder(dividingBy:5.6)
            let blinking=active && phase>5.38
            let eyeHeight: CGFloat = blinking ? 3 : 17
            let tint=Color(agentHex:agent.appearance.color)
            ZStack {
                Circle().fill(.black.opacity(0.10)).blur(radius:9).offset(y:6).padding(8)
                Circle().fill(RadialGradient(colors:[.white.opacity(0.92),tint,tint.opacity(0.94),.black.opacity(0.80)],center:UnitPoint(x:0.30,y:0.19),startRadius:0,endRadius:76)).padding(6)
                Circle().strokeBorder(.white.opacity(0.24),lineWidth:1).padding(6)
                HStack(spacing:12) {
                    Capsule().fill(Color.black.opacity(0.86)).frame(width:7,height:eyeHeight)
                    Capsule().fill(Color.black.opacity(0.86)).frame(width:7,height:eyeHeight)
                }.offset(x:active ? CGFloat(sin(t*0.75)*2.0):0,y:-2)
            }.scaleEffect(1+breath)
            .overlay(alignment:.bottomTrailing) {
                Circle().fill(!online ? Color.gray : agent.animates ? Color.green : Color.secondary.opacity(0.5)).frame(width:10,height:10).overlay(Circle().stroke(.white.opacity(0.9),lineWidth:2)).padding(8)
            }
        }.accessibilityHidden(true)
    }
}
struct FloatingAgent: View {
    let agent: Agent
    let online: Bool
    let hide: () -> Void
    @State private var expanded=false
    var body: some View {
        VStack(spacing:3) {
            Button { expanded.toggle() } label: { Forma(agent:agent,online:online).frame(width:82,height:82) }.buttonStyle(.plain).accessibilityLabel("\(agent.name), \(online ? agent.status : "Connection unavailable")")
            VStack(spacing:3) {
                Text(agent.name).font(.system(size:12,weight:.semibold)).lineLimit(1)
                Text(online ? agent.status : "Offline · last known").font(.system(size:10)).foregroundStyle(.secondary).lineLimit(2)
                if expanded {
                    Text(agent.title).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    Button("Hide agent",action:hide).buttonStyle(.borderless).font(.caption2)
                }
            }.multilineTextAlignment(.center).padding(.horizontal,8).padding(.vertical,6)
             .frame(maxWidth:170).background(.regularMaterial,in:RoundedRectangle(cornerRadius:13))
        }.padding(5).frame(width:188,height:172,alignment:.top)
    }
}
@MainActor final class PresencePanels {
    private var panels:[String:NSPanel]=[:]
    private var hosts:[String:NSHostingView<FloatingAgent>]=[:]
    func update(agents:[Agent], online:Bool, enabled:Bool, hidden:Set<String>, onHide:@escaping (String)->Void) {
        let desired=enabled ? Array(agents.filter{ !hidden.contains($0.id) && $0.state == "ready" }.prefix(4)) : []
        let ids=Set(desired.map(\.id))
        for key in Array(panels.keys) where !ids.contains(key) { panels.removeValue(forKey:key)?.orderOut(nil); hosts.removeValue(forKey:key) }
        for (index,agent) in desired.enumerated() {
            let view=FloatingAgent(agent:agent,online:online,hide:{ onHide(agent.id) })
            if let host=hosts[agent.id] { host.rootView=view; continue }
            let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:188,height:172),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.isReleasedWhenClosed=false; panel.isOpaque=false; panel.backgroundColor = .clear; panel.hasShadow=false
            panel.level = .floating; panel.isFloatingPanel=true; panel.hidesOnDeactivate=false; panel.isMovableByWindowBackground=true
            panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]; panel.animationBehavior = .none
            let host=NSHostingView(rootView:view); panel.contentView=host
            if let screen=NSScreen.main ?? NSScreen.screens.first {
                let visible=screen.visibleFrame
                let rows=max(1,Int(visible.height/182)); let col=index/rows; let row=index%rows
                panel.setFrameOrigin(NSPoint(x:max(visible.minX,visible.maxX-198-CGFloat(col)*190),y:max(visible.minY,visible.maxY-182-CGFloat(row)*178)))
            }
            hosts[agent.id]=host; panels[agent.id]=panel; panel.orderFrontRegardless()
        }
    }
    func closeAll() { for panel in panels.values { panel.orderOut(nil) }; panels.removeAll(); hosts.removeAll() }
}
