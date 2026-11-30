import SwiftUI

struct WorkspaceEditor:View {
    @EnvironmentObject var store:KelvinStore;@Environment(\.dismiss) var dismiss;@State private var name=""
    var body:some View{NavigationStack{Form{TextField("Название",text:$name)}.navigationTitle("Пространство").toolbar{ToolbarItem(placement:.cancellationAction){Button("Отмена"){dismiss()}};ToolbarItem(placement:.confirmationAction){Button("Создать"){let n=name.trimmingCharacters(in:.whitespacesAndNewlines);guard !n.isEmpty else{return};store.change{$0.workspaces.append(Workspace(name:n))};dismiss()}.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)}}}}
}
struct MemoryEditor:View {
    @EnvironmentObject var store:KelvinStore;@Environment(\.dismiss) var dismiss
    let record:MemoryRecord?;@State private var text="";@State private var category="Личное"
    var body:some View{NavigationStack{Form{TextField("Категория",text:$category);TextEditor(text:$text).frame(minHeight:150);Text("Не сохраняй пароли в памяти.").font(.footnote);if let history=record?.revisions,!history.isEmpty{Section("Предыдущие версии"){ForEach(Array(history.reversed().enumerated()),id:\.offset){entry in Button{ text=entry.element.text;category=entry.element.category }label:{VStack(alignment:.leading){Text(entry.element.text).lineLimit(3);Text(entry.element.date.formatted()).font(.caption).foregroundStyle(.secondary)}}}}}}.navigationTitle("Memory").toolbar{ToolbarItem(placement:.cancellationAction){Button("Отмена"){dismiss()}};ToolbarItem(placement:.confirmationAction){Button("Сохранить"){store.change{a in if let record,let i=a.memories.firstIndex(where:{$0.id==record.id}){var history=a.memories[i].revisions ?? [];history.append(MemoryRevision(text:a.memories[i].text,category:a.memories[i].category,date:a.memories[i].modified));a.memories[i].revisions=Array(history.suffix(20));a.memories[i].text=text;a.memories[i].category=category;a.memories[i].modified=Date();a.memories[i].shareWithModel=false}else{a.memories.append(MemoryRecord(workspace:store.selectedWorkspace,category:category,text:text))}};dismiss()}.disabled(text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)}}.onAppear{if let record{text=record.text;category=record.category}}}}
}
struct ModelEditor:View {
    @EnvironmentObject var store:KelvinStore;@Environment(\.dismiss) var dismiss;@State private var key="";@State private var status="";@State private var unlocked=false
    @Environment(\.scenePhase) private var phase
    var body:some View{NavigationStack{Form{Section(store.provider.rawValue){TextField(store.provider.example,text:$store.model).autocorrectionDisabled().textInputAutocapitalization(.never);if unlocked{SecureField("Новый API-ключ",text:$key).textInputAutocapitalization(.never).autocorrectionDisabled();Button("Сохранить ключ"){do{try SecretStore.set(key,id:"provider.\(store.provider.id)");key="";status="Ключ сохранён локально"}catch{status=error.localizedDescription}}.disabled(key.isEmpty);Button("Удалить ключ",role:.destructive){do{try SecretStore.remove("provider.\(store.provider.id)");status="Ключ удалён"}catch{status=error.localizedDescription}}}else{Button("Разблокировать управление ключом"){Task{do{try await SecretStore.authenticate();unlocked=true}catch{status="Доступ не предоставлен"}}}};Text(status).font(.caption)};Text("Ключ используется только в HTTPS-запросах к \(store.provider.host). Сохранение ключа не подтверждает доступность модели.").font(.footnote)}.navigationTitle("Model").toolbar{ToolbarItem(placement:.confirmationAction){Button("Готово"){store.saveModel();dismiss()}}}}.onDisappear{key="";unlocked=false}.onChange(of:phase){_,v in if v == .background{key="";unlocked=false}}}
}
struct VaultEditor:View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var phase
    @State private var unlocked=false
    @State private var status=""
    @State private var shown=""
    @State private var selected:Provider?
    @State private var credentials:[VaultLabel]=[]
    @State private var edit:VaultCredential?
    @State private var editing=false
    @State private var removal:UUID?
    @State private var reveal=false
    struct VaultLabel:Identifiable {let id:UUID;let name:String}
    var body:some View {
        NavigationStack {
            Form {
                if unlocked {
                    Section("Сервисы") {
                        ForEach(credentials){item in Button{open(item.id)}label:{Label(item.name,systemImage:"lock.shield")}}
                        Button{edit=VaultCredential(id:UUID(),service:"",login:"",secret:"");editing=true}label:{Label("Добавить защищённый доступ",systemImage:"plus")}
                    }
                    if editing,let current=edit {
                        Section("Данные доступа") {
                            TextField("Сервис",text:credentialBinding(\.service))
                            TextField("Логин",text:credentialBinding(\.login)).autocorrectionDisabled().textInputAutocapitalization(.never)
                            if reveal { TextField("Пароль или токен",text:credentialBinding(\.secret)).autocorrectionDisabled().textInputAutocapitalization(.never) } else { SecureField("Пароль или токен",text:credentialBinding(\.secret)).autocorrectionDisabled().textInputAutocapitalization(.never) }
                            Toggle("Показать секрет",isOn:$reveal)
                            Button("Сохранить"){do{if let edit{try PasswordVault.put(edit)};closeSecret();reload();status="Сохранено"}catch{status="Не удалось сохранить доступ"}}.disabled(current.service.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || current.secret.isEmpty)
                            Button("Удалить",role:.destructive){removal=current.id}
                            Button("Закрыть"){closeSecret()}
                        }
                    }
                    Section("Ключи моделей") {
                        ForEach(Provider.allCases){p in Button{do{shown=try SecretStore.read("provider.\(p.id)");selected=p}catch{shown="";selected=nil;status="Ключ не найден или недоступен"}}label:{Label(p.rawValue,systemImage:"key")}}
                        if let selected{Text(selected.rawValue).font(.caption);Text(shown).textSelection(.enabled);Button("Скрыть"){shown="";self.selected=nil}}
                    }
                } else {Button("Разблокировать"){Task{do{try await SecretStore.authenticate();unlocked=true;reload()}catch{status="Доступ не предоставлен"}}}}
                Text(status).font(.caption)
                Text("Секреты не участвуют в запросах к моделям, не синхронизируются и не экспортируются. Прямое использование сохранённых паролей браузером появится позже.").font(.footnote)
            }.navigationTitle("Vault.").toolbar{ToolbarItem(placement:.confirmationAction){Button("Готово"){dismiss()}}}
        }.onChange(of:phase){_,v in if v == .background{lock()}}.onDisappear{lock()}
            .confirmationDialog("Удалить защищённый доступ?",isPresented:Binding(get:{removal != nil},set:{if !$0{removal=nil}})){Button("Удалить",role:.destructive){if let removal{do{try PasswordVault.delete(removal);closeSecret();reload()}catch{status="Удаление не удалось"}};removal=nil};Button("Отмена",role:.cancel){removal=nil}}
    }
    private func credentialBinding(_ key:WritableKeyPath<VaultCredential,String>)->Binding<String>{Binding(get:{edit?[keyPath:key] ?? ""},set:{edit?[keyPath:key]=$0})}
    private func reload(){do{credentials=try PasswordVault.list().map{VaultLabel(id:$0.0,name:$0.1)}}catch{status="Не удалось получить список"}}
    private func open(_ id:UUID){do{edit=try PasswordVault.get(id);editing=true;status=""}catch{status="Доступ не предоставлен"}}
    private func closeSecret(){edit=nil;editing=false;reveal=false}
    private func lock(){shown="";selected=nil;closeSecret();unlocked=false;credentials=[]}
}
struct OnboardingView:View {
    @EnvironmentObject var store:KelvinStore;@Environment(\.dismiss) var dismiss;@State private var name="";@State private var runtime="iPhone"
    var body:some View{NavigationStack{KelvinSection(title:"Давай познакомимся.",subtitle:"Personal Intelligence."){KelvinSphere().frame(height:180);TextField("Как к тебе обращаться?",text:$name).textFieldStyle(.roundedBorder);Picker("Где будет работать Kelvin?",selection:$runtime){Text("Мой iPhone").tag("iPhone");Text("Мой компьютер").tag("Computer");Text("Мой VPS").tag("VPS")};Text("Локальный клиент готов к настройке API. Компьютеры и VPS подключим в третьем блоке.").foregroundStyle(.secondary);Button("Начать"){store.settings{$0.name=name;$0.runtime=runtime;$0.onboarded=true};dismiss()}.buttonStyle(.borderedProminent);Button("Пропустить"){store.settings{$0.onboarded=true};dismiss()}}}.interactiveDismissDisabled()}
}
struct VoicePreview:View {
    @Environment(\.dismiss) var dismiss
    var body:some View{VStack(spacing:24){Text("kelvin.").font(.system(size:34,weight:.semibold));Spacer();KelvinSphere().frame(width:240,height:240);Text("Голос.").font(.largeTitle);Text("Голосовой движок появится в Block 02. Микрофон не используется.").multilineTextAlignment(.center).foregroundStyle(.secondary).padding();Spacer();KelvinIcon(name:"xmark",label:"Закрыть"){dismiss()}}.padding()}
}
