import Foundation
import Observation
import OSLog
import UIKit
import AirlineEmpireCore

/// The app's single owner of the game session (composition root,
/// docs/UI_ARCHITECTURE.md §2). Holds the latest snapshot for views,
/// forwards commands, and pumps real time into the simulation while the
/// scene is active. No game rules live here.
@MainActor
@Observable
final class GameController {
    private(set) var snapshot: GameState?
    /// Changes only on a new simulation value, including commands while paused.
    /// Airport quotes debounce this revision; body evaluation never runs a forecast.
    private(set) var airportInvestmentRevision: UInt64 = 0
    /// The same O(1) revision for the passenger-experience service quote, so a
    /// paused route, fare or fleet change re-quotes it too.
    private(set) var passengerExperienceRevision: UInt64 = 0
    /// The same O(1) revision for the map's render caches. The map used to
    /// key them on `snapshotReceivedAt`, which moves only on a tick — so a
    /// route opened, assigned or closed while paused (the state every game
    /// starts in) did not appear on the map until time ran.
    private(set) var mapRevision: UInt64 = 0
    private(set) var catalog: ContentCatalog?
    /// Game Center's view of progress: `GameCenterCatalog.fingerprint` of
    /// the published progression, assigned only when it changes. The app
    /// scene observes this rather than `snapshot`, which it would otherwise
    /// re-evaluate its whole body for, several times a second (SHELL-11).
    private(set) var progressionFingerprint: Int?
    private(set) var recentEvents: [SimEvent] = []
    private(set) var speed: SimSpeed = .paused
    struct MapRouteRequest: Equatable {
        let id = UUID()
        let routeID: RouteID
    }
    var mapRouteRequest: MapRouteRequest?

    /// The 3D Hub View presentation (docs/HUB_VIEW_3D.md). Set to open the
    /// hub for an airport; the shell presents it full screen.
    struct HubRequest: Identifiable, Equatable {
        let id = UUID()
        let airport: AirportCode
    }
    var hubRequest: HubRequest?

    /// Asks the shell to present the hub. The hub is iOS 18 only and the app
    /// still runs on 17 (HUB-08): every caller checks today, but a request
    /// that slipped through would raise an empty full-screen cover with no
    /// way out, so the request itself refuses rather than trusting callers.
    /// A runtime check rather than `@available`: `AwayReportView` makes its
    /// availability check one call up, in a helper the annotation would turn
    /// into a compile error.
    func openHub(_ airport: AirportCode) {
        guard #available(iOS 18.0, *) else { return }
        hubRequest = HubRequest(airport: airport)
    }

    func showRouteOnMap(_ routeID: RouteID) {
        mapRouteRequest = MapRouteRequest(routeID: routeID)
    }

    #if DEBUG
    /// Test acknowledgement: distinguishes an OS-intercepted tap from a
    /// request already delivered to the asynchronous simulation.
    private(set) var manualAdvanceRequests = 0
    #endif
    private(set) var lastRejection: CommandRejection?
    private(set) var loadedFromBackup: Int?
    /// The result of the most recent save, so "Save now" can say what
    /// happened instead of looking identical whether it worked or not
    /// (UIUX_FORENSIC_AUDIT UI-012).
    private(set) var lastSaveOutcome: SaveOutcome?

    /// The reason the last *unannounced* save failed, if one did.
    ///
    /// A backgrounding autosave must not interrupt, but it must not lie
    /// either: this is reported quietly in Settings' Save section, where a
    /// player looks when they want to know the state of their save, rather
    /// than as a modal attached to nothing they did.
    private(set) var quietSaveFailure: String?
    /// Whether this game's saves are landing, as the session last published
    /// it (CORE-01). A failing autosave used to stop at a string in Core that
    /// nothing read; `SaveHealthBanner` raises `saveHealthWarning` instead.
    private(set) var saveHealth: SaveHealth = .healthy
    /// The failure count at which the player hid the warning, if they did.
    /// It comes back after `saveWarningRepeatAfter` more failures: hiding a
    /// banner must not mean never hearing that saving is still broken.
    private var saveWarningDismissedAt: Int?
    private static let saveWarningRepeatAfter = 5
    @ObservationIgnored private var saveHealthTask: Task<Void, Never>?
    /// True while a saved airline is read and decoded off the main actor.
    /// The menu shows progress and holds its controls for it (SHELL-04).
    private(set) var isLoading = false
    /// Why the last transition into a game failed, if it did. Founding used
    /// to fail through `assertionFailure`, which is a no-op in release — the
    /// button simply did nothing, forever.
    private(set) var startupFailure: String?
    /// Set when the simulation was auto-paused for the player rather than by
    /// them, so the UI can say why time stopped.
    private(set) var autoPauseReason: AutoPauseReason?
    /// The last thing worth celebrating. Milestones, era changes, completed
    /// programs and finished missions used to arrive as one grey line in a
    /// feed; for a game whose stated payload is ownership of a growing
    /// network, nothing ever marked growth (UIUX_FORENSIC_AUDIT UI-014).
    private(set) var celebration: Celebration?
    /// What happened while the player was away (AE-050): the account of the
    /// last offline catch-up, shown once as the "While you were away" sheet.
    private(set) var awayReport: OfflineCatchUpReport?
    /// True while the session runs a catch-up, so the shell can say why the
    /// world has not moved for a second.
    private(set) var isCatchingUp = false
    /// When the scene last went to the background with a game open, on the
    /// continuous clock: monotonic and counting device sleep, so a warm return
    /// measures the real absence whatever the device clock was set to.
    @ObservationIgnored private var backgroundedAt: ContinuousClock.Instant?
    /// The game-time window a catch-up's events fall in. They still reach the
    /// feed, but not the celebration banner or the audio director: a week of
    /// catch-up is one account, not a burst of banners and chimes.
    @ObservationIgnored private var quietEventsAfter: SimTime?
    @ObservationIgnored private var quietEventsUntil: SimTime?

    var preferences: Preferences

    /// Sound and haptics. Owned here rather than by the scene because the
    /// three moments audio cares about — a game beginning, a game ending, and
    /// a tick publishing events — are all moments only this object sees
    /// (docs/AUDIO_ARCHITECTURE.md §3).
    let feedback: Feedback

    init(savesDirectory: URL? = nil) {
        #if DEBUG
        // Isolate UI journeys without deleting saves or granting paid access.
        // Keep the same directory when a journey deliberately relaunches.
        if savesDirectory == nil,
           let value = ProcessInfo.processInfo.environment["AE_UI_TEST_SAVE_ID"],
           let id = UUID(uuidString: value) {
            self.savesDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("AE-UI-\(id.uuidString)", isDirectory: true)
        } else {
            self.savesDirectory = savesDirectory
        }
        #else
        self.savesDirectory = savesDirectory
        #endif
        let preferences = Preferences()
        let feedback = Feedback(preferences: preferences)
        // A setting takes effect on the sound already playing the moment it
        // changes, from the one place every audio setting is written. It was
        // eight `onChange`s on a Settings `List` section, whose rows — and so
        // whose modifiers — exist only while scrolled into view (MGMT-06).
        preferences.onAudioSettingsChanged = { [weak feedback] in
            feedback?.settingsChanged()
        }
        self.preferences = preferences
        self.feedback = feedback
    }


    private var session: GameSession?
    private(set) var activeSaveSlot: String?
    private let savesDirectory: URL?
    private var backgroundSaveTask: UIBackgroundTaskIdentifier = .invalid
    private(set) var isSavingAndQuitting = false
    private var sessionCheckpoint: SessionCheckpoint?
    private(set) var lastSessionReport: SessionReport?
    private(set) var lastSessionNextMove: String?
    /// The world seed a collapsed airline asked to replay. The game-over
    /// screen says its seed "replays the same world", and then handed the
    /// player a blank seed field; this carries it to the founding screen,
    /// which takes it once (`takeReplaySeed`).
    private(set) var replaySeed: UInt64?

    /// Leaves a collapsed airline for the founding screen, with its seed
    /// ready to fly the same world again. The save goes with it: it can
    /// never be continued, and on the free tier it held the one slot.
    func startAgain(fromCollapsed seed: UInt64) {
        let collapsed = activeSaveSlot
        let leaving = session
        let pendingSave = backgroundSaveWork
        quitToMenu()
        if let collapsed {
            deleteSlot(collapsed)
            // A background save still in flight (Control Centre pulled just
            // before the tap makes the scene `.inactive`) recreated the slot
            // directory after this deletion, and the collapsed airline came
            // back on the menu — holding the free tier's only slot (CORE-12).
            // Detaching first lets any autosave already running finish; then
            // the slot is deleted again once nothing can write to it.
            let store = FileSaveStore(rootDirectory: saveRoot)
            Task {
                await leaving?.detachSaveManager()
                await pendingSave?.value
                try? store.deleteSlot(collapsed)
            }
        }
        replaySeed = seed
    }

    /// The pending replay seed, handed over once.
    func takeReplaySeed() -> UInt64? {
        defer { replaySeed = nil }
        return replaySeed
    }

