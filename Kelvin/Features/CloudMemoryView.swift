import SwiftUI
struct CloudMemoryView:View {
    @EnvironmentObject var store:KelvinStore
    @Environment(\.dismiss) var dismiss
    @State private var snapshot:CloudMemory.Snapshot?
    @State private var status=""
    @State private var busy=false
    @State private var restore=false
    @State private var upload=false
    @AppStorage("kelvin.icloud.tag") private var tag=""
    @AppStorage("kelvin.icloud.user") private var user=""
    var body:some View{NavigationStack{KelvinSection(title:"iCloud.",subtitle:"Опциональная синхронизация резервных копий. Только по твоему запросу."){
        if !CloudMemory.enabled{ContentUnavailableView("iCloud capability не настроена",systemImage:"icloud.slash",description:Text("Нужна подпись Apple и приватный CloudKit container. Можно экспортировать JSON в iCloud Drive уже сейчас."))}
        else{Button("Проверить облачную копию"){Task{await read()}}.disabled(busy);if let snapshot{KelvinRow(title:"Облачная копия",subtitle:snapshot.date.formatted(),icon:"icloud");Button("Восстановить на iPhone"){restore=true}.disabled(busy || store.busy != nil)};Button("Сохранить локальную память в iCloud"){upload=true}.disabled(busy || store.busy != nil);Text("При конфликте версий загрузка блокируется. Vault не синхронизируется. Автоматическое слияние пока не поддерживается.").font(.footnote).foregroundStyle(.secondary)}
        if busy{ProgressView()};Text(status).font(.caption)
    }.toolbar{ToolbarItem(placement:.confirmationAction){Button("Готово"){dismiss()}}}}.confirmationDialog("Заменить локальную память облачной копией?",isPresented:$restore,titleVisibility:.visible){Button("Восстановить",role:.destructive){if let snapshot{do{try store.importData(snapshot.data);tag=snapshot.tag;user=snapshot.user;status="Копия восстановлена"}catch{status="Не удалось восстановить копию"}}};Button("Отмена",role:.cancel){}}.confirmationDialog("Отправить всю память в приватный iCloud?",isPresented:$upload,titleVisibility:.visible){Button("Сохранить"){Task{await write()}};Button("Отмена",role:.cancel){}}}
    private func read() async{busy=true;defer{busy=false};do{snapshot=try await CloudMemory.read();status=snapshot==nil ? "Облачной копии пока нет":"Копия найдена"}catch{status="Не удалось получить копию"}}
    private func write() async{busy=true;defer{busy=false};do{let result=try await CloudMemory.write(data:store.exportData(),expectedTag:tag.isEmpty ? nil:tag,expectedUser:user.isEmpty ? nil:user);snapshot=result;tag=result.tag;user=result.user;status="Сохранено"}catch{status="Не удалось сохранить. Возможен конфликт: сначала проверь облачную копию."}}
}
