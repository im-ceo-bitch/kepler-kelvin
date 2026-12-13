import SwiftUI
import AuthenticationServices
import CryptoKit
import Security
import UIKit

private struct KelvinMailCredential: Codable, Identifiable, Equatable {
    let id: UUID
    let provider: KelvinMailProvider
    let subject: String
    let email: String
    let client: String
    var work: Bool
    var days: Int
    var access: String
    var refresh: String
    var scope: String
    var expires: Date
    var checked: Date
    let consentedAt: Date
}

// Independent, device-only Keychain item. Never part of Vault, cloud snapshots or .kelvinpass.
private enum KelvinMailKeychain {
    static func query(_ owner: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.kelvin.ac.mail.v1." + owner, kSecAttrAccount as String: "connections", kSecAttrSynchronizable as String: false] }
    static func load(_ owner: String) throws -> [KelvinMailCredential] {
        var q = query(owner); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else { throw KelvinMailError.storage }
        return try JSONDecoder().decode([KelvinMailCredential].self, from: data)
    }
    static func save(_ values: [KelvinMailCredential], owner: String) throws {
        let q = query(owner)
        if values.isEmpty { let status = SecItemDelete(q as CFDictionary); guard status == errSecSuccess || status == errSecItemNotFound else { throw KelvinMailError.storage }; return }
        let data = try JSONEncoder().encode(values)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound { var item = q; item[kSecValueData as String] = data; item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly; guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw KelvinMailError.storage } }
        else if status != errSecSuccess { throw KelvinMailError.storage }
    }
}

private final class KelvinMailNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor private final class KelvinMailBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var pending: CheckedContinuation<URL, Error>?
    private var attempt = UUID()
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
    func open(_ url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            guard pending == nil else { continuation.resume(throwing: KelvinMailError.denied); return }
            pending = continuation
            let id = UUID(); attempt = id
            let web = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { [weak self] url, _ in
                Task { @MainActor in if self?.attempt == id { self?.finish(url) } }
            }
            session = web; web.presentationContextProvider = self; web.prefersEphemeralWebBrowserSession = true
            if !web.start() { finish(nil) }
        }
    }
    private func finish(_ url: URL?) {
        let continuation = pending; pending = nil; session = nil; attempt = UUID()
        if let url { continuation?.resume(returning: url) } else { continuation?.resume(throwing: KelvinMailError.cancelled) }
    }
    func cancel() { let web = session; finish(nil); web?.cancel() }
}