    /// The menu's "since you opened this campaign" card belongs to the
    /// session that just ended. It outlived that save's deletion and the
    /// next airline's founding, and greeted the menu with a stranger's recap.
    private func clearSessionReport() {
        lastSessionReport = nil
        lastSessionNextMove = nil
    }
    private var saveManager: SaveManager?
    private var pumpTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var rejectionTask: Task<Void, Never>?
    /// When the current *tick* arrived in real time.
    ///
    /// Wall-clock rather than simulation time on purpose: it is a
    /// *presentation* clock, it never re-enters the simulation, and it resets
    /// every time Core hands over a new tick. The map's caches key on it —
    /// route styling and label placement re-decide per tick, not per publish
    /// (docs/MAP_INTERACTION_ARCHITECTURE.md §3), so it deliberately does
    /// *not* move on a publish that carried no new tick.
    private(set) var snapshotReceivedAt = Date()
    /// The continuous presentation clock, in two halves: when the last
    /// snapshot was published, and how far past its tick the simulation had
    /// already been handed at that moment.
    ///
    /// Separate from `snapshotReceivedAt` because they answer different
    /// questions and moved at different rates the moment anything depended on
    /// both: the caches want "which tick is this" (3.75 s apart at 1×), and
    /// flight prediction wants "what time is it now" (every publish, 4 Hz).
    /// Predicting from the tick alone is what made aircraft jump backwards —
    /// the prediction ran on real time while its base stepped in whole ticks,
    /// so every tick landed a correction (tasks/BUGS.md BUG-058).
    private(set) var publishedAt = Date()
    /// Game minutes the pump has consumed past `snapshot.clock.now` — Core's
    /// fractional tick accumulator, as of `publishedAt`.
    private(set) var publishedTickFraction: Double = 0
    /// How far ahead of a published snapshot the map may predict.
    ///
    /// The pump publishes every 250 ms, so this is never reached while the
    /// app is running. It exists for when it stops being reached — a stall, a
    /// return from the background — where extrapolating minutes of real time
    /// from a stale snapshot would fling every aircraft down its route and
    /// then yank it back on the next publish. Holding still is the honest
    /// answer when the last truth is that old.
    private static let maxPredictionSeconds: TimeInterval = 1.5
    /// Solvency stage at the last pump, so entering danger fires the
    /// auto-pause exactly once rather than every quarter second.
    private var lastSolvencyStage: SolvencyModel.Stage = .healthy
    /// Monotonic id so a repeated celebration still re-triggers its animation.
    @ObservationIgnored private var celebrationCounter: Int64 = 0
    /// Events published since the last snapshot refresh, awaiting the audio
    /// director. Bounded: a very long stall must not grow this without limit,
    /// and the director would thin the batch to a handful anyway.
    @ObservationIgnored private var pendingAudioEvents: [SimEvent] = []

    var hasGame: Bool { session != nil }

    /// Derived read models, computed once per simulation tick instead of once
    /// per render (UIUX_FORENSIC_AUDIT UI-016).
    ///
    /// Screens recompute their read models inside `body`, and `body` runs on
    /// every one of the four snapshots a second the pump publishes — so the
    /// map rebuilt eighty airports, a twenty-five-point great-circle arc per
    /// route (the rivals' too) and every airborne flight, four times a second,
    /// for a picture that had barely changed. `docs/UI_ARCHITECTURE.md` §5
    /// requires snapshot→frame work to be O(visible), not O(world).
    ///
    /// The cache key is the tick count, which is exactly when the answers can
    /// change. `@ObservationIgnored` because the cache is not state a view
    /// should observe — the snapshot it derives from already is.
    @ObservationIgnored private var cachedMap: MapModel?
    @ObservationIgnored private var cachedNetwork: NetworkSummary?
    @ObservationIgnored private var cachedFleetSummary: FleetSummary?
    @ObservationIgnored private var cachedFleetBoard: FleetBoard?
    @ObservationIgnored private var cachedBriefing: BriefingModel?
    @ObservationIgnored private var cachedRouteCards: [RouteCardModel]?
    @ObservationIgnored private var cachedFleetCards: [FleetCardModel]?
    @ObservationIgnored private var cachedCompetition: CompetitionSummary?
    @ObservationIgnored private var cachedDashboard: DashboardModel?
    @ObservationIgnored private var cachedProgression: ProgressionModel?
    /// Doubly optional on purpose: the inner `nil` is a real answer — a quiet
    /// airline with nothing to do — and a single optional could not tell it
    /// apart from "not computed yet", so the most expensive derivation of the
    /// six would re-run on every gesture frame precisely when it has nothing
    /// to say.
    @ObservationIgnored private var cachedNextMove: HomeNextMove??
    /// The aircraft market's route comparison, per route. Keyed because the
    /// market sheet can switch routes without the snapshot changing, and each
    /// comparison prices every eligible airframe on the pair.
    @ObservationIgnored private var cachedAircraftMarket: [RouteID: AircraftMarketComparison] = [:]

    /// Drops every derived cache. Called on each published snapshot.
    ///
    /// This used to be `invalidateCachesIfNeeded` and skip the work when
    /// `clock.tickCount` had not moved. The tick is the wrong key. While the
    /// game is paused, `GameSession.submit` applies the command with
    /// `engine.applyNow` — which builds its context with
    /// `tick: SimDuration(minutes: 0)` and never touches the clock — and then
    /// publishes. So a paused player who opened a route, bought an aircraft or
    /// changed a fare got a genuinely new `GameState` with an unchanged tick,
    /// the guard returned early, and every screen kept showing the figures
    /// from before their own command (tasks/BUGS.md BUG-031).
    ///
    /// Clearing unconditionally costs one recomputation per published
    /// snapshot, which is what already happened on every tick while running.
    /// The cache's actual job is to stop repeated `body` evaluations between
    /// snapshots from each rebuilding the map, and it still does that.
    private func invalidateCaches() {
        cachedMap = nil
        cachedRouteCards = nil
        cachedFleetCards = nil
        cachedNetwork = nil
        cachedFleetSummary = nil
        cachedFleetBoard = nil
        cachedBriefing = nil
        cachedCompetition = nil
        cachedDashboard = nil
        cachedProgression = nil
        cachedNextMove = nil
        cachedAircraftMarket = [:]
    }

    /// The competitive picture — Home's one rival fact, the World hub's live
    /// line, the Competitors screen. Computed once per snapshot like the
    /// rest: it walks every route and the market-move record.
    var competitionSummary: CompetitionSummary? {
        guard let snapshot, let catalog else { return nil }
        if let cachedCompetition { return cachedCompetition }
        let summary = snapshot.competitionSummary(catalog: catalog)
        cachedCompetition = summary
        return summary
    }

    /// The network at a glance — Home's pulse, the Routes board's header.
    var networkSummary: NetworkSummary? {
        guard let snapshot, let player = snapshot.playerAirline else { return nil }
        if let cachedNetwork { return cachedNetwork }
        let summary = snapshot.networkSummary(for: player.id)
        cachedNetwork = summary
        return summary
    }

    /// The fleet at a glance — the Fleet board's header.
    var fleetSummary: FleetSummary? {
        guard let snapshot, let player = snapshot.playerAirline else { return nil }
        if let cachedFleetSummary { return cachedFleetSummary }
        let summary = snapshot.fleetSummary(for: player.id)
        cachedFleetSummary = summary
        return summary
    }

    /// The fleet health board — the Fleet tab's actionable header. Computed
    /// once per snapshot like the other read models: it walks the fleet, each
    /// assigned route and the maintenance arithmetic.
    var fleetBoard: FleetBoard? {
        guard let snapshot, let player = snapshot.playerAirline, let catalog else { return nil }
        if let cachedFleetBoard { return cachedFleetBoard }
        let board = snapshot.fleetBoard(for: player.id, catalog: catalog)
        cachedFleetBoard = board
        return board
    }

    /// The briefing's decision hierarchy — its lead alerts and the summaries
    /// under them. Computed once per snapshot, like the summaries it composes.
    var briefingModel: BriefingModel? {
        guard let snapshot, let catalog else { return nil }
        if let cachedBriefing { return cachedBriefing }
        let model = snapshot.briefingModel(catalog: catalog)
        cachedBriefing = model
        return model
    }

    /// Every eligible airframe priced on one route, with route, fare and
    /// frequency held constant. Nil without a route, a player or content, and
    /// nil for a route that is not this airline's.
    ///
    /// Cached per route: the sheet switches routes without a new snapshot,
    /// and each comparison prices every eligible airframe through the demand
    /// engine.
    func aircraftMarketComparison(for routeID: RouteID?) -> AircraftMarketComparison? {
        guard let routeID, let snapshot, let catalog else { return nil }
        if let cached = cachedAircraftMarket[routeID] { return cached }
        let comparison = snapshot.aircraftMarketComparison(
            routeID: routeID, catalog: catalog,
            era: min(snapshot.progression.era, eraCeiling))
        if let comparison { cachedAircraftMarket[routeID] = comparison }
        return comparison
    }

    /// The airline at a glance — the map's top bar and briefing strip, the
    /// briefing's own header and stat grid.
    ///
    /// Cached because the map home reads it on every body pass, and the map's
    /// body is driven by a finger: it walks the routes, the fleet and the
    /// asset valuation, which is not per-gesture-frame work.
    var dashboard: DashboardModel? {
        guard let snapshot else { return nil }
        if let cachedDashboard { return cachedDashboard }
        let model = snapshot.dashboardModel()
        cachedDashboard = model
        return model
    }

    /// The one thing worth doing next, on the map home (AE-048).
    ///
    /// A derivation over `OnboardingModel`, the fleet and `marketOpportunities`
    /// — no stored progress, nothing persisted, and therefore nothing that can
    /// survive a new game or go stale against the state it describes.
    var progressionModel: ProgressionModel? {
        guard let snapshot, let catalog else { return nil }
        if let cachedProgression { return cachedProgression }
        let model = snapshot.progressionModel(catalog: catalog)
        cachedProgression = model
        return model
    }

    var homeNextMove: HomeNextMove? {
        guard let snapshot, let model = mapModel else { return nil }
        if let cachedNextMove { return cachedNextMove }
        let move = HomeNextMove.resolve(snapshot: snapshot, model: model,
                                        catalog: catalog,
                                        fleetSummary: fleetSummary,
                                        allowedAirports: recommendationAirports)
        cachedNextMove = .some(move)
        return move
    }

    var mapModel: MapModel? {
        guard let snapshot, let catalog else { return nil }
        if let cachedMap { return cachedMap }
        let model = snapshot.mapModel(catalog: catalog,
                                      allowedAirports: recommendationAirports)
        cachedMap = model
        return model
    }

