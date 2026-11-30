import Foundation
import SwiftUI
import Speech
import AVFoundation

// Engineering acceptance host only; does not define Kelvin's product UI.
@MainActor final class LocalConsoleState: ObservableObject {
    @Published var draft=""
    @Published var log="Kelvin Local Runtime · engineering console\n"
    @Published var busy=false
    @Published var listening=false
    @Published var pending: LocalPlan?
    @Published var pendingSteps:String?
    @Published var external=false
    @Published var lastPrompt=""
    @Published var canExternal=false
    struct LocalPlan: Decodable, Sendable { let operation:String; let parameters:[String]; let input:String? }
    struct LocalResponse: Decodable { let route:String; let plan:LocalPlan?; let job_id:Int? }
    struct JobEnvelope:Decodable { struct Job:Decodable {let state:String;let result:String?}; let result:Job }
    private let bridge=LocalChatBridge()
    private let audio=AVAudioEngine()
    private var recognition:SFSpeechRecognitionTask?
    private var request:SFSpeechAudioBufferRecognitionRequest?
    private var hasTap=false
    func send() { pending=nil;pendingSteps=nil;canExternal=false; let text=draft.trimmingCharacters(in:.whitespacesAndNewlines);guard !text.isEmpty,!busy else{return};draft="";lastPrompt=text;perform { try $0.send(text) } }
    func perform(_ action:@escaping @Sendable (LocalChatBridge)throws->String) { guard !busy else{return};busy=true;let bridge=self.bridge;Task { let result=await Task.detached { Result{try action(bridge)} }.value;switch result { case .success(let value):log += "\n"+value;if let response=try? JSONDecoder().decode(LocalResponse.self,from:Data(value.utf8)) {canExternal=response.route=="needs_intelligence" && !lastPrompt.isEmpty;if response.route=="needs_confirmation" {pending=response.plan};if let id=response.job_id {watch(id)};if response.route=="proposed_plan",let obj=try? JSONSerialization.jsonObject(with:Data(value.utf8)) as? [String:Any],let steps=obj["steps"],let bytes=try? JSONSerialization.data(withJSONObject:steps) {pendingSteps=String(decoding:bytes,as:UTF8.self)}};case .failure(let error):log += "\nОшибка: "+error.localizedDescription };if log.count>40000 {log=String(log.suffix(40000))};busy=false } }
    func approveExternal() { let text=lastPrompt;guard canExternal,!text.isEmpty else{return};canExternal=false;pendingSteps=nil;perform {try $0.send(text,external:true)} }
    func approveSteps() {guard let steps=pendingSteps else{return};pendingSteps=nil;perform {try $0.runPlan(steps)} }
    func watch(_ id:Int) { let bridge=self.bridge;Task { for _ in 0..<60 { try? await Task.sleep(nanoseconds:1_000_000_000);let value=await Task.detached {try? bridge.job(id)}.value;guard let value=value,let job=try? JSONDecoder().decode(JobEnvelope.self,from:Data(value.utf8)).result else{continue};if !["queued","running"].contains(job.state){log += "\nЗадача \(id): \(job.state)\n"+(job.result ?? "");return} };log += "\nЗадача \(id) ещё не завершена; проверь журнал." } }
    func approve() { guard let plan=pending else{return};pending=nil;let needsSwitch=["inspect","ocr","click","key","type","browser-status"].contains(plan.operation);if needsSwitch {log += "\nПереключись на выбранное приложение в течение 5 секунд."};perform {if needsSwitch{Thread.sleep(forTimeInterval:5)};return try $0.confirmed(plan.operation,parameters:plan.parameters,input:plan.input)} }
    func pauseImmediately() {let bridge=self.bridge;Task {let result=await Task.detached{try? bridge.pause()}.value;log += "\n"+(result ?? "Не удалось включить паузу; проверь Runtime.")}}
    func stopListening() { if audio.isRunning { audio.stop() };if hasTap { audio.inputNode.removeTap(onBus:0);hasTap=false };request?.endAudio();recognition?.cancel();recognition=nil;request=nil;listening=false }
    func listen() {
        if listening { stopListening();return }
        guard let recognizer=SFSpeechRecognizer(locale:Locale(identifier:"ru-RU")),recognizer.supportsOnDeviceRecognition,recognizer.isAvailable else {log += "\nЛокальное распознавание русского недоступно. Используй клавиатуру или системную диктовку.";return}
        SFSpeechRecognizer.requestAuthorization { status in Task { @MainActor in
            guard status == .authorized else {self.log += "\nНет разрешения Speech Recognition.";return}
            AVCaptureDevice.requestAccess(for:.audio) { allowed in Task { @MainActor in
                guard allowed,!self.listening else {return};self.start(recognizer)
            } }
        } }
    }
    private func start(_ recognizer:SFSpeechRecognizer) { let req=SFSpeechAudioBufferRecognitionRequest();req.requiresOnDeviceRecognition=true;req.shouldReportPartialResults=true;request=req;let node=audio.inputNode;let format=node.outputFormat(forBus:0);guard format.sampleRate>0,format.channelCount>0 else {log += "\nМикрофон недоступен.";request=nil;return};node.installTap(onBus:0,bufferSize:1024,format:format){buffer,_ in req.append(buffer)};hasTap=true
        do {audio.prepare();try audio.start();listening=true} catch {stopListening();log += "\nМикрофон не запущен.";return}
        recognition=recognizer.recognitionTask(with:req){ result,error in Task { @MainActor in if let result=result {self.draft=result.bestTranscription.formattedString};if error != nil || result?.isFinal == true {self.stopListening()} } }
    }
}
@main struct KelvinLocalConsole:App {
    @StateObject private var state=LocalConsoleState()
    var body:some Scene { WindowGroup { VStack(alignment:.leading,spacing:12) { Text("Kelvin · Local Runtime").font(.title2);Text("Локальный чат · модели по отдельному разрешению").foregroundStyle(.secondary);ScrollView { Text(state.log).font(.system(.body,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) };if let pending=state.pending { HStack { Text("Подтвердить: "+pending.operation+" "+pending.parameters.joined(separator:" ")+(pending.operation=="ask-chatgpt" ? " · отправка через OpenAI API, возможна оплата" : ""));Button("Подтвердить"){state.approve()}.disabled(state.busy);Button("Отмена"){state.pending=nil} } };if let steps=state.pendingSteps { VStack(alignment:.leading) {Text(steps).font(.caption);HStack {Button("Выполнить предложенный план"){state.approveSteps()}.disabled(state.busy);Button("Отмена"){state.pendingSteps=nil}}} };TextField("Локальное поручение",text:$state.draft).onSubmit{state.send()};HStack { Button("Выполнить"){state.send()}.disabled(state.busy);Button(state.listening ? "Остановить запись":"Голос"){state.listen()};Button("Разрешить моделям последний запрос"){state.external=true}.disabled(state.busy || !state.canExternal);Button("Задачи"){state.perform{try $0.jobs()}}.disabled(state.busy);Button("Пауза"){state.pauseImmediately()};Button("Продолжить"){state.perform{try $0.resume()}}.disabled(state.busy) } }.padding(20).frame(minWidth:650,minHeight:450).confirmationDialog("Отправить последний запрос разрешённым облачным моделям, если локальная недоступна?",isPresented:$state.external,titleVisibility:.visible){Button("Разрешить отправку"){state.approveExternal()};Button("Отмена",role:.cancel){}} } }
}
