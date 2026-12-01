#if os(macOS) && DEBUG
import SwiftUI
import Foundation

#if !KELVIN_VOICE_ONLY
@MainActor private struct MacLiveHost:View {
    @State private var executable=""
    @State private var result=""
    @State private var busy=false
    var body:some View {
        VStack(spacing:8) {
            TextField("Absolute path to existing OpenClaw executable (optional)",text:$executable).textFieldStyle(.roundedBorder).disabled(busy).padding(.horizontal)
            KelvinLiveAcceptance(taskSubmit:{ text in
                guard !busy,!executable.isEmpty else { result="Set the path to the existing OpenClaw CLI first.";return "Task not submitted." }
                let cli=executable;busy=true;defer{busy=false}
                let response=await Task.detached { Result { try LocalChatBridge().invoke(["delegate","--executable",cli,"--confirm"],input:text) } }.value
                switch response {
                case .success(let value):result=String(value.prefix(16000));return "Runtime response received. Check the local result and verify external effects."
                case .failure:result="OpenClaw delegation not confirmed; check the existing Runtime.";return "OpenClaw outcome not confirmed. Do not retry automatically."
                }
            })
            if busy { ProgressView("Existing OpenClaw task running") }
            if !result.isEmpty { ScrollView { Text(result).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }.frame(maxHeight:130).padding(.horizontal) }
        }.padding(.top)
    }
}
#endif
#if KELVIN_VOICE_ONLY
// Engineering-only voice surface. Avoid a dynamic form, focus changes, modal
// presentation modifiers and unconstrained animated geometry during connection.
private struct VoiceTestConfig: Decodable {
    let endpoint: String
    let token: String
    let pin: String
    static func load() -> VoiceTestConfig? {
        guard let path = ProcessInfo.processInfo.environment["KELVIN_VOICE_TEST_CONFIG"] else { return nil }
        let url = URL(fileURLWithPath: path)
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url), data.count < 4096,
              let config = try? JSONDecoder().decode(Self.self, from: data),
              let endpoint = URLComponents(string: config.endpoint), endpoint.scheme == "wss", endpoint.host == "127.0.0.1",
              endpoint.path == "/live", endpoint.port != nil, endpoint.query == nil, endpoint.fragment == nil,
              endpoint.user == nil, endpoint.password == nil,
              config.token.range(of: "^[A-Za-z0-9_-]{43,128}$", options: .regularExpression) != nil,
              config.pin.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { return nil }
        return config
    }
}
@MainActor private struct MacVoiceOnlyView: View {
    let config: VoiceTestConfig?
    @StateObject private var voice = NekoAppleVoice()
    @State private var consent = false
    @State private var headphones = false
    var body: some View {
        VStack(spacing: 20) {
            Text("Kelvin Live · Voice test").font(.headline)
            KelvinPresence(expression: FormaExpression(rawValue: voice.presence.pose.rawValue) ?? .idle,
                           animated: voice.phase == .listening, audioLevel: CGFloat(voice.presence.audioLevel))
                .frame(width: 180, height: 180)
            Text(voice.detail.isEmpty ? "Готов к подключению" : voice.detail)
                .foregroundStyle(.secondary)
            Text("Русский · Gemini Live").font(.caption)
            Toggle("Разрешаю передачу аудио микрофона в Google Gemini", isOn: $consent)
                .disabled(voice.active)
            Toggle("Наушники · режим совместимости без эхоподавления", isOn: $headphones)
                .disabled(voice.active)
            if headphones {
                Text("Подключи наушники, не используй динамики. Режим диагностики, не подтверждает работу эхоподавления.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button("Начать разговор") {
                guard let config, let url = URL(string: config.endpoint), consent else { return }
                Task { await voice.start(relay: url, token: config.token, language: "ru", acknowledged: true, localCertificateSHA256: config.pin, headphonesWithoutAEC: headphones) }
            }.buttonStyle(.borderedProminent).disabled(config == nil || !consent || voice.active)
            Button("Остановить · выключить микрофон", role: .destructive) {
                voice.stop(); consent = false
            }.disabled(!voice.active)
            if config == nil { Text("Нет локальной конфигурации. Запусти Acceptance из терминала.").foregroundStyle(.red) }
            Text(voice.presence.caption).font(.callout).lineLimit(4).frame(height: 80)
            Text("Только голос. Камера, экран, память и OpenClaw отключены.").font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(width: 520, height: 620)
        .onChange(of: voice.phase) { _, phase in
            print("VOICE TEST phase: \(phase.rawValue)")
        }
        .onDisappear { voice.stop() }
    }
}
#endif
@main struct KelvinMacLiveAcceptance:App {
    #if KELVIN_VOICE_ONLY
    private let config = VoiceTestConfig.load()
    #endif
    var body:some Scene {
        WindowGroup {
            #if KELVIN_VOICE_ONLY
            MacVoiceOnlyView(config: config)
            #else
            MacLiveHost().frame(minWidth:480,minHeight:580)
            #endif
        }
    }
}
#endif