    /// The airports the game may *recommend*: the free region for a free
    /// airline, nil (everything) for Pro. Every "open a route here" the game
    /// suggests — the first-route tutorial, the Home row, the map's dashed
    /// arcs — is filtered through it, so a free player is never advised into
    /// a market the route sheet then refuses. Locked cities stay visible and
    /// badged where the player browses; they are just not *advice*.
    var recommendationAirports: Set<AirportCode>? {
        guard eraCeiling < .empire, let catalog,
              let home = snapshot?.playerAirline?.homeAirport else { return nil }
        if let cached = cachedRecommendationAirports, cached.home == home {
            return cached.airports
        }
        let airports = ContentAccess.free.servableAirports(home: home, catalog: catalog)
        cachedRecommendationAirports = (home, airports)
        return airports
    }
    /// Per home airport: the free region never changes within a game.
    @ObservationIgnored private var cachedRecommendationAirports: (home: AirportCode, airports: Set<AirportCode>)?

    var routeCards: [RouteCardModel] {
        guard let snapshot, let catalog, let player = snapshot.playerAirline
        else { return [] }
        if let cachedRouteCards { return cachedRouteCards }
        let cards = snapshot.routeCards(for: player.id, catalog: catalog)
        cachedRouteCards = cards
        return cards
    }

    var fleetCards: [FleetCardModel] {
        guard let snapshot, let catalog, let player = snapshot.playerAirline
        else { return [] }
        if let cachedFleetCards { return cachedFleetCards }
        let cards = snapshot.fleetCards(for: player.id, catalog: catalog)
        cachedFleetCards = cards
        return cards
    }

    func routeCard(_ id: RouteID) -> RouteCardModel? {
        routeCards.first { $0.id == id }
    }

    func fleetCard(_ id: AircraftID) -> FleetCardModel? {
        fleetCards.first { $0.id == id }
    }

    enum SaveOutcome: Equatable {
        case saved(slot: String)
        case failed(String)
    }

    /// Something the player earned, worth a moment on screen.
    struct Celebration: Hashable, Identifiable {
        let id: Int64
        let title: String
        let detail: String
        let icon: String
    }

    enum AutoPauseReason: Equatable {
        /// The airline dropped below the overdraft floor; the administration
        /// countdown has started (docs/CORE_LOOP.md §2 — fast-forward never
        /// skips a decision the player opted to be paused for).
        case solvencyDanger
        /// The airline earned an era the player's purchases do not cover
        /// (docs/MONETIZATION.md §4). Time stops here until Pro; every
        /// command still works, so nothing the player built is taken away.
        case eraCeiling
    }

    // MARK: Entitlement ceiling

    /// Runtime expansion policy. Saved progress is preserved, and simulation
    /// time continues independently of the current purchase entitlement.
    var eraCeiling: Era = .regional {
        didSet {
            guard oldValue != eraCeiling else { return }
            if let session {
                let ceiling = eraCeiling
                Task { await session.setProgressionCeiling(ceiling) }
            }
            // The ceiling is an input to the derived models — the map's
            // recommendation filter, the next move, the aircraft market's
            // era — but `refresh` only invalidates when the tick or the event
            // count moves. A paused game, which is how every game starts and
            // loads, kept serving the old tier's advice to a player who had
            // just bought Pro (SHELL-02).
            invalidateCaches()
            cachedRecommendationAirports = nil
            mapRevision &+= 1
            airportInvestmentRevision &+= 1
            passengerExperienceRevision &+= 1
            if let snapshot { checkEraCeiling(snapshot) }
        }
    }

    /// Whether the era wall is up: the airline has earned an era its access
    /// does not cover (or a lapsed save is already past the free ceiling).
    /// The current airline remains playable either way.
    private(set) var isBeyondEraCeiling = false

    /// The era the airline has *qualified for* but cannot enter without Pro,
    /// or nil. Distinct from `isBeyondEraCeiling` so the wall can say "National
    /// era earned" — true — instead of appearing on the first day of Regional
    /// and staying up for the whole era, which is what it used to do.
    private(set) var earnedLockedEra: Era?

    /// Set after the first publish of a game, so qualification that was
    /// already true when a save loaded is not celebrated again on every
    /// launch — only the moment it is earned during play.
    @ObservationIgnored private var eraQualificationObserved = false

    // MARK: Lifecycle

    func startNewGame(airlineName: String, home: AirportCode, seed: UInt64,
                      scenario: ScenarioCode = "entrepreneur",
                      livery: Livery = .default) {
        guard session == nil, !isLoading else { return }
        startupFailure = nil
        clearSessionReport()
        let catalog: ContentCatalog
        do {
            catalog = try Self.bundledCatalog()
        } catch {
            // Release builds do not trap on assertionFailure, so this used to
            // be a button that silently did nothing.
            startupFailure = "The game's content could not be loaded. Reinstalling the app usually fixes this."
            return
        }
        guard let spec = catalog.scenario(scenario) else {
            startupFailure = "That scenario is missing from this build."
            return
        }
        let state = ScenarioBootstrap.newGame(scenario: scenario,
                                              worldSeed: seed,
                                              startYear: spec.startYear)
        let session = GameSession(state: state, systems: GamePipeline.standard(),
                                  catalog: catalog)
        self.catalog = catalog
        self.session = session
        self.activeSaveSlot = UUID().uuidString.lowercased()
        self.lastSolvencyStage = .healthy
        Task {
            await session.setProgressionCeiling(self.eraCeiling)
            let result = await session.beginScenario(spec, airlineName: airlineName,
                                                     home: home, livery: livery)
            if case .rejected(let rejection) = result {
                // Founding is the one command whose failure must not leave the
                // player looking at a half-built game.
                self.quitToMenu()
                self.startupFailure = rejection.message
                return
            }
            await self.attachPersistence()
            if let slot = self.activeSaveSlot {
                _ = await self.save(session: session, slot: slot, announce: false)
            }
            await self.subscribe()
            await self.refresh()
            // The clock's ignition, and the other half of BUG-040. The
            // scene-phase handler calls setPumping when the phase changes —
            // but at every launch the phase settles on .active while the
            // player is still on the menu, where `session` is nil and the
            // guard returns. Founding is when a session finally exists, so
            // founding must start the pump; without this line the game only
            // ever ran for a player who left the app and came back.
            self.setPumping(true)
        }
    }

    /// Opens a saved airline.
    ///
    /// The file read, the envelope and payload decode, any migration, and
    /// the content load all run off the main actor (SHELL-04 / CORE-04).
    /// They ran on it when the player tapped Continue — the same freeze
    /// `importCampaign` was moved off for — and a damaged latest generation
    /// decoded more than once on the way to a backup.
    func loadGame(slot: String) {
        guard session == nil, !isLoading, !isImporting else { return }
        startupFailure = nil
        clearSessionReport()
        isLoading = true
        let root = saveRoot
        Task {
            defer { self.isLoading = false }
            do {
                let opened = try await Task.detached(priority: .userInitiated) {
                    () throws -> (result: LoadResult, catalog: ContentCatalog,
                                  manager: SaveManager, away: Double?) in
                    let catalog = try GameController.bundledCatalog()
                    let manager = SaveManager(store: FileSaveStore(rootDirectory: root))
                    let result = try manager.load(slot: slot)
                    // The absence runs from when this generation was written.
                    // A recovered backup is older than its meta file, so it
                    // earns nothing rather than a gap the meta cannot vouch for.
                    let away = result.generation == 0
                        ? manager.store.meta(slot: slot)?.savedAt.map { Date().timeIntervalSince($0) }
                        : nil
                    return (result, catalog, manager, away)
                }.value
                // A game may have begun while this one was being read.
                guard self.session == nil else { return }
                self.begin(state: opened.result.state, catalog: opened.catalog,
                           manager: opened.manager, slot: slot,
                           generation: opened.result.generation, awaySeconds: opened.away)
            } catch {
                Self.logSaveProblem(error, while: "Opening a saved airline")
                // Reported on the menu, which has no rejection alert of its
                // own — this used to be set and never shown to anyone
                // (UI-004). And it says what actually went wrong: every
                // failure used to blame "a newer version of the game",
                // checksum damage included.
                self.startupFailure = Self.openFailureMessage(error)
            }
        }
    }

    /// What the player reads when a save will not open: `SaveError`'s own
    /// sentence, never a raw decoder dump (that goes to the log).
    nonisolated static func openFailureMessage(_ error: any Error) -> String {
        if let save = error as? SaveError, let text = save.errorDescription { return text }
        return "That save could not be opened. Try again, or choose another airline."
    }

    /// The shipped content: the shared, already-parsed copy when there is
    /// one (the default save codec checks every save against it, so it is
    /// usually loaded by the time anything asks), otherwise a fresh load that
    /// throws its real reason. Callable from any thread — the menu warms it
    /// off the main actor.
    nonisolated static func bundledCatalog() throws -> ContentCatalog {
        if let shipped = ContentCatalog.shipped { return shipped }
        return try ContentCatalog.loadBundled()
    }

    /// The technical account of a save or load failure, for the device log.
    /// The player sees `SaveError.errorDescription` or `SaveFailure.message`.
    nonisolated static func logSaveProblem(_ error: any Error, while action: String) {
        let detail = (error as? SaveError)?.technicalDetail ?? String(describing: error)
        Logger(subsystem: "com.airlineempire.persistence", category: "saves")
            .error("\(action, privacy: .public) failed: \(detail, privacy: .public)")
    }

    /// Makes a loaded world the running game: a slot load and an import end
    /// the same way, and two copies of this would drift.
    private func begin(state: GameState, catalog: ContentCatalog, manager: SaveManager,
                       slot: String, generation: Int, awaySeconds: Double? = nil) {
        let session = GameSession(state: state,
                                  systems: GamePipeline.standard(), catalog: catalog)
        self.catalog = catalog
        self.session = session
        self.activeSaveSlot = slot
        self.saveManager = manager
        self.loadedFromBackup = generation > 0 ? generation : nil
        self.lastSolvencyStage = .healthy
        Task {
            await session.setProgressionCeiling(self.eraCeiling)
            await session.attachSaveManager(manager, autosaveSlot: slot,
                                            autosaveEveryGameDays: 1)
            self.watchSaveHealth(session)
            // Before anything subscribes: the time away is history by the
            // time the player sees the game, so its events go to the feed
            // ring and the account, never to banners or the speakers, and
            // the audio director is seeded from the world as it now stands.
            var report: OfflineCatchUpReport?
            if let awaySeconds, self.earnsCatchUp(awaySeconds, catalog: catalog) {
                self.isCatchingUp = true
                report = await session.catchUp(awaySeconds: awaySeconds)
                self.isCatchingUp = false
            }
            guard self.session === session else { return }
            // The credited absence is in the world now; move the anchor past
            // it, or a crash before the next autosave would reload this slot
            // and credit the same absence twice (CORE-07).
            if (report?.ticksRun ?? 0) > 0 {
                _ = await self.save(session: session, slot: slot, announce: false)
            }
            await self.subscribe()
            await self.refresh()
            if let report, report.isWorthShowing { self.awayReport = report }
            // Same as founding: a loaded game needs its clock started
            // (BUG-040).
            self.setPumping(true)
        }
    }

