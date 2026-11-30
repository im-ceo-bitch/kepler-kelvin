import SwiftUI
import WebKit

/// A user-driven, temporary browser. No JavaScript bridge, credential injection,
/// model access to DOM, or automatic actions. Agent automation is a separate contract.
@MainActor final class KelvinBrowserState: ObservableObject {
    @Published var url: URL?
    @Published var canBack = false
    @Published var canForward = false
    @Published var loading = false
    @Published var error: String?
    weak var web: WKWebView?
    func open(_ raw: String) {
        do { let target = try BrowserAddress.validate(raw); guard let web else { throw KelvinError.busy }; error = nil; web.load(URLRequest(url: target)) }
        catch { self.error = "Enter a valid HTTPS address without embedded credentials." }
    }
    func refresh(_ web: WKWebView) { url = web.url; canBack = web.canGoBack; canForward = web.canGoForward; loading = web.isLoading }
}
struct KelvinBrowserWebView: UIViewRepresentable {
    @ObservedObject var browser: KelvinBrowserState
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config); web.navigationDelegate = context.coordinator; web.uiDelegate = context.coordinator; browser.web = web; return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(browser) }
    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) { web.stopLoading(); web.navigationDelegate = nil; web.uiDelegate = nil }
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let browser: KelvinBrowserState
        init(_ browser: KelvinBrowserState) { self.browser = browser }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, (try? BrowserAddress.validate(url.absoluteString)) != nil else { decisionHandler(.cancel); return }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { browser.refresh(webView) }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { browser.refresh(webView) }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { browser.refresh(webView) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { browser.refresh(webView); browser.error = "Navigation failed." }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { browser.refresh(webView); browser.error = "Unable to open this page." }
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.targetFrame == nil, let url = action.request.url, (try? BrowserAddress.validate(url.absoluteString)) != nil { webView.load(action.request) }; return nil
        }
    }
}
struct KelvinBrowserPage: View {
    @StateObject private var browser = KelvinBrowserState()
    @State private var address = ""
    @State private var sessionID = UUID()
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("https://", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder).onSubmit { browser.open(address) }
                Button("Open") { browser.open(address) }
            }.padding(.horizontal, 12)
            HStack {
                KelvinIconButton(symbol: "chevron.left", label: "Back") { browser.web?.goBack() }.disabled(!browser.canBack)
                KelvinIconButton(symbol: "chevron.right", label: "Forward") { browser.web?.goForward() }.disabled(!browser.canForward)
                KelvinIconButton(symbol: browser.loading ? "xmark" : "arrow.clockwise", label: browser.loading ? "Stop loading" : "Reload") { if browser.loading { browser.web?.stopLoading(); browser.loading = false } else { browser.web?.reload() } }
                Spacer()
                Button("New session") { browser.web?.stopLoading(); browser.web = nil; browser.url = nil; browser.canBack = false; browser.canForward = false; browser.loading = false; browser.error = nil; address = ""; sessionID = UUID() }.font(.footnote)
            }.padding(.horizontal, 12)
            if let host = browser.url?.host { Label(host, systemImage: "lock").font(.caption).foregroundStyle(.secondary) }
            if let error = browser.error { Text(error).font(.caption).foregroundStyle(.secondary) }
            if browser.loading { ProgressView() }
            KelvinBrowserWebView(browser: browser).id(sessionID).frame(maxWidth: .infinity, maxHeight: .infinity)
            Text("Temporary browser session. Websites are not sent to AI models. Navigation is manual.").font(.caption2).foregroundStyle(.secondary).padding(8)
        }.onDisappear { browser.web?.stopLoading() }
    }
}
