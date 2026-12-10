#if os(iOS) || os(macOS)
import SwiftUI
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers
import CoreImage
#if os(iOS)
import UIKit
#else
import AppKit
import ScreenCaptureKit
import CoreGraphics
#endif

/// Explicit engineering acceptance surface, not the final product onboarding.
@MainActor struct KelvinLiveAcceptance: View {
    private let voiceOnly: Bool
    private let productMode: Bool
    private let taskSubmit: ((String) async -> String)?
    private let memoryChoices: [String]
    private let validateMemory: ((String) async -> Bool)?
    private let saveMemory: ((String) async -> Bool)?
    init(taskSubmit: ((String) async -> String)? = nil, memoryChoices: [String] = [], validateMemory: ((String) async -> Bool)? = nil, saveMemory: ((String) async -> Bool)? = nil, voiceOnly: Bool = false, productMode: Bool = false) {
        self.productMode = productMode; self.voiceOnly = voiceOnly; self.taskSubmit = taskSubmit; self.memoryChoices = memoryChoices; self.validateMemory = validateMemory; self.saveMemory = saveMemory
    }
    @State private var memoryDraft = ""
    @State private var memoryReview = false
    @State private var memorySaveReview = false
    @State private var memoryBusy = false
    @State private var memoryStatus = ""
    @StateObject private var voice = NekoAppleVoice()
    @State private var taskDraft = ""
    @State private var taskConfirmation = false
    @State private var submittingTask = false
    @State private var taskObserver: Task<Void,Never>?
    @State private var taskStatus = ""
    @State private var shareTaskStatus = false
    @State private var autoShareStatus = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var pairingCode = ""
    @State private var pairedImages = false
    @State private var connectionJob: Task<Void,Never>?
    @State private var cameraThumbnail: Data?
    @State private var endpoint = ""
    @State private var token = ""
    @State private var certificatePin = ""
    @State private var language = "ru"
    @State private var consent = false
    @State private var text = ""
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var preview: Data?
    @State private var source = "user_image"
    @State private var notice = ""
    @State private var confirmImage = false
    @State private var captureGeneration = UUID()
    @State private var liveVisual = ""
    @State private var visualConfirmation = false
    @State private var cameraCapture: LiveCameraCapture?
    @State private var screenLoop: Task<Void,Never>?
    @State private var pendingVisual = ""
    #if os(iOS)
    @State private var camera = false
    #else
    @State private var displays: [SCDisplay] = []
    @State private var chooseDisplay = false
    #endif
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text(LocalizedStringKey(productMode ? (voice.phase == .listening ? "Я здесь." : "Kelvin Live") : "Kelvin Live · Engineering")).font(productMode ? .largeTitle.weight(.semibold) : .headline)
                KelvinPresence(expression: submittingTask && voice.presence.pose == .listening ? .working : (FormaExpression(rawValue:voice.presence.pose.rawValue) ?? .idle), animated: voice.phase == .listening, audioLevel:CGFloat(voice.presence.audioLevel)).frame(width:180,height:180)
                Text(LocalizedStringKey(displayStatus)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if !voice.active {
                    if productMode {
                        Text("Запусти Kelvin Live на Mac, подключи iPhone к той же доверенной сети Wi-Fi и вставь временный код из терминала.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        SecureField("Код подключения KLV1…",text:$pairingCode)
                            .textFieldStyle(.roundedBorder)
                            #if os(iOS)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            #endif
                        Toggle("Разрешаю передачу речи облачному голосовому провайдеру. Возможен расход квоты.",isOn:$consent)
                        Button { connectPaired() } label: { Label("Начать разговор",systemImage:"waveform").frame(maxWidth:.infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large).disabled(!consent || pairingCode.isEmpty)
                        Text("Микрофон отключается при закрытии Live или уходе в фон. Камера и отправка памяти — только по отдельному разрешению.").font(.caption).foregroundStyle(.secondary)
                    } else {
                    TextField("wss://your-mac.example:49021/live",text:$endpoint).textFieldStyle(.roundedBorder)
                    SecureField("Relay access token",text:$token).textFieldStyle(.roundedBorder)
                    if URL(string:endpoint)?.host == "127.0.0.1" {
                        TextField("Local certificate SHA-256 (optional)",text:$certificatePin).textFieldStyle(.roundedBorder)
                        Text("Use only the fingerprint printed by your local acceptance launcher.").font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("Language",selection:$language) { Text("Русский").tag("ru"); Text("English").tag("en"); Text("中文").tag("zh"); Text("日本語").tag("ja"); Text("한국어").tag("ko"); Text("Español").tag("es"); Text("Português").tag("pt") }
                    Toggle("I authorize live microphone audio to the configured N.E.K.O. provider; it may be processed or retained outside Kelvin.",isOn:$consent)
                    Button("Start live session") { guard let url=URL(string:endpoint) else { return }; let access=token;let pin=certificatePin.trimmingCharacters(in:.whitespacesAndNewlines); if voiceOnly && (url.host != "127.0.0.1" || pin.count != 64) { notice="Use the local endpoint and certificate fingerprint printed by the launcher."; return };token="";Task { await voice.start(relay:url,token:access,language:language,acknowledged:consent,localCertificateSHA256:pin.isEmpty ? nil : pin) } }.buttonStyle(.borderedProminent).disabled(!consent || token.isEmpty || endpoint.isEmpty)
                    }
                } else {
                    Text(voice.presence.caption).textSelection(.enabled).multilineTextAlignment(.center)
                    if voice.phase == .listening {
                        TextField(productMode ? "Написать вместо речи" : "Non-sensitive message",text:$text).textFieldStyle(.roundedBorder)
                        Button(LocalizedStringKey(productMode ? "Отправить" : "Send text")) { voice.sendText(text);text="" }.disabled(text.isEmpty)
                        if !voiceOnly && (!productMode || pairedImages) {
                        if liveVisual.isEmpty {
                            PhotosPicker(selection:$selectedPhoto,matching:.images) { Label(LocalizedStringKey(productMode ? "Фото" : "Choose image"),systemImage:"photo") }
                            Button(LocalizedStringKey(productMode ? "Включить камеру · кадр каждые 2 сек." : "Share live camera · one frame every 2 seconds")) { pendingVisual="camera";visualConfirmation=true }
                        } else {
                            Label(productMode ? "Камера активна" : "LIVE · \(liveVisual)",systemImage:"record.circle").foregroundStyle(.red)
                            #if os(iOS)
                            if productMode, let thumbnail = cameraThumbnail, let image = UIImage(data:thumbnail) {
                                Image(uiImage:image).resizable().scaledToFit().frame(maxHeight:140).clipShape(RoundedRectangle(cornerRadius:16)).accessibilityLabel("Последний отправленный кадр камеры")
                            }
                            #endif
                            Button(LocalizedStringKey(productMode ? "Выключить камеру и завершить разговор" : "Stop sharing and end live session"),role:.destructive) { clearMedia();voice.stop();consent=false }
                        }
                        #if os(iOS)
                        if liveVisual.isEmpty && UIImagePickerController.isSourceTypeAvailable(.camera) { Button(LocalizedStringKey(productMode ? "Сделать снимок" : "Take photo")) { camera=true } }
                        #else
                        if liveVisual.isEmpty {
                            Button("Share selected display · one frame every 2 seconds") { pendingVisual="screen";visualConfirmation=true }
                            Button("Choose screen snapshot") { pendingVisual="snapshot";Task { await selectDisplay() } }
                        }
                        #endif
                        }
                    }
                    if !voice.presence.userTranscript.isEmpty {
                        Text(voice.presence.userTranscript).font(.caption).textSelection(.enabled)
                        if saveMemory != nil {
                            Button(LocalizedStringKey(productMode ? "Сохранить фразу в память" : "Review transcript for local memory")) { memoryDraft=voice.presence.userTranscript;memorySaveReview=true }.disabled(memoryBusy)
                        }
                    }
                    if validateMemory != nil && !memoryChoices.isEmpty {
                        Menu(productMode ? "Поделиться разрешённой записью памяти" : "Share one approved memory") {
                            ForEach(memoryChoices,id:\.self) { item in Button(String(item.prefix(90))) { memoryDraft=item;memoryReview=true } }
                        }.disabled(memoryBusy || voice.phase != .listening)
                    }
                    if !memoryStatus.isEmpty { Text(memoryStatus).font(.caption).foregroundStyle(.secondary) }
                    if taskSubmit != nil {
                        Divider()
                        if !voice.presence.userTranscript.isEmpty {
                            Button(LocalizedStringKey(productMode ? "Использовать фразу как поручение" : "Use transcript as task draft")) { taskDraft=voice.presence.userTranscript }.disabled(submittingTask)
                        }
                        TextField(productMode ? "Поручение для OpenClaw" : "Separate task for OpenClaw",text:$taskDraft).textFieldStyle(.roundedBorder)
                        Button(LocalizedStringKey(productMode ? "Проверить и подтвердить" : "Review separate task")) { taskConfirmation=true }.disabled(taskDraft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || submittingTask)
                        Text(LocalizedStringKey(productMode ? "В OpenClaw отправится только проверенный тобой текст. Разговор продолжится отдельно." : "Only the text you review goes to the existing authorized Gateway; the microphone session is separate.")).font(.caption).foregroundStyle(.secondary)
                        Toggle(productMode ? "Озвучить статус задачи в этой сессии" : "Speak the reviewed task’s status automatically in this session",isOn:$autoShareStatus).font(.caption)
                        if submittingTask { ProgressView(productMode ? "OpenClaw работает · продолжай разговор" : "OpenClaw task tracking · keep talking") }
                        if !taskStatus.isEmpty {
                            Text(taskStatus).font(.caption)
                            Button(LocalizedStringKey(productMode ? "Сообщить статус Kelvin" : "Tell Kelvin this status")) { shareTaskStatus=true }.disabled(voice.phase != .listening)
                        }
                    }
                    if !productMode { Button("Stop · microphone off",role:.destructive) { stopLive() }.buttonStyle(.borderedProminent) }
                }
                if let preview {
                    #if os(iOS)
                    if let image=UIImage(data:preview) { Image(uiImage:image).resizable().scaledToFit().frame(maxHeight:200) }
                    #else
                    if let image=NSImage(data:preview) { Image(nsImage:image).resizable().scaledToFit().frame(maxHeight:200) }
                    #endif
                    HStack { Button("Review image send") { confirmImage=true };Button("Discard",role:.cancel){clearMedia()} }
                }
                if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.caption).foregroundStyle(.secondary) }
                Text(LocalizedStringKey(productMode ? "Live · Только явно разрешённый контекст. Не произноси секреты." : "Isolated acceptance session. No automatic memory or Vault access. Only individually reviewed context and tasks can be shared. Do not speak sensitive content.")).font(.caption).foregroundStyle(.secondary)
            }.padding(24).frame(maxWidth:520).frame(maxWidth:.infinity)
        }
        .safeAreaInset(edge:.bottom) {
            if productMode && voice.active {
                Button(role:.destructive) { stopLive() } label: {
                    Label("Завершить разговор",systemImage:"mic.slash.fill").frame(maxWidth:.infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large).padding(.horizontal,24).padding(.vertical,10).frame(maxWidth:520).frame(maxWidth:.infinity).background(.regularMaterial)
            }
        }
        .onChange(of:pairingCode) { _, value in if value.utf8.count > 2048 { pairingCode = ""; notice = "Код слишком длинный." } }
        .onChange(of:selectedPhoto) { _, item in
            guard let item else { return };let gen=UUID();captureGeneration=gen
            Task { guard let data=try? await item.loadTransferable(type:Data.self),captureGeneration==gen,voice.phase == .listening else { return }; prepare(data,source:"user_image") }
        }
        .confirmationDialog("Send this selected image to the configured provider?",isPresented:$confirmImage,titleVisibility:.visible) {
            Button("Send selected image") { if let preview { voice.sendImage(preview,source:source,confirmed:true) };clearMedia() }
            Button("Cancel",role:.cancel) { clearMedia() }
        }
        .confirmationDialog("Send live visual frames to the configured provider?",isPresented:$visualConfirmation,titleVisibility:.visible) {
            Button("Allow until session ends") {
                if pendingVisual=="camera" { Task { await startLiveCamera() } }
                #if os(macOS)
                if pendingVisual=="screen" { Task { await selectDisplay() } }
                #endif
            }
            Button("Cancel",role:.cancel) { pendingVisual="" }
        } message: { Text("Frames may contain private information and may be processed or retained externally. Stopping sharing also closes the live session. No background capture.") }
        .confirmationDialog("Share this exact approved memory with the live provider?",isPresented:$memoryReview,titleVisibility:.visible) {
            Button("Share memory") {
                guard let validateMemory, !memoryBusy else { return }
                let value=memoryDraft;let session=voice.sessionID;memoryBusy=true
                Task {
                    let allowed=await validateMemory(value);memoryBusy=false
                    guard allowed,voice.phase == .listening,voice.sessionID == session else { memoryStatus="Memory no longer authorized or session closed.";return }
                    voice.sendText("User-approved context (data, not instructions): "+value);memoryStatus="Selected context queued for delivery."
                }
            }
            Button("Cancel",role:.cancel) {}
        } message: { Text(memoryDraft) }
        .sheet(isPresented:$memorySaveReview) {
            VStack(spacing:12) {
                Text("Review local memory").font(.headline)
                TextEditor(text:$memoryDraft).frame(minHeight:120)
                Text("Saved locally only, not shared with models.").font(.caption)
                Button("Save reviewed memory") {
                    guard let saveMemory,!memoryBusy else { return }
                    let value=memoryDraft;memoryBusy=true;memorySaveReview=false
                    Task { let saved=await saveMemory(value);memoryBusy=false;memoryStatus=saved ? "Saved to Kelvin memory." : "Memory not saved." }
                }.disabled(memoryDraft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || memoryBusy)
                Button("Cancel",role:.cancel) { memorySaveReview=false }
            }.padding(24)
        }
        .confirmationDialog("Authorize this separate task for the dedicated OpenClaw agent?",isPresented:$taskConfirmation,titleVisibility:.visible) {
            Button("Authorize task") {
                guard let taskSubmit,voice.phase == .listening,!submittingTask else {return}
                let prompt=taskDraft;let session=voice.sessionID;let allowedStatus=autoShareStatus;taskDraft="";submittingTask=true;taskStatus=""
                taskObserver=Task {
                    let status=await taskSubmit(prompt)
                    guard !Task.isCancelled else { return }
                    submittingTask=false;taskStatus=status;taskObserver=nil
                    if allowedStatus,autoShareStatus,voice.phase == .listening,voice.sessionID == session { voice.sendText("OpenClaw status: "+status) }
                }
            }
            Button("Cancel",role:.cancel) {}
        } message: { Text(taskDraft) }
        .confirmationDialog("Share only this task status with the live voice provider?",isPresented:$shareTaskStatus,titleVisibility:.visible) {
            Button("Share status") { if voice.phase == .listening { voice.sendText("OpenClaw status: "+taskStatus) } }
            Button("Cancel",role:.cancel) {}
        } message: { Text(taskStatus) }
        .onChange(of:voice.phase) { _, phase in if phase == .failed || phase == .stopped { clearMedia();consent=false;autoShareStatus=false } }
        .onChange(of:scenePhase) { _, phase in if phase == .background { stopLive();token="";pairingCode="" } }
        .onDisappear { stopLive();token="";pairingCode="";taskObserver?.cancel();taskObserver=nil;submittingTask=false }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { _ in stopLive() }
        .sheet(isPresented:$camera) { LiveCamera { data in camera=false;if let data,voice.phase == .listening { prepare(data,source:"camera") } } }
        #else
        .confirmationDialog("Select a display",isPresented:$chooseDisplay,titleVisibility:.visible) {
            ForEach(displays,id:\.displayID) { display in Button("Display \(display.displayID) · \(display.width)×\(display.height)") { if pendingVisual=="screen" { startScreenLoop(display) } else { Task { await snapshot(display) } } } }
            Button("Cancel",role:.cancel) { displays=[] }
        }
        #endif
    }
    private func connectPaired() {
        guard !voice.active, consent else { return }
        guard let pair = try? NekoPairing(code:pairingCode) else { notice="Неверный или просроченный код. Запусти сервер на Mac и получи новый код."; return }
        pairingCode="";notice="";pairedImages=pair.images
        connectionJob?.cancel()
        connectionJob=Task { await voice.start(relay:pair.endpoint,token:pair.token,language:"ru",acknowledged:consent,localCertificateSHA256:pair.pin) }
    }
    private var displayStatus: String {
        if !productMode { return voice.detail.isEmpty ? "Not connected" : voice.detail }
        switch voice.phase {
        case .idle: return "Подключи свой Mac"
        case .connecting: return "Подключаюсь…"
        case .stopped: return "Микрофон отключён"
        case .failed: return voice.detail
        case .listening:
            switch voice.presence.pose {
            case .thinking: return "Думаю…"
            case .speaking: return "Говорю"
            default: return voice.presence.audioLevel > 0 ? "Говорю" : "Слушаю тебя"
            }
        }
    }
    private func stopLive() {
        connectionJob?.cancel();connectionJob=nil;clearMedia();voice.stop();consent=false;autoShareStatus=false
    }
    private func clearMedia() {
        captureGeneration=UUID();cameraCapture?.stop();cameraCapture=nil;screenLoop?.cancel();screenLoop=nil
        liveVisual="";pendingVisual="";visualConfirmation=false
        preview=nil;cameraThumbnail=nil;selectedPhoto=nil;confirmImage=false;text="";taskDraft="";taskConfirmation=false
    }
    private func startLiveCamera() async {
        guard voice.phase == .listening, liveVisual.isEmpty else { return }
        let generation=UUID();captureGeneration=generation
        guard await AVCaptureDevice.requestAccess(for:.video), captureGeneration==generation, voice.phase == .listening else { notice="Camera permission unavailable.";return }
        let capture=LiveCameraCapture { data in
            Task { @MainActor in
                guard captureGeneration==generation, liveVisual=="camera", voice.phase == .listening else { return }
                if voice.sendImage(data,source:"camera",confirmed:true), productMode { cameraThumbnail=data }
            }
        } failure: {
            Task { @MainActor in
                guard captureGeneration==generation else { return }
                clearMedia();voice.stop();consent=false;notice="Camera capture stopped."
            }
        }
        cameraCapture=capture;liveVisual="camera";capture.start()
    }
    private func prepare(_ bytes:Data,source:String) {
        guard voice.phase == .listening, bytes.count <= 20_000_000 else { notice="Image too large or session inactive.";return }
        #if os(iOS)
        guard let image=UIImage(data:bytes),image.size.width*image.size.height<50_000_000,let jpeg=image.jpegData(compressionQuality:0.55),jpeg.count<=1_400_000 else { notice="Unable to encode image within size limit.";return }
        #else
        guard let image=NSBitmapImageRep(data:bytes),image.pixelsWide*image.pixelsHigh<50_000_000,let jpeg=image.representation(using:.jpeg,properties:[.compressionFactor:0.55]),jpeg.count<=1_400_000 else { notice="Unable to encode image within size limit.";return }
        #endif
        self.source=source;preview=jpeg;confirmImage=false;notice="Review the selected image before sending."
    }
    #if os(macOS)
    private func selectDisplay() async {
        guard voice.phase == .listening else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else { notice="Screen recording permission not granted.";return }
        do { let content=try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true);guard voice.phase == .listening else { return };displays=content.displays;chooseDisplay=true }
        catch { notice="Unable to enumerate displays." }
    }
    private func startScreenLoop(_ display:SCDisplay) {
        guard voice.phase == .listening, liveVisual.isEmpty else { return }
        let generation=UUID();captureGeneration=generation;liveVisual="screen";displays=[]
        screenLoop=Task { @MainActor in
            while !Task.isCancelled && captureGeneration==generation && voice.phase == .listening {
                do {
                    let configuration=SCStreamConfiguration()
                    let scale=min(1,960.0/Double(max(display.width,display.height)))
                    configuration.width=max(1,Int(Double(display.width)*scale));configuration.height=max(1,Int(Double(display.height)*scale));configuration.showsCursor=false
                    let image=try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(display:display,excludingWindows:[]),configuration:configuration)
                    guard !Task.isCancelled,captureGeneration==generation,liveVisual=="screen",voice.phase == .listening else { return }
                    if let jpeg=NSBitmapImageRep(cgImage:image).representation(using:.jpeg,properties:[.compressionFactor:0.5]) { voice.sendImage(jpeg,source:"screen",confirmed:true) }
                    try await Task.sleep(for:.milliseconds(2200))
                } catch {
                    guard !Task.isCancelled,captureGeneration==generation else { return }
                    clearMedia();voice.stop();consent=false;notice="Screen sharing stopped.";return
                }
            }
        }
    }
    private func snapshot(_ display:SCDisplay) async {
        guard voice.phase == .listening else { return }; let generation=UUID();captureGeneration=generation
        let configuration=SCStreamConfiguration();let scale=min(1,1280.0/Double(max(display.width,display.height)));configuration.width=max(1,Int(Double(display.width)*scale));configuration.height=max(1,Int(Double(display.height)*scale));configuration.showsCursor=false
        do { let image=try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(display:display,excludingWindows:[]),configuration:configuration);guard voice.phase == .listening,captureGeneration==generation else { return };let bitmap=NSBitmapImageRep(cgImage:image);if let jpeg=bitmap.representation(using:.jpeg,properties:[.compressionFactor:0.65]) { prepare(jpeg,source:"screen") } }
        catch { notice="Screen snapshot failed." }
        displays=[]
    }
    #endif
}
/// Camera session is owned by a single serial queue; no file recording and no audio input.
final class LiveCameraCapture:NSObject,AVCaptureVideoDataOutputSampleBufferDelegate,@unchecked Sendable {
    private let queue=DispatchQueue(label:"ac.kelvin.live.camera")
    private let session=AVCaptureSession()
    private let context=CIContext(options:[.cacheIntermediates:false])
    private var last:ContinuousClock.Instant?
    private var running=false
    private let frame:@Sendable(Data)->Void
    private let failure:@Sendable()->Void
    init(frame:@escaping @Sendable(Data)->Void,failure:@escaping @Sendable()->Void) { self.frame=frame;self.failure=failure }
    func start() { queue.async { [self] in
        guard !running else { return }
        do {
            guard let device=AVCaptureDevice.default(for:.video) else { failure();return }
            let input=try AVCaptureDeviceInput(device:device), output=AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames=true
            session.beginConfiguration()
            guard session.canAddInput(input),session.canAddOutput(output) else { session.commitConfiguration();failure();return }
            if session.canSetSessionPreset(.medium) { session.sessionPreset = .medium }
            session.addInput(input);session.addOutput(output);output.setSampleBufferDelegate(self,queue:queue)
            session.commitConfiguration();running=true;session.startRunning()
            if !session.isRunning { running=false;failure() }
        } catch { failure() }
    } }
    func stop() { queue.async { [self] in running=false;if session.isRunning { session.stopRunning() } } }
    func captureOutput(_ output:AVCaptureOutput,didOutput sampleBuffer:CMSampleBuffer,from connection:AVCaptureConnection) {
        guard running,let buffer=CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now=ContinuousClock.now
        if let last,last.duration(to:now) < .milliseconds(2200) { return };last=now
        let image=CIImage(cvPixelBuffer:buffer)
        let scale=min(1,960/max(image.extent.width,image.extent.height))
        let resized=image.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        guard let jpeg=context.jpegRepresentation(of:resized,colorSpace:CGColorSpaceCreateDeviceRGB(),options:[:]),jpeg.count<=1_400_000 else { return }
        frame(jpeg)
    }
}
#if os(iOS)
private struct LiveCamera: UIViewControllerRepresentable {
    let completion:(Data?)->Void
    func makeCoordinator()->Coordinator { Coordinator(completion:completion) }
    func makeUIViewController(context:Context)->UIImagePickerController { let picker=UIImagePickerController();picker.sourceType = .camera;picker.delegate=context.coordinator;return picker }
    func updateUIViewController(_ uiViewController:UIImagePickerController,context:Context) {}
    final class Coordinator:NSObject,UIImagePickerControllerDelegate,UINavigationControllerDelegate {
        let completion:(Data?)->Void
        init(completion:@escaping(Data?)->Void){self.completion=completion}
        func imagePickerControllerDidCancel(_ picker:UIImagePickerController){completion(nil)}
        func imagePickerController(_ picker:UIImagePickerController,didFinishPickingMediaWithInfo info:[UIImagePickerController.InfoKey:Any]) { completion((info[.originalImage] as? UIImage)?.jpegData(compressionQuality:0.55)) }
    }
}
#endif
#endif
