import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import CryptoKit

// Local, explicitly timed semantic capture. No pixels, text values, clipboard, or key strings are recorded.
struct LearningSelector: Codable, Hashable {
    let role: String
    let fingerprint: String
    let stable: String? // Only explicit AX identifiers; scoped to the same page.
}
struct LearningScope: Codable {
    let app: String
    let host: String
}
struct LearningStep: Codable {
    let op: String
    let target: LearningSelector
}
struct LearningTrace: Codable {
    let scope: LearningScope
    let steps: [LearningStep]
    let anchor: LearningSelector
    let anchorInitiallyAbsent: Bool
}
struct LearningRequest: Decodable {
    let target: LearningSelector
    let value: String?
}
private let learnPress: Set<String> = ["AXButton", "AXLink", "AXMenuButton", "AXRadioButton", "AXCheckBox", "AXTab", "AXPopUpButton", "AXDisclosureTriangle"]
private let learnFields: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
private let learnAnchors = learnPress.union(learnFields).union(["AXHeading", "AXStaticText", "AXGroup", "AXToolbar", "AXOutline", "AXTable"])
private let learnApps: Set<String> = ["safari", "finder", "textedit", "xcode"]
private let forbiddenLabels = ["password", "passcode", "secret", "token", "credential", "private key", "seed phrase", "security code", "verification code", "one-time", "otp", "pin code", "credit card", "card number", "cvv", "парол", "секрет", "ключ", "код подтверждения", "номер карты", "пароль", "parol", "maxfiy", "tasdiqlash kodi"]
private func learnElement(_ raw: CFTypeRef?) -> AXUIElement? {
    guard let raw=raw, CFGetTypeID(raw)==AXUIElementGetTypeID() else { return nil }
    return unsafeBitCast(raw,to:AXUIElement.self)
}
private func learnText(_ e: AXUIElement, _ attr: String) -> String {
    (ax(e,attr) as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
}
private func learnRole(_ e: AXUIElement) -> String { learnText(e,kAXRoleAttribute) }
private func learnParent(_ e: AXUIElement) -> AXUIElement? { learnElement(ax(e,kAXParentAttribute)) }
private func learnChain(_ e: AXUIElement) -> [AXUIElement]? {
    var chain=[e]; var current=e
    while let parent=learnParent(current) {
        guard chain.count<50, !chain.contains(where:{CFEqual($0,parent)}) else { return nil }
        chain.append(parent); current=parent
    }
    return chain
}
private func learnWindow(_ app: NSRunningApplication) throws -> AXUIElement {
    guard let w=learnElement(ax(AXUIElementCreateApplication(app.processIdentifier),kAXFocusedWindowAttribute)) else { throw Failure("No accessible focused window") }
    return w
}
private func inLearnScope(_ e: AXUIElement, _ app: NSRunningApplication, _ scope: LearningScope, _ w: AXUIElement) -> Bool {
    var pid:pid_t=0
    guard AXUIElementGetPid(e,&pid) == .success,pid==app.processIdentifier,
          let chain=learnChain(e), chain.contains(where:{CFEqual($0,w)}) else { return false }
    for item in chain {
        if learnRole(item)=="AXSecureTextField" || learnText(item,kAXSubroleAttribute)=="AXSecureTextField" { return false }
        let metadata=[kAXIdentifierAttribute,kAXTitleAttribute,kAXDescriptionAttribute,kAXHelpAttribute].map{learnText(item,$0).lowercased()}.joined(separator:" ")
        if forbiddenLabels.contains(where:{metadata.contains($0)}) { return false }
    }
    if scope.app=="safari" {
        let areas=chain.filter{learnRole($0)=="AXWebArea"}
        // Browser chrome, cross-origin frames, unknown URLs and non-HTTPS pages are excluded.
        guard !areas.isEmpty, areas.allSatisfy({ area in
            guard let url=ax(area,kAXURLAttribute) as? URL else { return false }
            return url.scheme?.lowercased()=="https" && url.host?.lowercased()==scope.host && (url.port==nil || url.port==443) && url.user==nil && url.password==nil
        }) else { return false }
    }
    return true
}
private func learnSelector(_ e: AXUIElement) -> LearningSelector? {
    let role=learnRole(e)
    guard learnAnchors.contains(role) else { return nil }
    // Stable identifier preferred. Never use AXValue in fingerprints or stored captures.
    let identifier=learnText(e,kAXIdentifierAttribute)
    let label=learnText(e,kAXTitleAttribute)
    let description=learnText(e,kAXDescriptionAttribute)
    let semantic = !identifier.isEmpty ? "id:"+identifier : "label:"+label+"|description:"+description
    guard !identifier.isEmpty || !label.isEmpty || !description.isEmpty else { return nil }
    // Fingerprints are local pseudonyms, not an encryption or anonymity guarantee.
    // Context reduces same-label collisions across screens. Exclude URL queries/fragments.
    var context=[String]()
    if let chain=learnChain(e) {
        if let area=chain.first(where:{learnRole($0)=="AXWebArea"}),let url=ax(area,kAXURLAttribute) as? URL {
            context.append((url.host ?? "")+url.path)
        }
        if let container=chain.dropFirst().first(where:{["AXGroup","AXToolbar","AXOutline","AXTable","AXWindow"].contains(learnRole($0)) && !learnText($0,kAXIdentifierAttribute).isEmpty}) {
            context.append(learnRole(container)+":"+learnText(container,kAXIdentifierAttribute))
        }
    }
    let hash=SHA256.hash(data:Data(([role,semantic]+context).joined(separator:"\u{1f}").utf8)).map{String(format:"%02x",$0)}.joined()
    var stable: String? = nil
    if !identifier.isEmpty, let chain=learnChain(e),
       let area=chain.first(where:{learnRole($0)=="AXWebArea"}), let url=ax(area,kAXURLAttribute) as? URL {
        stable=SHA256.hash(data:Data([role,"id:"+identifier,url.host ?? "",url.path].joined(separator:"\u{1f}").utf8)).map{String(format:"%02x",$0)}.joined()
    }
    return LearningSelector(role:role,fingerprint:hash,stable:stable)
}
private func learnScan(_ app: NSRunningApplication, _ scope: LearningScope) throws -> [LearningSelector:[AXUIElement]] {
    let w=try learnWindow(app)
    var stack=[w], seen=[AXUIElement](), result=[LearningSelector:[AXUIElement]]()
    while let e=stack.popLast() {
        if seen.contains(where:{CFEqual($0,e)}) { continue }
        guard seen.count<1800 else { throw Failure("Accessibility tree exceeds learning limit; no partial match accepted") }
        seen.append(e)
        if learnRole(e)=="AXSecureTextField" || learnText(e,kAXSubroleAttribute)=="AXSecureTextField" { continue }
        if let selector=learnSelector(e), inLearnScope(e,app,scope,w) { result[selector,default:[]].append(e) }
        var children:CFTypeRef?
        let status=AXUIElementCopyAttributeValue(e,kAXChildrenAttribute as CFString,&children)
        if status == .success {
            guard let list=children as? [AXUIElement] else { throw Failure("Unexpected accessibility children; match not verified") }
            stack.append(contentsOf:list)
        } else if status != .attributeUnsupported && status != .noValue {
            throw Failure("Accessibility tree incomplete; match not verified")
        }
    }
    return result
}
private func learnHit(_ point: CGPoint, _ app: NSRunningApplication, _ scope: LearningScope, roles: Set<String>, verifyUnique: Bool = true) throws -> (AXUIElement,LearningSelector) {
    var raw:AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&raw) == .success,let hit=raw else { throw Failure("No accessible target under pointer") }
    let w=try learnWindow(app)
    guard inLearnScope(hit,app,scope,w),let chain=learnChain(hit) else { throw Failure("Pointer outside approved or safe scope") }
    for e in chain {
        if CFEqual(e,w) { break }
        if roles.contains(learnRole(e)) {
            guard let s=learnSelector(e), inLearnScope(e,app,scope,w) else { throw Failure("Target has no safe stable semantic identity") }
            if verifyUnique {
                let matches=try learnScan(app,scope)[s] ?? []
                guard matches.count==1,CFEqual(matches[0],e) else { throw Failure("Ambiguous target; no coordinates saved") }
            }
            return (e,s)
        }
    }
    throw Failure("Unsupported target under pointer")
}
private func learnCanPress(_ e: AXUIElement) -> Bool {
    var actions:CFArray?
    return AXUIElementCopyActionNames(e,&actions) == .success && ((actions as? [String]) ?? []).contains(kAXPressAction) && (ax(e,kAXEnabledAttribute) as? Bool ?? false)
}
private func learnCanInput(_ e: AXUIElement) -> Bool {
    var settable=DarwinBoolean(false)
    return learnFields.contains(learnRole(e)) && AXUIElementIsAttributeSettable(e,kAXValueAttribute as CFString,&settable) == .success && settable.boolValue && (ax(e,kAXEnabledAttribute) as? Bool ?? false)
}
private final class LearningCapture {
    let app: NSRunningApplication
    let scope: LearningScope
    var steps=[LearningStep]()
    var pending:LearningSelector?
    var typed=false
    var failed=false
    init(app:NSRunningApplication,scope:LearningScope) { self.app=app;self.scope=scope }
    func flush() throws {
        if let target=pending {
            guard typed else { throw Failure("Field focused without supported typing; demonstration incomplete") }
            steps.append(LearningStep(op:"input",target:target))
        }
        pending=nil;typed=false
        guard steps.count<=30 else { throw Failure("Too many actions") }
    }
    func event(_ type:CGEventType,_ event:CGEvent) {
        guard !failed else { return }
        do {
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { throw Failure("Capture interrupted") }
            let current=try front(scope.app)
            guard current.processIdentifier==app.processIdentifier else { throw Failure("Application changed") }
            if type == .leftMouseDown {
                try flush()
                guard event.getIntegerValueField(.mouseEventClickState)==1 else { throw Failure("Multiple click not supported") }
                let (e,s)=try learnHit(event.location,app,scope,roles:learnPress.union(learnFields),verifyUnique:false)
                if learnFields.contains(s.role) {
                    // Only teach input into an initially empty field. Check without persisting content.
                    guard learnCanInput(e), (ax(e,kAXValueAttribute) as? String)=="" else { throw Failure("Use an initially empty ordinary field") }
                    pending=s
                } else {
                    guard learnCanPress(e) else { throw Failure("Target has no supported press action") }
                    steps.append(LearningStep(op:"press",target:s))
                }
            } else if type == .keyDown {
                // Inspect only control-key category; never extract Unicode, characters, or store key codes.
                guard let target=pending, !event.flags.contains(.maskCommand), !event.flags.contains(.maskControl), !event.flags.contains(.maskAlternate),
                      ![36,48,53,76,115,116,117,119,121,123,124,125,126].contains(event.getIntegerValueField(.keyboardEventKeycode)),
                      let focused=learnElement(ax(AXUIElementCreateApplication(app.processIdentifier),kAXFocusedUIElementAttribute)),
                      learnSelector(focused)==target, inLearnScope(focused,app,scope,try learnWindow(app)) else { throw Failure("Unsupported keyboard action") }
                typed=true
            } else { throw Failure("Unsupported mouse or scroll action") }
            guard steps.count<=30 else { throw Failure("Too many actions") }
        } catch { failed=true }
    }
}
private let learnCallback: CGEventTapCallBack = { _,type,event,info in
    if let info=info { Unmanaged<LearningCapture>.fromOpaque(info).takeUnretainedValue().event(type,event) }
    return Unmanaged.passUnretained(event)
}
private func learnRecord(_ scope:LearningScope,_ seconds:Int) throws {
    guard CGPreflightListenEventAccess() else { throw Failure("Grant Input Monitoring to Kelvin; no recording started") }
    // Time to switch from Terminal. No events observed during this delay.
    Thread.sleep(forTimeInterval:5)
    let app=try front(scope.app)
    let initial=try learnScan(app,scope)
    guard !initial.isEmpty else { throw Failure("No supported semantic controls in scope") }
    let capture=LearningCapture(app:app,scope:scope)
    let types:[CGEventType]=[.leftMouseDown,.rightMouseDown,.otherMouseDown,.leftMouseDragged,.keyDown,.scrollWheel]
    let mask=types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
    guard let tap=CGEvent.tapCreate(tap:.cgSessionEventTap,place:.headInsertEventTap,options:.listenOnly,eventsOfInterest:mask,callback:learnCallback,userInfo:Unmanaged.passUnretained(capture).toOpaque()), let source=CFMachPortCreateRunLoopSource(kCFAllocatorDefault,tap,0) else { throw Failure("Input Monitoring unavailable") }
    let loop=CFRunLoopGetCurrent()
    CFRunLoopAddSource(loop,source,kCFRunLoopCommonModes); CGEvent.tapEnable(tap:tap,enable:true)
    defer { CGEvent.tapEnable(tap:tap,enable:false); CFRunLoopRemoveSource(loop,source,kCFRunLoopCommonModes); CFMachPortInvalidate(tap) }
    let deadline=ProcessInfo.processInfo.systemUptime+Double(seconds)
    while ProcessInfo.processInfo.systemUptime<deadline && !capture.failed {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode,0.1,false)
        if (try? front(scope.app).processIdentifier) != app.processIdentifier { capture.failed=true }
    }
    CGEvent.tapEnable(tap:tap,enable:false)
    guard !capture.failed else { throw Failure("Demonstration interrupted or unsupported; nothing saved") }
    try capture.flush()
    guard !capture.steps.isEmpty,let point=CGEvent(source:nil)?.location else { throw Failure("No supported actions") }
    let (_,anchor)=try learnHit(point,app,scope,roles:learnAnchors)
    guard initial[anchor]==nil, !initial.keys.contains(where:{anchor.stable != nil && $0.stable==anchor.stable}), !capture.steps.contains(where:{$0.target==anchor || (anchor.stable != nil && $0.target.stable==anchor.stable)}) else { throw Failure("Final pointer must identify a distinct new semantic marker") }
    let data=try JSONEncoder().encode(LearningTrace(scope:scope,steps:capture.steps,anchor:anchor,anchorInitiallyAbsent:true))
    print(String(decoding:data,as:UTF8.self))
}
func runInstantLearning(_ args:[String]) throws {
    guard args.count>=3,learnApps.contains(args[1]) else { throw Failure("Unsupported learning scope") }
    let scope=LearningScope(app:args[1],host:args[2]=="-" ? "":args[2])
    guard (scope.app=="safari" && scope.host.range(of:"^[a-z0-9.-]+$",options:.regularExpression) != nil && scope.host.contains(".")) || (scope.app != "safari" && scope.host.isEmpty) else { throw Failure("Exact Safari HTTPS host required") }
    try requireAX()
    if args[0]=="learning-focus" {
        guard args.count==3, let ids=bundles[scope.app] else { throw Failure("Invalid focus request") }
        let candidates=NSWorkspace.shared.runningApplications.filter { app in
            guard let id=app.bundleIdentifier else { return false }; return ids.contains(id)
        }
        guard candidates.count==1, let app=candidates.first else { throw Failure("Open exactly one approved application first") }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            guard app.activate(options:[]) else { throw Failure("Application activation failed") }
        }
        let end=ProcessInfo.processInfo.systemUptime+3
        while ProcessInfo.processInfo.systemUptime<end && NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier { Thread.sleep(forTimeInterval:0.1) }
        guard try front(scope.app).processIdentifier==app.processIdentifier, !(try learnScan(app,scope)).isEmpty else { throw Failure("Expected accessible scope not ready") }
        try emit(["focused":true]);return
    }
    if args[0]=="learning-record" {
        guard args.count==4,let seconds=Int(args[3]),(5...120).contains(seconds) else { throw Failure("Invalid recording duration") }
        try learnRecord(scope,seconds);return
    }
    guard args.count==3,["learning-match","learning-resolve","learning-press","learning-input"].contains(args[0]) else { throw Failure("Unknown learning operation") }
    var raw=Data()
    while raw.count<=8192 {
        let chunk=try FileHandle.standardInput.read(upToCount:min(4096,8193-raw.count)) ?? Data()
        if chunk.isEmpty { break }; raw.append(chunk)
    }
    guard raw.count<=8192 else { throw Failure("Invalid learning request") }
    let request=try JSONDecoder().decode(LearningRequest.self,from:raw)
    guard learnAnchors.contains(request.target.role),request.target.fingerprint.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else { throw Failure("Invalid selector") }
    let app=try front(scope.app), scanned=try learnScan(app,scope)
    guard !scanned.isEmpty else { throw Failure("No accessible controls in approved scope") }
    if let stable=request.target.stable {
        guard scope.app=="safari", stable.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else { throw Failure("Invalid stable identifier") }
    }
    let exact=scanned.filter { $0.key.role==request.target.role && $0.key.fingerprint==request.target.fingerprint && (request.target.stable==nil || $0.key.stable==request.target.stable) }
    let matches=exact.values.flatMap{$0}
    if args[0]=="learning-resolve" {
        guard let stable=request.target.stable, scope.app=="safari", stable.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else { throw Failure("No stable browser identifier") }
        let candidates=scanned.filter{$0.key.role==request.target.role && $0.key.stable==stable}
        let count=candidates.values.reduce(0){$0+$1.count}
        if count==1, let key=candidates.keys.first {
            let target=try JSONSerialization.jsonObject(with:JSONEncoder().encode(key))
            try emit(["count":count,"target":target])
        } else { try emit(["count":count]) }
        return
    }
    let stableCount = request.target.stable.map { stable in
        scanned.filter{$0.key.role==request.target.role && $0.key.stable==stable}.values.reduce(0){$0+$1.count}
    } ?? 0
    if args[0]=="learning-match" { try emit(["count":max(matches.count,stableCount>1 ? stableCount : 0)]);return }
    guard stableCount<=1 else { throw Failure("Stable identity ambiguous; no action taken") }
    guard matches.count==1 else { throw Failure("Target absent or ambiguous") }
    let e=matches[0]
    guard try front(scope.app).processIdentifier==app.processIdentifier,inLearnScope(e,app,scope,try learnWindow(app)) else { throw Failure("Scope changed") }
    if args[0]=="learning-press" {
        guard request.value==nil,learnPress.contains(request.target.role),learnCanPress(e),AXUIElementPerformAction(e,kAXPressAction as CFString) == .success else { throw Failure("Press failed; effect not verified") }
        try emit(["delivered":true]);return
    }
    guard let value=request.value,!value.isEmpty,value.count<=500,value.unicodeScalars.allSatisfy({!CharacterSet.controlCharacters.contains($0)}),learnCanInput(e),(ax(e,kAXValueAttribute) as? String)=="" else { throw Failure("Unsafe, nonempty or unsupported input") }
    guard AXUIElementSetAttributeValue(e,kAXValueAttribute as CFString,value as CFString) == .success,(ax(e,kAXValueAttribute) as? String)==value else { throw Failure("Input effect uncertain; no retry") }
    try emit(["delivered":true,"readback":true])
}
