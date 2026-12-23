import Foundation
import AppKit
import ServiceManagement
import Darwin

/// The signed desktop build carries the runtime in immutable bundle resources.
/// No subprocess searches PATH for the desktop Python interpreter.
enum KelvinZeroRuntime {
    static let label = "ac.kelvin.desktop.worker.plist"
    static var isDesktop: Bool { Bundle.main.object(forInfoDictionaryKey: "KelvinDistribution") as? String == "desktop" }
    static var bin: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/KelvinRuntime/bin", isDirectory: true)
    }
    static var python: URL { bin.appendingPathComponent("python/bin/python3") }
    static var engine: URL { bin.appendingPathComponent("kelvin-engine") }
    static var helper: URL { bin.appendingPathComponent("kelvin-mac-tools") }
    static var bridge: URL { bin.appendingPathComponent("desktop/desktop_setup.py") }
    static var bundled: Bool {
        isDesktop && FileManager.default.isExecutableFile(atPath: engine.path)
            && FileManager.default.isExecutableFile(atPath: python.path)
            && FileManager.default.isExecutableFile(atPath: helper.path)
            && FileManager.default.fileExists(atPath: bridge.path)
    }
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var base: URL { home.appendingPathComponent("Library/Application Support/Kelvin/ZeroSetup", isDirectory: true) }
    static var intent: URL { base.appendingPathComponent("standalone-enabled") }
    static var installedLocation: Bool {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        return path == "/Applications/KelvinMac.app" || path == home.appendingPathComponent("Applications/KelvinMac.app").path
    }
    static func privateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
        var s=stat()
        guard Darwin.lstat(url.path,&s)==0, (s.st_mode & S_IFMT)==S_IFDIR,
              s.st_uid==getuid(), (s.st_mode & 0o077)==0,
              url.resolvingSymlinksInPath().path==url.standardizedFileURL.path else { throw SetupError.denied }
    }
    static func readPrivate(_ url: URL, max: Int = 512_000) -> Data? {
        let fd=Darwin.open(url.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else{return nil}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var s=stat()
        guard Darwin.fstat(fd,&s)==0,(s.st_mode&S_IFMT)==S_IFREG,s.st_uid==getuid(),(s.st_mode&0o077)==0,s.st_size>=0,s.st_size<=off_t(max) else{return nil}
        return try? file.readToEnd()
    }
    static var startRequested: Bool {
        guard let d=readPrivate(intent,max:64) else{return false}
        return d==Data("enabled-v1".utf8)
    }
    static var migrationPhase: String? {
        guard let d=readPrivate(base.appendingPathComponent("active.json")),
              let o=(try? JSONSerialization.jsonObject(with:d)) as? [String:Any],
              let path=o["transaction"] as? String else{return nil}
        let r=URL(fileURLWithPath:path)
        let parent=home.appendingPathComponent("Library/Application Support/Kelvin/Migration").path
        guard r.deletingLastPathComponent().path==parent,r.lastPathComponent.hasPrefix("zero-setup-"),
              r.resolvingSymlinksInPath().path==r.standardizedFileURL.path,
              let j=readPrivate(r.appendingPathComponent("journal.json")),
              let p=(try? JSONSerialization.jsonObject(with:j)) as? [String:Any] else{return nil}
        return p["phase"] as? String
    }
    /// Any known legacy data or loaded legacy transport blocks fresh installation.
    /// Migration uses the independent Stage 03 transaction and never this path.
    static func legacyPresent() -> Bool {
        if FileManager.default.fileExists(atPath:base.appendingPathComponent("active.json").path) {return true}
        for relative in [".openclaw",".local/share/kelvin-connect",".local/share/kelvin-connect-secondary"] {
            var s=stat()
            if Darwin.lstat(home.appendingPathComponent(relative).path,&s)==0 {return true}
            if errno != ENOENT {return true}
        }
        let p=Process();p.executableURL=URL(fileURLWithPath:"/bin/launchctl");p.arguments=["list"]
        let pipe=Pipe();p.standardOutput=pipe;p.standardError=FileHandle.nullDevice;p.standardInput=FileHandle.nullDevice
        do {
            try p.run()
            let d=pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus==0,d.count<1_048_576 else{return true}
            let rows=String(decoding:d,as:UTF8.self).split(separator:"\n")
            return rows.contains { row in
                guard let label=row.split(whereSeparator:{$0.isWhitespace}).last?.lowercased() else{return false}
                if label=="ac.kelvin.desktop.worker" || label.range(of: #"^application\.com\.kelvin\.ac\.[0-9]+(?:\.[0-9]+)*$"#, options:.regularExpression) != nil {return false}
                return label.contains("openclaw") || label.contains("kelvin") || label.contains("salesengine") || label.contains("sellbird")
            }
        }catch{return true}
    }
    static var allowedMigrationWorker: Bool {
        isDesktop && bundled && installedLocation && ["activating","active","resuming","live","retiring","retired"].contains(migrationPhase ?? "")
    }
    @MainActor static func serviceStatus() -> String {
        switch SMAppService.agent(plistName:label).status {
        case .enabled:return "Enabled"
        case .requiresApproval:return "Requires approval"
        case .notRegistered:return "Not registered"
        case .notFound:return "Not in this build"
        @unknown default:return "Unknown"
        }
    }
    @MainActor static func enableStandalone() throws {
        guard bundled,installedLocation,!legacyPresent() else{throw SetupError.legacy}
        try privateDirectory(base)
        if !startRequested {
            let fd=Darwin.open(intent.path,O_CREAT|O_EXCL|O_WRONLY|O_NOFOLLOW|O_CLOEXEC,mode_t(0o600))
            guard fd>=0 else{throw SetupError.denied}
            let f=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            try f.write(contentsOf:Data("enabled-v1".utf8))
            try f.synchronize();try f.close()
        }
        let service=SMAppService.agent(plistName:label)
        if service.status == .notRegistered {
            do {try service.register()}
            catch {try? requestStop();throw error}
        }
        switch service.status {
        case .enabled:break
        case .requiresApproval:SMAppService.openSystemSettingsLoginItems()
        default:try? requestStop();throw SetupError.unavailable
        }
    }
    static func requestStop() throws {
        if !FileManager.default.fileExists(atPath:intent.path){return}
        guard startRequested else{throw SetupError.denied}
        // Worker observes the absent intent and drains; never terminate a running job.
        try FileManager.default.removeItem(at:intent)
    }
    @MainActor static func unregisterWhenIdle() throws {
        guard !startRequested else{throw SetupError.denied}
        let lock=home.appendingPathComponent("Library/Application Support/Kelvin/Engine/transport-review/executor.lock")
        let fd=Darwin.open(lock.path,O_RDWR|O_NOFOLLOW|O_CLOEXEC)
        if fd>=0 {
            defer{Darwin.close(fd)}
            var info=stat()
            guard Darwin.fstat(fd,&info)==0,(info.st_mode&S_IFMT)==S_IFREG,info.st_uid==getuid(),(info.st_mode&0o077)==0 else{throw SetupError.denied}
            guard Darwin.flock(fd,LOCK_EX|LOCK_NB)==0 else{throw SetupError.busy}
            let s=SMAppService.agent(plistName:label)
            if s.status != .notRegistered && s.status != .notFound {try s.unregister()}
        } else {
            guard errno==ENOENT else{throw SetupError.denied}
            let s=SMAppService.agent(plistName:label)
            if s.status != .notRegistered && s.status != .notFound {try s.unregister()}
        }
    }
    enum SetupError:LocalizedError {
        case denied,legacy,busy,unavailable,message(String)
        var errorDescription:String? {
            switch self {
            case .denied:return "Setup blocked by local permissions or an unexpected file."
            case .legacy:return "Legacy services or data found. Use controlled migration first."
            case .busy:return "Worker is still draining. Wait for outstanding jobs."
            case .unavailable:return "Install the notarized Desktop build in Applications."
            case .message(let s):return s
            }
        }
    }
    /// No command arguments from remote data. Only fixed bundle executables and typed local JSON.
    static func run(_ url:URL,args:[String],input:Data?=nil) async throws -> Data {
        try await Task.detached(priority:.utility) {
            let p=Process();p.executableURL=url;p.arguments=args
            p.environment=["HOME":home.path,"PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin","LANG":"en_US.UTF-8"]
            p.standardError=FileHandle.nullDevice
            let out=Pipe();p.standardOutput=out
            let stdin=Pipe();if input == nil {p.standardInput=FileHandle.nullDevice}else{p.standardInput=stdin}
            try p.run()
            if let input {
                do{try stdin.fileHandleForWriting.write(contentsOf:input);try stdin.fileHandleForWriting.close()}
                catch{try? stdin.fileHandleForWriting.close();throw SetupError.denied}
            }
            var bytes=Data()
            while let b=try out.fileHandleForReading.read(upToCount:8192),!b.isEmpty {
                if bytes.count+b.count>1_048_576 {p.terminate();throw SetupError.denied}
                bytes.append(b)
            }
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                let obj=(try? JSONSerialization.jsonObject(with:bytes)) as? [String:Any]
                throw SetupError.message((obj?["error"] as? String) ?? "Operation unavailable. Verify local state before retrying.")
            }
            return bytes
        }.value
    }
    @MainActor static func call(_ name:String,_ payload:[String:Any]=[:]) async throws -> [String:Any] {
        guard bundled,installedLocation else{throw SetupError.unavailable}
        let data=try JSONSerialization.data(withJSONObject:["operation":name,"payload":payload])
        let result=try await run(python,args:["-B","-E","-s",bridge.path],input:data)
        guard let object=try JSONSerialization.jsonObject(with:result) as? [String:Any] else{throw SetupError.denied}
        return object
    }
    @MainActor static func requestPermission(_ permission:String) async throws -> Bool {
        guard bundled,installedLocation else{throw SetupError.unavailable}
        let operation:String
        let preference:String
        switch permission {
        case "accessibility":operation="request-accessibility";preference="Privacy_Accessibility"
        case "screenRecording":operation="request-screen-recording";preference="Privacy_ScreenCapture"
        default:throw SetupError.denied
        }
        let d=try await run(helper,args:[operation])
        let result=(try JSONSerialization.jsonObject(with:d) as? [String:Any])?[permission] as? Bool ?? false
        if !result {openPrivacy(preference)}
        return result
    }
    @MainActor static func openPrivacy(_ page:String) {
        guard ["Privacy_Accessibility","Privacy_ScreenCapture","Privacy_AllFiles"].contains(page),
              let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?"+page) else{return}
        NSWorkspace.shared.open(url)
    }
}
