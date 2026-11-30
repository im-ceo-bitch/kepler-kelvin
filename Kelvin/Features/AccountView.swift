import SwiftUI
import AuthenticationServices

struct CloudAccountView:View {
    @Environment(\.dismiss) private var dismiss
    @State private var nonce:String?
    @State private var challengeDate=Date.distantPast
    @State private var info:AccountInfo?
    @State private var status=""
    @State private var busy=false
    @State private var delete=false
    var body:some View{NavigationStack{KelvinSection(title:"Account.",subtitle:"Cloudflare хранит только данные аккаунта и устройства."){
        if AccountAPI.base==nil {ContentUnavailableView("Backend не настроен",systemImage:"cloud.slash",description:Text("Для входа нужна доверенная конфигурация сервера в сборке Kelvin. Локальное приложение доступно без аккаунта."))}
        else if let info {KelvinRow(title:info.name,subtitle:"Аккаунт подтверждён сервером",icon:"person.crop.circle.badge.checkmark");Button("Выйти") {Task{await signout(removeAccount:false)}}.disabled(busy);Button("Удалить облачный аккаунт",role:.destructive){delete=true}.disabled(busy);Text("Локальная память не удаляется при выходе или удалении облачного аккаунта.").font(.footnote).foregroundStyle(.secondary)}
        else{Button("Подготовить защищённый вход"){Task{await challenge()}}.buttonStyle(.bordered).disabled(busy)
            if let nonce,Date().timeIntervalSince(challengeDate)<270{SignInWithAppleButton(.signIn,onRequest:{request in request.nonce=nonce;request.requestedScopes=[]},onCompletion:{result in Task{await complete(result,nonce:nonce)}}).frame(height:48).disabled(busy)}
        }
        if busy{ProgressView()};Text(status).font(.caption).foregroundStyle(.secondary)
    }.toolbar{ToolbarItem(placement:.confirmationAction){Button("Готово"){dismiss()}}}}.task{await refresh()}.confirmationDialog("Удалить аккаунт и регистрацию всех устройств?",isPresented:$delete,titleVisibility:.visible){Button("Удалить",role:.destructive){Task{await signout(removeAccount:true)}};Button("Отмена",role:.cancel){}}}
    private func challenge() async {busy=true;defer{busy=false};do{let c:AccountChallenge=try await AccountAPI.call("v1/challenge",method:"POST",body:[:]);nonce=c.nonce;challengeDate=Date();status=""}catch{status="Не удалось подготовить вход."}}
    private func complete(_ result:Result<ASAuthorization,Error>,nonce:String) async {busy=true;defer{busy=false;self.nonce=nil};do{let auth=try result.get();guard let credential=auth.credential as? ASAuthorizationAppleIDCredential,let bytes=credential.identityToken,let token=String(data:bytes,encoding:.utf8) else{throw DomainError.invalidResponse};let session:AccountSession=try await AccountAPI.call("v1/apple/session",method:"POST",body:["identityToken":token,"nonce":nonce,"deviceName":"iPhone"]);try AccountAPI.persist(session);let me:AccountInfo=try await AccountAPI.call("v1/me",token:session.token);info=me;status="Устройство зарегистрировано"}catch{status="Вход не завершён. Проверь конфигурацию и соединение."}}
    private func refresh() async {guard AccountAPI.base != nil,let session=try? AccountAPI.session() else{return};do{let me:AccountInfo=try await AccountAPI.call("v1/me",token:session.token);info=me}catch{status="Сессия не подтверждена сервером."}}
    private func signout(removeAccount:Bool) async {busy=true;defer{busy=false};do{let session=try AccountAPI.session();let _:AccountResult=try await AccountAPI.call(removeAccount ? "v1/account":"v1/session",method:"DELETE",token:session.token);try SecretStore.remove("cloudflare.session");info=nil;status=removeAccount ? "Облачный аккаунт удалён":"Сессия отозвана"}catch{status="Операция не подтверждена. Попробуй ещё раз."}}
}