@MainActor private final class KelvinMailModel: ObservableObject {
    @Published private(set) var accounts: [KelvinMailCredential] = []
    @Published private(set) var busy = false
    @Published private(set) var loaded = false
    @Published var message: String?
    private let owner: String
    private let browser = KelvinMailBrowser()
    private var generation = UUID()
    private let network: URLSession = {
        let c = URLSessionConfiguration.ephemeral; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.urlCache = nil; c.requestCachePolicy = .reloadIgnoringLocalCacheData; c.timeoutIntervalForRequest = 30; c.timeoutIntervalForResource = 60; c.urlCredentialStorage = nil
        return URLSession(configuration: c, delegate: KelvinMailNoRedirect(), delegateQueue: nil)
    }()
    init(owner: String) { self.owner = owner }
    private func ensure(_ epoch: UUID) throws {
        guard epoch == generation, !Task.isCancelled, UIApplication.shared.isProtectedDataAvailable, KelvinSessionStore.read()?.account.id == owner else { throw KelvinMailError.cancelled }
    }
    func load() {
        do { try ensure(generation); accounts = try KelvinMailKeychain.load(owner); loaded = true; message = nil }
        catch { accounts = []; loaded = false; message = KelvinMailError.storage.rawValue }
    }
    func close() { generation = UUID(); browser.cancel(); accounts = []; loaded = false; busy = false }
    static func configuration(_ provider: KelvinMailProvider) throws -> KelvinMailOAuth {
        let bundle = Bundle.main
        let key = provider.google ? "KelvinMailGoogleClientID" : "KelvinMailMicrosoftClientID"
        let client = bundle.object(forInfoDictionaryKey: key) as? String ?? ""
        let types = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        return try KelvinMailOAuth(provider: provider, client: client, registeredSchemes: types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] })
    }
    private func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw KelvinMailError.denied }
        return Self.base64(Data(bytes))
    }
    private static func base64(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    private struct Tokens: Decodable { let access_token: String; let refresh_token: String?; let expires_in: Double; let scope: String?; let token_type: String }
    private struct Profile: Decodable { let emailAddress: String?; let id: String?; let mail: String?; let userPrincipalName: String? }
    private func data(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await network.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw KelvinMailError.response }
        if http.statusCode == 401 || http.statusCode == 403 { throw KelvinMailError.expired }
        if http.statusCode == 400, request.httpMethod == "POST", let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any], payload["error"] as? String == "invalid_grant" { throw KelvinMailError.expired }
        guard (200..<300).contains(http.statusCode), data.count <= 256_000 else { throw KelvinMailError.network }; return data
    }
    private func tokens(_ config: KelvinMailOAuth, fields: [String: String], previousScope: String? = nil) async throws -> (Tokens, String) {
        var request = URLRequest(url: config.provider.token); request.httpMethod = "POST"; request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = fields; form["client_id"] = config.client; request.httpBody = KelvinMailOAuth.form(form)
        let token = try JSONDecoder().decode(Tokens.self, from: await data(request))
        guard token.token_type.lowercased() == "bearer", !token.access_token.isEmpty, token.expires_in.isFinite, token.expires_in > 0, token.expires_in <= 86400, let scope = token.scope ?? previousScope, config.allows(scope) else { throw KelvinMailError.denied }; return (token, scope)
    }
    private func profile(_ config: KelvinMailOAuth, access: String) async throws -> (String, String) {
        var request = URLRequest(url: config.provider.profile); request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        let value = try JSONDecoder().decode(Profile.self, from: await data(request))
        guard let email = config.provider.google ? value.emailAddress : (value.mail ?? value.userPrincipalName), email.contains("@"), email.count <= 320 else { throw KelvinMailError.response }
        guard let subject = config.provider.google ? email.lowercased() : value.id, !subject.isEmpty else { throw KelvinMailError.response }
        if !config.provider.google {
            var inbox = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me/mailFolders/inbox?$select=id")!); inbox.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
            struct Folder: Decodable { let id: String }; let folder = try JSONDecoder().decode(Folder.self, from: await data(inbox)); guard !folder.id.isEmpty else { throw KelvinMailError.response }
        }
        return (subject, email)
    }
    private func commit(_ values: [KelvinMailCredential], _ epoch: UUID) throws { try ensure(epoch); guard try KelvinMailKeychain.load(owner) == accounts else { load(); throw KelvinMailError.storage }; try KelvinMailKeychain.save(values, owner: owner); accounts = values }
    private func fail(_ error: Error, epoch: UUID) { guard epoch == generation else { return }; let e = error as? KelvinMailError; if e != .cancelled { message = (e ?? .network).rawValue } }
    func connect(_ provider: KelvinMailProvider, work: Bool, days: Int, replacing: UUID? = nil) async {
        guard loaded, !busy else { return }; busy = true; message = nil; let epoch = generation
        defer { if epoch == generation { busy = false } }
        do {
            try ensure(epoch); let config = try Self.configuration(provider), verifier = try random(), state = try random()
            let challenge = Self.base64(Data(SHA256.hash(data: Data(verifier.utf8))))
            let callback = try await browser.open(config.authorization(state: state, challenge: challenge), scheme: config.redirect.scheme!)
            try ensure(epoch)
            let code = try config.code(from: callback, state: state)
            let (token, scope) = try await tokens(config, fields: ["grant_type": "authorization_code", "code": code, "redirect_uri": config.redirect.absoluteString, "code_verifier": verifier])
            try ensure(epoch); let (subject, email) = try await profile(config, access: token.access_token); try ensure(epoch)
            let old = accounts.first { $0.id == replacing }
            if replacing != nil && (old?.subject != subject || old?.provider.family != provider.family) { throw KelvinMailError.mismatch }
            if accounts.contains(where: { $0.provider.family == provider.family && $0.subject == subject && $0.id != replacing }) { throw KelvinMailError.duplicate }
            guard let refresh = token.refresh_token ?? (old?.client == config.client ? old?.refresh : nil), !refresh.isEmpty else { throw KelvinMailError.denied }
            let value = KelvinMailCredential(id: old?.id ?? UUID(), provider: provider, subject: subject, email: email, client: config.client, work: work, days: days, access: token.access_token, refresh: refresh, scope: scope, expires: Date().addingTimeInterval(token.expires_in), checked: Date(), consentedAt: Date())
            try commit(accounts.filter { $0.id != value.id } + [value], epoch)
        } catch { fail(error, epoch: epoch) }
    }
    func verify(_ id: UUID) async {
        guard loaded, !busy, var value = accounts.first(where: { $0.id == id }) else { return }; busy = true; message = nil; let epoch = generation
        defer { if epoch == generation { busy = false } }
        do {
            try ensure(epoch); let config = try Self.configuration(value.provider); guard value.client == config.client else { throw KelvinMailError.expired }
            let (token, scope) = try await tokens(config, fields: ["grant_type": "refresh_token", "refresh_token": value.refresh], previousScope: value.scope)
            try ensure(epoch)
            value.access = token.access_token; value.refresh = token.refresh_token ?? value.refresh; value.expires = Date().addingTimeInterval(token.expires_in); value.scope = scope
            // Persist rotated refresh credential before the next provider request.
            try commit(accounts.map { $0.id == id ? value : $0 }, epoch)
            let (subject, email) = try await profile(config, access: value.access); try ensure(epoch)
            guard subject == value.subject else { try commit(accounts.filter { $0.id != id }, epoch); throw KelvinMailError.mismatch }
            guard !email.isEmpty else { throw KelvinMailError.response }; value.checked = Date(); try commit(accounts.map { $0.id == id ? value : $0 }, epoch); message = "Connection verified"
        } catch { fail(error, epoch: epoch) }
    }
    func update(_ id: UUID, work: Bool, days: Int) {
        guard loaded, !busy else { return }; let epoch = generation
        do { try commit(accounts.map { var v = $0; if v.id == id { v.work = work; v.days = days }; return v }, epoch) } catch { fail(error, epoch: epoch) }
    }
    func remove(_ id: UUID) {
        guard loaded, !busy else { return }; let epoch = generation
        do { try commit(accounts.filter { $0.id != id }, epoch); message = "Mail disconnected locally" } catch { fail(error, epoch: epoch) }
    }
}

