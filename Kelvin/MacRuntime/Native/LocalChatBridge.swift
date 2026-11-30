import Foundation

// Use from the future macOS UI target. No SwiftUI dependency, no socket or cloud transport.
struct LocalChatBridge: Sendable {
    struct BridgeError: LocalizedError { let message: String; var errorDescription: String? { message } }
    let home: URL
    let launchAgent: URL
    init(userHome: URL = FileManager.default.homeDirectoryForCurrentUser) {
        home=userHome.appendingPathComponent("Library/Application Support/Kelvin/MacRuntime",isDirectory:true)
        launchAgent=userHome.appendingPathComponent("Library/LaunchAgents/ac.kelvin.local-runtime.plist")
    }
    func invoke(_ args: [String], input: String? = nil) throws -> String {
        let data=try Data(contentsOf:launchAgent)
        guard let plist=try PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],let argv=plist["ProgramArguments"] as? [String],argv.count==4,argv[0].hasPrefix("/"),argv[1]=="-u",argv[2]==home.appendingPathComponent("kelvin_runtime.py").path,argv[3]=="worker",FileManager.default.isExecutableFile(atPath:argv[0]) else { throw BridgeError(message:"Local Runtime installation is missing or invalid.") }
        let p=Process();p.executableURL=URL(fileURLWithPath:argv[0]);p.arguments=[argv[2]]+args
        let out=Pipe();p.standardOutput=out;p.standardError=out
        let inputPipe=Pipe();p.standardInput=inputPipe
        try p.run()
        if let input=input { inputPipe.fileHandleForWriting.write(Data(input.utf8)) };try inputPipe.fileHandleForWriting.close()
        let result=out.fileHandleForReading.readDataToEndOfFile();p.waitUntilExit()
        let text=String(decoding:result,as:UTF8.self)
        guard p.terminationStatus==0 else { throw BridgeError(message:String(text.prefix(500))) }
        return text
    }
    func send(_ text: String, external:Bool = false) throws -> String { guard text.utf8.count<=64000 else { throw BridgeError(message:"Command too large") };return try invoke(external ? ["chat","--allow-external"] : ["chat"],input:text) }
    func confirmed(_ operation:String, parameters:[String], input:String?) throws -> String {
        if operation=="ask-chatgpt" {guard let input else {throw BridgeError(message:"Prompt required")};return try askChatGPT(input)}
        if operation=="chatgpt-draft" {return try invoke(["chatgpt-draft","--confirm"],input:input)}
        guard ["permissions","inspect","ocr","click","key","type","browser-status","browser-open"].contains(operation),parameters.count<=4,parameters.allSatisfy({!$0.hasPrefix("-")}) else {throw BridgeError(message:"Invalid native operation")}
        return try invoke(["native","--confirm",operation]+parameters,input:input)
    }
    func runPlan(_ json:String) throws -> String { try invoke(["run-plan","--confirm"],input:json) }
    func askChatGPT(_ text:String) throws -> String { try invoke(["ask-chatgpt","--confirm"],input:text) }
    func job(_ id:Int) throws -> String { try invoke(["chat","/job \(id)"]) }
    func jobs() throws -> String { try invoke(["chat","/jobs"]) }
    func pause() throws -> String { try invoke(["chat","/pause"]) }
    func resume() throws -> String { try invoke(["chat","/resume"]) }
}
