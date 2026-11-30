import Foundation
import SwiftUI
import UIKit
import UserNotifications

struct GitHubRunReport: Decodable {
    struct Run: Decodable { let name: String?; let status: String; let conclusion: String?; let head_sha: String }
    let workflow_runs: [Run]
}
struct GitHubCommitReceipt: Decodable { struct Commit: Decodable { let sha: String }; let commit: Commit }
enum GitHubLocal {
    static func request(path: String, token: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        guard let url = URL(string:"https://api.github.com/" + path), url.host == "api.github.com", url.scheme == "https" else { throw ExecutionError.invalidPlan }
        let session = URLSession(configuration:.ephemeral,delegate:NoRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url:url,timeoutInterval:60); req.httpMethod = method; req.httpBody = body
        req.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization");req.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept");req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        let (data,response) = try await session.data(for:req)
        guard let http = response as? HTTPURLResponse else { throw ExecutionError.response }
        guard (200...299).contains(http.statusCode) else { throw ExecutionError.http(http.statusCode) }
        guard data.count <= 4_000_000 else { throw ExecutionError.tooLarge }; return data
    }
    static func failedJobs(owner:String,repo:String,sha:String,run:Int64,token:String) async throws -> [CIJob] {
        try LocalOperation.inspectGitHub(owner:owner,repo:repo,sha:sha).validate();guard run>0 else{throw ExecutionError.invalidPlan}
        let data=try await request(path:"repos/\(owner)/\(repo)/actions/runs/\(run)/jobs?filter=latest&per_page=100",token:token)
        return try CILogPolicy.failures(JSONDecoder().decode(CIJobReport.self,from:data),run:run,sha:sha)
    }
    static func downloadJobLog(owner:String,repo:String,sha:String,run:Int64,job:Int64,token:String) async throws -> String {
        let jobs=try await failedJobs(owner:owner,repo:repo,sha:sha,run:run,token:token)
        guard jobs.contains(where:{$0.id==job}) else{throw ExecutionError.invalidPlan}
        let url=URL(string:"https://api.github.com/repos/\(owner)/\(repo)/actions/jobs/\(job)/logs")!
        let session=URLSession(configuration:.ephemeral,delegate:NoRedirect(),delegateQueue:nil);defer{session.invalidateAndCancel()}
        var req=URLRequest(url:url,timeoutInterval:30);req.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization");req.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
        let (_,response)=try await session.data(for:req)
        guard let http=response as? HTTPURLResponse,http.statusCode==302,let location=http.value(forHTTPHeaderField:"Location"),let signed=URL(string:location),CILogPolicy.allowedDownload(signed) else{throw ExecutionError.response}
        let download=URLSession(configuration:.ephemeral,delegate:NoRedirect(),delegateQueue:nil);defer{download.invalidateAndCancel()}
        // No token, cookies or redirect forwarding; cap streamed bytes before allocation grows.
        let (stream,reply)=try await download.bytes(for:URLRequest(url:signed,timeoutInterval:60))
        guard (reply as? HTTPURLResponse)?.statusCode==200 else{throw ExecutionError.response}
        var data=Data();for try await byte in stream{try Task.checkCancellation();guard data.count<4_000_000 else{throw ExecutionError.tooLarge};data.append(byte)}
        guard let text=String(data:data,encoding:.utf8) else{throw ExecutionError.response};return CILogPolicy.diagnosticLines(text)
    }
    static func execute(_ op:LocalOperation, bytes:Data?, token:String) async throws -> (String,String?) {
        try op.validate()
        switch op {
        case .inspectFile: throw ExecutionError.invalidPlan
        case .inspectGitHub(let owner,let repo,let sha):
            let data = try await request(path:"repos/\(owner)/\(repo)/actions/runs?head_sha=\(sha)&per_page=100",token:token)
            let runs = try JSONDecoder().decode(GitHubRunReport.self,from:data).workflow_runs.filter{$0.head_sha.lowercased()==sha.lowercased()}
            let text = runs.isEmpty ? "Запуски для этого коммита не найдены." : runs.map{"\($0.name ?? "Workflow"): \($0.status) / \($0.conclusion ?? "нет результата")"}.joined(separator:"\n")
            return (text,nil) // reporting success is not a successful build
        case .watchGitHub(let owner,let repo,let sha,let workflow,let attempts):
            let result=try await CIWatch.poll(sha:sha,attempts:attempts,fetch:{
                let data=try await request(path:"repos/\(owner)/\(repo)/actions/workflows/\(workflow)/runs?head_sha=\(sha)&per_page=100",token:token)
                return try JSONDecoder().decode(CIWatchReport.self,from:data)
            },pause:{try await Task.sleep(nanoseconds:10_000_000_000)})
            switch result {
            case .passed(let id):return ("Выбранный workflow завершился успешно. Run ID: \(id).",nil)
            case .failed(let id,let reason):throw ExecutionError.ciFailed("\(reason) · Run ID: \(id)")
            case .pending:throw ExecutionError.ciTimeout
            }
        case .uploadZIP(let owner,let repo,let branch,let name):
            guard let bytes, bytes.count <= 10_000_000, bytes.starts(with:[0x50,0x4b,0x03,0x04]) else { throw ExecutionError.missingInput }
            // No existing-file SHA is supplied. GitHub rejects overwriting an existing path.
            let data = try JSONSerialization.data(withJSONObject:["message":"Kelvin: upload \(name)","content":bytes.base64EncodedString(),"branch":branch])
            let receipt = try await request(path:"repos/\(owner)/\(repo)/contents/\(name)",token:token,method:"PUT",body:data)
            let sha = try JSONDecoder().decode(GitHubCommitReceipt.self,from:receipt).commit.sha
            guard sha.range(of:"^[a-fA-F0-9]{40}$",options:.regularExpression) != nil else { throw ExecutionError.response }
            return ("GitHub подтвердил коммит. Сборка ещё не проверена.",sha)
        }
    }
}
@MainActor final class LocalExecutor: ObservableObject {
    @Published private(set) var ledger = LocalLedger()
    @Published private(set) var ready = false
    @Published var error: String?
    @Published var handoff: String?
    private let url:URL
    private var active:[UUID:Task<Void,Never>] = [:]
    init() {
        let root=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Kelvin",isDirectory:true)
        url=root.appendingPathComponent("execution.json")
        do { try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.complete]); if FileManager.default.fileExists(atPath:url.path){ ledger=try JSONDecoder().decode(LocalLedger.self,from:Data(contentsOf:url)); ledger.recover() }; try save(ledger); ready=true } catch { self.error="Журнал недоступен. Исходные данные не заменены." }
    }
    private func save(_ value:LocalLedger) throws { try JSONEncoder().encode(value).write(to:url,options:[.atomic,.completeFileProtection]) }
    private func change(_ action:(inout LocalLedger)throws->Void)throws { guard ready else{throw ExecutionError.storage};var next=ledger;try action(&next);try save(next);ledger=next }
    func submit(_ op:LocalOperation, workspace:UUID?, bytes:Data? = nil, followWorkflow:String? = nil, followAttempts:Int = 12) {
        do {
            if let followWorkflow {guard case .uploadZIP(let owner,let repo,_,_)=op else{throw ExecutionError.invalidPlan};try LocalOperation.watchGitHub(owner:owner,repo:repo,sha:String(repeating:"0",count:40),workflow:followWorkflow,attempts:followAttempts).validate()}
            let job=LocalJob(workspace:workspace,operation:op);try change{try $0.add(job)};try change{try $0.update(job.id,.running)}
            active[job.id]=Task { [weak self] in
                guard let self else{return};var background=UIBackgroundTaskIdentifier.invalid
                background=UIApplication.shared.beginBackgroundTask(withName:"Kelvin local job") { [weak self] in Task { @MainActor in self?.cancel(job.id) } }
                defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) };self.active[job.id]=nil }
                do {
                    let result:(String,String?)
                    switch op {case .inspectFile(let name): guard let bytes else{throw ExecutionError.missingInput};result=("\(name) · \(bytes.count) байт. " + (String(data:bytes,encoding:.utf8) != nil ? "UTF-8 текст." : "Двоичный файл."),nil)
                    default: let token=try SecretStore.read(op.credentialID(workspace:workspace)); result=try await GitHubLocal.execute(op,bytes:bytes,token:token) }
                    try Task.checkCancellation();try self.change{try $0.update(job.id,.succeeded,result:result.0,sha:result.1)}
                    if let followWorkflow,let sha=result.1,case .uploadZIP(let owner,let repo,_,_)=op {
                        // Persist the successful write before starting a separate read-only job.
                        self.submit(.watchGitHub(owner:owner,repo:repo,sha:sha,workflow:followWorkflow,attempts:followAttempts),workspace:workspace)
                    } else { await self.notify(job.id) }
                } catch { let state:LocalJob.State = op.writesExternally ? .uncertain : (Task.isCancelled ? .interrupted : .failed);do{try self.change{try $0.update(job.id,state,result:(error as? ExecutionError)?.localizedDescription ?? "Операция не подтверждена. Проверь соединение и доступ.")};await self.notify(job.id)}catch{self.error="Не удалось сохранить итог. Проверь внешний сервис вручную."} }
            }
        } catch { self.error="Не удалось начать операцию. Проверь журнал и параметры." }
    }
    func clearFinished(workspace:UUID?) { do{try change{$0.removeFinished(in:workspace)}}catch{self.error="Не удалось очистить журнал."} }
    func cancel(_ id:UUID){active[id]?.cancel()}
    func requestNotifications() async throws -> Bool {try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.badge])}
    private func notify(_ job:UUID) async {let settings=await UNUserNotificationCenter.current().notificationSettings();guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else{return};let content=UNMutableNotificationContent();content.title="Kelvin";content.body="Задача завершена. Проверь результат в Activity.";content.sound = .default;try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:job.uuidString,content:content,trigger:nil))}
}
