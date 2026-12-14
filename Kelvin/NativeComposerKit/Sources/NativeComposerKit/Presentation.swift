#if os(iOS)
  import SwiftUI
  import UIKit

  enum ComposerPanel { case none, menu, model, attachments }
  struct ComposerMenuAction: Identifiable {
    var id: String
    var icon: String
    var title: String
    var run: () -> Void
  }
  final class ComposerPresentation: ObservableObject {
    @Published var panel: ComposerPanel = .none
    var menuActions: [ComposerMenuAction] = []
    var useGlass = true
    var compactMenu = false
    var animation: Animation = .spring(response: 0.36, dampingFraction: 0.86)
    func dismiss() {
      withAnimation(animation) { panel = .none }
      menuActions = []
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
          Button(action: item.run) {
            HStack(spacing: 12) {
              Image(systemName: item.icon).font(.system(size: 18)).frame(width: 34, height: 34)
                .background(.primary.opacity(0.08), in: Circle())
              Text(item.title).font(.system(size: 17))
              Spacer(minLength: 0)
            }.padding(.horizontal, 10).frame(minHeight: 58).contentShape(Rectangle())
          }.buttonStyle(.plain)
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
    public var body: some View {
      content.overlay {
        if portal.panel != .none {
          Color.clear.contentShape(Rectangle()).onTapGesture { portal.dismiss() }
            .accessibilityHidden(true)
        }
      }.safeAreaInset(edge: .bottom, spacing: 0) {
        VStack(spacing: showsBottomBar ? 8 : 0) {
          composer.environment(\.composerPortal, portal)
          if showsBottomBar {
            bottomBar.overlay {
              if portal.panel != .none {
                Color.clear.contentShape(Rectangle()).onTapGesture { portal.dismiss() }
                  .accessibilityHidden(true)
              }
            }.transition(.opacity.combined(with: .offset(y: 12)))
          }
        }
        .animation(
          reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.36, dampingFraction: 0.86),
          value: hidesBottomBar)
      }.overlayPreferenceValue(PlusAnchor.self) { anchor in
        GeometryReader { proxy in
          if portal.panel == .menu, let anchor {
            let rect = proxy[anchor]
            let w = min(CGFloat(260), max(1, proxy.size.width - 16))
            let x = min(max(8, rect.minX - 2), max(8, proxy.size.width - w - 8))
            let naturalHeight = CGFloat(portal.menuActions.count) * 58 + 16
            let availableAbove = max(0, rect.minY - 16)
            let availableHeight = availableAbove >= 74 ? availableAbove : max(16, proxy.size.height - 16)
            let h = portal.compactMenu ? min(naturalHeight, availableHeight) : naturalHeight
            let clippedRows: CGFloat? = portal.compactMenu && h < naturalHeight ? max(0, h - 16) : nil
            let compactY = min(max(h / 2 + 8, rect.minY - h / 2 - 6), max(h / 2 + 8, proxy.size.height - h / 2 - 8))
            if portal.compactMenu {
              Color.clear.contentShape(Rectangle()).onTapGesture { portal.dismiss() }.accessibilityHidden(true)
            }
            ComposerMenu(actions: portal.menuActions, glass: portal.useGlass, width: w, maxHeight: clippedRows)
              .accessibilityAction(.escape) { portal.dismiss() }
              .position(x: x + w / 2, y: portal.compactMenu ? compactY : max(h / 2 + 8, rect.midY - h / 2 + 14))
              .transition(.scale(scale: 0.16, anchor: .bottomLeading).combined(with: .opacity))
          }
        }.allowsHitTesting(portal.panel == .menu)
      }.background {
        ComposerKeyboardObserver { value in dockedKeyboard = value; keyboardVisibilityChanged(value) }
          .frame(width: 0, height: 0).accessibilityHidden(true)
      }.onChange(of: focused) { _, _ in if portal.panel == .menu { portal.dismiss() } }
    }
  }
#endif
