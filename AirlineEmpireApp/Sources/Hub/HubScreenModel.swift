import SwiftUI
import Observation
import AirlineEmpireCore

/// The dashboard's floating panels: one open at a time.
enum HubPanel: Equatable {
    case insights, alerts, profile, hubs, layers, search, board
    /// The upgrade card for one facility site.
    case upgrade(HubFacilityKind)
}

/// A short confirmation that slides in under the top bar.
struct HubToast: Equatable, Identifiable {
    let id = UUID()
    let systemImage: String
    let title: String
    let detail: String
}

enum HubInsightsTab: String, CaseIterable, Identifiable {
    case overview = "Overview", routes = "Routes", slots = "Slots", airline = "Airline"
    var id: String { rawValue }
}

/// The inspector's pages, swiped through under the aircraft profile.
enum HubInspectorPage: Int, CaseIterable, Identifiable {
    case flight, aircraft, route, turnaround
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .flight: "Flight"
        case .aircraft: "Aircraft"
        case .route: "Route"
        case .turnaround: "Turnaround"
        }
    }
}

extension HubShot {
    init(_ shot: HubCameraShot) {
        switch shot {
        case .overview: self = .overview
        case .gate: self = .gate
        case .terminal: self = .terminal
        case .district: self = .district
        case .facility: self = .overview
        }
    }
}

/// Where the world-anchored labels sit on screen this frame. Kept apart from
/// `HubScreenModel` so a camera move redraws the labels and nothing else:
/// they are re-projected every frame, in step with the render, so they stay
/// pinned to their building instead of trailing behind it.
@MainActor
@Observable
@available(iOS 18.0, *)
final class HubAnchorStore {
    private(set) var items: [HubProjectedAnchor] = []

    /// `changed` is the scene saying the list differs from the last one
    /// (a pop-up on screen has risen since): the comparison, which would
    /// walk every label before reaching the pop-ups at the end, is skipped
    /// (HUB-12). Otherwise an unchanged list leaves the overlay alone.
    func set(_ value: [HubProjectedAnchor], changed: Bool = false) {
        guard changed || value != items else { return }
        items = value
    }
}

/// The Hub View's state: which airport, which shot, which stand is in focus,
/// and the latest read of the simulation. One per presentation.
@MainActor
@Observable
@available(iOS 18.0, *)
final class HubScreenModel {
    enum Lighting: String, CaseIterable {
        case auto, day, night
    }

    let airport: AirportCode
    let layout: HubLayout
    let scene: HubSceneController
    private(set) var snapshot: HubSnapshot?
    let anchors = HubAnchorStore()
    private(set) var shot: HubShot = .overview
    private(set) var focus: Int?
    private(set) var lighting: Lighting = .auto

    func select(_ shot: HubShot) {
        self.shot = shot
        scene.show(shot, focus: focus)
    }

    func setFocus(_ index: Int?) {
        guard index != focus else { return }
        focus = index
        if let snapshot { push(snapshot) }
        if shot == .gate { scene.show(.gate, focus: focus) }
    }

    func setLighting(_ value: Lighting) {
        lighting = value
        applyLighting()
    }
    var boardTab: BoardTab = .departures
    var showsInspector = true
    var panel: HubPanel? {
        didSet {
            // Leaving an upgrade card lets the overview's overlays back.
            if case .upgrade = oldValue, panel != oldValue { scene.leaveFacility() }
            // A drag that starts on a world label pans the camera, unless a
            // panel is open: then it may be the panel's.
            scene.labelsPassCameraGestures = panel == nil
            updateBlueprint()
        }
    }
    var insightsTab: HubInsightsTab = .overview
    var inspectorPage: HubInspectorPage = .flight
    var searchQuery = ""
    private(set) var overlays: Set<HubOverlay> = Set(HubOverlay.allCases)
    private(set) var highlightedRoute: RouteID?
    /// Another airport of the network, chosen in the hubs panel; the screen
    /// watches it (`onChange`) and swaps the airport. A request the screen
    /// observes rather than a closure it sets: a closure from the screen
    /// would capture the view, and with it the `@State` box that holds this
    /// model, so the model, its `ARView` and the whole scene would outlive
    /// every visit (HUB-01).
    private(set) var requestedHub: AirportCode?

