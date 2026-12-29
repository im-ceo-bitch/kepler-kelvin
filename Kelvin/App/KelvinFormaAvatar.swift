import SwiftUI
import NativeComposerKit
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
    var character = KelvinFormaCatalog.presets[0]
    var frozen = false
    var onReady: ((Bool) -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var ready = false

    private var payload: KelvinFormaPayload {
        let dark = scheme == .dark
        let color = dark ? "#F1EFE9" : "#0A0A0C"
        let paper = dark ? "#000000" : "#FFFFFF"
        return .init(state: state, size: Int(min(1024, max(1, size.isFinite ? size.rounded() : 36))), foreground: color,
                     background: paper, paused: !active || scenePhase != .active, reduced: reduced || frozen, interactive: interactive,
                     shape: character.shape, expression: character.expression, skin: character.skin, preview: preview)
    }
    private var rendersLive: Bool { active && !frozen && scenePhase == .active && !reduced }
    private var safeSize: CGFloat { min(1024, max(1, size.isFinite ? size : 36)) }
    var body: some View {
        ZStack {
            if !rendersLive || !ready { KelvinFormaThumbnail(character: character) }
            if rendersLive, let html = KelvinFormaResource.html {
                KelvinFormaWebView(html: html, payload: payload, ready: $ready)
                    .opacity(ready ? 1 : 0)
                    .allowsHitTesting(ready && interactive)
            }
        }
        .frame(width: safeSize, height: safeSize)
        .onChange(of: rendersLive) { _, _ in ready = false }
        .onChange(of: ready && rendersLive) { _, available in onReady?(available) }
        .accessibilityHidden(true)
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
        private var restartAttempted = false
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
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            failed()
            guard valid, !restartAttempted, let html = KelvinFormaResource.html else { return }
            restartAttempted = true; webView.loadHTMLString(html, baseURL: nil)
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // loadHTMLString uses about:blank. No link, redirect or external navigation is permitted.
            let allowed = action.request.url?.absoluteString == "about:blank" && action.targetFrame?.isMainFrame == true && !loaded
            decisionHandler(allowed ? .allow : .cancel)
        }
    }
}