// Remote runtime onboarding is separate from the local runtime preference.
// This view only supports a fixed OpenClaw diagnostic until remote execution is audited.
struct RuntimeConnectionPanel: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var nodes:[RuntimeNode]=[]
    @State private var jobs:[RuntimeJob]=[]
    @State private var pair:RuntimePair?
    @State private var pairKind="computer"
    @State private var busy=false
    @State private var status=""
    @State private var revoke:RuntimeNode?
    @State private var confirmPair=false
    @State private var signedIn=false
    private var now:Int {Int(Date().timeIntervalSince1970)}
    var body:some View {
        VStack(alignment:.leading,spacing:14){
            Divider();Text("Подключённые узлы").font(.headline)
            if AccountAPI.base == nil {Text("Cloudflare backend не настроен в этой сборке.").font(.footnote).foregroundStyle(.secondary)}
            else if !signedIn {Text("Для подключения компьютера или VPS войди в Account.").font(.footnote).foregroundStyle(.secondary)}
            else {
                Picker("Тип узла",selection:$pairKind){Text("Компьютер").tag("computer");Text("VPS").tag("vps")}.pickerStyle(.segmented).disabled(busy)
                Button("Создать одноразовый код"){confirmPair=true}.buttonStyle(.borderedProminent).disabled(busy)
                if let p=pair,p.expiresAt>now {
                    VStack(alignment:.leading,spacing:8){Text("Код действует до \(Date(timeIntervalSince1970:Double(p.expiresAt)).formatted(date:.omitted,time:.shortened))").font(.caption);Text(p.code).font(.system(.caption,design:.monospaced)).textSelection(.enabled).privacySensitive();Text("Передай его только своему компьютеру или VPS. В терминале Kelvin Core используй команду pair с адресом своего backend. Не отправляй код в чат.").font(.footnote);Button("Скрыть код"){pair=nil}}.padding(12).background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:16))
                }
                if nodes.isEmpty {Text("Нет зарегистрированных узлов.").foregroundStyle(.secondary).font(.footnote)}
                ForEach(nodes){n in
                    VStack(alignment:.leading,spacing:8){
                        KelvinRow(title:n.name,subtitle:n.label+" · "+(n.revoked_at != nil ? "Доступ отозван":n.available(at:now) ? "Недавно на связи":"Недоступен"),icon:n.kind=="vps" ? "server.rack":"laptopcomputer")
                        if n.revoked_at == nil {HStack{Button("Проверить OpenClaw"){Task{await enqueue(n)}}.buttonStyle(.bordered).disabled(busy || !n.available(at:now));Spacer();Button("Отозвать",role:.destructive){revoke=n}.disabled(busy)}}
                    }.padding(12).background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:16))
                }
                Text("Удалённые проверки").font(.headline)
                ForEach(jobs){j in VStack(alignment:.leading,spacing:6){Text(j.displayState).font(.subheadline.weight(.medium));Text(nodes.first{$0.id==j.node_id}?.name ?? "Узел").font(.caption).foregroundStyle(.secondary);if j.active {Button("Отменить",role:.destructive){Task{await cancel(j)}}.disabled(busy)}}.frame(maxWidth:.infinity,alignment:.leading).padding(10)}
            }
            if busy {ProgressView()};Button("Обновить состояние"){Task{await refresh()}}.disabled(busy || AccountAPI.base == nil)
            if !status.isEmpty {Text(status).font(.caption).foregroundStyle(.secondary)}
            Text("Удалённая версия поддерживает только проверку состояния OpenClaw. Предпочтение среды не переключает автоматически исполнение задач. Пароли, память и файлы не передаются.").font(.footnote).foregroundStyle(.secondary)
        }
        .task{await refresh();while !Task.isCancelled {try? await Task.sleep(for:.seconds(15));guard !Task.isCancelled else{break};if scenePhase == .active {if let p=pair,p.expiresAt<=now{pair=nil};await refresh()}}}
        .onChange(of:scenePhase){_,phase in if phase != .active {pair=nil} else {Task{await refresh()}}}
        .confirmationDialog("Создать код для доверенного устройства?",isPresented:$confirmPair,titleVisibility:.visible){Button("Создать"){Task{await createPair()}};Button("Отмена",role:.cancel){}}
        .confirmationDialog("Отозвать доступ этого узла?",isPresented:Binding(get:{revoke != nil},set:{if !$0{revoke=nil}}),titleVisibility:.visible){Button("Отозвать",role:.destructive){if let n=revoke{revoke=nil;Task{await revokeNode(n)}}};Button("Отмена",role:.cancel){revoke=nil}}
    }
    private func reload(token:String) async throws {let a:RuntimeNodes=try await AccountAPI.call("v1/runtime/nodes",token:token);let b:RuntimeJobs=try await AccountAPI.call("v1/runtime/jobs",token:token);nodes=a.nodes;jobs=b.jobs;signedIn=true}
    private func refresh() async {guard !busy else{return};busy=true;defer{busy=false};do{try await reload(token:AccountAPI.session().token);status=""}catch{nodes=[];jobs=[];pair=nil;signedIn=false;status="Не удалось подтвердить сессию или получить состояние узлов."}}
    private func createPair() async {guard !busy else{return};busy=true;defer{busy=false};pair=nil;do{try await SecretStore.authenticate();let s=try AccountAPI.session();let p:RuntimePair=try await AccountAPI.call("v1/runtime/pair",method:"POST",body:["kind":pairKind],token:s.token);pair=p;status="Код создан."}catch{status="Код не создан."}}
    private func enqueue(_ n:RuntimeNode) async {await mutate("jobs",["jobID":UUID().uuidString.lowercased(),"nodeID":n.id,"kind":"health"])}
    private func cancel(_ j:RuntimeJob) async {await mutate("cancel",["jobID":j.id])}
    private func revokeNode(_ n:RuntimeNode) async {await mutate("revoke",["nodeID":n.id])}
    private func mutate(_ path:String,_ payload:[String:String]) async {guard !busy else{return};busy=true;defer{busy=false};do{let s=try AccountAPI.session();let receipt:RuntimeAccepted=try await AccountAPI.call("v1/runtime/"+path,method:"POST",body:payload,token:s.token);guard receipt.accepted else{throw DomainError.invalidResponse};try await reload(token:s.token);status="Операция подтверждена сервером."}catch{status="Результат не подтверждён. Обнови состояние перед повтором."}}
}
