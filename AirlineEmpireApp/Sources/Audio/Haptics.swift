#if canImport(UIKit)
import UIKit
#endif
import AirlineEmpireCore

/// Plays the haptic a cue asks for. The *choice* of haptic is Core's
/// (`AudioCue.haptic`), because it is a semantic decision and therefore
/// testable; this file is only the hands.

/// Plays haptics, with the generators kept alive rather than built per event.
///
/// A generator created at the moment of use fires late, which feels like lag
/// rather than like feedback; `prepare()` is what warms the Taptic Engine.
/// That warmth lasts only a few seconds, though, so preparing every generator
/// once when the scene became active bought nothing for a cue a minute later
/// (SHELL-10). Each generator is re-prepared right after it fires instead:
/// haptic cues come in runs — a stepper, a burst of landings — and the next
/// one of a run is the one most likely to be close behind.
@MainActor
final class HapticEngine {
    #if canImport(UIKit)
    private let selection = UISelectionFeedbackGenerator()
    private let light = UIImpactFeedbackGenerator(style: .light)
    private let medium = UIImpactFeedbackGenerator(style: .medium)
    private let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private let notice = UINotificationFeedbackGenerator()
    #endif

    func play(_ style: HapticStyle) {
        #if canImport(UIKit)
        switch style {
        case .selection:
            selection.selectionChanged()
            selection.prepare()
        case .light:
            light.impactOccurred()
            light.prepare()
        case .medium:
            medium.impactOccurred()
            medium.prepare()
        case .heavy:
            heavy.impactOccurred()
            heavy.prepare()
        case .success:
            notice.notificationOccurred(.success)
            notice.prepare()
        case .warning:
            notice.notificationOccurred(.warning)
            notice.prepare()
        case .error:
            notice.notificationOccurred(.error)
            notice.prepare()
        }
        #endif
    }
}
