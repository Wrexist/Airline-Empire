import Foundation
import Observation
import SwiftUI
import AirlineEmpireCore

/// The one thing views and the controller talk to about feedback
/// (docs/AUDIO_ARCHITECTURE.md §3).
///
/// Everything the game can be heard or felt to do goes through here, as a
/// semantic cue: `feedback.play(.routeOpened)`. No view knows a filename, a
/// volume, or whether a cue is also a haptic — which is what makes it
/// possible to re-voice the whole game by editing two files.
///
/// It owns three things and decides nothing about *whether* a simulation
/// moment deserves a sound: that lives in Core's `AudioDirector`, where it can
/// be tested. This class is the hands.
@MainActor
@Observable
final class Feedback {

    private let preferences: Preferences
    @ObservationIgnored private let audio: any AudioOutput
    @ObservationIgnored private let haptics = HapticEngine()

    /// Core's policy, one per game. Nil between games — which is precisely
    /// what stops the previous airline's history leaking into the next one
    /// (tasks/BUGS.md BUG-013).
    @ObservationIgnored private var director: AudioDirector?
    /// Monotonic seconds since the app started, handed to the director so its
    /// cooldowns are real-time and its tests can supply their own clock.
    @ObservationIgnored private let started = ContinuousClock.now

    /// Cues whose asset could not be loaded. Empty in a healthy build; the
    /// settings screen shows it when it is not, because a missing sound is
    /// otherwise indistinguishable from a working one.
    var missingAssets: [AudioCue] { audio.unavailable.sorted { $0.rawValue < $1.rawValue } }

    /// Whether the `AVAudioEngine` is actually running.
    ///
    /// A UI test on a booted simulator can prove the pipeline *starts* — the
    /// session activates, the graph wires, every buffer decodes — which is
    /// the strongest audio claim CI can make. It cannot prove anything was
    /// heard; that still needs a person and a device.
    var engineIsRunning: Bool { audio.isRunning }

    convenience init(preferences: Preferences) {
        self.init(preferences: preferences, audio: AudioEngine())
    }

    /// `audio` is the seam the facade tests replace; the app always passes
    /// the real engine, through the initialiser above.
    init(preferences: Preferences, audio: any AudioOutput) {
        self.preferences = preferences
        self.audio = audio
        // A headset connecting restarts the engine behind the facade's back;
        // the continuous layers have to be re-derived exactly as they are
        // after a return from the background.
        audio.onSystemRestart = { [weak self] in self?.audioSystemDidRestart() }
    }

    // MARK: - Lifecycle

    func prepare() async {
        await audio.prepare()
        // The scene changed phase while the buffers decoded; the next
        // `.active` prepares again, and nothing should start for this one.
        guard !Task.isCancelled else { return }
        // A player who muted everything should not pay for a running engine
        // on every launch and foreground; `settingsChanged` was the only
        // place that idled it.
        audio.setActive(!preferences.audio.isSilent)
    }

    func applicationDidEnterBackground() {
        audio.suspend()
    }

    /// The return from a real background. The engine was suspended on the
    /// way out, so it restarts and the layers are re-derived. An engine that
    /// is still running was never suspended, and restarting it re-activated
    /// the audio session — blocking IPC on the main thread — and replayed
    /// every voice for nothing (SHELL-08).
    func applicationWillEnterForeground() {
        guard !audio.isRunning else { return }
        if !preferences.audio.isSilent { audio.resume() }
        forgetContinuousLayers()
    }

    /// The system stopped the engine and it came back (AirPods in or out, an
    /// interruption that ended). The facade forgets what it believed was
    /// sounding, so the next re-derive asks again. In a game that is the
    /// next snapshot, a quarter of a second away; on the menu there is no
    /// snapshot, nothing re-derived, and the menu music stayed silent until
    /// the scene left and came back (SHELL-03) — so the menu asks here.
    func audioSystemDidRestart() {
        forgetContinuousLayers()
        if isMenuSoundscape { replayMenuSoundscape() }
    }

    /// Whether the last soundscape asked for was the menu's: no game state.
    @ObservationIgnored private var isMenuSoundscape = false

    private func replayMenuSoundscape() {
        updateSoundscape(state: nil, speed: .paused, stage: .healthy)
    }

    /// Both continuous layers were torn down — on the way into the
    /// background, or by the system stopping the engine — and forcing a
    /// re-derive is what brings them back on the next snapshot.
    private func forgetContinuousLayers() {
        lastMix = nil
        musicState = .menu
        audioHasMusic = false
        lastMusicGain = -1
    }