    /// Opens a save file written by the real engine, from a path handed over
    /// on the command line — `-AEUITestLoadSave <path>`.
    ///
    /// For the UI tests only, and a narrow affordance on purpose: the file
    /// goes through the same codec, migrations and session setup as a slot
    /// load, so what the screens then show is a world the simulation built
    /// (`ae-rival-probe` writes it after five simulated years), not a state
    /// assembled for the camera. A late-game world is ~1,800 sunrise taps
    /// away from a fresh one; a save is how a player reaches it too.
    func loadFixtureIfRequested() {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-AEUITestLoadSave"),
              arguments.indices.contains(flag + 1), session == nil else { return }
        loadGame(fileURL: URL(fileURLWithPath: arguments[flag + 1]))
        #endif
    }

    private func loadGame(fileURL: URL) {
        startupFailure = nil
        clearSessionReport()
        do {
            let catalog = try GameController.bundledCatalog()
            let manager = makeSaveManager()
            let state = try manager.codec.decode(try Data(contentsOf: fileURL))
            let session = GameSession(state: state, systems: GamePipeline.standard(),
                                      catalog: catalog)
            self.catalog = catalog
            self.session = session
            let slot = UUID().uuidString.lowercased()
            self.activeSaveSlot = slot
            self.saveManager = manager
            self.loadedFromBackup = nil
            self.lastSolvencyStage = .healthy
            Task {
                await session.setProgressionCeiling(self.eraCeiling)
                await session.attachSaveManager(manager, autosaveSlot: slot,
                                                autosaveEveryGameDays: 1)
                self.watchSaveHealth(session)
                await self.subscribe()
                await self.refresh()
                self.setPumping(true)
            }
        } catch {
            self.startupFailure = "The save at \(fileURL.lastPathComponent) could not be opened: \(error)"
        }
    }

    func clearStartupFailure() {
        startupFailure = nil
    }

    /// The saved airlines, most recently played first (CORE-10). Reads the
    /// store directly: building a `SaveManager` here parsed the whole
    /// content catalog on the main actor just to list a directory.
    func availableSlots() -> [(slot: String, meta: SlotMeta?)] {
        let store = saveManager?.store ?? FileSaveStore(rootDirectory: saveRoot)
        return Self.newestFirst(store.slots().map { ($0, store.meta(slot: $0)) })
    }

    /// Slots ordered by when they were last saved, newest first; a slot
    /// whose meta cannot say goes last. The store sorts by name, which is a
    /// UUID — an arbitrary order for a player with several airlines.
    nonisolated static func newestFirst(_ entries: [(slot: String, meta: SlotMeta?)])
        -> [(slot: String, meta: SlotMeta?)] {
        entries.sorted { lhs, rhs in
            switch (lhs.meta?.savedAt, rhs.meta?.savedAt) {
            case let (left?, right?) where left != right: left > right
            case (.some, nil): true
            case (nil, .some): false
            default: lhs.slot < rhs.slot
            }
        }
    }

    /// A copy of the campaign to keep outside the app.
    ///
    /// Checked as a save is checked (CORE-09). It used to encode whatever
    /// the session held, so in the one situation export exists for — saves
    /// failing — it could produce a file import would then refuse.
    func exportCampaign() async throws -> CampaignDocument {
        guard let session else { throw CocoaError(.fileNoSuchFile) }
        let state = await session.snapshot
        // With the catalog, the envelope records the content version the
        // campaign was played on, as every save now does, instead of "0".
        let catalog = self.catalog
        let root = saveRoot
        let data = try await Task.detached { () throws -> Data in
            let codec = JSONSaveCodec(catalog: catalog)
            do {
                try SaveManager(store: FileSaveStore(rootDirectory: root), codec: codec)
                    .validate(state)
            } catch SaveError.failedIntegrityCheck {
                throw SaveError.corruptPayload("This airline failed its integrity check, so a backup made from it now could not be imported again. Your last good save is unchanged and still opens from the menu.")
            }
            return try codec.encode(state)
        }.value
        return CampaignDocument(data: data)
    }

    /// True while an imported file is being read, checked and written. The
    /// menu shows progress and holds its controls for it.
    private(set) var isImporting = false

    /// Imports only validated data and always into a fresh slot. An invalid
    /// file or a failed write cannot replace a campaign the player already has.
    ///
    /// The read, the decode, the write — which fsyncs — and the content load
    /// all run off the main actor. They used to run on it, so a large late-game
    /// save froze the menu for as long as it took, with no sign that anything
    /// was happening. The decoded state goes straight into the session rather
    /// than being read back from the slot just written: a second decode on the
    /// main actor would have put half the freeze back.
    func importCampaign(from url: URL, access: ContentAccess) async throws {
        guard session == nil, !isImporting, !isLoading,
              access.allowsNewSave(existingSaves: availableSlots().count) else {
            throw SaveError.corruptPayload("Keep your current campaign, or use Pro to keep more than one.")
        }
        isImporting = true
        defer { isImporting = false }
        let root = saveRoot
        let imported: (slot: String, state: GameState, catalog: ContentCatalog,
                       manager: SaveManager)
        do {
            imported = try await Task.detached(priority: .userInitiated) {
                () throws -> (slot: String, state: GameState, catalog: ContentCatalog,
                              manager: SaveManager) in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let limit = 32 * 1024 * 1024
                let data = try handle.read(upToCount: limit + 1) ?? Data()
                guard data.count <= limit else {
                    throw SaveError.corruptPayload("This file is too large to be an Airline Empire campaign.")
                }
                // Built here, not on the main actor: the default codec parses
                // the shipped content on first use.
                let manager = SaveManager(store: FileSaveStore(rootDirectory: root))
                let state = try manager.codec.decode(data)
                guard state.playerAirline != nil else {
                    throw SaveError.corruptPayload("This save does not contain a founded airline.")
                }
                let slot = UUID().uuidString.lowercased()
                try manager.save(state, slot: slot)
                let catalog = try GameController.bundledCatalog()
                return (slot, state, catalog, manager)
            }.value
        } catch {
            // The menu shows `localizedDescription`, which `SaveError` keeps
            // to a sentence (CORE-02); the decoder's account goes to the log.
            Self.logSaveProblem(error, while: "Importing a campaign")
            throw error
        }
        // The slot is written either way; it is on the menu if a game began
        // in the meantime.
        guard session == nil else { return }
        startupFailure = nil
        clearSessionReport()
        begin(state: imported.state, catalog: imported.catalog, manager: imported.manager,
              slot: imported.slot, generation: 0)
    }

    /// Removes a save. The menu listed slots with no way to manage them, and
    /// no way to tell the rolling autosave from a deliberate one
    /// (UIUX_FORENSIC_AUDIT UI-035).
    @discardableResult
    func deleteSlot(_ slot: String) -> Bool {
        let manager = saveManager ?? makeSaveManager()
        do {
            try manager.store.deleteSlot(slot)
            // The recap may describe the airline that was just deleted.
            clearSessionReport()
            return true
        } catch {
            lastSaveOutcome = .failed("That save could not be deleted.")
            return false
        }
    }

    /// A player-facing name for a slot. `auto` is the rolling autosave; a
    /// named slot is something the player asked for.
    static func slotLabel(_ slot: String) -> String {
        if slot == "auto" { return "Autosave" }
        return UUID(uuidString: slot) == nil ? slot.capitalized : "Campaign"
    }

    private func makeSaveManager() -> SaveManager {
        SaveManager(store: FileSaveStore(rootDirectory: saveRoot))
    }

