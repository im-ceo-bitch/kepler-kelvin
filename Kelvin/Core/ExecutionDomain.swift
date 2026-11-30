import Foundation

// Tool plans are typed, not executable model-generated code. Only explicit UI approval can start a task.
enum LocalOperation: Codable, Equatable {
    case inspectFile(name: String)
    case inspectGitHub(owner: String, repo: String, sha: String)
    case watchGitHub(owner: String, repo: String, sha: String, workflow: String, attempts: Int)
    case uploadZIP(owner: String, repo: String, branch: String, name: String)
    static func githubCredentialID(workspace:UUID?,owner:String,repo:String) -> String { "integration.github.\(workspace?.uuidString ?? "personal").\(owner.lowercased())/\(repo.lowercased())" }
    func credentialID(workspace:UUID?) throws -> String {
        switch self {case .inspectFile:throw ExecutionError.invalidPlan;case .inspectGitHub(let o,let r,_),.watchGitHub(let o,let r,_,_,_),.uploadZIP(let o,let r,_,_):return Self.githubCredentialID(workspace:workspace,owner:o,repo:r)}
    }
    var writesExternally: Bool { if case .uploadZIP = self { return true }; return false }
    var title: String {
        switch self {
        case .inspectFile(let name): return "Проверить \(name)"
        case .inspectGitHub(let owner, let repo, _): return "Проверить сборку \(owner)/\(repo)"
        case .watchGitHub(let owner,let repo,_,let workflow,_): return "Отследить \(workflow) · \(owner)/\(repo)"
        case .uploadZIP(let owner, let repo, let branch, let name): return "Загрузить \(name) в \(owner)/\(repo):\(branch)"
        }
    }
    func validate() throws {
        func component(_ s: String) -> Bool { !s.isEmpty && s.count <= 100 && s != "." && s != ".." && s.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil }
        switch self {
        case .inspectFile(let name): guard !name.isEmpty, name.count <= 255, !name.contains("/"), !name.contains("\\") else { throw ExecutionError.invalidPlan }
        case .inspectGitHub(let owner, let repo, let sha): guard component(owner), component(repo), sha.range(of:"^[a-fA-F0-9]{40}$",options:.regularExpression) != nil else { throw ExecutionError.invalidPlan }
        case .watchGitHub(let owner,let repo,let sha,let workflow,let attempts): guard component(owner),component(repo),sha.range(of:"^[a-fA-F0-9]{40}$",options:.regularExpression) != nil,component(workflow),workflow.hasSuffix(".yml") || workflow.hasSuffix(".yaml"),(1...30).contains(attempts) else{throw ExecutionError.invalidPlan}
        case .uploadZIP(let owner, let repo, let branch, let name): guard component(owner), component(repo), component(branch), component(name), name.lowercased().hasSuffix(".zip") else { throw ExecutionError.invalidPlan }
        }
    }
}
enum ExecutionError: LocalizedError {
    case invalidPlan, invalidTransition, missingInput, storage, response, http(Int), tooLarge, ciFailed(String), ciTimeout, invalidTable
    var errorDescription: String? { switch self {
    case .invalidPlan: return "Недопустимые параметры задания."
    case .invalidTransition: return "Недопустимое изменение состояния."
    case .missingInput: return "Выбери исходный файл заново."
    case .storage: return "Не удалось сохранить журнал. Действие остановлено."
    case .response: return "Сервис не подтвердил результат."
    case .http(let code): return "Сервис вернул HTTP \(code)."
    case .tooLarge: return "Превышен допустимый размер файла."
    case .ciFailed(let reason): return "Workflow не прошёл: \(reason)."
    case .ciTimeout: return "Лимит проверок исчерпан. Успех не подтверждён."
    case .invalidTable: return "Нужен корректный CSV с колонками id,amount и уникальными ID."
    } }
}
struct LocalJob: Codable, Equatable, Identifiable {
    enum State: String, Codable { case awaitingApproval, running, succeeded, failed, interrupted, uncertain, cancelled }
    var id = UUID()
    var workspace: UUID?
    var operation: LocalOperation
    private(set) var state: State = .awaitingApproval
    private(set) var updated = Date()
    private(set) var result: String?
    private(set) var commitSHA: String?
    mutating func transition(_ next: State, result: String? = nil, sha: String? = nil) throws {
        let allowed: Bool
        switch (state,next) {
        case (.awaitingApproval,.running),(.awaitingApproval,.cancelled),(.running,.succeeded),(.running,.failed),(.running,.interrupted),(.running,.uncertain),(.running,.cancelled): allowed = true
        default: allowed = false
        }
        guard allowed, !(operation.writesExternally && next == .interrupted) else { throw ExecutionError.invalidTransition }
        state = next; updated = Date(); self.result = result; commitSHA = sha
    }
    mutating func recover() { if state == .running { try? transition(operation.writesExternally ? .uncertain : .interrupted, result: "Приложение было остановлено. Проверь результат перед новым запуском.") } }
}
struct LocalLedger: Codable {
    var jobs: [LocalJob] = []
    mutating func add(_ job: LocalJob) throws { try job.operation.validate(); guard jobs.count < 5000, !jobs.contains(where:{$0.id == job.id}) else { throw ExecutionError.invalidPlan }; jobs.append(job) }
    mutating func update(_ id: UUID, _ next: LocalJob.State, result: String? = nil, sha: String? = nil) throws {
        guard let i = jobs.firstIndex(where:{$0.id == id}) else { throw ExecutionError.invalidPlan }; try jobs[i].transition(next,result:result,sha:sha)
    }
    mutating func recover() { for i in jobs.indices { jobs[i].recover() } }
    mutating func removeFinished(in workspace: UUID?) { jobs.removeAll { $0.workspace == workspace && $0.state != .running && $0.state != .awaitingApproval && $0.state != .uncertain } }
    func scoped(_ workspace: UUID?) -> [LocalJob] { jobs.filter{$0.workspace == workspace}.sorted{$0.updated > $1.updated} }
}
struct RoutineQuestion { let key: String; let title: String }
enum RoutineDiscovery {
    static func next(_ answers: [String:String]) -> RoutineQuestion? {
        let role = (answers["Профессия"] ?? "").lowercased()
        let follow = role.contains("бухгалтер") ? "Как получаешь счета и сверяешь платежи?" : role.contains("предприним") ? "Как обрабатываешь заявки и обращения клиентов?" : "Какая операция повторяется чаще всего?"
        let questions = [RoutineQuestion(key:"Профессия",title:"Чем ты занимаешься?"),RoutineQuestion(key:"Рутина",title:"Как проходит обычный рабочий день?"),RoutineQuestion(key:"Что отнимает время?",title:follow),RoutineQuestion(key:"Инструменты",title:"Какие программы и файлы используешь?"),RoutineQuestion(key:"Окружение",title:"С кем взаимодействуешь и от кого зависят рабочие задачи?"),RoutineQuestion(key:"Частота и время",title:"Сколько раз в неделю повторяется эта операция и сколько времени занимает?"),RoutineQuestion(key:"Цели",title:"На что хочешь высвободить время?"),RoutineQuestion(key:"Стиль общения",title:"Какие ответы тебе удобнее: короткие или подробные?"),RoutineQuestion(key:"Границы автоматизации",title:"Что Kelvin может делать сам, а что только после подтверждения?")]
        return questions.first{(answers[$0.key] ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
    }
    static func suggestions(_ answers: [String:String]) -> [String] {
        let all = answers.values.joined(separator:" ").lowercased()
        var result: [String] = []
        if all.contains("github") || all.contains("гитхаб") { result.append("Загрузка ZIP и проверка конкретного запуска GitHub Actions — доступна через Activity.") }
        if ["excel","таблиц","документ","счета","файл"].contains(where: {all.contains($0)}) { result.append("Начни с локальной сверки двух CSV (id, amount) в Activity. Полноценное редактирование Excel пока не подключено.") }
        if ["instagram","инстаграм","клиент"].contains(where: {all.contains($0)}) { result.append("Кандидат на автоматизацию: типовые ответы клиентам. Отправка через Meta пока не подключена.") }
        return result
    }
}

/// A model proposal can only populate a form; it never grants permission or starts execution.
struct ToolProposal: Decodable {
    enum Kind: String, Decodable { case file, upload, ci }
    let kind: Kind
    let owner: String
    let repo: String
    let branch: String
    let sha: String
    static let instructions = """
    Ты планировщик Kelvin. Предложи только один из доступных инструментов: file (проверка метаданных выбранного файла), upload (загрузка выбранного ZIP в корень GitHub), ci (проверка запусков GitHub по полному SHA). Верни исключительно JSON с ключами kind, owner, repo, branch, sha (строки). Не угадывай владельца, репозиторий, ветку или SHA: неизвестные значения оставляй пустыми. Не запрашивай пароли, ключи или файлы. Не утверждай, что действие выполнено. Если задача не соответствует инструментам, верни {\"kind\":\"unsupported\",\"owner\":\"\",\"repo\":\"\",\"branch\":\"\",\"sha\":\"\"}.
    """
    static func parse(_ text:String) throws -> ToolProposal {
        guard text.utf8.count <= 4000,let data=text.data(using:.utf8),let raw=try JSONSerialization.jsonObject(with:data) as? [String:String],Set(raw.keys)==Set(["kind","owner","repo","branch","sha"]) else{throw ExecutionError.invalidPlan}
        let proposal=try JSONDecoder().decode(ToolProposal.self,from:data)
        for field in [proposal.owner,proposal.repo,proposal.branch,proposal.sha] { guard field.count <= 100, field.isEmpty || (field != "." && field != ".." && field.range(of:"^[A-Za-z0-9_.-]+$",options:.regularExpression) != nil) else {throw ExecutionError.invalidPlan} }
        if !proposal.sha.isEmpty {guard proposal.sha.range(of:"^[a-fA-F0-9]{40}$",options:.regularExpression) != nil else{throw ExecutionError.invalidPlan}}
        return proposal
    }
}


// A successful upload, an unrelated CI run, a skipped run, and a completed failing run
// are never treated as a successful build. Use the explicitly chosen workflow endpoint.
struct CIRun: Decodable, Equatable {
    let id: Int64
    let run_attempt: Int
    let head_sha: String
    let status: String
    let conclusion: String?
}
struct CIWatchReport: Decodable { let workflow_runs: [CIRun]; let total_count: Int }
enum CIWatch {
    enum Outcome: Equatable { case pending, passed(Int64), failed(Int64,String) }
    static func evaluate(_ report: CIWatchReport, sha: String) throws -> Outcome {
        guard report.total_count <= report.workflow_runs.count else { throw ExecutionError.response }
        let runs=report.workflow_runs.filter{$0.head_sha.lowercased()==sha.lowercased()}
        guard let newest=runs.max(by:{($0.id,$0.run_attempt)<($1.id,$1.run_attempt)}) else{return .pending}
        guard newest.id>0,newest.run_attempt>0 else{throw ExecutionError.response}
        guard newest.status=="completed" else{return .pending}
        if newest.conclusion=="success" {return .passed(newest.id)}
        let allowed=["failure","cancelled","timed_out","action_required","neutral","skipped","stale","startup_failure"]
        guard let conclusion=newest.conclusion,allowed.contains(conclusion) else{throw ExecutionError.response}
        return .failed(newest.id,conclusion)
    }
    static func poll(sha:String,attempts:Int,fetch:() async throws -> CIWatchReport,pause:() async throws -> Void) async throws -> Outcome {
        guard (1...30).contains(attempts) else{throw ExecutionError.invalidPlan}
        for i in 0..<attempts {
            try Task.checkCancellation()
            let value=try evaluate(await fetch(),sha:sha)
            if value != .pending {return value}
            if i+1<attempts {try await pause()}
        }
        return .pending
    }
}

// Deliberately narrow accounting tool: UTF-8 CSV with two columns, unique IDs,
// decimal amounts, no currency conversion or implicit tolerance. Never edits source files.
struct CSVReconciliation: Equatable {
    struct Difference: Equatable { let id: String; let left: Decimal?; let right: Decimal? }
    let compared: Int
    let differences: [Difference]
    static func parse(_ data:Data) throws -> [String:Decimal] {
        guard data.count<=2_000_000, var text=String(data:data,encoding:.utf8) else{throw ExecutionError.invalidTable}
        if text.hasPrefix("\u{feff}"){text.removeFirst()}
        text=text.replacingOccurrences(of:"\r\n",with:"\n")
        var lines=text.components(separatedBy:"\n");if lines.last==""{lines.removeLast()}
        guard lines.first=="id,amount",lines.count>1,lines.count<=20001 else{throw ExecutionError.invalidTable}
        var result:[String:Decimal]=[:]
        for line in lines.dropFirst(){
            let fields=line.components(separatedBy:",")
            guard fields.count==2,fields[0].range(of:"^[A-Za-z0-9_.-]{1,80}$",options:.regularExpression) != nil, result[fields[0]]==nil,fields[1].range(of:"^-?[0-9]{1,15}(\\.[0-9]{1,6})?$",options:.regularExpression) != nil,let amount=Decimal(string:fields[1],locale:Locale(identifier:"en_US_POSIX")) else{throw ExecutionError.invalidTable}
            result[fields[0]]=amount
        }
        return result
    }
    static func compare(_ left:Data,_ right:Data)throws -> Self {
        let a=try parse(left),b=try parse(right),keys=Set(a.keys).union(b.keys).sorted()
        return Self(compared:keys.count,differences:keys.compactMap{a[$0]==b[$0] ? nil : Difference(id:$0,left:a[$0],right:b[$0])})
    }
}

struct CIJob: Decodable, Identifiable {
    let id: Int64
    let run_id: Int64
    let head_sha: String
    let name: String
    let status: String
    let conclusion: String?
}
struct CIJobReport: Decodable { let total_count:Int; let jobs:[CIJob] }
enum CILogPolicy {
    static func failures(_ report:CIJobReport,run:Int64,sha:String)throws->[CIJob] {
        guard run>0,report.total_count<=report.jobs.count else{throw ExecutionError.response}
        return report.jobs.filter{$0.id>0 && $0.run_id==run && $0.head_sha.lowercased()==sha.lowercased() && $0.status=="completed" && $0.conclusion=="failure"}
    }
    // GitHub returns a short-lived signed redirect. Never forward the GitHub credential.
    static func allowedDownload(_ url:URL)->Bool {
        guard url.scheme=="https",url.user==nil,url.password==nil,url.port==nil || url.port==443,let host=url.host?.lowercased() else{return false}
        return host.hasSuffix(".actions.githubusercontent.com") || host.hasSuffix(".blob.core.windows.net")
    }
    static func diagnosticLines(_ text:String)->String {
        let deny=["password","authorization","bearer ","token","secret","api_key","api-key","private key","ghp_","github_pat_","sk-","cookie","-----begin","https://","http://"]
        return String(text.components(separatedBy:.newlines).filter{line in
            let lower=line.lowercased();return line.utf8.count<=1500 && (lower.contains("error:") || lower.contains("fatal error") || lower.contains("failed")) && !deny.contains(where:lower.contains)
        }.suffix(80).joined(separator:"\n").prefix(12000))
    }
}


// Model can suggest a public address, not arbitrary JS, a POST, or credential-bearing URLs.
enum BrowserPolicy {
    static func safe(_ url:URL)->Bool {url.scheme=="https" && url.user==nil && url.password==nil && url.host != nil && (url.port==nil || url.port==443)}
    static func proposal(_ text:String)->URL? {
        let value=text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard value.utf8.count<=2048,!value.contains(where:{$0.isWhitespace}),let url=URL(string:value),safe(url),url.query==nil,url.fragment==nil,let host=url.host,host.contains("."),!host.hasSuffix(".local"),!host.hasSuffix(".localhost"),host.range(of:"^[A-Za-z0-9.-]+$",options:.regularExpression) != nil,host.rangeOfCharacter(from:.letters) != nil else{return nil}
        return url
    }
}

// Account-scoped remote diagnostics. No memory, credentials, file contents or prompts.
struct RuntimeNode: Codable, Identifiable, Equatable {
    var id:String; var name:String; var kind:String; var seen_at:Int; var expires_at:Int; var revoked_at:Int?
    func available(at now:Int)->Bool { revoked_at == nil && expires_at > now && seen_at > now-120 && seen_at <= now+60 }
    var label:String {kind == "vps" ? "VPS" : "Computer"}
}
struct RuntimeJob: Codable, Identifiable, Equatable {
    var id:String;var node_id:String;var kind:String;var state:String;var created_at:Int;var expires_at:Int;var result:String?
    var active:Bool {state == "queued" || state == "running"}
    var displayState:String {switch state {case "queued":return "В очереди";case "running":return "Проверяется";case "succeeded":return result == "healthy" ? "Узел сообщил: OpenClaw доступен" : "Результат не подтверждён";case "failed":return "Диагностика не пройдена";case "cancelled":return "Отменено";case "expired":return "Истёк срок выполнения";default:return "Неизвестное состояние"}}
}
struct RuntimeNodes: Codable {var nodes:[RuntimeNode]}
struct RuntimeJobs: Codable {var jobs:[RuntimeJob]}
struct RuntimePair: Codable {var code:String;var expiresAt:Int}
struct RuntimeAccepted: Codable {var accepted:Bool}
