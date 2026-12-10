#if os(iOS)
import SwiftUI

/// Measured in the containing window's SwiftUI global coordinate space.
/// Opt-in; ordinary standalone composers incur no geometry observation.
public enum ComposerTransitionPart: Hashable { case text, attachment(UUID) }
public struct ComposerTransitionFrames: PreferenceKey {
    public static var defaultValue: [ComposerTransitionPart: CGRect] { [:] }
    public static func reduce(value: inout [ComposerTransitionPart: CGRect], nextValue: () -> [ComposerTransitionPart: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}
extension View {
    @ViewBuilder func composerTransitionFrame(_ part: ComposerTransitionPart, enabled: Bool) -> some View {
        if enabled {
            self.background { GeometryReader { p in
                Color.clear.preference(key: ComposerTransitionFrames.self, value: [part: p.frame(in: .global)])
            }}
        } else { self }
    }
}
#endif