    private var saveRoot: URL {
        savesDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                   in: .userDomainMask)[0]
            .appendingPathComponent("AirlineEmpire/saves", isDirectory: true)
    }

    private func attachPersistence() async {
        guard let session, let activeSaveSlot else { return }
        let manager = makeSaveManager()
        saveManager = manager
        await session.attachSaveManager(manager, autosaveSlot: activeSaveSlot,
                                        autosaveEveryGameDays: 1)
        watchSaveHealth(session)
    }

    // MARK: Save health (CORE-01)

    /// Follows the session's save health for as long as it is the game.
    private func watchSaveHealth(_ session: GameSession) {
        saveHealthTask?.cancel()
        saveHealthTask = Task { [weak self] in
            let updates = await session.saveHealthUpdates()
            for await health in updates {
                guard let self, self.session === session else { return }
                self.applySaveHealth(health)
            }
        }
    }

    private func applySaveHealth(_ health: SaveHealth) {
        if let failure = health.lastFailure {
            // An explicit save reports (and logs) its own failure in `save`;
            // an autosave has nobody to report to but Settings, the banner
            // and the log.
            if health.lastAttempt == .autosave {
                if health.consecutiveFailures != saveHealth.consecutiveFailures {
                    Logger(subsystem: "com.airlineempire.persistence", category: "saves")
                        .error("Autosave failed \(health.consecutiveFailures, privacy: .public) time(s) in a row: \(failure.detail, privacy: .public)")
                }
                quietSaveFailure = Self.quietFailureText(failure)
            }
        } else {
            quietSaveFailure = nil
            saveWarningDismissedAt = nil
        }
        saveHealth = health
    }

    /// The failure worth a banner right now, or nil: two failures in a row,
    /// or one no retry can fix, and not hidden by the player since.
    var saveHealthWarning: SaveFailure? {
        guard saveHealth.needsAttention, let failure = saveHealth.lastFailure else { return nil }
        if let dismissed = saveWarningDismissedAt,
           saveHealth.consecutiveFailures < dismissed + Self.saveWarningRepeatAfter {
            return nil
        }
        return failure
    }

    func dismissSaveHealthWarning() {
        saveWarningDismissedAt = saveHealth.consecutiveFailures
    }

    /// Settings' quiet line for a failed unannounced save.
    nonisolated static func quietFailureText(_ failure: SaveFailure) -> String {
        "The last automatic save did not complete. \(failure.message) \(failure.advice)"
    }

    /// Backgrounding: save, quietly. A failure here is recorded but never
    /// interrupts — the player is already looking at another app.
    ///
    /// Skipped when nothing has happened since the last save. The scene
    /// calls this on `.inactive` as well as `.background` — a force-quit
    /// from the app switcher may never reach `.background` — and `.inactive`
    /// is every notification banner and Control Centre pull. Each save
    /// rotates the slot's backups, so a paused game glanced away from five
    /// times overwrote five generations of history with five copies of the
    /// same state.
    func saveOnBackground() {
        guard let session, let slot = activeSaveSlot,
              backgroundSaveTask == .invalid else { return }
        let mark = saveMark(for: session)
        guard mark == nil || mark != lastSavedMark else {
            // Nothing to write, but the player was here until now. The meta's
            // `savedAt` is where a cold relaunch measures the absence from,
            // and leaving it at the last real save credited every minute
            // spent in a paused game since as time away (SHELL-06, CORE-07).
            let store = saveManager?.store ?? FileSaveStore(rootDirectory: saveRoot)
            let now = Date()
            Task.detached(priority: .utility) { try? store.touchMeta(slot: slot, savedAt: now) }
            return
        }
        let identifier = UIApplication.shared.beginBackgroundTask(withName: "Save campaign") {
            MainActor.assumeIsolated { self.endBackgroundSave() }
        }
        backgroundSaveTask = identifier
        backgroundSaveWork = Task {
            _ = await self.save(session: session, slot: slot, announce: false, mark: mark)
            // Only this save's own task: if it outlived its background time,
            // the expiry handler already ended it, and the identifier now
            // held may be a newer save's, which this must not cut short
            // (CORE-13).
            self.endBackgroundSave(identifier)
        }
    }

    /// The background save in flight, if any, so leaving a slot for good can
    /// wait for it (`startAgain`).
    @ObservationIgnored private var backgroundSaveWork: Task<Void, Never>?

    /// What a save captured, in the two counters `refresh` already trusts to
    /// say whether the world changed: the tick, and the event count (every
    /// command applied while paused emits one). Read from the published
    /// snapshot when the save is *asked for* — the session can only be at
    /// or past it, so a matching mark later means the slot is at least as new.
    private struct SaveMark: Equatable {
        let session: ObjectIdentifier
        let tick: Int64
        let events: Int64
    }

    /// The last mark a save completed with. Nil after a failure, so the next
    /// chance always tries again.
    @ObservationIgnored private var lastSavedMark: SaveMark?

    private func saveMark(for session: GameSession) -> SaveMark? {
        guard let snapshot, publishedSession == ObjectIdentifier(session) else { return nil }
        return SaveMark(session: ObjectIdentifier(session),
                        tick: snapshot.clock.tickCount,
                        events: snapshot.eventLog.totalCount)
    }

    private func endBackgroundSave(_ identifier: UIBackgroundTaskIdentifier? = nil) {
        guard backgroundSaveTask != .invalid else { return }
        if let identifier, identifier != backgroundSaveTask { return }
        UIApplication.shared.endBackgroundTask(backgroundSaveTask)
        backgroundSaveTask = .invalid
    }

    /// An explicit save, which must report what happened either way.
    func saveNow() {
        guard let session, let slot = activeSaveSlot else { return }
        let mark = saveMark(for: session)
        Task { _ = await self.save(session: session, slot: slot, announce: true, mark: mark) }
    }

    /// Saves, waits for it, and only then leaves.
    ///
    /// The ordering is the whole point, and it belongs here rather than in a
    /// screen. `saveNow` starts a `Task`; `quitToMenu` releases the session
    /// synchronously; and `save` opens with `guard let session`. A screen that
    /// called the two in sequence therefore queued a save, tore the session
    /// down before the task could start, and the save returned having written
    /// nothing — silently, because the code path that reports a failure was
    /// never reached (tasks/BUGS.md BUG-021).
    @discardableResult
    func saveAndQuit() async -> Bool {
        guard !isSavingAndQuitting, let session, let slot = activeSaveSlot else { return false }
        isSavingAndQuitting = true
        let wasPumping = pumpTask != nil
        setPumping(false)
        defer { isSavingAndQuitting = false }
        guard await save(session: session, slot: slot, announce: true, announceSuccess: false) else {
            if self.session === session { setPumping(wasPumping) }
            return false
        }
        guard self.session === session else { return false }
        let closingState = await session.snapshot
        guard self.session === session else { return false }
        let report = sessionCheckpoint.flatMap { start in
            SessionCheckpoint(closingState).flatMap { SessionReport(from: start, to: $0) }
        }
        let nextMove = homeNextMove?.title
        quitToMenu()
        lastSessionReport = report
        lastSessionNextMove = nextMove
        lastSaveOutcome = nil // The saved-session card is the confirmation.
        return true
    }

    private func save(session: GameSession, slot: String, announce: Bool,
                      announceSuccess: Bool = true, mark: SaveMark? = nil) async -> Bool {
        do {
            try await session.saveNow(slot: slot)
            guard self.session === session else { return true }
            lastSavedMark = mark
            quietSaveFailure = nil
            if announce && announceSuccess { lastSaveOutcome = .saved(slot: slot) }
            return true
        } catch {
            guard self.session === session else { return false }
            // A failed write may have left the slot behind the last mark.
            lastSavedMark = nil
            // Swallowing this is how a failing save became indistinguishable
            // from a working one (UI-012). But `lastSaveOutcome` is what
            // `GameShell` raises an alert from, and `saveOnBackground` passes
            // `announce: false` precisely so it never interrupts — setting it
            // here regardless meant a failed autosave greeted the player with
            // a modal on return, attached to nothing they had done
            // (tasks/BUGS.md BUG-026).
            //
            // The advice follows the cause (CORE-08): "free some storage"
            // only for a full disk, never for an integrity refusal that every
            // retry will repeat. The technical account goes to the log.
            let failure = SaveFailure(error)
            Self.logSaveProblem(error, while: announce ? "Saving" : "Saving quietly")
            if announce {
                lastSaveOutcome = .failed("Saving failed. \(failure.message) \(failure.advice)")
            } else {
                quietSaveFailure = Self.quietFailureText(failure)
            }
            return false
        }
    }

    func clearSaveOutcome() {
        lastSaveOutcome = nil
    }

    /// Leaves the current game and returns to the menu. Without this the
    /// game-over screen is a dead end — no new game, no other save
    /// (tasks/BUGS.md BUG-003).
    func quitToMenu() {
        mapRouteRequest = nil
        // Per-game presentation state, like the map request above. A cover
        // torn down with its shell (the airline collapsing under an open hub)
        // does not reliably write nil back through its binding, and the next
        // airline's shell then opened straight into the old airport's hub —
        // and held back its own away report while it did (SHELL-01).
        hubRequest = nil
        pumpTask?.cancel()
        pumpTask = nil
        isPumping = false
        eventTask?.cancel()
        eventTask = nil
        rejectionTask?.cancel()
        rejectionTask = nil
        session = nil
        activeSaveSlot = nil
        sessionCheckpoint = nil
        saveManager = nil
        snapshot = nil
        progressionFingerprint = nil
        catalog = nil
        recentEvents = []
        speed = .paused
        lastRejection = nil
        loadedFromBackup = nil
        lastSaveOutcome = nil
        autoPauseReason = nil
        celebration = nil
        // The account and the absence belong to the airline being left.
        awayReport = nil
        isCatchingUp = false
        backgroundedAt = nil
        quietEventsAfter = nil
        quietEventsUntil = nil
        isBeyondEraCeiling = false
        earnedLockedEra = nil
        eraQualificationObserved = false
        // Per-game, like everything else here. Without this the next airline
        // opens Settings to a warning that *this* one's autosave failed
        // (tasks/BUGS.md BUG-028) — the same leak class as BUG-013.
        quietSaveFailure = nil
        saveHealthTask?.cancel()
        saveHealthTask = nil
        saveHealth = .healthy
        saveWarningDismissedAt = nil
        lastSavedMark = nil
        lastSolvencyStage = .healthy
        pendingAudioEvents = []
        // The director goes with the game. Without this the next airline
        // inherits the last one's history and never hears its own first route
        // (tasks/BUGS.md BUG-013).
        feedback.endSession()
        playMenuSoundscape()
        // Every derived cache, by the one function that knows them all. This
        // was an inline copy of that list and had already drifted once: a
        // cache added for a screen is a cache the *next* airline inherits
        // unless somebody remembers two places (BUG-013's shape).
        invalidateCaches()
    }

    /// The menu's music. The soundscape is otherwise derived from each game
    /// snapshot, and the menu has none — so `music_menu` was decoded at
    /// every launch and never heard.
    func playMenuSoundscape() {
        feedback.updateSoundscape(state: nil, speed: .paused, stage: .healthy)
    }

    /// Game minutes to add to the published snapshot's clock to get the world
    /// as it stands at `date` — the map's client-side prediction, in the one
    /// unit the simulation measures time in.
    ///
    /// Monotonic by construction: `publishedTickFraction` is the part of a
    /// tick already paid for in real time, so the base it is added to never
    /// steps forwards without the fraction stepping back by the same amount.
    /// Paused returns the frozen fraction rather than zero — the aircraft
    /// stay where the pause found them instead of stepping back to the last
    /// tick (BUG-058).
    func predictedGameMinutes(at date: Date) -> Double {
        // With the pump stopped (Control Center, a banner, the app switcher)
        // the world is not moving, so neither is the prediction. It used to
        // keep extrapolating from the last publish for up to 1.5 s of 16x —
        // aircraft ran ahead, then snapped back on the first publish after
        // returning.
        guard isPumping else { return publishedTickFraction }
        let realSeconds = min(max(0, date.timeIntervalSince(publishedAt)),
                              Self.maxPredictionSeconds)
        return publishedTickFraction + realSeconds * speed.gameMinutesPerRealSecond
    }

    /// Whether the simulation pump is running (the scene is active).
    @ObservationIgnored private var isPumping = false

    // MARK: Time control

    func setSpeed(_ newSpeed: SimSpeed) {
        // Prediction restarts from this instant: `refresh` no longer
        // re-stamps `publishedAt` while paused, and extrapolating a resumed
        // speed from a stale stamp would jump aircraft ahead.
        publishedAt = Date()
        speed = newSpeed
        autoPauseReason = nil
        guard let session else { return }
        Task {
            await session.setSpeed(newSpeed)
            await self.refresh()
        }
    }

    func advanceToNextMorning() {
        guard let session else { return }
        #if DEBUG
        manualAdvanceRequests += 1
        #endif
        Task {
            await session.advanceToNextMorning()
            await self.refresh()
        }
    }

    /// The first takeoff, without the dead wait before it.
    ///
    /// Schedules are built at midnight and a new game starts at 00:00 on a
    /// day that has none, so the first departure (06:00 at the earliest) was
    /// minutes of real time on a map where nothing moved. This runs the
    /// world — every system, the same ticks the clock would have run — to
    /// half an hour before the player's next departure and plays at 1x, so
    /// the takeoff is seconds away. Near a departure it only sets the speed,
    /// which is what makes a second press harmless where "advance to next
    /// morning" used to skip the whole first day.
    func skipToFirstBoarding() {
        guard let session, let player = snapshot?.playerAirline?.id else { return }
        Task {
            var state = await session.snapshot
            if Self.nextDeparture(of: player, in: state) == nil {
                await session.advanceToNextMorning()
                state = await session.snapshot
            }
            if let departure = Self.nextDeparture(of: player, in: state) {
                let tick = state.meta.tickMinutes
                let minutes = departure.rawMinutes - 30 - state.clock.now.rawMinutes
                if minutes >= tick {
                    await session.advance(ticks: Int(minutes / tick))
                }
            }
            guard self.session === session else { return }
            self.setSpeed(.x1)
        }
    }

    private static func nextDeparture(of player: AirlineID, in state: GameState) -> SimTime? {
        state.flights.values.filter { flight in
            guard flight.kind == .revenue,
                  state.routes[flight.route]?.airline == player else { return false }
            if case .scheduled = flight.phase { return true }
            return false
        }.map(\.departureTime).min()
    }

    /// Several mornings, one refresh: what `count` taps of the sunrise do
    /// to the world, without the screen catching up between them. The UI
    /// journeys' week control uses it (`-AEUITestSunriseWeek`).
    func advanceMornings(_ count: Int) {
        guard let session, count > 0 else { return }
        #if DEBUG
        manualAdvanceRequests += 1
        #endif
        Task {
            for _ in 0..<count {
                await session.advanceToNextMorning()
            }
            await self.refresh()
        }
    }

    func dismissAutoPause() {
        autoPauseReason = nil
    }

    // MARK: Time away (AE-050)

    func dismissAwayReport() {
        awayReport = nil
    }

    /// Whether this launch catches up at all: the player's setting, and never
    /// under a UI journey. The journeys launch fresh, relaunch the same save
    /// on purpose and count days by the sunrise control, and a world that
    /// moved on between two launches would be a journey that photographs a
    /// different day every run.
    private var catchUpAllowed: Bool {
        preferences.catchUpWhileAway && !Self.isUITestLaunch
    }

    private static let isUITestLaunch: Bool = {
        let process = ProcessInfo.processInfo
        return process.arguments.contains { $0.hasPrefix("-AEUITest") }
            || process.environment["AE_UI_TEST_SAVE_ID"] != nil
    }()

    /// The scene went to the background with a game open: the absence starts.
    /// Only a real background — `.inactive` is a banner or the app switcher,
    /// and the player has not left.
    func sceneDidEnterBackground() {
        guard session != nil else { return }
        backgroundedAt = .now
    }

    /// The scene is back. A return to a game that stayed in memory catches up
    /// here; one the system closed in the meantime is reopened from the menu
    /// and catches up from its save's own timestamp (`loadGame(slot:)`).
    func sceneDidBecomeActive() {
        guard let since = backgroundedAt else { return }
        backgroundedAt = nil
        let away = since.duration(to: .now)
        let seconds = Double(away.components.seconds)
            + Double(away.components.attoseconds) / 1e18
        catchUp(awaySeconds: seconds)
    }

    /// Whether an absence earns any catch-up at all — asked before the
    /// session is, so a short app switch does not flash "Catching up".
    private func earnsCatchUp(_ awaySeconds: Double, catalog: ContentCatalog?) -> Bool {
        guard catchUpAllowed, let catalog else { return false }
        return OfflineCatchUp.creditedGameMinutes(awaySeconds: awaySeconds,
                                                  tuning: catalog.tuning.offline) > 0
    }

    private func catchUp(awaySeconds: Double) {
        guard let session, earnsCatchUp(awaySeconds, catalog: catalog) else { return }
        // Everything the catch-up publishes is newer than the world on
        // screen, and the window closes at the report's end.
        quietEventsAfter = snapshot?.clock.now
        quietEventsUntil = nil
        isCatchingUp = true
        Task {
            let report = await session.catchUp(awaySeconds: awaySeconds)
            guard self.session === session else { return }
            self.isCatchingUp = false
            self.quietEventsUntil = report?.end ?? self.quietEventsAfter
            await self.refresh()
            if let report, report.isWorthShowing { self.awayReport = report }
            // As in `begin`: a crash before the next autosave must not credit
            // this absence a second time from the old save's timestamp
            // (CORE-07).
            if (report?.ticksRun ?? 0) > 0, self.session === session,
               let slot = self.activeSaveSlot {
                _ = await self.save(session: session, slot: slot, announce: false)
            }
        }
    }

    /// An event the catch-up produced: the feed keeps it, banners and audio
    /// do not.
    private func isQuiet(_ event: SimEvent) -> Bool {
        guard let after = quietEventsAfter else { return false }
        return event.at > after && (quietEventsUntil.map { event.at <= $0 } ?? true)
    }

    /// Whether the scene is active, as the scene-phase handler last said.
    ///
    /// The async tails of founding and loading start the pump themselves
    /// (BUG-040), and used to do it whatever the phase: a player who left
    /// during a long load's catch-up came back to a world that had been
    /// running in the background. `setPumping` now asks this as well, so a
    /// tail that finishes in the background leaves the clock stopped and the
    /// return to `.active` starts it (SHELL-05). True until told otherwise,
    /// so a controller with no scene (the unit tests) still runs.
    @ObservationIgnored private var isSceneActive = true

    /// The scene-phase handler's entry point: records the phase, then starts
    /// or stops the pump to match.
    func setSceneActive(_ active: Bool) {
        isSceneActive = active
        setPumping(active)
    }

    /// The most real time one pump step may hand the simulation.
    ///
    /// The pump wakes every 250 ms, so this is never reached while the app is
    /// running. `ContinuousClock` counts device sleep, though, and the first
    /// wake after a suspension could otherwise feed hours of absence at the
    /// chosen speed — around the capped catch-up, which is the one path that
    /// is meant to account for time away (SHELL-05).
    private static let maxPumpStepSeconds: Double = 1

    /// Runs while the scene is active: feeds elapsed real time to the
    /// session ~4×/second and refreshes the snapshot.
    func setPumping(_ active: Bool) {
        pumpTask?.cancel()
        pumpTask = nil
        let run = active && isSceneActive && session != nil
        isPumping = run
        guard run else { return }
        // Prediction restarts from now, not from the publish before the
        // pause (see `predictedGameMinutes`).
        publishedAt = Date()
        pumpTask = Task { [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                // `try?` swallows the cancellation, so a cancelled loop used
                // to run one more pump and refresh on every `.inactive`,
                // every save-and-quit and every restart of the pump.
                guard !Task.isCancelled else { return }
                guard let self, let session = self.session else { return }
                let now = ContinuousClock.now
                let elapsed = last.duration(to: now)
                last = now
                let seconds = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                _ = await session.pump(elapsedSeconds: min(seconds, Self.maxPumpStepSeconds))
                await self.refresh()
            }
        }
    }

    // MARK: Commands

    /// Would this command be accepted right now?
    ///
    /// Core validates every command against the state before applying it, and
    /// that validation is public — so a screen can ask the same question
    /// *before* the player commits, disable the control, and say why. This is
    /// what replaces "tap the button, watch nothing happen" (UI-004, UI-006).
    ///
    /// It is a pre-check, not a guarantee: `submit` validates the command
    /// again when it applies it — at once, between two ticks — against the
    /// world as it is then, and a refusal there is `submit`'s own result.
    func precheck(_ command: any Command) -> CommandRejection? {
        guard let snapshot, let catalog else { return nil }
        return ExpansionAccess.rejection(for: command, state: snapshot,
                                         catalog: catalog, ceiling: eraCeiling)
            ?? command.validate(state: snapshot, catalog: catalog)
    }

    /// What `submit` returns when there is no game to submit to.
    static let noGameRejection = CommandRejection(
        code: "game.noSession",
        message: "No airline is open right now. Open one from the menu and try again.")

    /// Submits a command. Returns the rejection if the command could not even
    /// be attempted, so a sheet can stay open and explain itself rather than
    /// dismissing into an alert the player may never see.
    ///
    /// Nil means "attempted": the command was handed to the session, and its
    /// refusal, if any, arrives through `lastRejection`. Screens that wait
    /// for one of the two treat nil as a promise, so nil is never returned
    /// for a command that went nowhere (APP-OPS-06).
    @discardableResult
    func submit(_ command: any Command) -> CommandRejection? {
        // Not attempted, and said so. This used to be nil — "submitted" — and
        // a sheet that outlived its game waited, disabled, for a result that
        // could never come. Not raised through `reject`: there is no game to
        // make a sound in or an alert to belong to.
        guard let session else { return Self.noGameRejection }
        // A new attempt starts from no refusal. A screen waits for a change
        // in `lastRejection`, and one that equalled a refusal nobody cleared
        // (an alert cannot present over a sheet) was no change at all.
        if lastRejection != nil { lastRejection = nil }
        if let rejection = precheck(command) {
            reject(rejection)
            return rejection
        }
        Task {
            let result = await session.submit(command)
            // The game can be quit while a command is in flight. Without this
            // the refusal of a command belonging to an abandoned session
            // would still make a noise on the menu — the "sound after
            // switching saves" case in the audio bug hunt.
            guard self.session === session else { return }
            if case .rejected(let rejection) = result {
                self.reject(rejection)
            }
            await self.refresh()
        }
        return nil
    }

    /// Every refusal, from whichever path raised it — the pre-check, the
    /// immediate result, or the session's tick-boundary stream — makes
    /// the same sound. A command that succeeds makes none here: its own
    /// domain event will voice it a moment later, and playing a confirmation
    /// as well would say the same thing twice
    /// (docs/AUDIO_ARCHITECTURE.md §4).
    private func reject(_ rejection: CommandRejection) {
        lastRejection = rejection
        feedback.play(.uiError)
    }

    func clearRejection() {
        lastRejection = nil
    }

    /// Called by the settings screen after a toggle. Turning sound off should
    /// silence the sound currently playing, not merely the next one.
    func audioSettingsChanged() {
        feedback.settingsChanged()
    }

    func dismissCelebration() {
        celebration = nil
    }

    /// A banner for something the player just did that the simulation does
    /// not emit as an event — signing for the first aircraft, becoming Pro.
    /// Same overlay and the same one-at-a-time rule as the event banners.
    func celebrate(title: String, detail: String, icon: String) {
        celebrationCounter += 1
        celebration = Celebration(id: celebrationCounter, title: title,
                                  detail: detail, icon: icon)
    }

    /// The first landing, celebrated when it happens.
    ///
    /// The "First flight" milestone is checked by the daily progression pass,
    /// so its banner — and the first-flight offer keyed to it — arrived at
    /// the next midnight: minutes of real time after the aircraft actually
    /// touched down, with the moment long gone. The landing is visible in the
    /// counters the instant it happens.
    private func celebrateFirstLanding(_ state: GameState) {
        let passengers = state.progression.counters.passengersCarried
        celebrate(title: "Your first flight has landed",
                  detail: passengers > 0
                      ? "\(Format.count(passengers)) passengers flew with you. Their fares are in the bank."
                      : "Your airline is flying. Fares arrive with every landing.",
                  icon: "airplane.arrival")
    }


    /// The four things the simulation emits that a player worked for.
    /// Deliberately narrow: celebrating everything celebrates nothing.
    private func noteCelebration(_ event: SimEvent) {
        celebrationCounter += 1
        switch event.kind {
        case .eraAdvanced(let era):
            celebration = Celebration(
                id: celebrationCounter, title: "A new era",
                detail: "Your airline has reached \(Vocab.era(era)).", icon: "flag.fill")
        case .milestoneReached(let code) where code == "firstFlight":
            // Celebrated at the landing itself (`celebrateFirstLanding`).
            // Keyed on the code alone, not on whether that banner has shown:
            // in a multi-day advance the event can arrive before the refresh
            // that celebrates the landing, and the player saw "First flight"
            // replaced a moment later by "Your first flight has landed".
            celebrationCounter -= 1
        case .milestoneReached(let code):
            celebration = Celebration(
                id: celebrationCounter, title: Vocab.milestone(code),
                detail: Vocab.milestoneDetail(code), icon: "star.fill")
        case .achievementUnlocked(let code):
            celebration = Celebration(
                id: celebrationCounter, title: Vocab.achievement(code),
                detail: Vocab.achievementDetail(code), icon: "rosette")
        case .capabilityCompleted(let code):
            celebration = Celebration(
                id: celebrationCounter, title: Vocab.capability(code),
                detail: "The program is finished and in effect.",
                icon: Vocab.capabilityIcon(code))
        case .missionCompleted(_, let reward):
            celebration = Celebration(
                id: celebrationCounter, title: "Mission complete",
                detail: "\(Format.money(reward)) paid into your account.",
                icon: "target")
        // A building that took weeks to put up opens; a station earns a
        // status. Both are the player's own (the feed filter has decided).
        case .facilityOpened(let airline, let airport, let service, let level)
            where airline == snapshot?.playerAirline?.id:
            celebration = Celebration(
                id: celebrationCounter,
                title: "\(HubFacilityKind(service: service).buildingName(level)) open",
                detail: "At \(airport.raw). \(Vocab.momentDetail(.facilityOpened(airport, service, level: level)))",
                icon: "building.2.fill")
        case .hubStatusRaised(let airline, let airport, let status)
            where airline == snapshot?.playerAirline?.id:
            celebration = Celebration(
                id: celebrationCounter, title: "\(airport.raw) is now a \(status.title.lowercased())",
                detail: Vocab.hubStatusDetail(status), icon: "flag.fill")
        default:
            celebrationCounter -= 1
        }
    }

    // MARK: Snapshot plumbing

    private func subscribe() async {
        guard let session else { return }
        // Replacing the session replaces the streams; cancelling the old
        // consumers finishes their iteration (tasks/TECH_DEBT.md TD-002).
        eventTask?.cancel()
        rejectionTask?.cancel()
        recentEvents = []
        // Anything the previous game left queued is not this game's news.
        // `loadGame` can replace a session without passing through
        // `quitToMenu`, so the reset belongs here as well as there.
        pendingAudioEvents = []
        // Seeds the audio director from the state as loaded. A save that has
        // already flown carries that fact in its route statistics, so the
        // first-time moments are established as *past* rather than replayed
        // at somebody who has been playing for a season (BUG-013).
        feedback.beginSession(state: await session.snapshot)
        // Player feed only: rivals' private books are not our news (BUG-004).
        let events = await session.events(playerFeedOnly: true)
        eventTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.recentEvents.append(event)
                if self.recentEvents.count > 200 {
                    self.recentEvents.removeFirst(self.recentEvents.count - 200)
                }
                // Time away is told once, by the account (AE-050).
                if self.isQuiet(event) { continue }
                self.noteCelebration(event)
                // Queued rather than played. Audio is decided per *batch* so
                // the director can see that eleven flights departed together
                // and say so once; playing from inside this loop would be one
                // sound per event, which is the spam the policy exists to
                // prevent (docs/AUDIO_ARCHITECTURE.md §5).
                self.pendingAudioEvents.append(event)
            }
        }
        // `submit` applies every command at once and returns its refusal
        // directly; this stream now only carries a refusal raised at a tick
        // boundary by an engine-level caller (BUG-005, audit 2026-10-18).
        let rejections = await session.rejections()
        rejectionTask = Task { [weak self] in
            for await rejection in rejections {
                guard let self else { return }
                self.reject(rejection)
            }
        }
    }

    private func refresh() async {
        guard let session else { return }
        // One hop, so the three values describe one instant. As three awaits,
        // the pump could advance the session between them — a fraction from
        // after a tick paired with the state from before it, which is the
        // aircraft-jumps-ahead shape BUG-058 was.
        let publication = await session.publication()
        let state = publication.state
        let fraction = publication.pendingGameMinutes
        let sessionSpeed = publication.speed
        guard self.session === session else { return }
        // Refreshes overlap: the pump's and a command's can both be waiting
        // on the session, and the one that asked first can resume last. Its
        // world is older than the one already on screen, and publishing it
        // stepped every view back a tick. Dropped; its queued audio rides
        // the next refresh.
        if let current = snapshot, publishedSession == ObjectIdentifier(session),
           Self.isOlder(state, than: current) {
            return
        }
        if sessionCheckpoint == nil {
            sessionCheckpoint = SessionCheckpoint(state)
        }
        if state.clock.tickCount != snapshot?.clock.tickCount {
            snapshotReceivedAt = Date()
        }
        // Every mutation is a tick or an applied command (which emits an
        // event), so these two counters — plus the session's identity — say
        // in O(1) whether this publish carries a new world at all.
        let sessionID = ObjectIdentifier(session)
        let sameSession = publishedSession == sessionID
        let changed = snapshot == nil || !sameSession
            || state.clock.tickCount != snapshot?.clock.tickCount
            || state.eventLog.totalCount != snapshot?.eventLog.totalCount
        publishedSession = sessionID
        // This pair *is* the current game time, and `state.clock.now +
        // fraction` is continuous across a tick boundary precisely because the
        // fraction drops by a tick as the clock gains one. While paused
        // nothing moves, and re-stamping it four times a second only redrew
        // every view that reads the clock.
        if changed || sessionSpeed != .paused || fraction != publishedTickFraction {
            publishedAt = Date()
            publishedTickFraction = fraction
        }
        if changed {
            // The pump publishes four times a second at every speed, and
            // between ticks — for 3.75 s at a time at 1x, forever while
            // paused — it publishes the same world. Clearing every cache and
            // reassigning `snapshot` on each of those rebuilt the map, the
            // dashboard and the next move for a picture that had not changed.
            invalidateCaches()
            airportInvestmentRevision &+= 1
            passengerExperienceRevision &+= 1
            mapRevision &+= 1
            if sameSession, let previous = snapshot,
               previous.progression.counters.flightsCompleted == 0,
               state.progression.counters.flightsCompleted > 0 {
                celebrateFirstLanding(state)
            }
            snapshot = state
        }
        if speed != sessionSpeed { speed = sessionSpeed }
        if changed {
            // A collapsed airline is over: nothing may keep simulating (and
            // autosaving) behind the game-over screen.
            if state.progression.gameOver, sessionSpeed != .paused {
                setSpeed(.paused)
            }
            checkEraCeiling(state)
            checkSolvency(state)
            let fingerprint = GameCenterCatalog.fingerprint(of: state.progression)
            if fingerprint != progressionFingerprint { progressionFingerprint = fingerprint }
        }
        publishAudio(state)
    }

    /// The session whose state `snapshot` holds, so a new or imported game
    /// always publishes even if its counters happen to match the last one's.
    @ObservationIgnored private var publishedSession: ObjectIdentifier?

    /// Whether `state` comes from before `current` in the same session, by
    /// the counters that only ever grow: the tick, then — for commands
    /// applied while paused, which do not move the clock — the event count.
    nonisolated static func isOlder(_ state: GameState, than current: GameState) -> Bool {
        if state.clock.tickCount != current.clock.tickCount {
            return state.clock.tickCount < current.clock.tickCount
        }
        return state.eventLog.totalCount < current.eventLog.totalCount
    }

    /// Hands the batch to the director together with the state that produced
    /// it. Drained unconditionally — the director is asked on every refresh
    /// even with no events, because the once-per-campaign moments are read
    /// from the world rather than from the feed.
    private func publishAudio(_ state: GameState) {
        let batch = pendingAudioEvents
        pendingAudioEvents.removeAll(keepingCapacity: true)
        feedback.handle(events: batch, state: state, speed: speed)
        // The continuous layer is derived from the same instant as the
        // discrete one, so the bed and the cues can never describe different
        // moments (docs/AUDIO_ARCHITECTURE.md §6).
        feedback.updateSoundscape(state: state, speed: speed,
                                  stage: lastSolvencyStage)
    }

    /// Present an expansion offer without pausing the player's operations.
    ///
    /// The wall appears when the airline has *earned* the next era and its
    /// access stops it there — the moment the offer is both true and wanted —
    /// not when it merely enters the last free era. Properties are assigned
    /// only on change: this runs on every publish, and an `@Observable`
    /// assignment invalidates its readers even when the value is the same.
    private func checkEraCeiling(_ state: GameState) {
        var earned: Era?
        if eraCeiling < .empire, state.progression.era == eraCeiling,
           let next = EraGate.next(after: eraCeiling),
           let catalog, let player = state.playerAirline,
           EraGate.isPassed(next, player: player, state: state, catalog: catalog,
                            tuning: catalog.tuning.progression) {
            earned = next
        }
        let beyond = eraCeiling < .empire
            && (state.progression.era > eraCeiling || earned != nil)
        if earned != earnedLockedEra {
            if let earned, earnedLockedEra == nil, eraQualificationObserved {
                celebrationCounter += 1
                celebration = Celebration(
                    id: celebrationCounter,
                    title: "\(Vocab.era(earned)) era earned",
                    detail: "Your airline qualifies for the next chapter. Keep flying free, or open it with Pro.",
                    icon: "crown.fill")
            }
            earnedLockedEra = earned
        }
        if beyond != isBeyondEraCeiling { isBeyondEraCeiling = beyond }
        eraQualificationObserved = true
        if autoPauseReason == .eraCeiling { autoPauseReason = nil }
    }

    /// Money trouble, heard and acted on.
    ///
    /// Two separate consequences of one observation, deliberately not
    /// entangled: crossing a solvency threshold always *sounds*, and it pauses
    /// only if the player asked for that. Tying the warning to the auto-pause
    /// setting would have made a preference about fast-forward silently also
    /// a preference about being told the airline is failing.
    ///
    /// Fast-forward must never skip the one decision that ends the game
    /// (docs/CORE_LOOP.md §2), so crossing into the administration countdown
    /// pauses once, and says so.
    private func checkSolvency(_ state: GameState) {
        guard let catalog,
              let player = state.playerAirline?.id,
              let solvency = state.solvencyModel(for: player, catalog: catalog)
        else { return }
        let previous = lastSolvencyStage
        lastSolvencyStage = solvency.stage

        // Only a transition sounds. The stage is recomputed four times a
        // second and holding at `.danger` for a week must not be a week of
        // warnings (docs/AUDIO_ARCHITECTURE.md §4).
        if solvency.stage > previous {
            switch solvency.stage {
            case .watch: feedback.play(.solvencyWarning)
            case .danger: feedback.play(.solvencyDanger)
            case .healthy: break
            }
        }

        guard preferences.autoPauseOnDanger else { return }
        guard solvency.stage == .danger, previous != .danger else { return }
        guard speed != .paused else { return }
        setSpeed(.paused)
        autoPauseReason = .solvencyDanger
    }
}

