import SwiftUI
import UIKit
import WebKit

// Local-only host for the unmodified upstream avatar. No message, key, or account data is passed to JavaScript.
struct KelvinFormaAvatar: View {
    static var isAvailable: Bool { KelvinFormaResource.html != nil }
    let state: KelvinFormaState
    var size: CGFloat = 36
    var active = true
    var interactive = false
    var preview = ""
    @AppStorage("kelvin.forma.shape") private var shape = "cercle"
    @AppStorage("kelvin.forma.expression") private var expression = "neutre"
    @AppStorage("kelvin.forma.skin") private var skin = "encre"
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @State private var ready = false

    private var payload: KelvinFormaPayload {
        let dark = scheme == .dark
        let color = dark ? "#F1EFE9" : "#0A0A0C"
        let paper = dark ? "#000000" : "#FFFFFF"
        return .init(state: state, size: max(1, Int(size.rounded())), foreground: color,
                     background: paper, paused: !active || scenePhase != .active, reduced: reduced, interactive: interactive,
                     shape: shape, expression: expression, skin: skin, preview: preview)
    }
    var body: some View {
        ZStack {
            if !ready { fallback }
            if let html = KelvinFormaResource.html {
                KelvinFormaWebView(html: html, payload: payload, ready: $ready)
                    .opacity(ready ? 1 : 0)
                    .allowsHitTesting(ready && interactive)
            }
        }
        .frame(width: Self.isAvailable ? size : min(size, 40), height: Self.isAvailable ? size : min(size, 40))
        .accessibilityHidden(true)
    }
    @ViewBuilder private var fallback: some View {
        if state == .thinking || state == .working {
            ProgressView().controlSize(size > 40 ? .large : .small)
        } else {
            Image(systemName: "waveform").font(.system(size: Self.isAvailable ? size * 0.48 : min(size, 40), weight: .medium))
                .foregroundStyle(KelvinDesign.accent(accent))
        }
    }
}

private enum KelvinFormaResource {
    static let html: String? = {
        guard let url = Bundle.main.url(forResource: "forma", withExtension: "html", subdirectory: "KelvinFormaResources"),
              let html = try? String(contentsOf: url, encoding: .utf8),
              html.contains("kelvin-forma-bundle-v1"), html.utf8.count <= 4_000_000 else { return nil }
        return html
    }()
}

@MainActor private struct KelvinFormaWebView: UIViewRepresentable {
    let html: String
    let payload: KelvinFormaPayload
    @Binding var ready: Bool

    func makeCoordinator() -> Coordinator { Coordinator(ready: $ready, payload: payload) }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.scrollView.bounces = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.allowsLinkPreview = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        view.loadHTMLString(html, baseURL: nil)
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.ready = $ready
        context.coordinator.payload = payload
        context.coordinator.send(to: view)
    }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.valid = false
        view.navigationDelegate = nil
        view.stopLoading()
    }
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var ready: Binding<Bool>
        var payload: KelvinFormaPayload
        var valid = true
        private var loaded = false
        private var last: KelvinFormaPayload?
        private var sequence = 0
        init(ready: Binding<Bool>, payload: KelvinFormaPayload) { self.ready = ready; self.payload = payload }
        func send(to view: WKWebView) {
            guard valid, loaded, last != payload, let script = payload.javascript else { return }
            last = payload; sequence += 1
            let token = sequence
            view.evaluateJavaScript(script) { [weak self] value, error in
                guard let self, self.valid, self.sequence == token else { return }
                self.ready.wrappedValue = error == nil && (value as? Bool == true)
            }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true; last = nil; send(to: webView)
        }
        private func failed() { loaded = false; last = nil; sequence += 1; if valid { ready.wrappedValue = false } }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed() }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed() }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // loadHTMLString uses about:blank. No link, redirect or external navigation is permitted.
            let allowed = action.request.url?.absoluteString == "about:blank" && action.targetFrame?.isMainFrame == true && !loaded
            decisionHandler(allowed ? .allow : .cancel)
        }
    }
}

// Native configuration UI; preview uses the same original engine as the chat.
struct KelvinFormaSettings: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("kelvin.forma.shape") private var shape = "cercle"
    @AppStorage("kelvin.forma.expression") private var expression = "neutre"
    @AppStorage("kelvin.forma.skin") private var skin = "encre"
    @State private var preview = "idle"
    private let shapes = ["cercle", "galet", "squircle", "capsule", "triangle", "hexagone", "nuage", "goutte"]
    private let expressions = ["neutre", "attentif", "surpris", "excite", "heureux", "hilare", "colere", "triste", "effraye", "mefiant", "confus", "curieux", "fier", "timide", "blase", "somnolent"]
    private let colors = ["encre", "brun", "rouge", "orange", "ambre", "vert", "turquoise", "bleu", "violet", "rose", "gris", "creme"]
    private let states = ["idle", "thinking", "wink", "wide", "alert", "notify", "exclaim", "sleep", "egg", "hexagon", "play", "orbit", "burst", "comet"]
    private let shapeLabels = ["Circle", "Pebble", "Rounded square", "Capsule", "Triangle", "Hexagon", "Cloud", "Drop"]
    private let expressionLabels = ["Neutral", "Attentive", "Surprised", "Excited", "Happy", "Laughing", "Angry", "Sad", "Afraid", "Suspicious", "Confused", "Curious", "Proud", "Shy", "Bored", "Sleepy"]
    private let colorLabels = ["Ink", "Brown", "Red", "Orange", "Amber", "Green", "Turquoise", "Blue", "Purple", "Pink", "Gray", "Cream"]
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    KelvinFormaAvatar(state: .idle, size: 240, interactive: true, preview: preview)
                        .frame(maxWidth: .infinity).listRowBackground(Color.clear)
                }
                Section("Character") {
                    Picker("Shape", selection: $shape) { ForEach(shapes.indices, id: \.self) { i in Text(LocalizedStringKey(shapeLabels[i])).tag(shapes[i]) } }
                    Picker("Color", selection: $skin) { ForEach(colors.indices, id: \.self) { i in Text(LocalizedStringKey(colorLabels[i])).tag(colors[i]) } }
                    Picker("Expression", selection: $expression) { ForEach(expressions.indices, id: \.self) { i in Text(LocalizedStringKey(expressionLabels[i])).tag(expressions[i]) } }
                    Button("Reset to default") { shape = "cercle"; skin = "encre"; expression = "neutre"; preview = "idle" }
                }
                Section("Animations") {
                    Picker("Preview", selection: $preview) { ForEach(states, id: \.self) { value in Text(value.capitalized).tag(value) } }
                }
            }.navigationTitle("Kelvin").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