// Gallery uses frozen frames captured from the original engine; only the hero runs a live WebView.
private struct KelvinFormaThumbnail: View {
    let character: KelvinFormaCharacter
    var expressionOnly = false
    @Environment(\.colorScheme) private var scheme
    private func thumbnail(_ name: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "KelvinFormaResources/Thumbnails") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }
    var body: some View {
        let mode = scheme == .dark ? "dark" : "light"
        let key = expressionOnly ? "expression-\(character.expression)" : "shape-\(character.shape)-\(character.skin)"
        let base = thumbnail("\(key)-\(mode)")
        if let image = base, !expressionOnly, character.expression != "neutre",
           let expression = thumbnail("expression-\(character.expression)-light"),
           let index = KelvinFormaCatalog.colors.firstIndex(of: character.skin) {
            // Shape alpha includes the neutral eyes. Retint the silhouette, then
            // use only the eyes inside the light expression's circular border.
            let skin = KelvinFormaCatalog.hex[index]
            Image(uiImage: image).renderingMode(.template).resizable().scaledToFit()
                .foregroundStyle(KelvinDesign.adaptive(skin, character.skin == "encre" ? 0xF1EFE9 : skin))
                .overlay {
                    (scheme == .dark ? Color.black : Color.white).mask {
                        Image(uiImage: expression).resizable().scaledToFit()
                            .contrast(1.1).compositingGroup().luminanceToAlpha()
                            .mask { Circle().scaleEffect(0.54) }
                            .scaleEffect(character.shape == "goutte" ? 0.72 : 1)
                    }
                }.accessibilityHidden(true)
        } else if let image = base {
            Image(uiImage: image).resizable().scaledToFit().accessibilityHidden(true)
        } else {
            Image(systemName: "person.crop.circle").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

@MainActor struct KelvinFormaSettings: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("kelvin.ui.accent") private var accent = KelvinDesign.defaultAccent
    @State private var collection: KelvinFormaCollection
    @State private var editor = false
    @State private var draft = KelvinFormaCharacter()
    @State private var preview = "idle"
    @State private var previewReady = false
    @State private var editingName = false
    @FocusState private var nameFocused: Bool
    let onSave: (KelvinFormaCollection) -> Void

    init(collection: KelvinFormaCollection, onSave: @escaping (KelvinFormaCollection) -> Void) {
        _collection = State(initialValue: collection); self.onSave = onSave
    }
    private var current: KelvinFormaCharacter { editor ? draft : collection.selected }
    private var tint: Color { KelvinDesign.accent(accent) }
    private var columns: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 10), count: 3) }
    private let shapeLabels = ["Circle", "Pebble", "Rounded square", "Capsule", "Triangle", "Hexagon", "Cloud", "Drop"]
    private let expressionLabels = ["Neutral", "Attentive", "Surprised", "Excited", "Happy", "Laughing", "Angry", "Sad", "Afraid", "Suspicious", "Confused", "Curious", "Proud", "Shy", "Bored", "Sleepy"]
    private let colorLabels = ["Ink", "Brown", "Red", "Orange", "Amber", "Green", "Turquoise", "Blue", "Purple", "Pink", "Gray", "Cream"]
    private let animationLabels = ["Idle", "Thinking", "Wink", "Wide", "Alert", "Notify", "Exclaim", "Sleep", "Egg", "Hexagon", "Play", "Orbit", "Burst", "Comet"]
    @Environment(\.accessibilityReduceTransparency) private var opaque
    private func change(_ action: () -> Void) { KelvinHaptics.selection(); withAnimation(KelvinMotion.selection(reduced)) { action() } }
    private func begin(_ character: KelvinFormaCharacter) { change { draft = character; preview = "idle"; editor = true } }
    private func close() { nameFocused = false; if editor { change { editor = false; preview = "idle" } } else { dismiss() } }
    private func confirm() {
        nameFocused = false
        if editor { change { collection.store(draft); editor = false; preview = "idle" } }
        else { onSave(collection); dismiss() }
    }
    var body: some View {
        VStack(spacing: 14) {
            hero.padding(.horizontal, 20)
            ScrollView {
                VStack(spacing: 22) {
                    if editor { editorBody } else { gallery }
                }.padding(.horizontal, 20).padding(.bottom, 30).frame(maxWidth: 580).frame(maxWidth: .infinity)
            }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
        }
        .background(KelvinDesign.background.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        .presentationDetents([.large]).presentationDragIndicator(.hidden)
        .interactiveDismissDisabled(editor || editingName)
        .alert("Character name", isPresented: $editingName) {
            TextField("Character name", text: $draft.name)
            Button("Cancel", role: .cancel) { draft = collection.selected }
            Button("Save") { if draft.id.hasPrefix("preset-") && draft.name == collection.selected.name { return }; change { collection.store(draft) } }
        }
    }
    private var topBar: some View {
        HStack {
            KelvinIconButton(symbol: editor ? "chevron.left" : "xmark", label: editor ? "Back" : "Close", haptics: false, action: close)
            Spacer()
            Text(LocalizedStringKey(editor ? "Customize character" : "Characters")).font(.headline)
            Spacer()
            KelvinIconButton(symbol: "checkmark", label: "Done", prominent: true, haptics: false, action: confirm)
        }.padding(.horizontal, 20).padding(.vertical, 8).background { if opaque { KelvinDesign.background } else { Rectangle().fill(.regularMaterial) } }
    }
    private var hero: some View {
        VStack(spacing: 0) {
            KelvinFormaAvatar(state: .idle, size: 214, active: true, interactive: true, preview: preview, character: current, onReady: { available in
                previewReady = available
                if !available { preview = "idle" }
            })
                .frame(height: 218)
            if editor {
                TextField("Character name", text: $draft.name).font(.headline).multilineTextAlignment(.center)
                    .textFieldStyle(.plain).focused($nameFocused).submitLabel(.done).onSubmit { nameFocused = false }
                    .padding(.horizontal, 18).padding(.vertical, 11).frame(maxWidth: 230).overlayGlassCapsule()
            } else {
                Button { draft = collection.selected; editingName = true } label: {
                    HStack(spacing: 7) { Text(current.name).font(.headline).lineLimit(1); Image(systemName: "pencil").font(.caption.weight(.medium)) }
                        .padding(.horizontal, 18).padding(.vertical, 10)
                }.buttonStyle(KelvinPressStyle()).overlayGlassCapsule().accessibilityLabel("Character name")
            }
        }.frame(maxWidth: .infinity)
    }
    private var gallery: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Characters").font(.title2.weight(.semibold))
            LazyVGrid(columns: columns, spacing: 10) {
                Button { begin(KelvinFormaCharacter()) } label: {
                    VStack(spacing: 8) { Image(systemName: "plus").font(.system(size: 30, weight: .medium)); Text("Create").font(.caption.weight(.medium)) }
                        .frame(maxWidth: .infinity).frame(height: 118).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 22))
                }.buttonStyle(KelvinPressStyle())
                ForEach(collection.custom + KelvinFormaCatalog.presets) { character in tile(character) }
            }
            Button { begin(collection.selected) } label: {
                Label("Customize character", systemImage: "slider.horizontal.3").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
            }.buttonStyle(KelvinPressStyle()).overlayGlassCapsule()
        }
    }
    private func tile(_ character: KelvinFormaCharacter) -> some View {
        let selected = collection.selected.id == character.id
        return Button { guard !selected else { return }; change { collection.choose(character); preview = "idle" } } label: {
            VStack(spacing: 2) {
                KelvinFormaThumbnail(character: character).frame(width: 88, height: 88)
                Text(character.id.hasPrefix("preset-") ? KelvinLanguage.text(shapeLabels[KelvinFormaCatalog.shapes.firstIndex(of: character.shape) ?? 0], locale: locale) : character.name).font(.caption).lineLimit(1)
            }.frame(maxWidth: .infinity).frame(height: 118)
                .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 22))
                .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(selected ? tint : .clear, lineWidth: 1.5) }
        }.buttonStyle(KelvinPressStyle())
            .overlay(alignment: .topTrailing) {
                if selected { Button { begin(character) } label: { Image(systemName: "pencil").font(.system(size: 13, weight: .semibold)).frame(width: 44, height: 44).contentShape(Rectangle()) }.buttonStyle(KelvinPressStyle()).foregroundStyle(tint).accessibilityLabel("Customize character") }
            }
            .contextMenu {
                Button { begin(character) } label: { Label("Customize character", systemImage: "pencil") }
                if !character.id.hasPrefix("preset-") { Button(role: .destructive) { change { collection.remove(character.id) } } label: { Label("Delete", systemImage: "trash") } }
            }.accessibilityAddTraits(selected ? .isSelected : [])
    }
    private var editorBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Shape").font(.title3.weight(.semibold))
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(KelvinFormaCatalog.shapes.indices, id: \.self) { index in
                    let shape = KelvinFormaCatalog.shapes[index]
                    optionTile(title: shapeLabels[index], selected: draft.shape == shape, character: KelvinFormaCharacter(shape: shape, skin: draft.skin)) { change { draft.shape = shape; preview = "idle" } }
                }
            }
            Text("Color").font(.title3.weight(.semibold))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 12) {
                ForEach(KelvinFormaCatalog.colors.indices, id: \.self) { index in
                    let color = KelvinFormaCatalog.colors[index]
                    Button { guard draft.skin != color else { return }; change { draft.skin = color; preview = "idle" } } label: {
                        Circle().fill(color == "encre" ? KelvinDesign.adaptive(0x0A0A0C, 0xF1EFE9) : KelvinDesign.adaptive(KelvinFormaCatalog.hex[index], KelvinFormaCatalog.hex[index]))
                            .frame(width: 30, height: 30).padding(5)
                            .overlay { Circle().strokeBorder(draft.skin == color ? tint : KelvinDesign.line, lineWidth: draft.skin == color ? 2 : 0.5) }
                            .frame(minWidth: 44, minHeight: 44)
                    }.buttonStyle(KelvinPressStyle()).accessibilityLabel(LocalizedStringKey(colorLabels[index])).accessibilityAddTraits(draft.skin == color ? .isSelected : [])
                }
            }
            Text("Expression").font(.title3.weight(.semibold))
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(KelvinFormaCatalog.expressions.indices, id: \.self) { index in
                    let expression = KelvinFormaCatalog.expressions[index]
                    optionTile(title: expressionLabels[index], selected: draft.expression == expression, character: KelvinFormaCharacter(expression: expression), expressionOnly: true) { change { draft.expression = expression; preview = "idle" } }
                }
            }
            if !reduced && previewReady {
                Text("Animations").font(.title3.weight(.semibold))
                Text("Animation preview only").font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(KelvinFormaCatalog.animations.indices, id: \.self) { index in
                        let animation = KelvinFormaCatalog.animations[index]
                        Button { guard preview != animation else { return }; change { preview = animation } } label: {
                            Text(LocalizedStringKey(animationLabels[index])).font(.caption.weight(.medium)).frame(maxWidth: .infinity, minHeight: 46)
                                .background(KelvinDesign.surface, in: Capsule()).overlay { Capsule().strokeBorder(preview == animation ? tint : .clear, lineWidth: 1.5) }
                        }.buttonStyle(KelvinPressStyle()).accessibilityAddTraits(preview == animation ? .isSelected : [])
                    }
                }
            }
            Button("Reset to default") { change { draft.shape = "cercle"; draft.skin = "encre"; draft.expression = "neutre"; preview = "idle" } }.font(.subheadline).foregroundStyle(tint)
        }
    }
    private func optionTile(title: String, selected: Bool, character: KelvinFormaCharacter, expressionOnly: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 0) {
                KelvinFormaThumbnail(character: character, expressionOnly: expressionOnly).frame(width: 65, height: 65)
                Text(LocalizedStringKey(title)).font(.caption2).lineLimit(2).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).frame(height: 93).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(selected ? tint : .clear, lineWidth: 1.5) }
        }.buttonStyle(KelvinPressStyle()).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