    func requestHub(_ code: AirportCode) {
        guard code != airport else { return }
        requestedHub = code
    }
    /// Set by the screen: sends the facility change to the simulation (the
    /// same command the Airport Services screen sends); nil when accepted
    /// for now, or why it was refused. It must not capture the screen (see
    /// `requestedHub`).
    var requestUpgrade: ((HubFacilityKind, Int) -> CommandRejection?)?
    /// The facility whose next level has been ordered and not yet seen in a
    /// snapshot.
    private(set) var pendingUpgrade: HubFacilityKind?
    private(set) var upgradeError: String?
    private(set) var toast: HubToast?

    var upgradeOffers: [HubUpgradeOffer] { snapshot?.upgrades ?? [] }

    func offer(_ kind: HubFacilityKind) -> HubUpgradeOffer? {
        upgradeOffers.first { $0.kind == kind }
    }

    /// Opens a facility's upgrade card and flies the camera to its site.
    func openUpgrade(_ kind: HubFacilityKind) {
        upgradeError = nil
        panel = .upgrade(kind)
        shot = .overview
        scene.showFacility(kind)
    }

    /// Orders the next level of `kind`. The works start when the
    /// simulation has applied the order (`refresh`); the building opens
    /// after its build time.
    func build(_ kind: HubFacilityKind) {
        guard let offer = offer(kind), let next = offer.next, offer.canUpgrade, pendingUpgrade == nil else { return }
        upgradeError = nil
        if let rejection = requestUpgrade?(kind, next.level) {
            upgradeError = rejection.message
        } else {
            pendingUpgrade = kind
            scene.showBlueprint(nil)
            scene.showFacility(kind)
        }
    }

    /// The next level as a blueprint on the site while its card is open
    /// and it can be ordered.
    private func updateBlueprint() {
        guard case .upgrade(let kind) = panel, let offer = offer(kind), let next = offer.next,
              offer.construction == nil, pendingUpgrade != kind else {
            scene.showBlueprint(nil)
            return
        }
        scene.showBlueprint((kind: kind, level: next.level))
    }

    /// The simulation refused the pending order after accepting it for now.
    func upgradeRejected(_ message: String) {
        guard pendingUpgrade != nil else { return }
        pendingUpgrade = nil
        upgradeError = message
    }

    private func announce(_ offer: HubUpgradeOffer) {
        show(HubToast(systemImage: offer.kind.systemImage,
                      title: "\(offer.buildingName) open at \(airport.raw)",
                      detail: offer.effect))
    }

    /// Set by the screen: plays a hub cue (docs/HUB_PROGRESSION_PLAN.md §6,
    /// "Audio"). It must not capture the screen (see `requestedHub`).
    var onCue: ((AudioCue) -> Void)?

    /// The opening of a building: the camera flies to it if nothing else is
    /// open, the reveal plays, the toast says what it does. A replay brings
    /// its own chime; a live opening is already voiced by the game's audio
    /// director from the event, and must not chime twice.
    private func celebrate(_ offer: HubUpgradeOffer, replay: Bool) {
        if replay {
            scene.replayFacility(offer.kind)
            onCue?(.facilityOpened)
        }
        if panel == nil { openUpgrade(offer.kind) }
        withAnimation(HubMotion.panel) { announce(offer) }
    }

