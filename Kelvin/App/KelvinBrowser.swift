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

import AuthenticationServices
import CryptoKit
import UIKit

/// External browser, PKCE and per-flow callback. No passwords or cookies are exposed to Kelvin.
@MainActor final class KelvinAccountAuthorization: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private static func base64url(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"") }
    private static func random() -> String { base64url(Data((0..<32).map { _ in UInt8.random(in:0...255) })) }
    static var googleClientID: String? {
        guard let id = Bundle.main.object(forInfoDictionaryKey:"KelvinGoogleOAuthClientID") as? String, id.range(of:"^[A-Za-z0-9-]+\\.apps\\.googleusercontent\\.com$",options:.regularExpression) != nil else { return nil }
        return id
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor() }
    private func browser(_ url: URL, scheme: String) async throws -> URL {
        guard session == nil else { throw KelvinError.busy }
        defer { session = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let auth = ASWebAuthenticationSession(url:url,callbackURLScheme:scheme) { callback,error in
                if let callback { continuation.resume(returning:callback) } else { continuation.resume(throwing:error ?? KelvinError.denied) }
            }
            auth.presentationContextProvider = self; auth.prefersEphemeralWebBrowserSession = true; session = auth
            if !auth.start() { continuation.resume(throwing:KelvinError.denied) }
        }
    }
    func openRouter() async throws -> String {
        let verifier = Self.random(), nonce = Self.random(), scheme = "com.kelvin.ac.connect"
        let callback = "\(scheme)://openrouter/\(nonce)"
        var url = URLComponents(string:"https://openrouter.ai/auth")!; url.queryItems = [.init(name:"callback_url",value:callback),.init(name:"code_challenge",value:Self.base64url(Data(SHA256.hash(data:Data(verifier.utf8))))),.init(name:"code_challenge_method",value:"S256")]
        let result = try await browser(url.url!,scheme:scheme)
        guard result.scheme == scheme, result.host == "openrouter", result.path == "/" + nonce, let values = URLComponents(url:result,resolvingAgainstBaseURL:false)?.queryItems, values.filter({$0.name == "code"}).count == 1, let code = values.first(where:{$0.name == "code"})?.value else { throw KelvinError.denied }
        return try await ProviderAuthorization().exchangeOpenRouter(code:code,verifier:verifier)
    }
    func google() async throws -> String {
        guard let id = Self.googleClientID else { throw KelvinError.denied }
        let scheme = id.split(separator:".").reversed().joined(separator:"."), redirect = scheme + ":/oauth2redirect/google", verifier = Self.random(), nonce = Self.random()
        var url = URLComponents(string:"https://accounts.google.com/o/oauth2/v2/auth")!; url.queryItems = ["client_id":id,"redirect_uri":redirect,"response_type":"code","scope":"https://www.googleapis.com/auth/cloud-platform","state":nonce,"code_challenge":Self.base64url(Data(SHA256.hash(data:Data(verifier.utf8)))),"code_challenge_method":"S256","access_type":"online","prompt":"consent"].map{.init(name:$0.key,value:$0.value)}
        let result = try await browser(url.url!,scheme:scheme)
        guard result.scheme == scheme, result.host == nil, result.path == "/oauth2redirect/google", let values = URLComponents(url:result,resolvingAgainstBaseURL:false)?.queryItems, values.filter({$0.name == "state"}).count == 1, values.first(where:{$0.name == "state"})?.value == nonce, values.filter({$0.name == "code"}).count == 1, let code = values.first(where:{$0.name == "code"})?.value else { throw KelvinError.denied }
        return try await ProviderAuthorization().exchangeGoogle(code:code,verifier:verifier,clientID:id,redirect:redirect)
    }
}
