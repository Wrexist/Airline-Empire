import XCTest
import SwiftUI
import AirlineEmpireCore
@testable import AirlineEmpire

/// The app shell's lifecycle: what survives leaving a game, what a changed
/// entitlement invalidates, when the clock may run, and what a command
/// submitted to no game returns (docs: the 2026-12 shell audit).
final class ShellLifecycleTests: XCTestCase {
    @MainActor
    private func waitForGame(_ controller: GameController) async throws {
        for _ in 0..<250 {
            if controller.snapshot?.playerAirline != nil { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Campaign did not finish loading")
    }

    private func temporarySaves() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    // SHELL-01: the hub request is per-game presentation state.
    @MainActor
    func testQuitToMenuClearsTheHubRequest() throws {
        guard #available(iOS 18.0, *) else {
            throw XCTSkip("The hub, and so a hub request, needs iOS 18.")
        }
        let root = temporarySaves()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = GameController(savesDirectory: root)
        controller.openHub("ARN")
        XCTAssertNotNil(controller.hubRequest)
        controller.quitToMenu()
        XCTAssertNil(controller.hubRequest,
                     "The next airline's shell must not open into the last one's hub")
    }

    // HUB-08: a hub request can never be raised where the hub cannot run.
    @MainActor
    func testOpenHubIsRefusedBelowIOS18() {
        let controller = GameController(savesDirectory: temporarySaves())
        controller.openHub("ARN")
        if #available(iOS 18.0, *) {
            XCTAssertNotNil(controller.hubRequest)
        } else {
            XCTAssertNil(controller.hubRequest)
        }
    }

    // APP-OPS-06: nil from `submit` means "attempted", so a command with no
    // game to go to must say it went nowhere.
    @MainActor
    func testSubmitWithoutAGameReturnsARejection() {
        let controller = GameController(savesDirectory: temporarySaves())
        let rejection = controller.submit(
            CloseRouteCommand(airline: AirlineID(raw: 1), route: RouteID(raw: 1)))
        XCTAssertEqual(rejection, GameController.noGameRejection)
        XCTAssertNil(controller.lastRejection,
                     "No game means no alert and no sound on the menu")
    }

    // SHELL-07: on iOS 18 an iPad keeps one container at every width, so a
    // Split View resize cannot rebuild the Airline, Finance and World tabs.
    // Every iPhone keeps its tab bar (iPhone Duo folds); only an iOS 17 iPad
    // still lets the size class choose.
    @MainActor
    func testOnlyAnIOS17IPadLetsTheSizeClassChooseTheShell() {
        let classes: [UserInterfaceSizeClass?] = [.compact, .regular, nil]
        for sizeClass in classes {
            XCTAssertEqual(GameShell.container(isPhone: false, sizeClass: sizeClass,
                                               adaptableTabsAvailable: true), .adaptableTabs)
            XCTAssertEqual(GameShell.container(isPhone: true, sizeClass: sizeClass,
                                               adaptableTabsAvailable: true), .tabBar)
            XCTAssertEqual(GameShell.container(isPhone: true, sizeClass: sizeClass,
                                               adaptableTabsAvailable: false), .tabBar)
        }
        XCTAssertEqual(GameShell.container(isPhone: false, sizeClass: .regular,
                                           adaptableTabsAvailable: false), .splitView)
        XCTAssertEqual(GameShell.container(isPhone: false, sizeClass: .compact,
                                           adaptableTabsAvailable: false), .tabBar)
    }

    // SHELL-02: Pro bought while paused must reach the derived models at once.
    @MainActor
    func testEraCeilingChangeInvalidatesDerivedModels() async throws {
        let root = temporarySaves()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = GameController(savesDirectory: root)
        controller.startNewGame(airlineName: "Ceiling", home: "ARN", seed: 7, scenario: "founder")
        try await waitForGame(controller)
        // No pump: nothing but the ceiling may invalidate from here on.
        controller.setSceneActive(false)
        XCTAssertEqual(controller.eraCeiling, .regional)
        XCTAssertNotNil(controller.mapModel, "Warm the cache under the free ceiling")
        let revision = controller.mapRevision

        controller.eraCeiling = .empire

        XCTAssertGreaterThan(controller.mapRevision, revision,
                             "Map views keyed on the revision must redraw")
        let snapshot = try XCTUnwrap(controller.snapshot)
        let catalog = try XCTUnwrap(controller.catalog)
        XCTAssertNil(controller.recommendationAirports)
        XCTAssertEqual(controller.mapModel,
                       snapshot.mapModel(catalog: catalog, allowedAirports: nil),
                       "The map must be rebuilt for the Pro tier, not served from the free one")
    }