    private func show(_ toast: HubToast) {
        self.toast = toast
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if self?.toast?.id == toast.id {
                withAnimation(HubMotion.panel) { self?.toast = nil }
            }
        }
    }

    /// A panel down the right side (insights, an upgrade card) is open:
    /// the inspector steps aside for it.
    var sidePanelOpen: Bool {
        switch panel {
        case .insights, .upgrade: true
        default: false
        }
    }

    /// Opens `panel`, or closes it if it is already open.
    func toggle(_ panel: HubPanel) {
        self.panel = self.panel == panel ? nil : panel
    }

    func setOverlay(_ overlay: HubOverlay, _ on: Bool) {
        if on { overlays.insert(overlay) } else { overlays.remove(overlay) }
        scene.setOverlays(overlays)
    }

    /// Lights one route of the fan (nil for none) and swings the camera
    /// back to the overview, where the fan is drawn.
    func highlight(_ route: RouteID?) {
        highlightedRoute = highlightedRoute == route ? nil : route
        scene.highlightRoute(highlightedRoute)
        if highlightedRoute != nil {
            if !overlays.contains(.routes) { setOverlay(.routes, true) }
            if shot != .overview { select(.overview) }
        }
    }

    var searchResults: [HubSearchResult] {
        snapshot?.search(searchQuery, layout: layout) ?? []
    }

    /// Takes the camera to a search result.
    func choose(_ result: HubSearchResult) {
        switch result.target {
        case .stand(let index):
            setFocus(index)
            select(.gate)
            showsInspector = true
        case .route(let id):
            if highlightedRoute != id { highlight(id) }
        case .shot(let shot):
            select(HubShot(shot))
        }
        searchQuery = ""
        panel = nil
    }

    /// An alert about a stand focuses it; anything else opens the
    /// insights it comes from.
    func open(_ alert: HubAlert) {
        if let stand = alert.standIndex {
            setFocus(stand)
            select(.gate)
            showsInspector = true
            panel = nil
        } else {
            insightsTab = alert.kind == .lowLoad ? .routes : alert.kind == .slots ? .slots : .overview
            panel = .insights
        }
    }

    /// The board row's stand, when the flight is at one.
    func open(_ row: HubBoardRow) {
        if let stand = snapshot?.occupants.first(where: { $0.flight?.code == row.code })?.standIndex {
            setFocus(stand)
            select(.gate)
            showsInspector = true
            panel = nil
        } else if let link = snapshot?.insights.routes.first(where: { $0.other == row.airport }) {
            highlight(link.routeID)
            panel = nil
        }
    }

    var focusedRoute: HubRouteLink? {
        guard let id = focusedOccupant?.routeID else { return nil }
        return snapshot?.insights.routes.first { $0.routeID == id }
    }

    enum BoardTab: String, CaseIterable {
        case departures = "Departures", arrivals = "Arrivals", delays = "Delays"
    }

    private var groundServices = 0

    /// Builds the scene in one go (the tests).
    convenience init(airport: AirportCode, spec: AirportSpec, facilities: AirportFacilities, uiTest: Bool) {
        let layout = HubLayout.make(airport: spec, facilities: facilities)
        self.init(airport: airport, layout: layout, scene: HubSceneController(layout: layout, idleDrift: !uiTest),
                  groundServices: facilities.groundServices)
    }

    /// Builds the scene in stages that let a tap through between them
    /// (`HubSceneController.build`, HUB-05). Nil if the task is cancelled
    /// first: the hub closed, or switched airport, while it was built.
    static func build(airport: AirportCode, spec: AirportSpec, facilities: AirportFacilities,
                      uiTest: Bool) async -> HubScreenModel? {
        let layout = HubLayout.make(airport: spec, facilities: facilities)
        guard let scene = await HubSceneController.build(layout: layout, idleDrift: !uiTest) else { return nil }
        return HubScreenModel(airport: airport, layout: layout, scene: scene,
                              groundServices: facilities.groundServices)
    }

    private init(airport: AirportCode, layout: HubLayout, scene: HubSceneController, groundServices: Int) {
        self.airport = airport
        self.layout = layout
        self.scene = scene
        self.groundServices = groundServices
        scene.onProjected = { [weak self] anchors, changed in
            self?.anchors.set(anchors, changed: changed)
        }
        scene.onTapAircraft = { [weak self] index in
            self?.setFocus(index)
            self?.showsInspector = true
        }
        scene.onTapFacility = { [weak self] kind in
            withAnimation(HubMotion.panel) { self?.openUpgrade(kind) }
        }
    }

    /// `-AEUITestHubCeremony hangar` plays a building's opening on arrival,
    /// for the captures.
    private static let forcedCeremony: HubFacilityKind? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-AEUITestHubCeremony"), i + 1 < args.count else { return nil }
        return HubFacilityKind(rawValue: args[i + 1])
    }()

    /// `-AEUITestHubStage boarding` holds the focused turnaround at one
    /// stage, so the captures show the reference's boarding moment.
    private static let heldStage: HubTurnaroundStage? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-AEUITestHubStage"), i + 1 < args.count else { return nil }
        return HubTurnaroundStage.allCases.first { $0.title.lowercased() == args[i + 1].lowercased() }
    }()

    func refresh(state: GameState, catalog: ContentCatalog) {
        guard var next = state.hubSnapshot(airport: airport, catalog: catalog, layout: layout) else { return }
        if let held = Self.heldStage, let stand = focus ?? next.focusStand {
            next = next.holding(held, progress: 0.45, atStand: stand)
        }
        let first = snapshot == nil
        let previousLevels = snapshot?.upgrades.map(\.level)
        groundServices = state.playerAirline?.facilities(at: airport).groundServices ?? groundServices
        var opened: [HubUpgradeOffer] = []
        if let previous = snapshot {
            for offer in next.upgrades {
                guard let before = previous.upgrades.first(where: { $0.kind == offer.kind }) else { continue }
                if offer.level > before.level {
                    // Opened since the last read: the reveal plays as the
                    // yard sees the new level.
                    if pendingUpgrade == offer.kind { pendingUpgrade = nil }
                    opened.append(offer)
                } else if let build = offer.construction, before.construction == nil {
                    // Ordered: the works are on the site from today.
                    if pendingUpgrade == offer.kind { pendingUpgrade = nil }
                    withAnimation(HubMotion.panel) {
                        show(HubToast(systemImage: "hammer.fill",
                                      title: "\(build.buildingName) under construction",
                                      detail: "Opens in \(build.daysLeft) days, around \(Format.shortDate(build.opensOn))."))
                    }
                }
            }
        }
        if first {
            focus = next.focusStand
        }
        // A status earned while the hub is open: the banners unveil as the
        // world shows it (before the push, so they roll down rather than
        // appear), the camera pulls back to see it, the toast names it.
        var raised: HubStatus?
        if let previous = snapshot, next.status.status > previous.status.status {
            raised = next.status.status
            scene.unveilHubStatus(next.status.status, livery: next.livery)
        }
        snapshot = next
        push(next)
        applyLighting()
        if first { scene.show(shot, focus: focus, animated: false) }
        for offer in opened { celebrate(offer, replay: false) }
        if let raised {
            // The building that earned it (the transfer centre) opens the
            // same morning: its ceremony first, the status after it.
            let city = next.city
            if opened.isEmpty {
                celebrate(raised, city: city)
            } else {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(5.5))
                    self?.celebrate(raised, city: city)
                }
            }
        }
        // Buildings that opened while the player was elsewhere get their
        // ceremony once, the next time this hub is opened.
        let missed = HubSeenBuildings.missed(at: airport, offers: next.upgrades, first: first)
        // Written when a level moves, not on every tick's refresh.
        if first || previousLevels != next.upgrades.map(\.level) {
            HubSeenBuildings.remember(next.upgrades, at: airport)
        }
        let missedStatus = HubSeenBuildings.missedStatus(at: airport, status: next.status.status, first: first)
        HubSeenBuildings.remember(next.status.status, at: airport)
        if first {
            let forced = Self.forcedCeremony.flatMap { kind in next.upgrades.first { $0.kind == kind } }
            if let offer = forced ?? missed.first {
                // Once the scene has settled; the captures wait for it.
                let delay = forced == nil ? 1.2 : 8
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(delay))
                    self?.celebrate(offer, replay: true)
                }
            }
            // A status earned while away gets its moment after the building's.
            if let status = missedStatus {
                let livery = next.livery, city = next.city
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(forced == nil && missed.isEmpty ? 1.2 : 6.5))
                    self?.scene.unveilHubStatus(status, livery: livery)
                    self?.celebrate(status, city: city)
                }
            }
        }
        updateBlueprint()
    }

    /// A station's new status: back to the overview if nothing else is open,
    /// so the banners show, and a toast with what it means.
    private func celebrate(_ status: HubStatus, city: String) {
        if panel == nil && shot != .overview { select(.overview) }
        withAnimation(HubMotion.panel) {
            show(HubToast(systemImage: "flag.fill", title: "\(city) is now a \(status.title)",
                          detail: Vocab.hubStatusDetail(status)))
        }
    }

    private func push(_ snapshot: HubSnapshot) {
        scene.apply(snapshot, focus: focus, groundServices: groundServices,
                    terminalLoad: snapshot.kpis.terminalLoad)
    }

    private func applyLighting() {
        switch lighting {
        case .auto: scene.setNight(snapshot?.nightFactor ?? 0)
        case .day: scene.setNight(0)
        case .night: scene.setNight(1)
        }
    }

    var isNight: Bool {
        switch lighting {
        case .auto: (snapshot?.nightFactor ?? 0) > 0.5
        case .day: false
        case .night: true
        }
    }

    var focusedOccupant: HubStandOccupant? {
        focus.flatMap { snapshot?.occupant(atStand: $0) }
    }

    var boardRows: [HubBoardRow] {
        guard let snapshot else { return [] }
        switch boardTab {
        case .departures: return snapshot.departures
        case .arrivals: return snapshot.arrivals
        case .delays: return snapshot.delays
        }
    }

    func count(_ tab: BoardTab) -> Int {
        guard let snapshot else { return 0 }
        switch tab {
        case .departures: return snapshot.departures.count
        case .arrivals: return snapshot.arrivals.count
        case .delays: return snapshot.delays.count
        }
    }

    /// Steps forward through the player's aircraft at the hub.
    func focusNext() {
        guard let snapshot else { return }
        let mine = snapshot.occupants.filter { $0.operatorKind == .player }.map(\.standIndex)
        let pool = mine.isEmpty ? snapshot.occupants.map(\.standIndex) : mine
        guard !pool.isEmpty else { return }
        if let focus, let i = pool.firstIndex(of: focus) {
            setFocus(pool[(i + 1) % pool.count])
        } else {
            setFocus(pool.first)
        }
    }
}

