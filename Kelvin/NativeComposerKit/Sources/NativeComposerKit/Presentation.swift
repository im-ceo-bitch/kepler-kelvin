#if os(iOS)
  import SwiftUI
  import UIKit

  enum ComposerPanel { case none, menu, model, attachments }
  struct ComposerMenuAction: Identifiable {
    var id: String
    let instance = UUID()
    var icon: String
    var title: String
    var run: () -> Void
  }
  final class ComposerPresentation: ObservableObject {
    @Published var panel: ComposerPanel = .none
    var menuActions: [ComposerMenuAction] = []
    var useGlass = true
    var compactMenu = false
    var animation: Animation? = KelvinInteractionMotion.dismissal.animation(reduced: false)
    private(set) var generation = UUID()
    func present(_ newPanel: ComposerPanel, using opening: Animation?) {
      generation = UUID()
      if newPanel != .menu { menuActions = [] }
      withAnimation(opening) { panel = newPanel }
    }
    func dismiss(ifCurrent expected: UUID) {
      if generation == expected { dismiss() }
    }
    func dismiss() {
      guard panel != .none || !menuActions.isEmpty else { return }
      generation = UUID()
      withAnimation(animation) { panel = .none }
      menuActions = []
    }
    func activate(_ item: ComposerMenuAction) {
      // An outgoing view can still receive a tap while a newer menu is open.
      guard panel == .menu, menuActions.contains(where: { $0.instance == item.instance }) else { return }
      dismiss()
      item.run()
    }
  }
  private struct PortalKey: EnvironmentKey { static let defaultValue: ComposerPresentation? = nil }
  extension EnvironmentValues {
    var composerPortal: ComposerPresentation? {
      get { self[PortalKey.self] }
      set { self[PortalKey.self] = newValue }
    }
  }
  struct PlusAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
      value = nextValue() ?? value
    }
  }
  struct ComposerGlass: ViewModifier {
    var radius: CGFloat
    var enabled: Bool
    var interactive: Bool = false
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @ViewBuilder func body(content: Content) -> some View {
      if reduced {
        content.background(
          Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: radius))
      } else {
        #if compiler(>=6.2)
          if #available(iOS 26.0, *), enabled {
            content.glassEffect(
              .regular.interactive(interactive), in: RoundedRectangle(cornerRadius: radius))
          } else {
            fallback(content)
          }
        #else
          fallback(content)
        #endif
      }
    }
    private func fallback(_ content: Content) -> some View {
      content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius)).overlay {
        RoundedRectangle(cornerRadius: radius).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
          .allowsHitTesting(false)
      }
    }
  }
  struct ComposerMenu: View {
    let actions: [ComposerMenuAction]
    let glass: Bool
    let width: CGFloat
    var maxHeight: CGFloat? = nil
    let activate: (ComposerMenuAction) -> Void
    var body: some View {
      Group {
        if let maxHeight {
          ScrollView { rows }.scrollBounceBehavior(.basedOnSize).frame(height: maxHeight)
        } else { rows }
      }.padding(8).frame(width: width).modifier(ComposerGlass(radius: 28, enabled: glass))
        .accessibilityAddTraits(.isModal)
    }
    private var rows: some View {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(actions) { item in
          Button { activate(item) } label: {
            HStack(spacing: 12) {
              Image(systemName: item.icon).font(.system(size: 18)).frame(width: 34, height: 34)
                .background(.primary.opacity(0.08), in: Circle())
              Text(item.title).font(.body).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
              Spacer(minLength: 0)
            }.padding(.horizontal, 10).frame(minHeight: 58).contentShape(Rectangle())
          }.buttonStyle(KelvinPressStyle(scales: false))
            .accessibilityLabel(item.title)
            .accessibilityIdentifier("kelvin.composer.menu." + item.id)
        }
      }
    }
  }
  /// Full-width screen integration. Hosts one composer; outside taps dismiss the active panel.
  public struct NativeComposerHost<Content: View, Composer: View, BottomBar: View>: View {
    @StateObject private var portal = ComposerPresentation()
    @State private var dockedKeyboard = false
    let focused: Bool
    let keyboardVisibilityChanged: (Bool) -> Void
    let content: Content
    let composer: Composer
    let bottomBar: BottomBar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    public init(
      focused: Bool, keyboardVisibilityChanged: @escaping (Bool) -> Void = { _ in },
      @ViewBuilder content: () -> Content, @ViewBuilder composer: () -> Composer,
      @ViewBuilder bottomBar: () -> BottomBar
    ) {
      self.focused = focused
      self.keyboardVisibilityChanged = keyboardVisibilityChanged
      self.content = content()
      self.composer = composer()
      self.bottomBar = bottomBar()
    }
    private var hidesBottomBar: Bool { focused || dockedKeyboard }
    private var showsBottomBar: Bool { !hidesBottomBar && BottomBar.self != EmptyView.self }
    @ViewBuilder private func attachmentMenu(in proxy: GeometryProxy, anchor: Anchor<CGRect>) -> some View {
      let generation = portal.generation
      let rect = proxy[anchor]
      let w = min(CGFloat(260), max(1, proxy.size.width - 16))
      let leading = direction == .rightToLeft ? rect.maxX + 2 - w : rect.minX - 2
      let x = min(max(8, leading), max(8, proxy.size.width - w - 8))
      let naturalHeight = CGFloat(portal.menuActions.count) * 58 + 16
      let top = proxy.safeAreaInsets.top + 8
      let bottom = max(top + 74, proxy.size.height - proxy.safeAreaInsets.bottom - 8)
      let availableAbove = max(0, min(bottom, rect.minY - 6) - top)
      let availableHeight = availableAbove >= 74 ? availableAbove : bottom - top
      let h = min(naturalHeight, availableHeight)
      let clippedRows: CGFloat? = max(0, h - 16)
      let compactY = min(max(top + h / 2, rect.minY - h / 2 - 6), bottom - h / 2)
      Color.clear.contentShape(Rectangle()).onTapGesture { portal.dismiss(ifCurrent: generation) }.accessibilityHidden(true)
      ComposerMenu(actions: portal.menuActions, glass: portal.useGlass, width: w, maxHeight: clippedRows, activate: portal.activate)
        .id(generation)
        .accessibilityAction(.escape) { portal.dismiss(ifCurrent: generation) }
        .position(x: x + w / 2, y: portal.compactMenu ? compactY : min(bottom - h / 2, max(top + h / 2, rect.midY - h / 2 + 14)))
        .transition(reduceMotion ? .identity : .scale(scale: 0.94, anchor: direction == .rightToLeft ? .bottomTrailing : .bottomLeading).combined(with: .opacity))
    }
    public var body: some View {
      content.accessibilityHidden(portal.panel != .none).overlay {
        if portal.panel != .none {
          Color.clear.contentShape(Rectangle()).onTapGesture { portal.dismiss() }
            .accessibilityHidden(true)
        }
      }.safeAreaInset(edge: .bottom, spacing: 0) {
        VStack(spacing: showsBottomBar ? 8 : 0) {
          composer.environment(\.composerPortal, portal).accessibilityHidden(portal.panel == .menu)
          if showsBottomBar {
            bottomBar.accessibilityHidden(portal.panel != .none).overlay {
              if portal.panel != .none {
                Color.clear.contentShape(Rectangle()).onTapGesture { portal.dismiss() }
                  .accessibilityHidden(true)
              }
            }.transition(reduceMotion ? .identity : .opacity)
          }
        }
        .animation(
          KelvinInteractionMotion.feedback.animation(reduced: reduceMotion),
          value: showsBottomBar)
      }.overlayPreferenceValue(PlusAnchor.self) { anchor in
        GeometryReader { proxy in
          if portal.panel == .menu, let anchor {
            attachmentMenu(in: proxy, anchor: anchor)
          }
        }.allowsHitTesting(portal.panel == .menu)
      }.background {
        ComposerKeyboardObserver { value in dockedKeyboard = value; keyboardVisibilityChanged(value) }
          .frame(width: 0, height: 0).accessibilityHidden(true)
      }.onChange(of: focused) { _, _ in if portal.panel == .menu { portal.dismiss() } }
    }
  }
#endif
