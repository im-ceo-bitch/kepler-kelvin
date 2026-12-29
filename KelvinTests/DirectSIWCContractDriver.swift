import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
private final class EventTrace: @unchecked Sendable {
    private let lock = NSLock(); private var textAt: Date?; private var finishedAt: Date?
    func add(_ event: PassResponseEvent) {
        lock.lock(); defer { lock.unlock() }
        if case .text(let text) = event, text == "OK", textAt == nil { textAt = Date() }
        if case .completed = event { finishedAt = Date() }
    }
    func elapsed() -> TimeInterval { lock.lock(); defer { lock.unlock() }; guard let textAt, let finishedAt else { return -1 }; return finishedAt.timeIntervalSince(textAt) }
}
@main struct Test {
    static func main() async throws {
        if CommandLine.arguments.count == 2 {
            try await transportTests(base: CommandLine.arguments[1]); return
        }
        var n=0
        func check(_ value:Bool,_ msg:String) {precondition(value,msg);n+=1}
        let config=try PassSIWCConfiguration(clientID:"oaiapp_fixture",redirect:"https://wallet.example.org/auth/callback")
        let auth=try config.authorizationURL(state:"state",nonce:"nonce",challenge:"challenge",hostID:"urn:uuid:123")
        let c=URLComponents(url:auth,resolvingAgainstBaseURL:false)!
        check(c.host=="auth.openai.com","official host");check(c.path=="/api/accounts/authorize","official path")
        let q=Dictionary(uniqueKeysWithValues:c.queryItems!.map{($0.name,$0.value!)})
        check(q["client_id"]=="oaiapp_fixture","client");check(q["redirect_uri"]==config.redirect.absoluteString,"redirect");check(q["code_challenge_method"]=="S256","pkce");check(q["state"]=="state" && q["nonce"]=="nonce","state and nonce");check(q["resource"]==PassSIWCConfiguration.resource,"resource");check(PassSIWCConfiguration.hasPlanScope(q["scope"]!),"scope")
        for bad in ["","dynamic_agent_client","sk-test"] {check((try? PassSIWCConfiguration(clientID:bad,redirect:config.redirect.absoluteString))==nil,"invalid client")}
        for bad in ["http://wallet.example.org/cb","https://user@wallet.example.org/cb","https://wallet.example.org/cb?x=1","https://wallet.example.org/cb#f","https://localhost/cb","https://wallet.example.org:8443/cb"] {check((try? PassSIWCConfiguration(clientID:config.clientID,redirect:bad))==nil,"unsafe redirect")}
        let base=config.redirect.absoluteString
        let valid=try config.code(from:URL(string:base+"?code=abc%2B123&state=state")!,state:"state");check(valid=="abc+123","callback")
        for bad in [base+"?code=abc&state=bad",base+"?code=abc&code=def&state=state",base+"?state=state&error=access_denied",base+"?code=abc&state=state&client_id=evil",base+"?code=abc&state=state&iss=https://evil.example",base+"?code=abc&state=state#x","https://evil.example/auth/callback?code=abc&state=state","https://wallet.example.org/other?code=abc&state=state"] {check((try? config.code(from:URL(string:bad)!,state:"state"))==nil,"callback rejected")}
        let loop = try PassSIWCConfiguration.loopback(port:1455)
        let loopBase = loop.redirect.absoluteString
        check(loop.matchesAttempt(URL(string:loopBase+"?state=state&code=abc")!,state:"state"),"correlated malformed registration")
        check((try? loop.registration(from:URL(string:loopBase+"?state=state&code=abc")!,state:"state")) == nil,"correlation never accepts missing client ID")
        check(loop.matchesAttempt(URL(string:loopBase+"?state=state&error=access_denied")!,state:"state"),"correlated denial")
        check(!loop.matchesAttempt(URL(string:loopBase+"?state=wrong&code=abc")!,state:"state"),"unrelated state ignored")
        check(!loop.matchesAttempt(URL(string:loopBase+"?state=state&state=state")!,state:"state"),"duplicate state ignored")
        check(!loop.matchesAttempt(URL(string:"http://127.0.0.1:1456/auth/callback?state=state")!,state:"state"),"wrong port ignored")
        check(!loop.matchesAttempt(URL(string:loopBase+"?state=state#fragment")!,state:"state"),"fragment ignored")
        check(!PassSIWCConfiguration.hasPlanScope("openid profile email"),"identity not inference")
        check(String(data:PassSIWCConfiguration.form(["code":"a+b c&d"]),encoding:.utf8)=="code=a%2Bb%20c%26d","form escaping")
        let modelData=Data(#"{"models":[{"slug":"gpt-test","visibility":"list"},{"slug":"hidden","visibility":"hidden"},{"slug":"../bad","visibility":"list"},{"slug":"gpt-test","visibility":"list"}]}"#.utf8)
        let models=try PassSIWCConfiguration.models(modelData);check(models==["openai/gpt-test"],"catalog")
        let mixed=Data(#"{"models":[null,42,{}, {"slug":"missing-visibility"},{"visibility":"hidden"},{"slug":123,"visibility":"list"},{"slug":"gpt-first","visibility":"list"},{"slug":"gpt-second","visibility":"list","display_name":null},{"slug":"gpt-first","visibility":"list"}]}"#.utf8)
        let contextFixture = Data(#"{"models":[{"slug":"gpt-test","visibility":"list","context_window":262144},{"slug":"hidden","visibility":"hidden","context_window":100000},{"slug":"bad","visibility":"list","context_window":"large"},{"slug":"duplicate","visibility":"list","context_window":128000},{"slug":"duplicate","visibility":"list","context_window":256000}]}"#.utf8)
        check(PassSIWCConfiguration.contextLimits(contextFixture,eligible:["openai/gpt-test","openai/hidden","openai/bad","openai/duplicate"]) == ["openai/gpt-test":262144],"only unambiguous numeric context capability")
        check(PassSIWCConfiguration.contextLimits(modelData,eligible:models).isEmpty,"missing context capability remains unknown")
        // Intercept before URLRequest construction. Never send the synthetic value.
        let paste = KelvinPasteGuard.shared
        let now = ContinuousClock.now
        let sample = "example-🍋-701.9"
        paste.remember(sample, now: now)
        check(!paste.matches("example-🍋-701.8"), "different suffix")
        for text in [sample, "caption " + sample, "history [" + sample + "]", "quick " + sample,
                     "title=" + sample, "diagnostic " + sample] {
            check(!PassCloudPrivacy.permits(text, secrets: []), "paste policy")
            check((try? PassSIWCInferenceTransport.request(prompt:text,model:"openai/gpt-test",access:"fixture")) == nil,
                "refuse request before transport")
        }
        paste.remember("70", now: now)
        check(paste.matches("code 70.") && !paste.matches("6709"), "short token")
        check(!paste.matches(sample, now: now.advanced(by: .seconds(301))), "expired hints")
        let largeRequest = try PassSIWCInferenceTransport.request(prompt:String(repeating:"a",count:32768),model:"openai/gpt-test",access:"fixture")
        check((largeRequest.httpBody?.count ?? 0) > 32768,"large context transport")
        check((try? PassSIWCInferenceTransport.request(prompt:String(repeating:"a",count:262145),model:"openai/gpt-test",access:"fixture")) == nil,"bounded transport")
        let mixedModels=try PassSIWCConfiguration.models(mixed)
        check(mixedModels==["openai/gpt-first","openai/gpt-second"],"skip malformed rows preserve order")
        let emptyModels=try PassSIWCConfiguration.models(Data(#"{"models":[]}"#.utf8))
        check(emptyModels.isEmpty,"empty list not fallback")
        let hiddenModels=try PassSIWCConfiguration.models(Data(#"{"models":[{"slug":"hidden","visibility":"hidden"},{}]}"#.utf8))
        check(hiddenModels.isEmpty,"no displayable models")
        for (body,reason) in [("","EMPTY_BODY"),("<html>private</html>","INVALID_JSON"),("[]","INVALID_ENVELOPE"),(#"{"models":null}"#,"MODELS_NOT_ARRAY"),(#"{"data":[{"id":"gpt-test"}]}"#,"UNEXPECTED_DATA_ENVELOPE"),(#"{"private":"secret"}"#,"MODELS_MISSING")] {
            do { _=try PassSIWCConfiguration.models(Data(body.utf8));preconditionFailure("invalid accepted") }
            catch let error as PassChatGPTError {check(error.diagnostic=="MODEL_CATALOG · HTTP 200 · "+reason,"safe catalog shape diagnostic")}
        }
        let many=try JSONSerialization.data(withJSONObject:["models":(0..<100).map{["slug":"gpt-\($0)","visibility":"list"]}])
        let capped=try PassSIWCConfiguration.models(many);check(capped.count==80 && capped.last=="openai/gpt-79","bounded catalog order")
        check(PassSIWCConfiguration.rsaPKCS1(modulus:Data(repeating:0x80,count:256),exponent:Data([1,0,1]))?.first==0x30,"DER")
        check(PassSIWCConfiguration.rsaPKCS1(modulus:Data(repeating:0x80,count:128),exponent:Data([1,0,1]))==nil,"short RSA")
        check(PassSIWCConfiguration.rsaPKCS1(modulus:Data(repeating:0x80,count:256),exponent:Data([4]))==nil,"even exponent")
        func stream(_ events:[String]) throws -> String {var p=PassSIWCResponseParser();for e in events {try p.line("data: "+e);try p.line("")};return try p.finish()}
        let delta=#"{"type":"response.output_text.delta","delta":"hello"}"#, end=#"{"type":"response.completed","response":{"status":"completed"}}"#
        check((try? stream([delta,end]))=="hello","completed stream")
        check((try? stream([delta]))==nil,"truncated stream")
        check((try? stream([delta,#"{"type":"response.failed"}"#]))==nil,"failed stream")
        check((try? stream([delta,#"{"type":"response.incomplete"}"#]))==nil,"incomplete stream")
        check((try? stream([delta,end,delta]))==nil,"late delta")
        check((try? stream([end]))==nil,"empty reply")
        check((try? stream([delta,#"{"type":"response.completed","response":{"status":"failed"}}"#]))==nil,"failed status")
        // Real wire fixtures exercise the same byte decoder as URLSession.
        func wire(_ body:String) throws -> String {var p=PassSIWCResponseParser();for b in body.utf8 {try p.feed(b)};return try p.finish()}
        let finalText=#"{"type":"response.completed","response":{"status":"completed","output":[{"type":"reasoning","summary":[{"text":"not an answer"}]},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Привет 👋"}]}]}}"#
        check((try? stream([finalText]))=="Привет 👋","terminal output without deltas")
        check((try? stream([delta,finalText]))=="Привет 👋","no duplication of terminal output")
        let minimalEnd=#"{"type":"response.completed","response":{}}"#
        check((try? stream([delta,minimalEnd]))=="hello","terminal event without redundant status")
        for sep in ["\n","\r\n","\r"] {
            let payload=["\u{FEFF}: heartbeat","event: response.completed","data: "+finalText,"","data: [DONE]","", ""].joined(separator:sep)
            check((try? wire(payload))=="Привет 👋","wire newline and UTF8")
        }
        check((try? wire("event: response.output_text.delta\ndata: {\"delta\":\"hello\"}\n\nevent: response.completed\ndata: {\"response\":{}}\n\n"))=="hello","named SSE events")
        check((try? wire("data: {\n data: bad\n\n"))==nil,"malformed SSE JSON")
        let broken:[(String,String)]=[("data: "+delta+"\n\n","MISSING_COMPLETION"),("data: "+end+"\n\n","EMPTY_OUTPUT_TEXT"),("data: not-json\n\n","INVALID_EVENT_JSON"),("event: response.failed\ndata: "+delta+"\n\n","EVENT_TYPE_MISMATCH"),("data: "+delta+"\n\ndata: "+end+"\n\ndata: "+delta+"\n\n","EVENT_AFTER_COMPLETION"),("data: {\"type\":\"response.completed\"}\n\n","MISSING_FINAL_RESPONSE")]
        for (body,reason) in broken {do {_=try wire(body);preconditionFailure("invalid stream accepted")} catch let error as PassChatGPTError {check(error.diagnostic=="MODEL_RESPONSE · HTTP 200 · "+reason,"stream failure reason")}}
        for (raw,reason) in [("application/json","UNEXPECTED_JSON"),("text/html","UNEXPECTED_HTML"),("text/event-streaming","UNEXPECTED_CONTENT_TYPE")] {do {try PassSIWCResponseParser.validateContentType(raw);preconditionFailure("wrong content type")} catch let error as PassChatGPTError {check(error.diagnostic=="MODEL_RESPONSE · HTTP 200 · "+reason,"media type reason")}}
        try PassSIWCResponseParser.validateContentType("Text/Event-Stream; charset=utf-8");check(true,"SSE media type")
        // Regression: HTTP 200 with no Content-Type on a real device.
        func httpWire(_ body: String, media: String?) throws -> String {
            var p = try PassSIWCResponseParser(contentType: media)
            for b in body.utf8 { try p.feed(b) }
            return try p.finish()
        }
        let validWire = "data: " + delta + "\n\ndata: " + end + "\n\n"
        for media: String? in [nil, "", "  ", "text/event-stream; charset=utf-8"] {
            check((try? httpWire(validWire, media:media)) == "hello", "valid response with optional header")
            check((try? httpWire("\u{FEFF}: heartbeat\r\n\r\nevent: response.completed\r\ndata: " + finalText + "\r\n\r\n", media:media)) == "Привет 👋", "terminal text with optional header")
        }
        let headerlessFailures = [("", "HEADERLESS_EMPTY_BODY"), ("\n \n", "HEADERLESS_EMPTY_BODY"), ("<html>private</html>", "HEADERLESS_HTML"), ("{\"private\":true}", "HEADERLESS_JSON"), ("[]", "HEADERLESS_JSON"), ("private text", "HEADERLESS_NOT_SSE"), ("data: " + delta + "\n\n", "MISSING_COMPLETION"), ("data: " + end + "\n\n", "EMPTY_OUTPUT_TEXT"), ("data: broken\n\n", "INVALID_EVENT_JSON"), ("data: [DONE]\n\n", "MISSING_COMPLETION"), (": heartbeat\n\n", "MISSING_COMPLETION")]
        for (body, reason) in headerlessFailures {
            do { _ = try httpWire(body, media:nil); preconditionFailure("invalid headerless body accepted") }
            catch let error as PassChatGPTError { check(error.diagnostic == "MODEL_RESPONSE · HTTP 200 · " + reason, "headerless diagnostic") }
        }
        check((try? httpWire(validWire, media:"text/html")) == nil, "explicit HTML rejected even with SSE body")
        check((try? httpWire(validWire, media:"application/json")) == nil, "explicit JSON rejected even with SSE body")
        check((try? httpWire("<html>\n" + validWire, media:nil)) == nil, "reject disguised HTML")
        let terminalErrors=[("subscription_sharing_usage_limit_exceeded","USAGE_LIMIT"),("subscription_sharing_user_not_eligible","PLAN_ACCESS_DENIED"),("token_expired","AUTH_EXPIRED"),("subscription_sharing_usage_unavailable","TEMPORARY_UNAVAILABLE"),("subscription_sharing_user_unavailable","TEMPORARY_UNAVAILABLE"),("subscription_sharing_unsupported_capability","UNSUPPORTED_CAPABILITY")]
        for (code,expected) in terminalErrors {let body=try JSONSerialization.data(withJSONObject:["type":"response.failed","response":["error":["code":code,"message":"secret must not be shown"]]]);do {_=try stream([delta,String(decoding:body,as:UTF8.self)]);preconditionFailure("failed stream accepted")} catch let error as PassChatGPTError {check(error.code==expected && error.diagnostic=="MODEL_RESPONSE · HTTP 200 · STREAM_FAILED · "+code,"server error code retained")}}
        let incomplete=#"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#
        do {_=try stream([delta,incomplete]);preconditionFailure("incomplete accepted")} catch let error as PassChatGPTError {check(error.diagnostic=="MODEL_RESPONSE · HTTP 200 · STREAM_INCOMPLETE · max_output_tokens","incomplete reason")}
        let refused=#"{"type":"response.completed","response":{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"refusal","refusal":"not allowed"}]}]}}"#
        check((try? stream([refused]))==nil,"refusal not a successful text response")
        let dynamic=try PassSIWCConfiguration.loopback(port:43210)
        let url=try dynamic.authorizationURL(state:"state",nonce:"nonce",challenge:"challenge",hostID:"urn:uuid:123")
        let dynamicQ=Dictionary(uniqueKeysWithValues:URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!.map{($0.name,$0.value!)})
        check(dynamicQ["client_id"]=="dynamic_agent_client","dynamic first sign in")
        check(dynamicQ["agent_name_hint"]=="Kelvin","own app identity")
        check(dynamicQ["redirect_uri"]=="http://127.0.0.1:43210/auth/callback","loopback exact")
        let good=dynamic.redirect.absoluteString+"?code=abc%2B123&state=state&client_id=oaiapp_fixture"
        let registration=try dynamic.registration(from:URL(string:good)!,state:"state")
        check(registration.code=="abc+123" && registration.clientID=="oaiapp_fixture","issued client exchange")
        for bad in ["?code=abc&state=state","?code=abc&state=state&client_id=dynamic_agent_client","?code=abc&state=wrong&client_id=oaiapp_fixture","?code=abc&state=state&client_id=oaiapp_a&client_id=oaiapp_b"] {check((try? dynamic.registration(from:URL(string:dynamic.redirect.absoluteString+bad)!,state:"state"))==nil,"reject invalid registration")}
        let returning=try PassSIWCConfiguration.loopback(port:43211,clientID:registration.clientID)
        let returningURL=try returning.authorizationURL(state:"new",nonce:"n",challenge:"c",hostID:"urn:uuid:123",idTokenHint:"hint")
        let returningQ=Dictionary(uniqueKeysWithValues:URLComponents(url:returningURL,resolvingAgainstBaseURL:false)!.queryItems!.map{($0.name,$0.value!)})
        check(returningQ["client_id"]=="oaiapp_fixture" && returningQ["agent_name_hint"]==nil && returningQ["id_token_hint"]=="hint","returning client")
        check((try? returning.registration(from:URL(string:returning.redirect.absoluteString+"?code=abc&state=new&client_id=oaiapp_wrong")!,state:"new"))==nil,"reject substituted issued ID")
        check(returningQ["prompt"] == nil, "no forced consent on normal reconnect")
        let consent = try returning.authorizationURL(state:"new",nonce:"n",challenge:"c",hostID:"urn:uuid:123",requestConsent:true)
        check(URLComponents(url:consent,resolvingAgainstBaseURL:false)?.queryItems?.contains(URLQueryItem(name:"prompt",value:"consent")) == true,"explicit consent")
        let firstConsent = try dynamic.authorizationURL(state:"state",nonce:"n",challenge:"c",hostID:"urn:uuid:123",requestConsent:true)
        check(URLComponents(url:firstConsent,resolvingAgainstBaseURL:false)?.queryItems?.contains(where:{$0.name=="prompt"}) == false,"first registration uses normal consent")
        for (query, expected) in [("state=new&error=access_denied","AUTH_CANCELLED"),("state=new&error=invalid_client","CLIENT_CONFIGURATION_REQUIRED"),("state=wrong&error=access_denied","INVALID_CALLBACK")] {
            do { _ = try returning.registration(from: URL(string:returning.redirect.absoluteString+"?"+query)!,state:"new");preconditionFailure("error callback accepted") }
            catch let error as PassChatGPTError { check(error.code == expected,"correlated OAuth error") }
        }
        let connection = UUID()
        let snapshot = PassSIWCModelSnapshot(subject:"fixture",clientID:"oaiapp_fixture",models:["openai/gpt-fixture"],limits:[:],selected:"openai/gpt-fixture",checkedAt:Date(),testedModel:"openai/gpt-fixture",connectionID:connection)
        check(snapshot.matches(subject:"fixture",clientID:"oaiapp_fixture",connectionID:connection),"same connection snapshot")
        check(!snapshot.matches(subject:"fixture",clientID:"oaiapp_fixture",connectionID:UUID()),"reject old connection snapshot")
        check(!snapshot.matches(subject:"other",clientID:"oaiapp_fixture",connectionID:connection),"reject other identity snapshot")
        for code in ["invalid_grant","invalid_refresh_token","token_expired","refresh_token_expired","refresh_token_invalidated","refresh_token_reused"] {
            let body = try JSONSerialization.data(withJSONObject:["error":code])
            check(PassSIWCDiagnostics.http(.refresh,status:400,body:body).code == "AUTH_EXPIRED","terminal rotation error")
        }
        check(PassSIWCDiagnostics.http(.refresh,status:503,body:Data()).code == "TEMPORARY_UNAVAILABLE","retry transient outage without clearing credentials")
        let request="GET /auth/callback?code=abc%2B123&state=state&client_id=oaiapp_fixture HTTP/1.1\r\nHost: 127.0.0.1:43210\r\n\r\n"
        let parsed=try dynamic.httpCallback(Data(request.utf8))
        check(parsed.absoluteString==good,"HTTP callback")
        for bad in [request.replacingOccurrences(of:"GET",with:"POST"),request.replacingOccurrences(of:"43210",with:"43211"),request.replacingOccurrences(of:"/auth/callback?",with:"/other?"),request+"body",request.replacingOccurrences(of:"Host:",with:"X-Host:"),request.replacingOccurrences(of:"127.0.0.1",with:"localhost")] {check((try? dynamic.httpCallback(Data(bad.utf8)))==nil,"reject invalid HTTP callback")}
        for bad in ["http://localhost:43210/auth/callback","http://0.0.0.0:43210/auth/callback","http://127.0.0.1:43210/other","https://example.com/auth/callback"] {check((try? PassSIWCConfiguration(clientID:PassSIWCConfiguration.dynamicClient,redirect:bad))==nil,"reject unsafe dynamic redirect")}
        let oauthError=Data(#"{"error":"invalid_grant","error_description":"private value"}"#.utf8)
        let exchange=PassSIWCDiagnostics.http(.tokenExchange,status:400,body:oauthError)
        check(exchange.code=="AUTH_CODE_EXPIRED","fresh authorization required")
        check(exchange.diagnostic=="TOKEN_EXCHANGE · HTTP 400 · invalid_grant","original OAuth code")
        check(PassSIWCDiagnostics.http(.refresh,status:400,body:oauthError).code=="AUTH_EXPIRED","expired refresh")
        let catalogError=Data(#"{"error":{"code":"insufficient_permissions","message":"private value"}}"#.utf8)
        let forbidden=PassSIWCDiagnostics.http(.catalog,status:403,body:catalogError)
        check(forbidden.code=="PLAN_ACCESS_DENIED","catalog denied")
        check(forbidden.diagnostic=="MODEL_CATALOG · HTTP 403 · insufficient_permissions","catalog stage")
        check(PassSIWCDiagnostics.http(.inference,status:429,body:Data()).code=="USAGE_LIMIT","inference limit")
        check(PassSIWCDiagnostics.http(.identity,status:401,body:Data()).diagnostic=="ID_TOKEN · HTTP 401","JWKS stage")
        check(PassSIWCDiagnostics.http(.catalog,status:401,body:Data()).code=="AUTH_EXPIRED","catalog token rejected")
        for unsafe in ["sk-secret", "eyJxxx", "oaiapp_secret", "Bearer", "https://example.org", "private value", "user@example.org", "abc.def", String(repeating:"a",count:65)] {
            check(PassSIWCDiagnostics.safeCode(unsafe)==nil,"redact unsafe diagnostic")
        }
        check(PassSIWCDiagnostics.serverCode(Data(#"{"error_description":"never show this"}"#.utf8))==nil,"never display error description")
        check(PassSIWCDiagnostics.serverCode(Data(repeating:65,count:16385))==nil,"bounded error body")
        check(PassSIWCDiagnostics.local(.catalog,URLError(.timedOut)).diagnostic=="MODEL_CATALOG · URLSession -1001","network stage")
        check(PassSIWCDiagnostics.local(.identity,PassChatGPTError(code:"INVALID_ID_TOKEN")).diagnostic=="ID_TOKEN · INVALID_ID_TOKEN","signature check stage")
        check(PassSIWCDiagnostics.local(.tokenExchange,exchange).diagnostic==exchange.diagnostic,"preserve original error")
        check(PassSIWCInferenceTransport.isPreHTTPDNSFailure(URLError(.cannotFindHost), status: nil, received: 0), "DNS -1003")
        check(PassSIWCInferenceTransport.isPreHTTPDNSFailure(URLError(.dnsLookupFailed), status: nil, received: 0), "DNS lookup")
        check(!PassSIWCInferenceTransport.isPreHTTPDNSFailure(URLError(.timedOut), status: nil, received: 0), "no timeout replay")
        check(!PassSIWCInferenceTransport.isPreHTTPDNSFailure(URLError(.cannotFindHost), status: 200, received: 0), "no HTTP replay")
        check(!PassSIWCInferenceTransport.isPreHTTPDNSFailure(URLError(.cannotFindHost), status: nil, received: 1), "no partial replay")
        var attempts = 0
        let recovered = try await PassSIWCInferenceTransport.retryDNS {
            attempts += 1
            if attempts == 1 { throw PassChatGPTError(code: "DNS_LOOKUP_FAILED") }
            return "OK"
        }
        check(recovered == "OK" && attempts == 2, "one DNS recovery")
        attempts = 0
        do { _ = try await PassSIWCInferenceTransport.retryDNS { attempts += 1; throw PassChatGPTError(code: "DNS_LOOKUP_FAILED") }; preconditionFailure("persistent DNS accepted") }
        catch let e as PassChatGPTError { check(e.code == "DNS_LOOKUP_FAILED" && attempts == 2, "bounded DNS retry") }
        attempts = 0
        do { _ = try await PassSIWCInferenceTransport.retryDNS { attempts += 1; throw PassChatGPTError(code: "NETWORK_FAILURE") }; preconditionFailure("network error accepted") }
        catch let e as PassChatGPTError { check(e.code == "NETWORK_FAILURE" && attempts == 1, "no ambiguous replay") }
        var cited = PassSIWCResponseParser()
        let event = #"{"type":"response.completed","response":{"model":"gpt-fixture","status":"completed","output":[{"type":"web_search_call","status":"completed"},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"OK","annotations":[{"type":"url_citation","url":"https://example.org/article","title":"Article"},{"type":"url_citation","url":"https://example.org/article","title":"Duplicate"},{"type":"url_citation","url":"https://user:pass@example.org","title":"Unsafe"},{"type":"url_citation","url":"javascript:alert(1)","title":"Unsafe"}]}]}]}}"#
        try cited.line("data: " + event); try cited.line(""); let output = try cited.finish()
        check(output == "OK" && cited.info.model == "gpt-fixture", "actual model metadata")
        check(cited.info.citations == [PassCitation(title:"Article",url:"https://example.org/article")], "deduplicate and reject unsafe citation URLs")
        check(cited.info.searched, "real web tool status")
        let web = try PassSIWCInferenceTransport.request(prompt:"fixture",model:"openai/gpt-fixture",access:"fixture-token",webSearch:true)
        let webBody = try JSONSerialization.jsonObject(with:web.httpBody!) as! [String:Any]
        check((webBody["tools"] as? [[String:String]])?.first?["type"] == "web_search" && (webBody["tool_choice"] as? [String:String])?["type"] == "web_search", "explicit web tool request")
        print("PASS \(n) mobile SIWC contract scenarios")
    }
    static func transportTests(base: String) async throws {
        let built = try PassSIWCInferenceTransport.request(prompt:"fixture prompt",model:"openai/gpt-fixture",access:"fixture-token")
        precondition(built.url?.absoluteString == "https://api.openai.com/v1/responses")
        precondition(built.httpMethod == "POST")
        precondition(built.value(forHTTPHeaderField:"Authorization") == "Bearer fixture-token")
        let body = try JSONSerialization.jsonObject(with:built.httpBody!) as! [String:Any]
        precondition(body["model"] as? String == "gpt-fixture" && body["stream"] as? Bool == true && body["store"] as? Bool == false)
        func request(_ route:String) -> URLRequest { var r = built; r.url = URL(string:base+route)!; return r }
        for route in ["/sse", "/headerless", "/terminal"] {
            let answer = try await PassSIWCInferenceTransport.execute(request(route))
            precondition(answer == "OK", "unexpected transport result")
        }
        let cases:[(String,String,String)] = [
            ("/empty","INVALID_MODEL_RESPONSE","HEADERLESS_EMPTY_BODY"),
            ("/html","INVALID_MODEL_RESPONSE","UNEXPECTED_HTML"),
            ("/truncated","INVALID_MODEL_RESPONSE","MISSING_COMPLETION"),
            ("/limit","USAGE_LIMIT","subscription_sharing_usage_limit_exceeded"),
            ("/json-error","USAGE_LIMIT","subscription_sharing_usage_limit_exceeded"),
            ("/redirect","INVALID_MODEL_RESPONSE","HTTP 302"),
            ("/failed","PLAN_ACCESS_DENIED","subscription_sharing_user_not_eligible")]
        for (path,code,reason) in cases {
            do { _ = try await PassSIWCInferenceTransport.execute(request(path)); preconditionFailure("transport accepted invalid response: " + path) }
            catch let e as PassChatGPTError {
                precondition(e.code == code && e.diagnostic?.contains(reason) == true && e.diagnostic?.contains("BYTES=") == true && e.diagnostic?.contains("req_fixture") == true && e.diagnostic?.contains("kelvin-") == true, "unexpected diagnostic: " + (e.diagnostic ?? e.code))
                precondition(e.diagnostic?.contains("never-log-this") != true && e.diagnostic?.contains("fixture-token") != true)
            }
        }
        let pending = Task { try await PassSIWCInferenceTransport.execute(request("/slow")) }
        try await Task.sleep(nanoseconds:100_000_000); pending.cancel()
        do { _ = try await pending.value; preconditionFailure("cancel accepted") } catch is CancellationError {}
        let trace = EventTrace()
        let liveAnswer = try await PassSIWCInferenceTransport.execute(request("/live"), onEvent: { trace.add($0) })
        precondition(liveAnswer == "OK" && trace.elapsed() >= 0.3, "text must arrive before completion, not simulated after the fact")
        print("PASS 12 HTTP transport integration scenarios (local HTTP fixture)")
    }

}
