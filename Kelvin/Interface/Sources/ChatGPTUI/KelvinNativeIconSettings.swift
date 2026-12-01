#if os(iOS)
import SwiftUI
import UIKit

@MainActor public struct KelvinNativeIconSettings: View {
    @State private var selected: String? = UIApplication.shared.alternateIconName
    @State private var changing = false
    @State private var error: String?
    public init() {}
    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("App icon").font(.headline)
            HStack(spacing: 18) {
                choice("White", preview: "KelvinIconWhitePreview", name: nil)
                choice("Black", preview: "KelvinIconBlackPreview", name: "KelvinBlack")
            }.frame(maxWidth: .infinity)
            if !UIApplication.shared.supportsAlternateIcons { Text("Alternate icons are unavailable on this device.").font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(16)
        .alert("App icon", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK", role: .cancel) { error = nil } } message: { Text(error ?? "") }
        .onAppear { selected = UIApplication.shared.alternateIconName }
    }
    private func choice(_ title: String, preview: String, name: String?) -> some View {
        Button {
            guard !changing, selected != name else { return }
            changing = true
            Task { @MainActor in
                defer { changing = false; selected = UIApplication.shared.alternateIconName }
                do { try await UIApplication.shared.setAlternateIconName(name) }
                catch { self.error = error.localizedDescription }
            }
        } label: {
            VStack(spacing: 8) {
                Image(preview, bundle: .module).resizable().scaledToFit().frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(.primary.opacity(0.10)) }
                HStack(spacing: 5) { Text(title); if selected == name { Image(systemName: "checkmark.circle.fill") } }
                    .font(.subheadline).foregroundStyle(.primary)
            }.frame(maxWidth: .infinity).padding(8)
        }.buttonStyle(.plain).disabled(changing || !UIApplication.shared.supportsAlternateIcons)
            .accessibilityAddTraits(selected == name ? .isSelected : [])
    }
}
#endif