    /// A new game, or a loaded one. Seeds the director from the state so a
    /// mature airline is never told it has just opened its first route, and
    /// drops everything the previous game left sounding.
    func beginSession(state: GameState) {
        audio.stopAll()
        director = AudioDirector(state: state)
        isMenuSoundscape = false
        // Every continuous piece of state resets with the game. Without this
        // a new airline inherits the last one's bed level and music state.
        lastMix = nil
        musicState = .menu
        audioHasMusic = false
        lastMusicGain = -1
        milestoneUntil = -1
        focus = .away
        hasSelection = false
        hub = nil
    }

    /// Back to the menu. The director goes with the game.
    func endSession() {
        audio.stopAll()
        director = nil
        lastMix = nil
        musicState = .menu
        audioHasMusic = false
        lastMusicGain = -1
        milestoneUntil = -1
        clearMapFocus()
        hub = nil
    }

    // MARK: - Playing

    /// Plays a cue the *player* caused — a tap, a confirmation, a refusal.
    ///
    /// These bypass the director entirely. The director exists to thin out
    /// what the simulation emits on its own schedule; a sound the player's
    /// own finger asked for must never be rate-limited, because a swallowed
    /// tap reads as a dropped input.
    func play(_ cue: AudioCue) {
        emit(cue)
    }

    /// Hands the simulation's events to Core's policy and plays whatever
    /// comes back. Called once per snapshot refresh, never per event.
    ///
    /// It is called on every refresh even when `events` is empty, because the
    /// first-time moments are read from *state* rather than from events —
    /// "your first flight has landed" is true the moment the statistics say
    /// so, whether or not the arrival happened to be in this batch.
    func handle(events: [SimEvent], state: GameState, speed: SimSpeed) {
        guard director != nil else { return }
        let cues = director?.cues(for: events, state: state, speed: speed,
                                  now: elapsed) ?? []
        for cue in cues { emit(cue) }
    }

    private var elapsed: Double {
        let duration = started.duration(to: ContinuousClock.now)
        return Double(duration.components.seconds)
            + Double(duration.components.attoseconds) / 1e18
    }

    private func emit(_ cue: AudioCue) {
        // One question, answered in Core: mute, then the layer's switch, then
        // master, then the layer's own volume (`AudioSettings.gain(for:)`).
        let gain = preferences.audio.gain(for: cue)
        if gain > 0 { audio.play(cue, gain: Float(gain)) }
        // A milestone opens a short window in which the continuous layers sit
        // back, so the cue that marks the moment is not competing with a bed.
        if cue.isMilestone || cue.priority == .critical {
            milestoneUntil = elapsed + MusicDirector.milestoneHold
        }
        // Haptics are a separate decision from sound, not a companion to it:
        // most cues have no haptic at all, and a few are felt without being
        // heard (docs/AUDIO_ARCHITECTURE.md §8).
        // Haptics ask a different question on purpose: a player who mutes
        // the game may still want to feel it.
        if preferences.audio.hapticsEnabled, let style = cue.haptic {
            haptics.play(style)
        }
    }

    // MARK: - The continuous layer

    /// Where the player is looking, and what they have singled out. Set by
    /// the map; everything else leaves it `.away`, which is silence.
    ///
    /// Held here rather than passed through every call because the bed has to
    /// be re-derived on every snapshot, and a screen that is not the map
    /// should not have to say so four times a second.
    @ObservationIgnored private var focus: SoundscapeFocus = .away
    @ObservationIgnored private var hasSelection = false
    @ObservationIgnored private var lastMix: AmbienceMix?
    @ObservationIgnored private var musicState: MusicState = .menu
    @ObservationIgnored private var milestoneUntil: Double = -1

    /// Called by the map as the camera and selection change.
    ///
    /// Cheap and idempotent: it stores, and the next snapshot applies. Doing
    /// the work here instead would run it on every gesture frame.
    func setMapFocus(_ focus: SoundscapeFocus, hasSelection: Bool) {
        self.focus = focus
        self.hasSelection = hasSelection
    }

    /// The map is no longer on screen.
    func clearMapFocus() {
        focus = .away
        hasSelection = false
    }

