import SwiftUI
import Speech
import AVFoundation

@MainActor final class VoiceInput: ObservableObject {
    @Published var transcript=""
    @Published var recording=false
    @Published var error:String?
    @Published var language="ru-RU"
    private let engine=AVAudioEngine()
    private var request:SFSpeechAudioBufferRecognitionRequest?
    private var recognition:SFSpeechRecognitionTask?
    private var tap=false
    private var sessionID=UUID()
    private let speaker=AVSpeechSynthesizer()
    func start() async {
        stop();let id=UUID();sessionID=id;speaker.stopSpeaking(at:.immediate);transcript="";error=nil
        let auth=await withCheckedContinuation{(c:CheckedContinuation<SFSpeechRecognizerAuthorizationStatus,Never>) in SFSpeechRecognizer.requestAuthorization{c.resume(returning:$0)}}
        let mic=await AVAudioApplication.requestRecordPermission()
        guard sessionID==id else{return}
        guard auth == .authorized,mic else{error="Нет разрешения на микрофон или распознавание.";return}
        guard let recognizer=SFSpeechRecognizer(locale:Locale(identifier:language)),recognizer.isAvailable,recognizer.supportsOnDeviceRecognition else{error="Локальное распознавание выбранного языка недоступно. Используй текстовый ввод.";return}
        do{let audio=AVAudioSession.sharedInstance();try audio.setCategory(.record,mode:.measurement);try audio.setActive(true);let r=SFSpeechAudioBufferRecognitionRequest();r.requiresOnDeviceRecognition=true;r.shouldReportPartialResults=true;request=r;let node=engine.inputNode;let format=node.outputFormat(forBus:0);guard format.sampleRate>0,format.channelCount>0 else{throw ExecutionError.response};node.installTap(onBus:0,bufferSize:1024,format:format){buffer,_ in r.append(buffer)};tap=true;engine.prepare();try engine.start();recording=true;recognition=recognizer.recognitionTask(with:r){[weak self] result,failure in Task{@MainActor in guard let self,self.sessionID==id else{return};if let result{self.transcript=result.bestTranscription.formattedString};if failure != nil || result?.isFinal==true{self.stop()}}}}catch{stop();self.error="Не удалось запустить микрофон."}
    }
    func stop(){sessionID=UUID();engine.stop();if tap{engine.inputNode.removeTap(onBus:0);tap=false};request?.endAudio();recognition?.cancel();request=nil;recognition=nil;recording=false;try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)}
    func speak(_ text:String){stop();speaker.stopSpeaking(at:.immediate);do{try AVAudioSession.sharedInstance().setCategory(.playback,mode:.spokenAudio);try AVAudioSession.sharedInstance().setActive(true)}catch{self.error="Не удалось настроить воспроизведение.";return};let utterance=AVSpeechUtterance(string:text);utterance.voice=AVSpeechSynthesisVoice(language:language);speaker.speak(utterance)}
    func close(){stop();speaker.stopSpeaking(at:.immediate)}
}
struct VoiceSession:View {
    @EnvironmentObject var store:KelvinStore
    @EnvironmentObject var executor:LocalExecutor
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var phase
    @StateObject private var voice=VoiceInput()
    @State private var confirm=false
    @State private var chat:UUID?
    @State private var autoSpeak=false
    var body:some View{VStack(spacing:18){Text("kelvin.").font(.system(size:34,weight:.semibold));Spacer();KelvinSphere(active:voice.recording || store.busy != nil).frame(width:190,height:190);Text(voice.recording ? "Я слушаю.":store.busy != nil ? "Размышляю.":"Я здесь.").font(.largeTitle);Picker("Язык",selection:$voice.language){Text("Русский").tag("ru-RU");Text("English").tag("en-US");Text("Türkçe").tag("tr-TR");Text("O‘zbekcha").tag("uz-UZ")}.pickerStyle(.menu).disabled(voice.recording);Toggle("Озвучивать готовый ответ",isOn:$autoSpeak).font(.caption);TextField("Твой запрос",text:$voice.transcript,axis:.vertical).lineLimit(2...4).textFieldStyle(.roundedBorder);if let error=voice.error{Text(error).font(.caption).foregroundStyle(.secondary)};if let chat,let last=store.chat(chat)?.messages.last,last.role == .assistant,!last.text.isEmpty{ScrollView{Text(last.text).textSelection(.enabled)}.frame(maxHeight:150);Button("Озвучить ответ"){voice.speak(last.text)}.disabled(last.incomplete)};Button("Подготовить поручение"){voice.close();executor.handoff=voice.transcript;dismiss()}.disabled(voice.transcript.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty);Spacer();HStack(spacing:18){KelvinIcon(name:voice.recording ? "stop.fill":"mic",label:voice.recording ? "Остановить запись":"Начать запись"){if voice.recording{voice.stop()}else{Task{await voice.start()}}};KelvinIcon(name:"arrow.up",label:"Отправить запрос"){voice.stop();confirm=true}.disabled(voice.transcript.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || store.busy != nil);KelvinIcon(name:"xmark",label:"Закрыть"){voice.close();dismiss()}};Text("Локальное распознавание · отправка текста только после подтверждения").font(.caption2).foregroundStyle(.secondary)}.padding(24).confirmationDialog("Отправить текст в \(store.provider.rawValue)?",isPresented:$confirm,titleVisibility:.visible){Button("Отправить"){let id=chat ?? store.createChat();chat=id;store.send(id,text:voice.transcript)};Button("Отмена",role:.cancel){}}message:{Text("Провайдер получит текст, историю диалога и разрешённый контекст памяти.")}.onChange(of:store.busy){old,new in if autoSpeak,phase == .active,let chat,old==chat,new==nil,let last=store.chat(chat)?.messages.last,last.role == .assistant,!last.incomplete,!last.text.isEmpty{voice.speak(last.text)}}.onDisappear{voice.close()}.onChange(of:phase){_,p in if p != .active{voice.close()}}}
}