/// The building levels the player last saw at each hub, so an opening that
/// happened while they were elsewhere still gets its moment
/// (docs/HUB_PROGRESSION_PLAN.md §6.5). A convenience, not game state: lost
/// with the app's preferences, it only skips a replay.
enum HubSeenBuildings {
    private static func key(_ airport: AirportCode) -> String { "ae.hub.seenBuildings.\(airport.raw)" }

    /// Buildings standing higher than when this hub was last open. Nothing
    /// on a first visit, when there is no memory to compare with.
    static func missed(at airport: AirportCode, offers: [HubUpgradeOffer], first: Bool) -> [HubUpgradeOffer] {
        guard first, let seen = UserDefaults.standard.dictionary(forKey: key(airport)) as? [String: Int] else { return [] }
        return offers.filter { offer in seen[offer.kind.rawValue].map { offer.level > $0 } ?? false }
    }

    static func remember(_ offers: [HubUpgradeOffer], at airport: AirportCode) {
        guard !offers.isEmpty else { return }
        let levels = Dictionary(offers.map { ($0.kind.rawValue, $0.level) }, uniquingKeysWith: { a, _ in a })
        if UserDefaults.standard.dictionary(forKey: key(airport)) as? [String: Int] != levels {
            UserDefaults.standard.set(levels, forKey: key(airport))
        }
    }

    private static func statusKey(_ airport: AirportCode) -> String { "ae.hub.seenStatus.\(airport.raw)" }

    /// The status, when it stands higher than when this hub was last open.
    /// Nothing on a first visit with no memory, as for the buildings.
    static func missedStatus(at airport: AirportCode, status: HubStatus, first: Bool) -> HubStatus? {
        guard first, let seen = UserDefaults.standard.object(forKey: statusKey(airport)) as? Int,
              status.rawValue > seen else { return nil }
        return status
    }

    static func remember(_ status: HubStatus, at airport: AirportCode) {
        if UserDefaults.standard.object(forKey: statusKey(airport)) as? Int != status.rawValue {
            UserDefaults.standard.set(status.rawValue, forKey: statusKey(airport))
        }
    }
}
