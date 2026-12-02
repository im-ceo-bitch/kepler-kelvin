import Foundation

// The bundled bootstrap has a fixed command vocabulary; no shell or provider secrets.
struct RuntimeDevice: Decodable, Identifiable, Sendable { let id:String; let name:String }
struct RuntimeReceipt: Decodable, Sendable {
    let ok: Bool
    let origin: String?
    let token: String?
    let error: String?
    var devices: [RuntimeDevice]? = nil
    var diff: String? = nil
    var sha256: String? = nil
    var jobId: String? = nil
}
enum LocalRuntime {
    static func environment() -> [String:String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath:nvm.path)) ?? []
        let bins = versions.sorted { $0.compare($1, options:.numeric) == .orderedDescending }.map { nvm.appendingPathComponent($0).appendingPathComponent("bin").path }
        var candidates: [String] = (env["PATH"] ?? "").split(separator:":").map { String($0) }
        candidates.append(contentsOf:["/usr/local/bin", "/opt/homebrew/bin"])
        candidates.append(home.appendingPathComponent(".local/bin").path)
        candidates.append(home.appendingPathComponent(".npm-global/bin").path)
        candidates.append(contentsOf:bins)
        candidates.append(contentsOf:["/usr/bin","/bin","/usr/sbin","/sbin"])
        env["PATH"] = candidates.filter { $0.hasPrefix("/") }.joined(separator:":")
        env["HOME"] = home.path
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        return env
    }
    static func run(_ action:String,token:String = "",fields:[String:String] = [:]) async -> RuntimeReceipt {
        await Task.detached(priority:.userInitiated) {
            guard let root=Bundle.main.resourceURL?.appendingPathComponent("Studio"), FileManager.default.fileExists(atPath:root.appendingPathComponent("local-runtime.py").path) else {
                return RuntimeReceipt(ok:false,origin:nil,token:nil,error:"Bundled Studio runtime missing. Install the unified Kelvin build.")
            }
            let process=Process(), input=Pipe(), output=Pipe()
            process.executableURL=URL(fileURLWithPath:"/usr/bin/env")
            process.arguments=["python3",root.appendingPathComponent("local-runtime.py").path]
            process.environment=environment()
            process.standardInput=input; process.standardOutput=output; process.standardError=FileHandle.nullDevice
            do {
                var request=fields; request["action"]=action; request["token"]=token
                let data=try JSONEncoder().encode(request)
                try process.run()
                input.fileHandleForWriting.write(data); try input.fileHandleForWriting.close()
                let result=output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus==0, result.count<1_500_000 else { throw CocoaError(.fileReadCorruptFile) }
                return try JSONDecoder().decode(RuntimeReceipt.self,from:result)
            } catch { return RuntimeReceipt(ok:false,origin:nil,token:nil,error:"Local Studio could not start. Existing OpenClaw was not modified.") }
        }.value
    }
}
