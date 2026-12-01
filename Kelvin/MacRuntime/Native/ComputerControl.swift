import Foundation
import AppKit
import ApplicationServices
import Vision
import CoreGraphics
import ScreenCaptureKit

// A deliberately narrow, interactive helper. No remote listener or persistent captures.
struct Failure: Error { let message: String; init(_ s: String) { message = s } }
let bundles: [String: [String]] = ["safari":["com.apple.Safari"], "telegram":["ru.keepcoder.Telegram", "org.telegram.desktop"], "finder":["com.apple.finder"], "xcode":["com.apple.dt.Xcode"], "chatgpt":["com.openai.chat"], "textedit":["com.apple.TextEdit"]]
func emit(_ value: [String: Any]) throws { let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]); print(String(decoding: data, as: UTF8.self)) }
func front(_ name: String) throws -> NSRunningApplication {
    guard let ids = bundles[name], let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier, ids.contains(id) else { throw Failure("Expected application is not foreground; no action taken.") }
    return app
}
func ax(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? { var value: CFTypeRef?; return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil }
func requireAX() throws { guard AXIsProcessTrusted() else { throw Failure("Grant Accessibility to the Kelvin helper in System Settings.") } }
func key(_ code: CGKeyCode, pid: pid_t, flags: CGEventFlags = []) throws {
    guard let down = CGEvent(keyboardEventSource:nil, virtualKey:code,keyDown:true), let up = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:false) else { throw Failure("Keyboard event unavailable") }; down.flags=flags; up.flags=flags; down.postToPid(pid); up.postToPid(pid)
}
func inspect(_ app: NSRunningApplication) throws -> [String: Any] {
    try requireAX(); let root=AXUIElementCreateApplication(app.processIdentifier)
    guard let raw = ax(root,kAXFocusedWindowAttribute), CFGetTypeID(raw)==AXUIElementGetTypeID() else { throw Failure("No accessible focused window") }
    let window = unsafeBitCast(raw, to: AXUIElement.self)
    var roles: [String:Int] = [:]; var visited=0
    func walk(_ e: AXUIElement, _ depth: Int) { guard depth<12,visited<300 else { return }; visited += 1; let role=ax(e,kAXRoleAttribute) as? String ?? "unknown"; roles[role,default:0] += 1; if role=="AXSecureTextField" { return }; for c in (ax(e,kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(60) { walk(c,depth+1) } }
    walk(window,0); return ["app":app.bundleIdentifier ?? "", "roles":roles,"visited":visited,"note":"Structure only; values and titles excluded"]
}
func window(_ app: NSRunningApplication) throws -> (CGWindowID, CGRect) {
    guard let list=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else { throw Failure("Window list unavailable") }
    for w in list where (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == app.processIdentifier && (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 {
        guard let id=(w[kCGWindowNumber as String] as? NSNumber)?.uint32Value, let b=w[kCGWindowBounds as String] as? [String:Any], let x=b["X"] as? NSNumber, let y=b["Y"] as? NSNumber, let width=b["Width"] as? NSNumber, let height=b["Height"] as? NSNumber else { continue }
        let r=CGRect(x:x.doubleValue,y:y.doubleValue,width:width.doubleValue,height:height.doubleValue); if r.width>50 && r.height>50 { return (id,r) }
    }; throw Failure("No on-screen target window")
}
@MainActor func run() async throws {
    let a=Array(CommandLine.arguments.dropFirst()); guard let op=a.first else { throw Failure("Use permissions, inspect, ocr, click, key, type or browser-status") }
    if op.hasPrefix("learning-") { try runInstantLearning(a); return }
    if op=="permissions" && a.count==1 { try emit(["accessibility":AXIsProcessTrusted(),"screenRecording":CGPreflightScreenCaptureAccess(),"inputMonitoring":CGPreflightListenEventAccess()]); return }
    guard a.count>=2 else { throw Failure("Target application required") }; let name=a[1]; let app=try front(name)
    switch op {
    case "inspect" where a.count==2: try emit(inspect(app))
    case "ocr" where a.count==2:
        guard CGPreflightScreenCaptureAccess() else { throw Failure("Grant Screen Recording; no capture made") }; let (id,_)=try window(app)
        let content=try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        guard let target=content.windows.first(where:{$0.windowID==id && $0.owningApplication?.processID==app.processIdentifier}) else { throw Failure("Target window not shareable") }
        let filter=SCContentFilter(desktopIndependentWindow:target); let config=SCStreamConfiguration();config.width=max(1,min(4096,Int(target.frame.width*2)));config.height=max(1,min(4096,Int(target.frame.height*2)));config.showsCursor=false
        let image=try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
        _=try front(name); let r=VNRecognizeTextRequest(); r.recognitionLevel = .accurate; try VNImageRequestHandler(cgImage:image,options:[:]).perform([r]); let lines=(r.results ?? []).prefix(100).compactMap{$0.topCandidates(1).first?.string}; try emit(["text":String(lines.joined(separator:"\n").prefix(12000)),"note":"Local OCR; may contain private text. Do not forward automatically."])
    case "click" where a.count==4:
        try requireAX(); guard let x=Double(a[2]),let y=Double(a[3]),x.isFinite,y.isFinite,x>=0,y>=0,x<=1,y<=1 else { throw Failure("Coordinates must be normalized within target window") }; let (_,r)=try window(app); let point=CGPoint(x:r.minX+x*r.width,y:r.minY+y*r.height); var hit:AXUIElement?; guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,let h=hit else { throw Failure("Target element not accessible") }; var pid:pid_t=0; guard AXUIElementGetPid(h,&pid) == .success,pid==app.processIdentifier else { throw Failure("Another application covers target") }; _=try front(name)
        guard let d=CGEvent(mouseEventSource:nil,mouseType:.leftMouseDown,mouseCursorPosition:point,mouseButton:.left),let u=CGEvent(mouseEventSource:nil,mouseType:.leftMouseUp,mouseCursorPosition:point,mouseButton:.left) else { throw Failure("Mouse event unavailable") }; d.postToPid(app.processIdentifier);u.postToPid(app.processIdentifier); try emit(["delivered":true,"verifiedEffect":false])
    case "key" where a.count==3:
        try requireAX(); let keys:[String:CGKeyCode]=["escape":53,"tab":48,"left":123,"right":124,"up":126,"down":125]; guard let code=keys[a[2]] else { throw Failure("Key not in safe list; submit and destructive shortcuts excluded") }; _=try front(name); try key(code,pid:app.processIdentifier); try emit(["delivered":true,"verifiedEffect":false])
    case "type" where a.count==2:
        try requireAX(); guard ["textedit","telegram","chatgpt"].contains(name) else { throw Failure("Draft text entry is limited to TextEdit, Telegram and the native ChatGPT app") }; var data=Data();while data.count<=16000 {let chunk=try FileHandle.standardInput.read(upToCount:min(4096,16001-data.count)) ?? Data();if chunk.isEmpty{break};data.append(chunk)}; guard data.count<=16000,let text=String(data:data,encoding:.utf8),!text.isEmpty,text.unicodeScalars.allSatisfy({!CharacterSet.controlCharacters.contains($0)}) else { throw Failure("Invalid text") }; let root=AXUIElementCreateApplication(app.processIdentifier); guard let focus=ax(root,kAXFocusedUIElementAttribute),CFGetTypeID(focus)==AXUIElementGetTypeID() else { throw Failure("No focused text field") }; let field=unsafeBitCast(focus,to:AXUIElement.self); guard (ax(field,kAXRoleAttribute) as? String)=="AXTextArea" else { throw Failure("Focus a normal text area") }; _=try front(name); for char in text { var units=Array(String(char).utf16);guard units.count<=20 else { throw Failure("Unsupported grapheme; partial entry possible") };_ = try front(name);guard let down=CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:true),let up=CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:false) else { throw Failure("Keyboard unavailable; partial entry possible") };units.withUnsafeMutableBufferPointer { b in down.keyboardSetUnicodeString(stringLength:b.count,unicodeString:b.baseAddress); up.keyboardSetUnicodeString(stringLength:b.count,unicodeString:b.baseAddress) };down.postToPid(app.processIdentifier);up.postToPid(app.processIdentifier) }; try emit(["delivered":true,"verifiedEffect":false])
    case "browser-status" where a.count==2 && name=="safari":
        try requireAX(); let root=AXUIElementCreateApplication(app.processIdentifier); guard let raw=ax(root,kAXFocusedWindowAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else { throw Failure("No Safari window") }; let w=unsafeBitCast(raw,to:AXUIElement.self); var hosts=Set<String>(); var n=0
        func scan(_ e:AXUIElement,_ depth:Int) { guard depth<12,n<300 else{return}; n += 1; if (ax(e,kAXRoleAttribute) as? String)=="AXWebArea", let url=ax(e,kAXURLAttribute) as? URL,let host=url.host {hosts.insert(host.lowercased())}; for c in (ax(e,kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(60){scan(c,depth+1)} };scan(w,0); try emit(["hosts":hosts.sorted(),"note":"Accessible web areas only, not proof of successful login"])
    default: throw Failure("Unsupported operation")
    }
}
@main struct ComputerControl { @MainActor static func main() async { do { try await run() } catch { let message=(error as? Failure)?.message ?? "Native operation failed"; FileHandle.standardError.write(Data((message+"\n").utf8)); exit(1) } } }