/// Player settings, persisted in `UserDefaults`.
///
/// The app previously had none at all — not sound, not haptics, not
/// auto-pause, which `docs/CORE_LOOP.md` §2 specifies as settable. These are
/// deliberately few: each one is a real choice, and defaults are what a first
/// session should want.
///
/// Main-actor, like every reader it has: the views, the controller and the
/// audio facade. That is what lets a setting change call straight into
/// `Feedback` (`onAudioSettingsChanged`) without an actor hop.
@MainActor
@Observable
final class Preferences {
    private enum Key {
        static let autoPause = "ae.autoPauseOnDanger"
        static let confirmDestructive = "ae.confirmDestructive"
        static let catchUpWhileAway = "ae.catchUpWhileAway"
    }

    private let defaults: UserDefaults

    /// Audio settings, whose *rules* live in Core (`AudioSettings`) so that
    /// "which switch wins" and "does this survive a relaunch" are questions a
    /// Linux test can answer. This object only stores and forwards.
    private var audioSettings: AudioSettings

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.autoPause: true,
            Key.confirmDestructive: true,
            Key.catchUpWhileAway: true,
        ])
        storedAutoPause = defaults.bool(forKey: Key.autoPause)
        storedConfirmDestructive = defaults.bool(forKey: Key.confirmDestructive)
        storedCatchUpWhileAway = defaults.bool(forKey: Key.catchUpWhileAway)
        // No `register(defaults:)` for audio: `AudioSettings(store:)` already
        // treats a missing key as its own default, which is that rule said
        // once rather than in two places that can disagree.
        audioSettings = AudioSettings(store: DefaultsStore(defaults: defaults))
    }

    private var storedAutoPause: Bool
    private var storedConfirmDestructive: Bool
    private var storedCatchUpWhileAway: Bool

    /// Whether the world moves on a little while the app is closed (AE-050).
    /// On by default — it is how a cozy builder rewards coming back — and it
    /// can never hurt the airline, but it is the player's world to stop.
    var catchUpWhileAway: Bool {
        get { storedCatchUpWhileAway }
        set { storedCatchUpWhileAway = newValue; defaults.set(newValue, forKey: Key.catchUpWhileAway) }
    }

    var autoPauseOnDanger: Bool {
        get { storedAutoPause }
        set { storedAutoPause = newValue; defaults.set(newValue, forKey: Key.autoPause) }
    }

    /// Whether selling, returning and closing ask first. On by default:
    /// these are unrecoverable and expensive.
    var confirmDestructive: Bool {
        get { storedConfirmDestructive }
        set { storedConfirmDestructive = newValue; defaults.set(newValue, forKey: Key.confirmDestructive) }
    }

    // MARK: Audio

    /// The resolved settings, for anything that needs to ask about gain.
    var audio: AudioSettings { audioSettings }

    /// Told after every audio setting is written. `GameController` points
    /// it at `Feedback.settingsChanged`, so a toggle reaches the sound already
    /// playing however the setting was changed — not only while a particular
    /// Settings row happens to be on screen (MGMT-06).
    @ObservationIgnored var onAudioSettingsChanged: (() -> Void)?

    private func mutateAudio(_ change: (inout AudioSettings) -> Void) {
        var next = audioSettings
        change(&next)
        audioSettings = next
        next.write(to: DefaultsStore(defaults: defaults))
        onAudioSettingsChanged?()
    }

    var masterVolume: Double {
        get { audioSettings.masterVolume }
        set { mutateAudio { $0.masterVolume = newValue } }
    }

    var sound: Bool {
        get { audioSettings.sound }
        set { mutateAudio { $0.sound = newValue } }
    }

    var soundVolume: Double {
        get { audioSettings.soundVolume }
        set { mutateAudio { $0.soundVolume = newValue } }
    }

    var music: Bool {
        get { audioSettings.music }
        set { mutateAudio { $0.music = newValue } }
    }

    var musicVolume: Double {
        get { audioSettings.musicVolume }
        set { mutateAudio { $0.musicVolume = newValue } }
    }

    var ambience: Bool {
        get { audioSettings.ambience }
        set { mutateAudio { $0.ambience = newValue } }
    }

    var ambienceVolume: Double {
        get { audioSettings.ambienceVolume }
        set { mutateAudio { $0.ambienceVolume = newValue } }
    }

    var haptics: Bool {
        get { audioSettings.haptics }
        set { mutateAudio { $0.haptics = newValue } }
    }

    var muteAll: Bool {
        get { audioSettings.muteAll }
        set { mutateAudio { $0.muteAll = newValue } }
    }
}

/// `UserDefaults` as Core's storage protocol.
///
/// `object(forKey:)` rather than `bool(forKey:)` on purpose: the typed
/// accessors return `false` and `0` for a missing key, which is exactly how a
/// fresh install ends up silent. Core distinguishes absent from off, and this
/// is what lets it.
private final class DefaultsStore: AudioSettingsStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    func bool(forKey key: String) -> Bool? {
        defaults.object(forKey: key) as? Bool
    }

    func double(forKey key: String) -> Double? {
        defaults.object(forKey: key) as? Double
    }

    func set(_ value: Bool, forKey key: String) { defaults.set(value, forKey: key) }
    func set(_ value: Double, forKey key: String) { defaults.set(value, forKey: key) }
}

/// Everything one publish needs, read in a single hop onto the session's
/// actor. An extension here rather than a method in Core: it adds nothing to
/// the simulation, only groups three public reads so they cannot interleave
/// with a pump (`GameController.refresh`).
private extension GameSession {
    struct Publication: Sendable {
        let state: GameState
        let pendingGameMinutes: Double
        let speed: SimSpeed
    }

    func publication() -> Publication {
        Publication(state: snapshot, pendingGameMinutes: pendingGameMinutes, speed: speed)
    }
}
