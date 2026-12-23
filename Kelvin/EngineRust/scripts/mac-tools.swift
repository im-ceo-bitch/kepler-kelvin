// Local operator helper. Network tasks can invoke only permissions/browsers through Rust's allowlist.
// Build with xcrun swiftc. Requires ordinary macOS permissions; never bypasses a denied grant.
import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

enum ToolError: Error { case invalid, denied, failed }
func emit(_ object: [String: Any]) throws { FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])); print() }
func exact(_ a: [String], _ count: Int) throws { if a.count != count { throw ToolError.invalid } }
func access() throws { if !AXIsProcessTrusted() { throw ToolError.denied } }
let browserIDs = ["com.apple.Safari","com.google.Chrome","org.mozilla.firefox","com.microsoft.edgemac"]
let a = Array(CommandLine.arguments.dropFirst())
do {
    guard let op = a.first else { throw ToolError.invalid }
    switch op {
    case "permissions":
        try exact(a,1)
        try emit(["accessibility": AXIsProcessTrusted(), "screenRecording": CGPreflightScreenCaptureAccess()])
    case "browsers":
        try exact(a,1)
        try emit(["apps": browserIDs.map { ["bundleID": $0, "installed": NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil] }])
    case "activate":
        try exact(a,2)
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: a[1]).first,
              app.activate(options: []) else { throw ToolError.failed }
        try emit(["requested":true,"bundleID":a[1]])
    case "open-url":
        try exact(a,3)
        guard browserIDs.contains(a[1]), let url = URL(string:a[2]), url.scheme=="https", url.host != nil,
              url.user==nil, url.password==nil,
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:a[1]) else { throw ToolError.invalid }
        let launch=Process()
        launch.executableURL=URL(fileURLWithPath:"/usr/bin/open")
        launch.arguments=["-b",a[1],url.absoluteString]
        launch.standardOutput=FileHandle.nullDevice;launch.standardError=FileHandle.nullDevice
        try launch.run();launch.waitUntilExit()
        guard launch.terminationStatus==0 else{throw ToolError.failed}
        _=app
        try emit(["requested":true,"bundleID":a[1]])
    case "click":
        try exact(a,3); try access()
        guard let x=Double(a[1]),let y=Double(a[2]),x.isFinite,y.isFinite else { throw ToolError.invalid }
        let p=CGPoint(x:x,y:y)
        guard let down=CGEvent(mouseEventSource:nil,mouseType:.leftMouseDown,mouseCursorPosition:p,mouseButton:.left),
              let up=CGEvent(mouseEventSource:nil,mouseType:.leftMouseUp,mouseCursorPosition:p,mouseButton:.left) else { throw ToolError.failed }
        down.post(tap:.cghidEventTap); up.post(tap:.cghidEventTap)
        try emit(["requested":true])
    case "key":
        try exact(a,2); try access()
        let keys:[String:CGKeyCode]=["return":36,"escape":53,"tab":48,"left":123,"right":124,"down":125,"up":126,"delete":51]
        guard let k=keys[a[1]],let down=CGEvent(keyboardEventSource:nil,virtualKey:k,keyDown:true),let up=CGEvent(keyboardEventSource:nil,virtualKey:k,keyDown:false) else { throw ToolError.invalid }
        down.post(tap:.cghidEventTap);up.post(tap:.cghidEventTap);try emit(["requested":true])
    case "type":
        try exact(a,1); try access()
        let data=FileHandle.standardInput.readData(ofLength:8193)
        guard data.count<=8192,let text=String(data:data,encoding:.utf8),!text.isEmpty else{throw ToolError.invalid}
        let units=Array(text.utf16)
        guard let down=CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:true),let up=CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:false) else{throw ToolError.failed}
        units.withUnsafeBufferPointer{ p in down.keyboardSetUnicodeString(stringLength:p.count,unicodeString:p.baseAddress);up.keyboardSetUnicodeString(stringLength:p.count,unicodeString:p.baseAddress) }
        down.post(tap:.cghidEventTap);up.post(tap:.cghidEventTap);try emit(["requested":true])
    case "clipboard-write":
        try exact(a,1)
        let data=FileHandle.standardInput.readData(ofLength:8193)
        guard data.count<=8192,let text=String(data:data,encoding:.utf8) else{throw ToolError.invalid}
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(text,forType:.string) else{throw ToolError.failed}
        try emit(["written":true])
    case "screenshot":
        // Only write a local operator-selected new file. No upload or clipboard capture.
        try exact(a,2)
        guard CGPreflightScreenCaptureAccess() else { throw ToolError.denied }
        let target=URL(fileURLWithPath:a[1]).standardizedFileURL
        guard target.pathExtension.lowercased()=="png",!FileManager.default.fileExists(atPath:target.path) else{throw ToolError.invalid}
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:temp)}
        let captured=temp.appendingPathComponent("screen.png")
        let proc=Process();proc.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture");proc.arguments=["-x","-t","png",captured.path]
        try proc.run();proc.waitUntilExit()
        guard proc.terminationStatus==0,FileManager.default.fileExists(atPath:captured.path) else{throw ToolError.failed}
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:captured.path)
        try FileManager.default.moveItem(at:captured,to:target)
        try emit(["saved":true])
    default: throw ToolError.invalid
    }
} catch {
    // No raw OS error containing paths, clipboard contents or other private data.
    FileHandle.standardError.write(Data("Kelvin local tool unavailable, denied or invalid.\n".utf8));exit(1)
}
