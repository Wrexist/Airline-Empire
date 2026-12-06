import SwiftUI
import AirlineEmpireCore

@main
struct AirlineEmpireApp: App {
    /// Answers the orientation question (`AEOrientation`): the Hub View
    /// holds an iPhone in landscape.
    @UIApplicationDelegateAdaptor(AEAppDelegate.self) private var appDelegate
    @State private var controller = GameController()
    /// The other half of the composition root. Owned here for the same reason
    /// `controller` is: it must outlive every screen, and exactly one of it
    /// must exist — two `Entitlements` would mean two transaction listeners
    /// racing to finish the same purchase.
    @State private var entitlements = Entitlements()
    /// Optional, and never in the way: see `GameCenter`.
    @State private var gameCenter = GameCenter()
    @Environment(\.scenePhase) private var scenePhase
    /// Set on `.background`, spent on the next `.active`. The work that
    /// belongs to *coming back* — restarting the audio route, the unprompted
    /// Pro offers — keys on this rather than on `.active`, which every
    /// notification banner and Control Centre pull also ends in (SHELL-08).
    @State private var wasBackgrounded = false
    /// Bumped on each return from a real background; the offers' task is
    /// keyed on it, so it runs once per return and never for a glance away.
    @State private var foregroundReturns = 0

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(controller)
                .environment(entitlements)
                .environment(gameCenter)
                // The controller owns feedback because it is the composition
                // root and because it is the only object that knows when a
                // game begins, ends, or publishes a tick — which is all three
                // of the moments audio cares about.
                .environment(\.feedback, controller.feedback)
                .task {
                    // The coastlines, parsed before anyone needs them rather
                    // than inside the first map frame (`WorldGeometry.warm`).
                    // Detached and low priority: nothing waits for it.
                    Task.detached(priority: .utility) { WorldGeometry.warm() }
                    // UI tests only: open a save the engine wrote, so the
                    // late game can be photographed (AE-037 COMP-07).
                    controller.loadFixtureIfRequested()
                    // Before the store, and without awaiting anything: GameKit
                    // answers on its own schedule and nothing waits for it.
                    // It used to start after `entitlements.start()`, which
                    // awaits the network — so a slow App Store held Game
                    // Center back for as long as it took (SHELL-11).
                    gameCenter.start()
                    // Starts the transaction listener and loads prices. Runs
                    // after the fixture load, not before: a first launch has
                    // to reach a playable screen whether or not the App Store
                    // answers, and this awaits the network.
                    await entitlements.start()
                }
                // Game Center hears about progress when the earned set changes,
                // which the fingerprint captures in one Int — not on every one
                // of the four snapshots a second the pump publishes. Read
                // from the controller's stored fingerprint rather than from
                // `controller.snapshot`: reading the snapshot here made the
                // whole scene body depend on it, and re-evaluate on every
                // publish (SHELL-11).
                .onChange(of: controller.progressionFingerprint) { _, _ in
                    guard let snapshot = controller.snapshot else { return }
                    gameCenter.reportAchievements(snapshot.progression)
                    if let player = snapshot.playerAirline?.id {
                        gameCenter.noteScores(
                            GameCenterCatalog.scores(for: player, in: snapshot))
                    }
                }
                // Keeps the clock's ceiling in step with what the player owns.
                // `initial: true` for the same reason the scene phase below
                // uses it: the first value is the one that matters most, and
                // `onChange` does not deliver it.
                .onChange(of: entitlements.access, initial: true) { _, access in
                    controller.eraCeiling = access.eraCeiling
                }
                // `initial: true` is load-bearing, and it is BUG-040's fix.
                // `onChange` does not fire for the value that is already
                // there: when the scene attaches already `.active`, the
                // change never comes, `setPumping` is never called, and the
                // game launches frozen — the speed control responds, the
                // world does not. Run 64 photographed it: an aircraft
                // assigned to a route, 16× selected, and the clock still at
                // day one, 00:00, two real minutes later. Whether a launch
                // hits it depends on whether `.active` lands before or after
                // this modifier attaches, which is a race no player should
                // be on the wrong side of.
                .onChange(of: scenePhase, initial: true) { _, phase in
                    // Scene-phase autosave (docs/PERSISTENCE_ARCHITECTURE §4).
                    // `.inactive` too, for a force-quit from the app switcher;
                    // the controller skips a save when nothing changed since
                    // the last one, so banners stop rotating the backups.
                    if phase == .background || phase == .inactive {
                        controller.saveOnBackground()
                    }
                    // One leaderboard submission per session, as the player
                    // leaves — scores only grow, so the latest is the best.
                    if phase == .background,
                       let snapshot = controller.snapshot,
                       let player = snapshot.playerAirline?.id {
                        gameCenter.noteScores(
                            GameCenterCatalog.scores(for: player, in: snapshot))
                        gameCenter.submitScores()
                    }
                    // Only a real background hands the audio route back
                    // (docs/AUDIO_ARCHITECTURE §9). `.inactive` is every
                    // notification banner, control centre pull and app
                    // switcher glance, and tearing the ambience down for each
                    // of those made the game audibly stutter at the moments
                    // the player had not left it.
                    //
                    // The same holds on the way back: only a return from a
                    // real background restarts the route. `.inactive → .active`
                    // re-activated the session (blocking IPC on the main
                    // thread) for an engine that had never stopped.
                    if phase == .background {
                        wasBackgrounded = true
                        controller.feedback.applicationDidEnterBackground()
                    } else if phase == .active, wasBackgrounded {
                        wasBackgrounded = false
                        controller.feedback.applicationWillEnterForeground()
                        foregroundReturns += 1
                    }
                    // Capped offline catch-up (AE-050): the same rule — only a
                    // real background is time away.
                    if phase == .background {
                        controller.sceneDidEnterBackground()
                    } else if phase == .active {
                        controller.sceneDidBecomeActive()
                    }
                    // Records the phase as well as starting or stopping the
                    // pump, so a load that finishes in the background does
                    // not start the clock behind the player (SHELL-05).
                    controller.setSceneActive(phase == .active)
                }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    // The buffers decode off the main actor; awaited so the
                    // menu's bed is asked for once there is an engine to
                    // play it (SHELL-10).
                    await controller.feedback.prepare()
                    guard !Task.isCancelled else { return }
                    // The menu has its own bed, decoded at launch; without a
                    // game there is no snapshot to derive it from.
                    if !controller.hasGame { controller.playMenuSoundscape() }
                }
                // The unprompted Pro offers belong to *coming back to the
                // game*, which is what their policy and `nudgeIfDue`'s own
                // documentation say. Keyed on `.active` they also ran on a
                // Control Centre pull, and could raise the paywall over a
                // decision the player was in the middle of (SHELL-08).
                .task(id: foregroundReturns) {
                    guard foregroundReturns > 0 else { return }
                    // Ownership may have changed on another device while
                    // suspended. Refresh before deciding whether to offer Pro.
                    await entitlements.refreshEntitlement()
                    guard !Task.isCancelled else { return }
                    if (controller.snapshot?.progression.counters.flightsCompleted ?? 0) > 0 {
                        // The first-flight offer is skipped when prices could
                        // not load (a first flight landed offline); it is
                        // made here instead, on the next return to the game.
                        //
                        // Both awaited (MON-02). The refresh above can return
                        // early when a renewal arriving on `Transaction.updates`
                        // started a newer one, and an offer decided against
                        // the expired entitlement in that gap opened the
                        // paywall over a paying subscriber. The offers wait
                        // for the refresh in flight before they decide.
                        await entitlements.offerOnFirstRunIfDue()
                        guard !Task.isCancelled else { return }
                        await entitlements.nudgeIfDue()
                    }
                }
        }
    }
}
