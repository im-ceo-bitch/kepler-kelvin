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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @State private var ready = false

    private var payload: KelvinFormaPayload {
        let dark = scheme == .dark
        let rgb = KelvinDesign.accents.first(where: { $0.0 == accent })?.1
        let color = accent == "Black" || rgb == nil ? (dark ? "#E6E6E6" : "#242424") : String(format: "#%06X", rgb ?? 0x242424)
        let label: String
        if accent == "Black" || rgb == nil { label = dark ? "#171717" : "#FFFFFF" }
        else {
            let value = rgb ?? 0x242424
            let channels = [Double((value >> 16) & 255), Double((value >> 8) & 255), Double(value & 255)].map { component -> Double in
                let v = component / 255
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            label = (0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]) > 0.179 ? "#111111" : "#FFFFFF"
        }
        return .init(state: state, size: max(1, Int(size.rounded())), foreground: color,
                     background: label, paused: !active || scenePhase != .active, reduced: reduced, interactive: interactive)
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