    /// What the open Hub View sounds like (docs/HUB_PROGRESSION_PLAN.md §6,
    /// "Audio"): whether works are under way at its airport, and how busy it
    /// is. Nil when no hub is open.
    struct HubSoundscape: Equatable {
        var constructionUnderWay: Bool
        var activity: Int
    }

    /// Set by the Hub View while it is on screen; it takes the bed from the
    /// map, which is covered and keeps the focus it had for when the hub
    /// closes. Stores only, like `setMapFocus`: the next snapshot applies it.
    @ObservationIgnored private var hub: HubSoundscape?

    func setHubSoundscape(_ soundscape: HubSoundscape?) {
        hub = soundscape
    }

    /// Re-derives the bed and the music state from the world.
    ///
    /// Called once per snapshot refresh, from the same place the cues are
    /// drained — so the continuous layer and the discrete one always describe
    /// the same instant.
    func updateSoundscape(state: GameState?, speed: SimSpeed,
                          stage: SolvencyModel.Stage) {
        isMenuSoundscape = state == nil
        applyAmbience(state: state, speed: speed, stage: stage)
        applyMusic(hasGame: state != nil, speed: speed, stage: stage)
    }

    private func applyAmbience(state: GameState?, speed: SimSpeed,
                               stage: SolvencyModel.Stage) {
        let ambienceGain = preferences.audio.gain(for: .ambience)
        guard ambienceGain > 0, let state,
              let player = state.playerAirline?.id else {
            if lastMix != nil { audio.stopAmbience(); lastMix = nil }
            return
        }
        let airborne = state.flights.values.reduce(into: 0) { count, flight in
            guard case .enRoute = flight.phase,
                  state.routes[flight.route]?.airline == player else { return }
            count += 1
        }
        let mix = hub.map {
            AmbienceDirector.hubMix(constructionUnderWay: $0.constructionUnderWay,
                                    activity: $0.activity, speed: speed, stage: stage)
        } ?? AmbienceDirector.mix(focus: focus, airborne: airborne,
                                  speed: speed, hasSelection: hasSelection,
                                  stage: stage)
        guard mix != lastMix else { return }
        guard let bed = mix.bed else {
            audio.stopAmbience()
            lastMix = mix
            return
        }
        // Movement rides on top of level rather than replacing it: a busy
        // network is more *present* in its activity band without the bed
        // itself getting louder. The 0.3 floor is what stops a paused, empty
        // early game from being literally inaudible.
        let gain = ambienceGain * mix.level * (0.3 + 0.7 * mix.movement)
        // Remembered only once the engine has taken it. While the engine is
        // down — an interruption whose end never arrived, a session that
        // would not configure — `startAmbience` does nothing, and a facade
        // that recorded the mix anyway never asked again (SHELL-09).
        if audio.startAmbience(bed, gain: Float(gain)) { lastMix = mix }
    }

    private func applyMusic(hasGame: Bool, speed: SimSpeed,
                            stage: SolvencyModel.Stage) {
        let musicGain = preferences.audio.gain(for: .music)
        guard musicGain > 0 else {
            if musicState != .menu || audioHasMusic { audio.stopMusic() }
            musicState = .menu
            audioHasMusic = false
            lastMusicGain = -1
            return
        }
        // A milestone holds for a fixed span and then falls back, so a
        // celebration is a moment rather than a mode.
        let now = elapsed
        let celebrating = now < milestoneUntil
        // The bed is derived without the celebration, and the celebration only
        // decides the level. `MusicDirector.asset(for: .milestone)` is nil on
        // purpose — a milestone is marked by its own cue, not by a track — so
        // handing that nil to `setMusic` faded the music out and gave the
        // moment twelve seconds of silence instead of the 0.55 duck the
        // director asks for (tasks/BUGS.md BUG-024). Keeping the bed and
        // dropping its gain is what "duck under the cue and return" means.
        let bed = MusicDirector.state(hasGame: hasGame, speed: speed,
                                      stage: stage, celebrating: false)
        let next = MusicDirector.state(hasGame: hasGame, speed: speed,
                                       stage: stage, celebrating: celebrating)
        let track = MusicDirector.asset(for: next) ?? MusicDirector.asset(for: bed)
        let gain = Float(musicGain * MusicDirector.duck(for: next))
        guard next != musicState else {
            // Nothing changed. Re-levelling every snapshot is not free and,
            // more importantly, it is a call into the fade machinery four
            // times a second for no reason — so it happens only when the
            // level actually moved (BUG-018).
            if gain != lastMusicGain, audio.setMusic(track, gain: gain, fade: 0) {
                lastMusicGain = gain
            }
            return
        }
        let fade = musicState.crossfadeSeconds(to: next)
        // Committed only if the engine carried it out, for the reason
        // `applyAmbience` gives: a state recorded for a call that was dropped
        // is a state the facade never asks for again (SHELL-09).
        guard audio.setMusic(track, gain: gain, fade: fade) else { return }
        musicState = next
        lastMusicGain = gain
        audioHasMusic = true
    }