    // SHELL-05: a game that finishes loading while the scene is not active
    // must not start the clock behind the player.
    @MainActor
    func testGameStartedWhileInactiveWaitsForTheSceneToRun() async throws {
        let root = temporarySaves()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = GameController(savesDirectory: root)
        controller.setSceneActive(false)
        controller.startNewGame(airlineName: "Background", home: "ARN", seed: 9, scenario: "founder")
        try await waitForGame(controller)
        controller.setSpeed(.x16)
        try await Task.sleep(for: .milliseconds(200))
        let start = try XCTUnwrap(controller.snapshot?.clock.tickCount)
        try await Task.sleep(for: .milliseconds(1_200))
        XCTAssertEqual(controller.snapshot?.clock.tickCount, start,
                       "No pump may run while the scene is inactive")

        controller.setSceneActive(true)
        var advanced = false
        for _ in 0..<50 {
            if let now = controller.snapshot?.clock.tickCount, now > start { advanced = true; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(advanced, "Becoming active must start the clock")
        controller.quitToMenu()
    }
}

/// A stand-in for `AudioEngine` that records what the facade asked of it.
@MainActor
private final class FakeAudio: AudioOutput {
    var isRunning = true
    var unavailable: Set<AudioCue> = []
    var onSystemRestart: (@MainActor () -> Void)?

    private(set) var musicRequests: [String?] = []
    private(set) var ambienceRequests: [AudioCue] = []
    private(set) var resumes = 0
    private(set) var musicStops = 0

    func prepare() async {}
    func suspend() { isRunning = false }
    func resume() { resumes += 1; isRunning = true }
    func play(_ cue: AudioCue, gain: Float) {}
    func startAmbience(_ cue: AudioCue, gain: Float) -> Bool {
        ambienceRequests.append(cue)
        return isRunning
    }
    func stopAmbience() {}
    func setMusic(_ track: String?, gain: Float, fade: Double) -> Bool {
        musicRequests.append(track)
        return isRunning
    }
    func stopMusic() { musicStops += 1 }
    func setActive(_ active: Bool) {}
    func stopEffects() {}
    func stopAll() {}
}

/// The audio facade's bookkeeping: what it believes is sounding, and when
/// it asks the engine again (SHELL-03, SHELL-08, SHELL-09, MGMT-06).
final class FeedbackFacadeTests: XCTestCase {
    /// Preferences on a throwaway defaults suite, so no test writes the
    /// host's real settings.
    @MainActor
    private func makePreferences() throws -> Preferences {
        let suiteName = "ae.tests.feedback.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let preferences = Preferences(defaults: defaults)
        preferences.muteAll = false
        preferences.music = true
        preferences.musicVolume = 0.5
        return preferences
    }

    private let menuTrack = MusicDirector.asset(for: .menu)

    @MainActor
    func testMenuMusicReturnsAfterTheSystemRestartsTheEngine() throws {
        let audio = FakeAudio()
        let feedback = Feedback(preferences: try makePreferences(), audio: audio)
        feedback.updateSoundscape(state: nil, speed: .paused, stage: .healthy)
        XCTAssertEqual(audio.musicRequests, [menuTrack])

        // AirPods in: the engine restarted itself, and on the menu no
        // snapshot will ever re-derive the bed.
        audio.onSystemRestart?()

        XCTAssertEqual(audio.musicRequests, [menuTrack, menuTrack],
                       "The menu must ask for its music again after a system restart")
    }

    @MainActor
    func testMusicDroppedByAStoppedEngineIsAskedForAgain() throws {
        let audio = FakeAudio()
        let feedback = Feedback(preferences: try makePreferences(), audio: audio)
        audio.isRunning = false
        feedback.updateSoundscape(state: nil, speed: .paused, stage: .healthy)
        audio.isRunning = true
        feedback.updateSoundscape(state: nil, speed: .paused, stage: .healthy)
        XCTAssertEqual(audio.musicRequests, [menuTrack, menuTrack],
                       "A request the engine dropped must not be remembered as applied")
        feedback.updateSoundscape(state: nil, speed: .paused, stage: .healthy)
        XCTAssertEqual(audio.musicRequests.count, 2,
                       "Once applied, an unchanged request is not repeated")
    }

    @MainActor
    func testForegroundResumesOnlyASuspendedEngine() throws {
        let audio = FakeAudio()
        let feedback = Feedback(preferences: try makePreferences(), audio: audio)
        // A banner or Control Centre: the engine never stopped.
        feedback.applicationWillEnterForeground()
        XCTAssertEqual(audio.resumes, 0)
        // A real background.
        feedback.applicationDidEnterBackground()
        feedback.applicationWillEnterForeground()
        XCTAssertEqual(audio.resumes, 1)
    }

    @MainActor
    func testEveryAudioSettingReportsItsChange() throws {
        let preferences = try makePreferences()
        var changes = 0
        preferences.onAudioSettingsChanged = { changes += 1 }
        preferences.muteAll = true
        preferences.music = false
        preferences.ambienceVolume = 0.2
        XCTAssertEqual(changes, 3)
        preferences.autoPauseOnDanger.toggle()
        XCTAssertEqual(changes, 3, "Only audio settings reach the sound")
    }

    @MainActor
    func testMutingMusicStopsItWithoutAScreenInvolved() throws {
        let preferences = try makePreferences()
        let audio = FakeAudio()
        let feedback = Feedback(preferences: preferences, audio: audio)
        // The wiring `GameController.init` makes.
        preferences.onAudioSettingsChanged = { [weak feedback] in feedback?.settingsChanged() }
        feedback.updateSoundscape(state: nil, speed: .paused, stage: .healthy)
        preferences.music = false
        XCTAssertGreaterThan(audio.musicStops, 0)
    }
}