@MainActor struct KelvinConnectedMailPage: View {
    @ObservedObject var state: AppState
    @StateObject private var model: KelvinMailModel
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @State private var selected: KelvinMailProvider?
    @State private var editing: UUID?
    @State private var removal: UUID?
    @State private var work = false
    @State private var days = 90
    @State private var consent = false
    @State private var authorized = false
    private let accent = KelvinDesign.adaptive(0x7948C5, 0xB99AE8)
    init(state: AppState) { self.state = state; _model = StateObject(wrappedValue: KelvinMailModel(owner: state.session.account.id)) }
    private func t(_ key: String) -> String { KelvinLanguage.text(key, locale: locale) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "envelope.badge").font(.system(size: 36, weight: .medium)).foregroundStyle(accent).accessibilityHidden(true)
                    Text(t("Kelvin Intelligence")).font(.largeTitle.bold())
                    Text(t("Private mail connections")).font(.headline)
                    Text(t("Read-only access")).font(.subheadline).foregroundStyle(.secondary)
                    Label(t("On-device processing"), systemImage: "lock.shield").font(.footnote.weight(.medium)).foregroundStyle(accent)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24).modifier(KelvinWalletCardSurface(radius: 32))
                if !authorized || !model.loaded {
                    Button { Task { await unlock() } } label: { Label(t("Unlock"), systemImage: "lock.open") }.buttonStyle(KelvinMailCapsuleStyle())
                } else {
                    if !model.accounts.isEmpty {
                        Text(t("Connected Mail")).font(.title2.bold())
                        ForEach([true, false], id: \.self) { isWork in
                            let group = model.accounts.filter { $0.work == isWork }
                            if !group.isEmpty {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(t(isWork ? "Work" : "Personal")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 10)
                                    ForEach(group) { account in
                                        Button { editing = account.id; work = account.work; days = account.days; consent = true; selected = account.provider } label: {
                                            HStack(spacing: 12) { providerIcon(account.provider); VStack(alignment: .leading, spacing: 4) { Text(account.email).font(.headline).lineLimit(1); Text(account.provider.title).font(.caption).foregroundStyle(.secondary); Text(t("Last verified") + ": " + KelvinLanguage.displayDate(account.checked, locale: locale)).font(.caption2).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }.padding(.vertical, 12).contentShape(Rectangle())
                                        }.buttonStyle(.plain).disabled(model.busy)
                                        if account.id != group.last?.id { Divider() }
                                    }
                                }.padding(18).modifier(KelvinWalletCardSurface(radius: 28))
                            }
                        }
                    }
                    Text(t("Connect mail")).font(.title2.bold())
                    VStack(spacing: 0) {
                        ForEach(KelvinMailProvider.allCases) { provider in
                            Button { editing = nil; work = provider.work; days = 90; consent = false; selected = provider } label: {
                                HStack(spacing: 12) { providerIcon(provider); VStack(alignment: .leading, spacing: 4) { Text(provider.title).font(.headline); Text(t((try? KelvinMailModel.configuration(provider)) == nil ? "Provider not configured" : (provider.work ? "Work" : "Personal"))).font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }.padding(.vertical, 13).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(model.busy)
                            if provider != KelvinMailProvider.allCases.last { Divider() }
                        }
                    }.padding(.horizontal, 18).modifier(KelvinWalletCardSurface(radius: 28))
                    Label(t("Mail metadata only"), systemImage: "hand.raised.fill").font(.footnote).foregroundStyle(.secondary)
                    Text(t("Mail analysis not available yet")).font(.footnote).foregroundStyle(.secondary)
                }
                if model.busy { ProgressView().frame(maxWidth: .infinity) }
                if let message = model.message { Text(t(message)).font(.footnote).foregroundStyle(.secondary).accessibilityAddTraits(.updatesFrequently) }
            }.padding(20).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }.background(KelvinDesign.dashboardBackground.ignoresSafeArea()).kelvinSettingsPage("Connected Mail").privacySensitive().tint(accent)
        .task { await unlock() }
        .onDisappear { model.close(); authorized = false }
        .onChange(of: phase) { _, new in if new == .background { model.close(); authorized = false; selected = nil }; if new == .active && !authorized && !model.busy { Task { await unlock() } } }
        .onChange(of: state.vaultAuthorized) { _, allowed in if !allowed { model.close(); authorized = false; selected = nil } }
        .onChange(of: state.sessionExpired) { _, expired in if expired { model.close(); authorized = false; selected = nil } }
        .sheet(item: $selected) { provider in configurationSheet(provider) }
        .confirmationDialog(t("Disconnect mail?"), isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })) {
            Button(t("Disconnect"), role: .destructive) { if let id = removal { model.remove(id) }; removal = nil }
            Button(t("Cancel"), role: .cancel) { removal = nil }
        } message: { Text(t("Remove provider access separately")) }
    }
    private func unlock() async {
        do { try await state.authorizeVaultAccess(); guard !Task.isCancelled else { return }; authorized = true; model.load() } catch { authorized = false }
    }
    private func providerIcon(_ provider: KelvinMailProvider) -> some View {
        Image(systemName: provider.google ? "envelope.fill" : "envelope.open.fill").font(.system(size: 19, weight: .medium)).foregroundStyle(provider.google ? Color.red : Color.blue).frame(width: 44, height: 44).background((provider.google ? Color.red : Color.blue).opacity(0.10), in: RoundedRectangle(cornerRadius: 14)).accessibilityHidden(true)
    }
    private func configurationSheet(_ provider: KelvinMailProvider) -> some View {
        NavigationStack {
            Form {
                Section { HStack { providerIcon(provider); Text(provider.title).font(.title2.bold()) }; Picker(t("Space"), selection: $work) { Text(t("Personal")).tag(false); Text(t("Work")).tag(true) }; Picker(t("Analysis period"), selection: $days) { ForEach([30, 90, 365], id: \.self) { n in Text(n, format: .number).tag(n) } } } footer: { Text(t("Days · future analysis")) }
                Section { Label(t("Read-only access"), systemImage: "lock.shield"); Text(t("Mail metadata only")); Text(t("No mail sent or deleted")); Text(t("No external AI access")); if editing == nil { Toggle(t("I allow mail access"), isOn: $consent) } }
                if let id = editing {
                    Section {
                        Button(t("Save")) { model.update(id, work: work, days: days); selected = nil }
                        Button(t("Verify connection")) { selected = nil; Task { await model.verify(id) } }
                        Button(t("Reconnect")) { let w = work, d = days; selected = nil; Task { await model.connect(provider, work: w, days: d, replacing: id) } }.disabled((try? KelvinMailModel.configuration(provider)) == nil)
                        Link(t("Manage provider access"), destination: URL(string: provider.google ? "https://myaccount.google.com/connections" : (provider.work ? "https://myapplications.microsoft.com/" : "https://account.live.com/consent/Manage"))!)
                        Button(t("Disconnect"), role: .destructive) { selected = nil; removal = id }
                    }
                } else {
                    Section {
                        Button { let w = work, d = days; selected = nil; Task { await model.connect(provider, work: w, days: d) } } label: { Text(t("Connect mail")).frame(maxWidth: .infinity) }.buttonStyle(KelvinMailCapsuleStyle()).disabled(!consent || (try? KelvinMailModel.configuration(provider)) == nil)
                        if (try? KelvinMailModel.configuration(provider)) == nil { Text(t("Provider not configured")).foregroundStyle(.secondary) }
                    }
                }
            }.navigationTitle(provider.title).navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("Close")) { selected = nil } } }
        }.presentationDragIndicator(.visible)
    }
}

private struct KelvinMailCapsuleStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity).padding(.horizontal, 16).frame(minHeight: 52)
            .foregroundStyle(.white).background(Color(red: 121.0/255, green: 72.0/255, blue: 197.0/255), in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.45)
    }
}