    @ObservationIgnored private var audioHasMusic = false
    @ObservationIgnored private var lastMusicGain: Float = -1

    /// Called when a setting changes, so a toggle takes effect on the sound
    /// already playing rather than only on the next one.
    func settingsChanged() {
        let settings = preferences.audio
        // Effects only. `stopAll` also stopped the music decks, and because
        // `musicState` and `lastMusicGain` were left untouched the next
        // refresh saw no change and never restarted them — so turning sound
        // effects off silenced the music for the rest of the session
        // (tasks/BUGS.md BUG-025).
        if settings.gain(for: .effects) == 0 { audio.stopEffects() }
        if settings.gain(for: .music) == 0 {
            audio.stopMusic()
            musicState = .menu
            audioHasMusic = false
            lastMusicGain = -1
        }
        if settings.gain(for: .ambience) == 0 { audio.stopAmbience() }
        // Force the next snapshot to re-derive rather than short-circuit on
        // an unchanged mix.
        lastMix = nil
        // Nothing audible means the engine has nothing to do, and a running
        // engine is not free. Muting the game should cost nothing rather than
        // merely produce nothing.
        audio.setActive(!settings.isSilent)
        // In a game the next snapshot re-derives; the menu has none, so
        // music switched back on there would otherwise wait for a scene change.
        if isMenuSoundscape { replayMenuSoundscape() }
    }
}

// MARK: - Environment

private struct FeedbackKey: EnvironmentKey {
    /// `EnvironmentKey.defaultValue` is a nonisolated requirement, and a
    /// main-actor `static let` satisfying it is a Swift 6 error (Xcode 27.1
    /// already warns). SwiftUI reads the environment on the main thread, so
    /// the requirement is met nonisolated and asserts that — once, on the
    /// rare read that finds no value set — rather than crossing actors
    /// unchecked.
    static var defaultValue: Feedback {
        MainActor.assumeIsolated { Feedback.unprepared }
    }
}

extension Feedback {
    /// A feedback object that was never prepared plays nothing, which is the
    /// right behaviour for a preview and for any view rendered outside the app.
    @MainActor static let unprepared = Feedback(preferences: Preferences(
        defaults: UserDefaults(suiteName: "ae.preview") ?? .standard))
}

extension EnvironmentValues {
    var feedback: Feedback {
        get { self[FeedbackKey.self] }
        set { self[FeedbackKey.self] = newValue }
    }
}

extension View {
    /// Plays a cue when `value` changes — the declarative form, for the many
    /// places where the interesting moment is a state change rather than a
    /// button action. `Hashable` rather than `Equatable`, to match
    /// `aeAnimation` and for the same reason: it erases cleanly.
    func aeFeedback(_ cue: AudioCue, on value: some Hashable) -> some View {
        modifier(FeedbackOnChange(cue: cue, value: AnyHashable(value)))
    }
}

extension View {
    /// The open/close pair for a sheet, as one modifier.
    ///
    /// Applied to a sheet's outermost container. Pushing onto a
    /// `NavigationStack` inside the sheet does not disappear that container,
    /// so a drill-down does not fire the closing sound — only the sheet
    /// actually going away does, including a swipe-dismiss, which an explicit
    /// call in the Cancel button would have missed.
    func aeSheetFeedback() -> some View {
        modifier(SheetFeedback())
    }
}

private struct SheetFeedback: ViewModifier {
    @Environment(\.feedback) private var feedback

    func body(content: Content) -> some View {
        content
            .onAppear { feedback.play(.uiSheetOpen) }
            .onDisappear { feedback.play(.uiSheetClose) }
    }
}

private struct FeedbackOnChange: ViewModifier {
    @Environment(\.feedback) private var feedback
    let cue: AudioCue
    let value: AnyHashable

    func body(content: Content) -> some View {
        content.onChange(of: value) { _, _ in feedback.play(cue) }
    }
}
