import SwiftUI
import UniformTypeIdentifiers

extension UTType { static let kelvinMemory = UTType(exportedAs:"com.kepler.kelvin.memory",conformingTo:.zip) }
struct MemoryDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.kelvinMemory,.json] }
    var data: Data
    init(data:Data) { self.data=data }
    init(configuration:ReadConfiguration) throws { guard let bytes=configuration.file.regularFileContents else {throw DomainError.invalidArchive};data=bytes }
    func fileWrapper(configuration:WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents:data) }
}
struct RootView: View {
    @EnvironmentObject private var store: KelvinStore
    @EnvironmentObject private var executor: LocalExecutor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page:KelvinPage = .home
    @State private var menu=false
    @State private var currentChat:UUID?
    @State private var draft=""
    @State private var search=""
    @State private var showArchived=false
    @State private var memorySearch=""
    @State private var sheet:Sheet?
    @State private var confirmSend=false
    @State private var confirmImport=false
    @State private var importData:Data?
    @State private var fileImport=false
    @State private var fileExport=false
    @State private var attach=false
    @State private var attachment=""
    @State private var document=MemoryDocument(data:Data())
    @State private var deleteChat:UUID?
    @State private var deleteWorkspace:UUID?
    @State private var deleteMemory:UUID?
    enum Sheet:String,Identifiable {case onboarding,workspace,memory,model,vault,voice,account,icloud;var id:String{rawValue}}
    var body:some View {
        VStack(spacing:0) {
            header
            if !store.ready { ContentUnavailableView("Хранилище недоступно",systemImage:"lock.shield",description:Text("Перезапусти приложение после разблокировки iPhone.")) }
            else if menu { sidebar }
            else { content }
        }
        .background(Color(uiColor:.systemBackground))
        .preferredColorScheme(store.archive.preferences.appearance == "system" ? nil : store.archive.preferences.appearance == "light" ? .light : .dark)
        .sheet(item:$sheet) { item in sheetContent(item) }
        .onAppear { if store.ready && !store.archive.preferences.onboarded { sheet = .onboarding } }
        .onChange(of:executor.handoff){_,value in if value != nil {sheet=nil;navigate(.activity)}}
        .alert("Kelvin",isPresented:Binding(get:{store.error != nil},set:{if !$0 {store.error=nil}})) { Button("OK",role:.cancel){store.error=nil} } message:{Text(store.error ?? "")}
        .confirmationDialog("Отправить запрос в \(store.provider.rawValue)?",isPresented:$confirmSend,titleVisibility:.visible) { Button("Отправить") { send() };Button("Отмена",role:.cancel){} } message:{Text("Сервис получит текущий запрос, часть истории выбранного диалога и только явно разрешённые релевантные записи памяти. Возможны расходы API.")}
        .confirmationDialog("Заменить локальную память импортом?",isPresented:$confirmImport,titleVisibility:.visible) { Button("Заменить",role:.destructive){if let data=importData {do{try store.importData(data);currentChat=nil}catch{store.error=error.localizedDescription}};importData=nil};Button("Отмена",role:.cancel){importData=nil} } message:{Text("Сначала экспортируй резервную копию. Пароли и подключения не импортируются.")}
        .confirmationDialog("Удалить диалог?",isPresented:Binding(get:{deleteChat != nil},set:{if !$0{deleteChat=nil}}),titleVisibility:.visible){Button("Удалить",role:.destructive){if let id=deleteChat{store.change{$0.conversations.removeAll{$0.id==id}};if currentChat==id{currentChat=nil}};deleteChat=nil};Button("Отмена",role:.cancel){deleteChat=nil}}
        .confirmationDialog("Удалить пространство и все его диалоги и записи памяти?",isPresented:Binding(get:{deleteWorkspace != nil},set:{if !$0{deleteWorkspace=nil}}),titleVisibility:.visible){Button("Удалить",role:.destructive){if let id=deleteWorkspace{store.change{$0.deleteWorkspace(id)};if store.selectedWorkspace==id{store.selectedWorkspace=nil;currentChat=nil}};deleteWorkspace=nil};Button("Отмена",role:.cancel){deleteWorkspace=nil}}
        .confirmationDialog("Удалить запись памяти?",isPresented:Binding(get:{deleteMemory != nil},set:{if !$0{deleteMemory=nil}}),titleVisibility:.visible){Button("Удалить",role:.destructive){if let id=deleteMemory{store.change{$0.memories.removeAll{$0.id==id}}};deleteMemory=nil};Button("Отмена",role:.cancel){deleteMemory=nil}}
        .fileImporter(isPresented:$fileImport,allowedContentTypes:[.kelvinMemory,.json]) { result in
            do { let url=try result.get();let granted=url.startAccessingSecurityScopedResource();defer{if granted{url.stopAccessingSecurityScopedResource()}};guard ((try url.resourceValues(forKeys:[.fileSizeKey])).fileSize ?? Int.max) <= 25_000_000 else{throw DomainError.tooLarge};importData=try Data(contentsOf:url);confirmImport=true }catch{store.error=error.localizedDescription}
        }
        .fileImporter(isPresented:$attach,allowedContentTypes:[.plainText,.json,.commaSeparatedText]){ result in
            do {let url=try result.get();let granted=url.startAccessingSecurityScopedResource();defer{if granted{url.stopAccessingSecurityScopedResource()}};guard ((try url.resourceValues(forKeys:[.fileSizeKey])).fileSize ?? Int.max) <= 32_000 else{throw DomainError.tooLarge};let data=try Data(contentsOf:url);guard let text=String(data:data,encoding:.utf8),text.count<=8000 else{throw DomainError.tooLarge};attachment="\n\nВложение (\(url.lastPathComponent)):\n\(text)"}catch{store.error=error.localizedDescription}
        }
        .fileExporter(isPresented:$fileExport,document:document,contentType:.kelvinMemory,defaultFilename:"kelvin-memory.kelvin"){ result in if case .failure = result {store.error="Экспорт не завершён."} }
    }
    private var header:some View {
        HStack {
            KelvinIcon(name:menu ? "xmark":"line.3.horizontal",label:"Меню") {withAnimation(reduceMotion ? nil : .easeInOut(duration:0.2)){menu.toggle()}}
            Spacer();Button{navigate(.home)}label:{Text("kelvin.").font(.system(size:32,weight:.semibold)).tracking(-1.8)}.buttonStyle(.plain);Spacer()
            KelvinIcon(name:"square.and.pencil",label:"Новый диалог"){currentChat=nil;draft="";attachment="";navigate(.home)}
        }.padding(.horizontal,16).padding(.vertical,8)
    }
    private var sidebar:some View {
        ScrollView {VStack(alignment:.leading,spacing:8){
            Text("YOUR INTELLIGENCE").font(.caption2).tracking(2).foregroundStyle(.secondary).padding(.horizontal,12)
            ForEach(KelvinPage.allCases){p in Button{navigate(p)}label:{HStack(spacing:14){Image(systemName:p.icon).frame(width:28);Text(p.title);Spacer();if page==p{Image(systemName:"checkmark")}}.padding(14).background(.primary.opacity(page==p ? 0.09:0),in:RoundedRectangle(cornerRadius:16))}.buttonStyle(.plain)}
            Divider();Text("ТЕКУЩЕЕ ПРОСТРАНСТВО").font(.caption2).foregroundStyle(.secondary);Text(workspaceName).font(.headline)
            ForEach(chats.prefix(6)){c in Button{currentChat=c.id;navigate(.conversations)}label:{Label(c.title,systemImage:c.pinned ? "pin":"bubble.left").lineLimit(1).padding(8)}.buttonStyle(.plain)}
        }.padding(18)}
    }
    private func navigate(_ p:KelvinPage){withAnimation(reduceMotion ? nil : .easeInOut(duration:0.2)){page=p;menu=false}}
    private var workspaceName:String {store.archive.workspaces.first{$0.id==store.selectedWorkspace}?.name ?? "Личное"}
    private var chats:[Conversation] {store.archive.conversations.filter{$0.workspace==store.selectedWorkspace && ($0.archived ?? false)==showArchived}.sorted{a,b in a.pinned==b.pinned ? a.modified>b.modified : a.pinned && !b.pinned}}
    @ViewBuilder private var content:some View {
        switch page {
        case .home:home
        case .conversations:conversations
        case .discover:discover
        case .activity:activity
        case .workspaces:workspaces
        case .connections:connections
        case .memory:memory
        case .vault:vault
        case .personal:personal
        case .infrastructure:infrastructure
        case .browser:BrowserWorkspace()
        }
    }
    private var home:some View {
        VStack(spacing:12){
            GeometryReader{g in ScrollView{VStack(spacing:16){
                KelvinSphere(active:store.busy != nil).frame(width:210,height:210)
                Text("Я здесь.").font(.system(size:38,weight:.medium)).tracking(-1)
                Text("Чем могу помочь?").foregroundStyle(.secondary)
                Button{navigate(.discover)}label:{Text("Что можно облегчить?").font(.subheadline.weight(.medium)).padding(12).background(.primary.opacity(0.08),in:Capsule())}.buttonStyle(.plain)
                Text("\(workspaceName) · \(store.provider.rawValue)").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity).frame(minHeight:max(0,g.size.height))}.scrollIndicators(.hidden)}
            composer
        }
    }
    private var composer:some View {
        VStack(spacing:5){
            if !attachment.isEmpty{HStack{Label("Текстовое вложение",systemImage:"doc.text");Spacer();Button("Убрать"){attachment=""}}.font(.caption).padding(.horizontal,20)}
            HStack(spacing:8){
                KelvinIcon(name:"plus",label:"Прикрепить текстовый файл"){attach=true}
                TextField("Спроси Kelvin…",text:$draft,axis:.vertical).lineLimit(1...4)
                if store.busy != nil{KelvinIcon(name:"stop.fill",label:"Остановить ответ"){store.stop()}}
                else if draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty{KelvinIcon(name:"waveform",label:"Голос"){sheet = .voice}}
                else{KelvinIcon(name:"arrow.up",label:"Отправить"){confirmSend=true}}
            }.padding(8).background(.thinMaterial,in:RoundedRectangle(cornerRadius:28)).padding(.horizontal,12).padding(.bottom,8)
        }
    }
    private func send(){if currentChat==nil || page == .home{currentChat=store.createChat()};guard let id=currentChat else{return};let text=draft+attachment;store.send(id,text:text);if store.busy==id{draft="";attachment=""};navigate(.conversations)}
    @ViewBuilder private var conversations:some View {
        if let id=currentChat,let c=store.chat(id),c.workspace==store.selectedWorkspace {
            VStack(spacing:8){HStack{Button{currentChat=nil}label:{Label("Диалоги",systemImage:"chevron.left")};Spacer();Text(c.title).lineLimit(1).font(.subheadline)}.padding(.horizontal,16)
                ScrollViewReader{proxy in ScrollView{LazyVStack(alignment:.leading,spacing:20){ForEach(c.messages){m in VStack(alignment:.leading,spacing:7){Text(m.role == .assistant ? "kelvin.":"Вы").font(.caption.weight(.semibold)).foregroundStyle(.secondary);Text(m.text.isEmpty ? "…":m.text).textSelection(.enabled);if m.incomplete{Text(store.busy==id ? "Генерация…":"Ответ не завершён").font(.caption).foregroundStyle(.secondary)}}.padding(14).frame(maxWidth:.infinity,alignment:.leading).background(.primary.opacity(m.role == .user ? 0.07:0),in:RoundedRectangle(cornerRadius:18)).id(m.id)};Color.clear.frame(height:1).id("bottom")}.padding(16)}.onChange(of:c.messages.last?.text){_,_ in proxy.scrollTo("bottom",anchor:.bottom)}}
                composer
            }
        } else {
            KelvinSection(title:"Conversations.",subtitle:workspaceName){
                TextField("Поиск по диалогам",text:$search).textFieldStyle(.roundedBorder)
                Toggle("Архив",isOn:$showArchived)
                Button{currentChat=nil;navigate(.home)}label:{KelvinRow(title:"Новый диалог",subtitle:"Начать разговор",icon:"plus")}.buttonStyle(.plain)
                ForEach(chats.filter{search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.messages.contains{$0.text.localizedCaseInsensitiveContains(search)}}){c in HStack{Button{currentChat=c.id}label:{KelvinRow(title:c.title,subtitle:c.modified.formatted(date:.abbreviated,time:.shortened),icon:c.pinned ? "pin":"bubble.left")}.buttonStyle(.plain);Menu{Button(c.pinned ? "Открепить":"Закрепить"){store.change{a in if let i=a.conversations.firstIndex(where:{$0.id==c.id}){a.conversations[i].pinned.toggle()}}};Button(c.archived == true ? "Восстановить":"Архивировать"){store.change{a in if let i=a.conversations.firstIndex(where:{$0.id==c.id}){a.conversations[i].archived = !(c.archived ?? false)}}}.disabled(store.busy==c.id);Button("Удалить",role:.destructive){deleteChat=c.id}.disabled(store.busy==c.id)}label:{Image(systemName:"ellipsis").padding(10)}}}
                if chats.isEmpty{ContentUnavailableView("Нет диалогов",systemImage:"bubble.left.and.bubble.right")}
            }
        }
    }
    private var discover:some View {DiscoveryInterview()}
    private var activity:some View {ExecutionView()}
    private var workspaces:some View{KelvinSection(title:"Workspaces.",subtitle:"Диалоги и память разделяются по пространствам."){
        Button{store.selectedWorkspace=nil;currentChat=nil;draft="";attachment=""}label:{KelvinRow(title:"Личное",subtitle:store.selectedWorkspace==nil ? "Выбрано":"Персональное пространство",icon:"person.crop.circle")}.buttonStyle(.plain).disabled(store.busy != nil)
        ForEach(store.archive.workspaces){w in HStack{Button{store.selectedWorkspace=w.id;currentChat=nil;draft="";attachment=""}label:{KelvinRow(title:w.name,subtitle:store.selectedWorkspace==w.id ? "Выбрано":"Рабочее пространство",icon:"square.stack")}.buttonStyle(.plain);Button(role:.destructive){deleteWorkspace=w.id}label:{Image(systemName:"trash")}}.disabled(store.busy != nil)}
        Button{sheet = .workspace}label:{KelvinRow(title:"Добавить пространство",subtitle:"Компания или проект",icon:"plus")}.buttonStyle(.plain)
    }}
    private var connections:some View{KelvinSection(title:"Connections.",subtitle:"Собственные API-ключи. Подписки ChatGPT и Claude не равны API-доступу."){
        ForEach(Provider.allCases){p in Button{store.choose(p);sheet = .model}label:{KelvinRow(title:p.rawValue,subtitle:store.provider==p ? "Выбранный провайдер":"Настроить модель",icon:"sparkle")}.buttonStyle(.plain).disabled(store.busy != nil)}
        Button{navigate(.infrastructure)}label:{KelvinRow(title:"Infrastructure",subtitle:"iPhone · Mac · VPS",icon:"server.rack")}.buttonStyle(.plain)
    }}
    private var memory:some View{KelvinSection(title:"Memory.",subtitle:"\(workspaceName) · Контекст принадлежит тебе."){
        Toggle("Разрешить выборочный контекст моделям",isOn:Binding(get:{store.archive.preferences.shareMemory},set:{v in store.settings{$0.shareMemory=v}}))
        Button{sheet = .memory}label:{KelvinRow(title:"Добавить запись",subtitle:"Предпочтения, цели, рутина",icon:"plus")}.buttonStyle(.plain)
        TextField("Поиск по памяти",text:$memorySearch).textFieldStyle(.roundedBorder)
        ForEach(store.archive.memories.filter{$0.workspace==store.selectedWorkspace && (memorySearch.isEmpty || $0.text.localizedCaseInsensitiveContains(memorySearch) || $0.category.localizedCaseInsensitiveContains(memorySearch))}){r in VStack(alignment:.leading,spacing:9){Text(r.category).font(.caption).foregroundStyle(.secondary);Text(r.text);Text(r.source+" · "+r.modified.formatted(date:.abbreviated,time:.omitted)).font(.caption2).foregroundStyle(.secondary);Toggle("Передавать модели при необходимости",isOn:Binding(get:{store.archive.memories.first{$0.id==r.id}?.shareWithModel ?? false},set:{v in store.change{a in if let i=a.memories.firstIndex(where:{$0.id==r.id}){a.memories[i].shareWithModel=v}}}));HStack{Button("Изменить"){memoryEdit=r;sheet = .memory};Spacer();Button("Удалить",role:.destructive){deleteMemory=r.id}}}.padding(14).background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:18))}
        Button{do{document=MemoryDocument(data:try store.exportData());fileExport=true}catch{store.error=error.localizedDescription}}label:{KelvinRow(title:"Экспорт всей памяти",subtitle:".kelvin · Файлы / iCloud Drive · без Vault",icon:"square.and.arrow.up")}.buttonStyle(.plain).disabled(store.busy != nil)
        Button{fileImport=true}label:{KelvinRow(title:"Импорт",subtitle:"Заменить память из резервной копии",icon:"square.and.arrow.down")}.buttonStyle(.plain).disabled(store.busy != nil)
        Button{sheet = .icloud}label:{KelvinRow(title:"iCloud",subtitle:"Управление облачной копией",icon:"icloud")}.buttonStyle(.plain)
        Text("Экспорт включает личные сведения и историю всех пространств. Автоматическая фоновая iCloud-синхронизация ещё не реализована.").font(.footnote).foregroundStyle(.secondary)
    }}
    @State private var memoryEdit:MemoryRecord?
    private var vault:some View{KelvinSection(title:"Vault.",subtitle:"Секреты не включаются в экспорт и контекст модели."){
        Button{sheet = .vault}label:{KelvinRow(title:"Разблокировать Vault",subtitle:"Face ID или код устройства",icon:"lock.shield")}.buttonStyle(.plain)
        Text("Vault хранит ключи моделей и вручную сохранённые пароли. Вход в сайты выполняется в официальной форме сервиса. Автоматическое использование сохранённых паролей пока недоступно.").font(.footnote).foregroundStyle(.secondary)
    }}
    private var personal:some View{KelvinSection(title:"Personal.",subtitle:"Интеллект, созданный вокруг тебя."){
        TextField("Имя",text:Binding(get:{store.archive.preferences.name},set:{v in store.settings{$0.name=v}})).textFieldStyle(.roundedBorder)
        TextField("Стиль общения",text:Binding(get:{store.archive.preferences.tone},set:{v in store.settings{$0.tone=v}})).textFieldStyle(.roundedBorder)
        Picker("Оформление",selection:Binding(get:{store.archive.preferences.appearance},set:{v in store.settings{$0.appearance=v}})){Text("Тёмное").tag("dark");Text("Светлое").tag("light");Text("Системное").tag("system")}.pickerStyle(.segmented)
        Button{navigate(.memory)}label:{KelvinRow(title:"Memory",subtitle:"Редактирование и экспорт",icon:"brain")}.buttonStyle(.plain)
        Button{navigate(.vault)}label:{KelvinRow(title:"Vault",subtitle:"Защищённые подключения",icon:"lock")}.buttonStyle(.plain)
        Button{navigate(.infrastructure)}label:{KelvinRow(title:"Infrastructure",subtitle:"Выбор вычислительной среды",icon:"server.rack")}.buttonStyle(.plain)
        Button{sheet = .account}label:{KelvinRow(title:"Account",subtitle:"Опциональный аккаунт Kelvin",icon:"person.crop.circle")}.buttonStyle(.plain)
        Button{sheet = .onboarding}label:{KelvinRow(title:"Первый запуск",subtitle:"Настроить заново",icon:"arrow.counterclockwise")}.buttonStyle(.plain)
    }}
    private var infrastructure:some View{KelvinSection(title:"Infrastructure.",subtitle:"Выбор предпочтительной среды и подключение доверенных узлов."){
        ForEach(["iPhone","Computer","VPS"],id:\.self){r in Button{store.settings{$0.runtime=r}}label:{KelvinRow(title:r,subtitle:store.archive.preferences.runtime==r ? "Предпочтительная среда":"Не выбрано",icon:r=="iPhone" ? "iphone":r=="Computer" ? "laptopcomputer":"server.rack")}.buttonStyle(.plain)}
        RuntimeConnectionPanel()
    }}
    @ViewBuilder private func sheetContent(_ item:Sheet)->some View {
        switch item {
        case .onboarding:OnboardingView()
        case .workspace:WorkspaceEditor()
        case .memory:MemoryEditor(record:memoryEdit).onDisappear{memoryEdit=nil}
        case .model:ModelEditor()
        case .vault:VaultEditor()
        case .voice:VoiceSession()
        case .account:CloudAccountView()
        case .icloud:CloudMemoryView()
        }
    }
}
