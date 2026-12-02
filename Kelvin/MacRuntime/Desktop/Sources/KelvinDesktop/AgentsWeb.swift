import AppKit
import SwiftUI
import WebKit
import DesktopCore

@MainActor struct AgentsWeb: NSViewRepresentable {
    let pairing: Pairing
    @Binding var notice:String
    func makeCoordinator() -> Coordinator { Coordinator(pairing:pairing,notice:$notice) }
    func makeNSView(context:Context) -> WKWebView {
        let config=WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        config.applicationNameForUserAgent="KelvinDesktop/1"
        config.defaultWebpagePreferences.allowsContentJavaScript=true
        config.preferences.javaScriptCanOpenWindowsAutomatically=false
        let web=WKWebView(frame:.zero,configuration:config); web.navigationDelegate=context.coordinator
        var request=URLRequest(url:pairing.origin,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:45)
        request.setValue("Bearer "+pairing.token,forHTTPHeaderField:"Authorization"); web.load(request); return web
    }
    func updateNSView(_ nsView:WKWebView,context:Context) {}
    static func dismantleNSView(_ nsView:WKWebView,coordinator:Coordinator) { nsView.stopLoading(); nsView.navigationDelegate=nil }
    @MainActor final class Coordinator:NSObject,WKNavigationDelegate {
        let pairing:Pairing; @Binding var notice:String
        init(pairing:Pairing,notice:Binding<String>) { self.pairing=pairing; _notice=notice }
        func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
            guard let url=action.request.url,pairing.rootDocument(url),action.targetFrame?.isMainFrame==true else { decisionHandler(.cancel); return }
            decisionHandler(.allow)
        }
        func webView(_ webView:WKWebView,decidePolicyFor response:WKNavigationResponse,decisionHandler:@escaping(WKNavigationResponsePolicy)->Void) {
            guard let http=response.response as? HTTPURLResponse,let url=http.url,pairing.rootDocument(url),http.statusCode==200,http.mimeType=="text/html",response.isForMainFrame else { notice="Agents page denied. Check private HTTPS and pairing."; decisionHandler(.cancel); return }
            decisionHandler(.allow)
        }
        func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { notice="Could not load Agents. Check the private Mac service and TLS certificate." }
        func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { notice="Agents page failed. Reconnect from the toolbar." }
        func webViewWebContentProcessDidTerminate(_ webView:WKWebView) { notice="Agents page stopped. Reconnect; Mac jobs may still be running." }
    }
}
