import SwiftUI
import AirlineEmpireCore

/// One frame of the map (docs/MAP_ARCHITECTURE.md §5).
///
/// A struct rather than a pile of closures inside `Canvas`, because the draw
/// has ten ordered layers and a hit-test that has to agree with them. It is
/// built, drawn, and thrown away every frame; the only thing that outlives it
/// is `geometry`, which the view keeps so a tap resolves against what was
/// actually on screen.
struct MapFrame {
    let model: MapModel
    let snapshot: GameState
    let projector: MapProjector
    let policy: MapDetailPolicy
    let overlay: MapOverlay
    let selection: MapHit?
    let speed: SimSpeed
    /// Real seconds on a clock that only the map's own idle animations read —
    /// the selection breath, an airport's movement ripple. Zero when the
    /// world is paused or Reduce Motion is on, so a still map is still.
    ///
    /// Measured from when the screen appeared, **not** from the snapshot.
    /// From the snapshot it reset on every tick — every 3.75 real seconds at
    /// 1× — so anything periodic reading it jumped back to phase zero four
    /// times a minute, mid-fade. A breath that stutters on the simulation's
    /// cadence is a breath that tells the player about the tick rate.
    let elapsed: TimeInterval
    /// Game minutes since the snapshot's clock, for flight interpolation —
    /// `GameController.predictedGameMinutes`. Not derived from `elapsed`:
    /// real seconds are the wrong unit for a world that runs on a fractional
    /// tick accumulator, and deriving it here is what let the two drift apart
    /// (tasks/BUGS.md BUG-058).
    let gameMinutes: Double
    /// `GameController.mapRevision` — the caches' key for "the world
    /// changed". Not the tick's arrival time: that moved only when time ran,
    /// so a route opened, assigned or closed while paused never appeared.
    let revision: UInt64
    /// The camera's settle generation — the label memory's re-decide signal.
    let settle: Int
    /// Height of chrome covering the canvas's bottom (the floating tab bar):
    /// the canvas bleeds under it by design, but a label placed there is
    /// unreadable by construction — run 84's dark map photographed one under
    /// the bar (EXP-03). Placement subtracts it; geometry does not.
    let bottomOcclusion: CGFloat
    /// The cached geometry this frame replays instead of rebuilding
    /// (docs/MAP_RUNTIME_BASELINE.md §2 is the bill it retires).
    let cache: MapRenderCache
    /// How much larger than standard the labels are drawn, for the player's
    /// text size (`MapLabelLayout.scale(for:)`).
    let labelScale: CGFloat

    /// What the frame drew, in screen space.
    struct Geometry {
        var airports: [(MapModel.MapAirport, CGPoint)] = []
        var flights: [(InterpolatedFlight, CGPoint)] = []
        /// Route polylines in the route cache's own screen space, with the
        /// transform they are currently displayed under. The tap is
        /// inverse-transformed instead of five thousand waypoints being
        /// re-projected per frame; the honesty guarantee — hit what was
        /// drawn — is unchanged.
        var routes: [MapRenderCache.CachedRouteHit] = []
        var routeTransform: CGAffineTransform = .identity
        /// The selected route is drawn per frame (halo underneath), so its
        /// hit polyline is in *current* screen space, separately.
        var selectedRoute: (MapModel.MapRoute, [CGPoint])?
        /// The boxes the airport labels were drawn in, so tapping a name
        /// selects its airport rather than whatever lies under the text.
        var labels: [(AirportCode, CGRect)] = []
    }

    private(set) var geometry = Geometry()

    /// The labels this frame placed, kept so the draw-stats probe can measure
    /// churn between consecutive frames (MapDrawStats). Assigned in `draw`;
    /// costs one array copy of at most ~30 elements.
    private(set) var placedLabels: [MapLabel] = []

    /// Interpolating fifty flights was doing a linear scan of eighty airports
    /// twice each, thirty times a second; then the index itself was rebuilt
    /// every frame. It is the cache's now, rebuilt when the world changes.
    private let airportsByCode: [AirportCode: MapModel.MapAirport]

    /// The world copies on screen (`MapProjector.visibleWorldOffsets`),
    /// derived once per frame for every layer that draws per copy.
    private let worldOffsets: [Double]

    init(model: MapModel, snapshot: GameState, projector: MapProjector,
         policy: MapDetailPolicy, overlay: MapOverlay, selection: MapHit?,
         speed: SimSpeed, elapsed: TimeInterval, gameMinutes: Double,
         revision: UInt64, settle: Int,
         bottomOcclusion: CGFloat = 0,
         cache: MapRenderCache,
         labelScale: CGFloat = 1) {
        self.model = model
        self.snapshot = snapshot
        self.projector = projector
        self.policy = policy
        self.overlay = overlay
        self.selection = selection
        self.speed = speed
        self.elapsed = elapsed
        self.gameMinutes = gameMinutes
        self.revision = revision
        self.settle = settle
        self.bottomOcclusion = bottomOcclusion
        self.cache = cache
        self.labelScale = labelScale
        self.airportsByCode = cache.airportIndex(for: model, revision: revision)
        self.worldOffsets = projector.visibleWorldOffsets
    }

    /// Where a label is allowed to live: the canvas minus the strip the tab
    /// bar covers. One rect, derived once, shared by both label passes.
    private var labelBounds: CGRect {
        CGRect(x: 0, y: 0, width: projector.size.width,
               height: max(0, projector.size.height - bottomOcclusion))
    }

    private var playerLivery: Livery {
        snapshot.playerAirline?.livery ?? .default
    }

    private var playerColor: Color { Vocab.liveryColor(playerLivery) }

    // MARK: - Draw

    mutating func draw(into context: inout GraphicsContext, size: CGSize) {
        drawOcean(&context, size: size)
        // Graticule, land, lakes, borders and the terminator replay from the
        // cache — a pan is a translation, not a 29,000-point rebuild
        // (docs/MAP_RUNTIME_BASELINE.md §2, MapRenderCache).
        cache.drawGeography(into: &context, projector: projector,
                            policy: policy, date: snapshot.currentDate)
        // On the geography, under everything the airline draws: the world's
        // cities, lit on the night side (AE-047).
        drawCityLights(&context)
        // Airports are projected first, chosen second, drawn last.
        //
        // Three separate steps because they answer to three different needs,
        // and collapsing any two breaks something. The projection has to come
        // first because the label placer reads it — folding it into
        // `drawAirports` (where it used to live) meant the placer ran against
        // an empty list and **every airport label silently disappeared from
        // the map**, which a screenshot caught and nothing else could have.
        // Choosing before the country names is what lets them yield. Drawing
        // last is what keeps the codes on top of everything.
        projectAirports()
        let airportLabels = placeAirportLabels(measuringIn: context)
        placedLabels = airportLabels
        geometry.labels = airportLabels.compactMap { label -> (AirportCode, CGRect)? in
            guard let code = label.code else { return nil }
            return (code, label.box)
        }
        drawCountryLabels(&context, avoiding: airportLabels)
        drawEventRegions(&context)
        drawOpportunities(&context)
        drawRoutes(&context)
        drawFlightTrails(&context)
        drawAirports(&context)
        drawFlights(&context)
        draw(airportLabels, into: &context)
    }

    // MARK: - Geography

    /// Deep water with a little atmosphere in it. A flat fill is what made the
    /// old map read as a background rather than a place.
    private func drawOcean(_ context: inout GraphicsContext, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        context.fill(Path(rect), with: .color(AETheme.mapBackground))
        // A very soft vertical lift, brighter around the equator, so the plane
        // has depth without anything on it being harder to read.
        context.fill(Path(rect), with: .linearGradient(
            Gradient(colors: [AETheme.mapDeep, AETheme.mapBackground,
                              AETheme.mapDeep]),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
    }

    // MARK: - Events

    /// Events get geography: a soft field over the airports they reach, so
    /// "a storm over Southeast Asia" is a place rather than a sentence.
    private func drawEventRegions(_ context: inout GraphicsContext) {
        guard overlay == .disruption || overlay == .network else { return }
        for event in model.events where !event.isGlobal {
            guard event.affectedAirports.contains(where: { airportsByCode[$0] != nil })
            else { continue }
            let tint = eventTint(event)
            // Severity is a real number in 0…1 within a kind, and the field
            // was ignoring it: a mild storm and a severe one drew the same
            // circle. Size and strength both carry it now, and the word is
            // still on the card — colour and area are never the only signal
            // (DESIGN_SYSTEM §9a).
            let severity = CGFloat(max(0.2, min(1, event.severity)))
            let base: CGFloat = event.hasStarted ? 24 : 16
            let radius = base * (0.75 + severity * 0.55)
            // A weather system that is perfectly still reads as a stain on
            // the glass. This is a slow wander — a few points over several
            // seconds, seeded by the event's own id so two storms never drift
            // in step — not a simulation of anything: the *place* is Core's,
            // and only the last few points of it are the renderer's.
            let seed = Double(event.id % 17) * 0.37
            let drift = CGSize(
                width: CGFloat(sin(elapsed * 0.22 + seed)) * 5 * severity,
                height: CGFloat(cos(elapsed * 0.17 + seed * 1.7)) * 3.5 * severity)
            // On every copy of the world the airports themselves draw on —
            // projected in the loop rather than gathered into an array per
            // event per frame first.
            for offset in worldOffsets {
                for code in event.affectedAirports {
                    guard let position = airportsByCode[code]?.position else { continue }
                    let point = projector.project(position, offset: offset)
                    guard projector.isVisible(point, margin: 60) else { continue }
                    drawEventField(&context, event: event, at: point, tint: tint,
                                   severity: severity, radius: radius, drift: drift)
                }
            }
        }
    }

    /// One event's field and ring at one projected airport.
    private func drawEventField(_ context: inout GraphicsContext,
                                event: MapModel.MapEvent, at point: CGPoint,
                                tint: Color, severity: CGFloat, radius: CGFloat,
                                drift: CGSize) {
        let centre = CGPoint(x: point.x + drift.width,
                             y: point.y + drift.height)
        let rect = CGRect(x: centre.x - radius, y: centre.y - radius,
                          width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: rect), with: .radialGradient(
            Gradient(colors: [
                tint.opacity(Double(severity)
                             * (event.hasStarted ? 0.34 : 0.18)),
                tint.opacity(0)]),
            center: centre, startRadius: 0, endRadius: radius))
        // A ring on the airport itself once it is actually happening.
        // The field says "weather here"; this says "this airport is
        // in it" — which is the airport whose flights the tracker
        // will now name a storm over (AE-046).
        if event.hasStarted {
            strokeCircle(&context, at: point, radius: 7 + severity * 3,
                         color: tint.opacity(0.5), width: 1)
        }
    }

    private func eventTint(_ event: MapModel.MapEvent) -> Color {
        switch event.kind {
        case .storm: AETheme.negative
        case .airportClosure: AETheme.negative
        case .strike: AETheme.caution
        case .tourismBoom: AETheme.positive
        case .fuelShock: AETheme.caution
        }
    }

    // MARK: - Opportunities

    /// Where the player could go. This is what fills an early-game map, and
    /// it is also the demand overlay — the same ranking, drawn.
    private func drawOpportunities(_ context: inout GraphicsContext) {
        // `contains`, not `filter(…).isEmpty`: this runs every frame, and the
        // answer is known at the first player route.
        guard overlay == .opportunity || !model.routes.contains(where: \.isPlayer)
        else { return }
        for opportunity in model.opportunities {
            let unwrapped = MapGeodesy.unwrap([opportunity.from, opportunity.to])
            guard let a = unwrapped.first, let b = unwrapped.last else { continue }
            // Every world copy on screen, as routes and airports draw. Only
            // copy 0 used to carry the arcs, so zoomed out — or parked on the
            // dateline — the second coastline had its airports and none of a
            // first-session player's proposals.
            for offset in MapGeodesy.copies(of: unwrapped, visible: worldOffsets) {
                let from = projector.project(a, offset: offset)
                let to = projector.project(b, offset: offset)
                guard projector.isVisible(from, margin: 120)
                        || projector.isVisible(to, margin: 120) else { continue }
                var path = Path()
                path.move(to: from)
                path.addLine(to: to)
                // Dashed and dim: a proposal, never mistaken for a route that
                // exists.
                context.stroke(path,
                               with: .color(AETheme.positive.opacity(
                                opportunity.servableNow ? 0.42 : 0.18)),
                               style: StrokeStyle(lineWidth: 1.1, dash: [4, 5]))
                let radius: CGFloat = 5
                context.stroke(
                    Path(ellipseIn: CGRect(x: to.x - radius, y: to.y - radius,
                                           width: radius * 2, height: radius * 2)),
                    with: .color(AETheme.positive.opacity(0.55)), lineWidth: 1)
            }
        }
    }

    // MARK: - Routes

    private mutating func drawRoutes(_ context: inout GraphicsContext) {
        var selectedRoute: RouteID?
        if case .route(let id) = selection { selectedRoute = id }
        // Everything unselected replays from the cache (rivals under players,
        // z-order preserved at build). The hit polylines come back in the
        // cache's own space with the transform they are shown under.
        let replay = cache.drawRoutes(
            into: &context, model: model, projector: projector,
            policy: policy, overlay: overlay, revision: revision,
            selectedRoute: selectedRoute, playerColor: playerColor,
            style: { self.routeStyle($0, isPlayer: $1, isSelected: false) },
            shows: { self.showsRoute($0) })
        // Stored as the cache's own array — no per-frame copy into tuples;
        // the tap converts, at tap rate (`MapHitGeometry.hit`).
        geometry.routes = replay.hits
        geometry.routeTransform = replay.transform
        // The selected route alone is drawn per frame — its halo has to sit
        // under its own stroke, and one route is a per-frame cost nothing
        // notices. Selection changes re-key the cache (a tap-rate event).
        if let selectedRoute,
           let route = model.routes.first(where: { $0.id == selectedRoute }) {
            drawRoute(route, into: &context, isPlayer: route.isPlayer)
        }
    }

    private mutating func drawRoute(_ route: MapModel.MapRoute,
                                    into context: inout GraphicsContext,
                                    isPlayer: Bool) {
        let isSelected = selection == .route(route.id)
        // The selection always draws. A rival route selected on the Rivals
        // layer vanished the moment the player zoomed out to the world or
        // switched layer, leaving its card describing a line not on the map.
        guard isSelected || showsRoute(route) else { return }
        // Unwrapped so a Pacific crossing does not draw a line back across the
        // whole map (BUG-012), and drawn in each world copy it reaches into.
        let unwrapped = MapGeodesy.unwrap(route.arc)
        guard !unwrapped.isEmpty else { return }

        let style = routeStyle(route, isPlayer: isPlayer, isSelected: isSelected)
        var drawnForHitTest: [CGPoint]?

        for offset in MapGeodesy.copies(of: unwrapped, visible: worldOffsets) {
            let points = unwrapped.map {
                projector.project(MapPoint(x: $0.x + offset, y: $0.y))
            }
            guard points.contains(where: { projector.isVisible($0, margin: 120) })
            else { continue }

            var path = Path()
            for (index, point) in points.enumerated() {
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            // A selected route gets a halo underneath rather than a colour
            // change, so it reads as *chosen* without losing what its colour
            // was saying.
            if isSelected {
                context.stroke(path, with: .color(.white.opacity(0.55)),
                               style: StrokeStyle(lineWidth: style.width + 4,
                                                  lineCap: .round, lineJoin: .round))
            }
            // The player's operating network carries a soft glow under the
            // line — an airline's routes should read as the live wiring of
            // the map, not pen strokes on it. Only routes that are actually
            // flying: a grounded route earning a glow would be the map
            // flattering the player.
            if isPlayer, route.health != .grounded, !isSelected {
                context.stroke(path, with: .color(style.color.opacity(0.16)),
                               style: StrokeStyle(lineWidth: style.width + 5,
                                                  lineCap: .round, lineJoin: .round))
            }
            context.stroke(path, with: .color(style.color.opacity(style.opacity)),
                           style: StrokeStyle(lineWidth: style.width, lineCap: .round,
                                              lineJoin: .round, dash: style.dash))
            if drawnForHitTest == nil { drawnForHitTest = points }
        }

        // Every drawn route is selectable, rivals included. This per-frame
        // path now only ever draws the selected route; its polyline is in
        // current screen space, so it lives in the dedicated slot rather
        // than among the cache-space entries.
        if let drawnForHitTest { geometry.selectedRoute = (route, drawnForHitTest) }
    }

    private func showsRoute(_ route: MapModel.MapRoute) -> Bool {
        if route.isPlayer { return true }
        switch overlay {
        case .competition: return true
        case .network, .disruption: return policy.level >= .regional
        case .opportunity, .profitability: return false
        }
    }

    struct RouteStyle {
        let color: Color
        let width: CGFloat
        let opacity: Double
        let dash: [CGFloat]
    }

    /// Health drives weight, opacity and dash as well as colour, so the map
    /// is readable without relying on hue — and so a grounded route looks
    /// *stopped* rather than merely differently coloured.
    private func routeStyle(_ route: MapModel.MapRoute, isPlayer: Bool,
                            isSelected: Bool) -> RouteStyle {
        guard isPlayer else {
            return RouteStyle(color: Vocab.liveryColor(route.livery),
                              width: policy.level >= .regional ? 1.0 : 0.7,
                              opacity: policy.rivalRouteOpacity, dash: [])
        }
        // Frequency reads as weight: a trunk route should look like one.
        let weight = min(3.4, 1.3 + CGFloat(route.dailyRoundTrips) * 0.24)
        switch overlay {
        case .profitability:
            return RouteStyle(color: profitColor(route.health),
                              width: weight, opacity: 0.95, dash: [])
        default:
            break
        }
        switch route.health {
        case .grounded:
            return RouteStyle(color: AETheme.mutedText, width: 1.4,
                              opacity: 0.7, dash: [3, 4])
        case .disrupted:
            return RouteStyle(color: AETheme.negative, width: weight,
                              opacity: 0.9, dash: [7, 3])
        case .weak:
            return RouteStyle(color: AETheme.caution, width: weight,
                              opacity: 0.85, dash: [])
        case .healthy:
            return RouteStyle(color: playerColor, width: weight,
                              opacity: 0.9, dash: [])
        case .strong:
            return RouteStyle(color: playerColor, width: weight + 0.8,
                              opacity: 1.0, dash: [])
        }
    }

    private func profitColor(_ health: MapModel.RouteHealth) -> Color {
        switch health {
        case .strong: AETheme.positive
        case .healthy: AETheme.positive.opacity(0.7)
        case .weak: AETheme.caution
        case .disrupted, .grounded: AETheme.negative
        }
    }

    // MARK: - Airports

    /// Which airports are on screen, and where. Separate from drawing them
    /// because the label placer needs the answer before anything is drawn.
    ///
    /// Every world copy on screen, as the geography has: zoomed out past one
    /// world, or parked on the dateline, the second copy of the coastline
    /// used to carry no airports at all. The same airport can therefore
    /// appear twice here — both copies draw and both answer a tap — and
    /// `labelAnchors` names it once.
    private mutating func projectAirports() {
        for offset in worldOffsets {
            for airport in model.airports {
                guard policy.shows(airport) else { continue }
                let point = projector.project(airport.position, offset: offset)
                guard projector.isVisible(point) else { continue }
                geometry.airports.append((airport, point))
            }
        }
    }

    /// One copy of each airport for the label placer: the one nearest the
    /// middle of the canvas, chosen by the rule the label memory's replay
    /// uses (`MapProjector.projectNearestCopy`), so the two always agree on
    /// which copy a name belongs to.
    ///
    /// Only a placement reads it — a replay frame re-projects the label
    /// memory instead — so `placeAirportLabels` hands it over as a closure
    /// and the dictionary and array below are built on the rare frame that
    /// places, not on all thirty a second (MAP-17).
    private var labelAnchors: [(MapModel.MapAirport, CGPoint)] {
        guard worldOffsets.count > 1 else { return geometry.airports }
        let middle = projector.size.width / 2
        var nearest: [AirportCode: Int] = [:]
        for (index, entry) in geometry.airports.enumerated() {
            if let current = nearest[entry.0.code],
               abs(geometry.airports[current].1.x - middle)
                <= abs(entry.1.x - middle) { continue }
            nearest[entry.0.code] = index
        }
        var anchors: [(MapModel.MapAirport, CGPoint)] = []
        for (index, entry) in geometry.airports.enumerated()
        where nearest[entry.0.code] == index {
            anchors.append(entry)
        }
        return anchors
    }

    /// Per airport, how many player routes touch it and how many of those
    /// are weak — the profit layer's reading. One pass over the routes for
    /// the whole frame; it used to filter every route once per airport.
    private func playerRouteHealth() -> [AirportCode: (total: Int, weak: Int)] {
        var result: [AirportCode: (total: Int, weak: Int)] = [:]
        for route in model.routes where route.isPlayer {
            let weak = route.health <= .weak ? 1 : 0
            for code in [route.origin, route.destination] {
                let current = result[code] ?? (total: 0, weak: 0)
                result[code] = (total: current.total + 1,
                                weak: current.weak + weak)
            }
        }
        return result
    }

    private func drawAirports(_ context: inout GraphicsContext) {
        // One pass over the flights, shared by every marker below.
        let movements = airportMovements()
        let routeHealth: [AirportCode: (total: Int, weak: Int)] =
            overlay == .profitability ? playerRouteHealth() : [:]
        for (airport, point) in geometry.airports {
            let radius = policy.radius(airport)
            let isSelected = selection == .airport(airport.code)

            // How busy this place is, always: the fraction of its daily
            // movements already claimed, which Core computes and no layer has
            // ever drawn. Only under the network overlay — the others put
            // their own heat here, and two fields on one marker is a colour
            // nobody can read.
            if overlay == .network, airport.slotPressure > 0.12 {
                let r = radius * 4.5
                let strength = min(0.22, airport.slotPressure * 0.24)
                context.fill(
                    Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r,
                                           width: r * 2, height: r * 2)),
                    with: .radialGradient(
                        cache.heatGradient(trafficTint(airport), strength: strength),
                        center: point, startRadius: 0, endRadius: r))
            }

            // And what is happening *now*: a ring for a movement in progress,
            // expanding and fading on the real clock so it reads as a pulse
            // rather than as a slowly growing circle. `elapsed` freezes with
            // the pause button and is zero under Reduce Motion, so a still
            // map is a still map — the same rule the selection breath obeys.
            // The buffer holds raw sums; a busy hub reads as fully busy.
            let movement = min(1, movements[airport.code] ?? 0)
            if movement > 0.02, elapsed > 0 {
                let phase = (elapsed / 1.6).truncatingRemainder(dividingBy: 1)
                let ring = radius + 3 + CGFloat(phase) * 11
                strokeCircle(&context, at: point, radius: ring,
                             color: trafficTint(airport)
                                 .opacity((1 - phase) * 0.55 * movement),
                             width: 1.2)
            }

            // Overlay-specific field behind the marker, so a heat reading and
            // the airport itself never fight for the same pixels.
            if let field = overlayField(airport, routeHealth: routeHealth) {
                let r = radius * 5
                context.fill(
                    Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r,
                                           width: r * 2, height: r * 2)),
                    with: .radialGradient(
                        cache.heatGradient(field, strength: 0.36),
                        center: point, startRadius: 0, endRadius: r))
            }

            // Home carries a ring; a hub a softer one. "Where am I" should
            // never be a question on this screen.
            if airport.isPlayerHome {
                strokeCircle(&context, at: point, radius: radius + 5,
                             color: AETheme.ember.opacity(0.85), width: 1.6)
                strokeCircle(&context, at: point, radius: radius + 9,
                             color: AETheme.ember.opacity(0.28), width: 1)
            } else if airport.isPlayerHub {
                strokeCircle(&context, at: point, radius: radius + 4,
                             color: playerColor.opacity(0.55), width: 1.2)
            }
            if isSelected {
                // A breathing pulse rather than a static ring: selection is
                // the one moment the map should visibly answer the finger.
                // `elapsed` freezes with the pause button, so a paused game
                // holds a steady ring — motion always means time is moving.
                let breath = (sin(elapsed * 2.4) + 1) / 2
                strokeCircle(&context, at: point,
                             radius: radius + 6 + breath * 3,
                             color: .white.opacity(0.85 - breath * 0.45),
                             width: 1.6)
                strokeCircle(&context, at: point, radius: radius + 4,
                             color: .white.opacity(0.9), width: 1.2)
            }

            let fill: Color = airport.closed ? AETheme.negative
                : airport.isPlayerHome ? AETheme.ember
                : airport.servedByPlayer ? playerColor
                : airport.competitorHubCount > 0 ? AETheme.rivalRoute.opacity(0.9)
                : .white.opacity(0.62)
            fillCircle(&context, at: point, radius: radius, color: fill)

            // A global hub reads as ◎ — ring around dot — so the world's
            // anchors are recognisable before any label appears. Skipped
            // where a stronger identity (home, hub, selection) already owns
            // the rings around this marker.
            if airport.tier == .global, !airport.isPlayerHome,
               !airport.isPlayerHub, !isSelected {
                strokeCircle(&context, at: point, radius: radius + 2.6,
                             color: fill.opacity(0.55), width: 1.0)
            }

            // The status the player has earned here, as pips on a small tab
            // beside the marker (docs/HUB_PROGRESSION_PLAN.md §3: "the map
            // gets a status badge on the airport"). Only the player's own
            // hubs carry one — a handful of fills a frame, nothing cached or
            // rebuilt (docs/MAP_PERFORMANCE_TARGETS.md).
            if let status = airport.playerHubStatus {
                drawHubBadge(&context, status: status, at: point, radius: radius)
            }

            // A closed airport gets a cross, because a red dot among coloured
            // dots is not a signal anybody can rely on.
            if airport.closed {
                var cross = Path()
                let arm = radius + 3
                cross.move(to: CGPoint(x: point.x - arm, y: point.y - arm))
                cross.addLine(to: CGPoint(x: point.x + arm, y: point.y + arm))
                cross.move(to: CGPoint(x: point.x + arm, y: point.y - arm))
                cross.addLine(to: CGPoint(x: point.x - arm, y: point.y + arm))
                context.stroke(cross, with: .color(AETheme.negative), lineWidth: 1.4)
            }
        }
    }

    /// The colour a place's traffic reads in: the airline's own where it
    /// flies, a rival's where they are based, and the map's neutral white
    /// where the traffic is nobody the player knows.
    private func trafficTint(_ airport: MapModel.MapAirport) -> Color {
        if airport.servedByPlayer || airport.isPlayerHome { return playerColor }
        if airport.competitorHubCount > 0 { return AETheme.rivalRoute }
        return .white
    }

    /// The world's cities, lit on the dark side.
    ///
    /// Airports rather than a city dataset: the content pack already carries
    /// ninety-odd of them with a catchment size, they are where the game's
    /// cities *are*, and a second dataset would be 500 KB to say the same
    /// thing slightly differently. Prominence sets the size,
    /// `SolarGeometry` decides how lit it is, and the whole layer is invisible at noon —
    /// which is the honest behaviour and also the cheap one.
    ///
    /// Drawn per frame rather than cached with the geography (they move
    /// with the camera like any marker), but *which* cities are lit, and how
    /// much, is the cache's: it changes once per tick, on the same clock the
    /// night polygon steps on (`MapRenderCache.cityLights`).
    private func drawCityLights(_ context: inout GraphicsContext) {
        // Below regional zoom a light is smaller than a pixel of meaning;
        // above it they are what makes the night side read as inhabited.
        let scale: CGFloat = policy.level == .world ? 0.75
            : policy.level == .regional ? 1.0 : 1.35
        let lit = cache.cityLights(for: model, revision: revision,
                                   date: snapshot.currentDate)
        for (airport, darkness) in lit {
            // A quiet town and a capital are not the same light.
            let radius = (1.4 + CGFloat(airport.prominence) * 5.2) * scale
            let strength = darkness * (0.28 + airport.prominence * 0.5)
            // Lit on every copy of the world the night side covers.
            for offset in worldOffsets {
                let point = projector.project(airport.position, offset: offset)
                guard projector.isVisible(point, margin: 20) else { continue }
                context.fill(
                    Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                           width: radius * 2, height: radius * 2)),
                    with: .radialGradient(
                        Gradient(colors: [AETheme.cityLight.opacity(strength),
                                          AETheme.cityLight.opacity(0)]),
                        center: point, startRadius: 0, endRadius: radius))
            }
        }
    }

    /// How much is happening at each airport right now, 0…1 per code.
    ///
    /// Derived from the flights the frame is already about to draw: a flight
    /// in the first moments of its leg is a departure at its origin, one in
    /// the last is an arrival at its destination. No new state, no events to
    /// subscribe to, and nothing remembered between frames — the map says
    /// "something is moving here" exactly while something is.
    ///
    /// The windows are fractions of a leg rather than minutes so that a
    /// forty-minute hop and a transatlantic both read as busy for a
    /// comparable slice of themselves.
    ///
    /// The values are raw sums; the reader clamps to 1. It moves with
    /// `gameMinutes`, so it cannot be cached per tick, but the dictionary is
    /// the cache's buffer, emptied and refilled in place rather than
    /// allocated (with a clamped copy on top) every frame (MAP-17).
    private func airportMovements() -> [AirportCode: Double] {
        let window = 0.07
        return cache.refillMovementBuffer { result in
            for flight in model.flights where flight.airborne {
                guard flight.flightMinutes > 0 else { continue }
                let progress = min(1, flight.progress
                                   + gameMinutes / Double(flight.flightMinutes))
                if progress < window {
                    let weight = 1 - progress / window
                    result[flight.origin, default: 0] += weight
                } else if progress > 1 - window {
                    let weight = (progress - (1 - window)) / window
                    result[flight.destination, default: 0] += weight
                }
            }
        }
    }

    /// The heat behind an airport for the current overlay, or nil when this
    /// overlay has nothing to say about airports. `routeHealth` is
    /// `playerRouteHealth()`, computed once per frame by the caller.
    private func overlayField(_ airport: MapModel.MapAirport,
                              routeHealth: [AirportCode: (total: Int, weak: Int)])
        -> Color? {
        switch overlay {
        case .network:
            return nil
        case .opportunity:
            // Only markets the player could actually open glow.
            let relevant = model.opportunities.contains {
                $0.destination == airport.code || $0.origin == airport.code
            }
            return relevant ? AETheme.positive : nil
        case .profitability:
            guard airport.servedByPlayer,
                  let routes = routeHealth[airport.code], routes.total > 0
            else { return nil }
            return routes.weak > routes.total / 2 ? AETheme.caution : AETheme.positive
        case .competition:
            guard airport.competitorCount > 0 else { return nil }
            return airport.competitorHubCount > 0
                ? AETheme.negative : AETheme.rivalRoute
        case .disruption:
            if airport.closed { return AETheme.negative }
            if airport.slotPressure > 0.85 { return AETheme.caution }
            return airport.weatherRisk == .severe || airport.weatherRisk == .high
                ? AETheme.caution.opacity(0.6) : nil
        }
    }

    // MARK: - Flights

    /// The part of each flight already flown, drawn over its route.
    ///
    /// The aircraft themselves have moved along their great circles since this
    /// map was built, and a player watching one cross the Atlantic could see
    /// *where* it was but not *how far along* — the route beneath it is one
    /// uniform line from end to end, so a flight an hour out and a flight an
    /// hour from landing look identical until you tap one. Every flight
    /// tracker made in the last decade answers this the same way, and it is
    /// the right answer: brighten the arc behind the aircraft.
    ///
    /// Player flights only. A rival trail would be the map's single most
    /// numerous element and would say nothing a player can act on; rivals
    /// keep their faint silhouettes.
    private func drawFlightTrails(_ context: inout GraphicsContext) {
        guard overlay != .opportunity else { return }
        let width: CGFloat = policy.level == .world ? 1.6 : 2.2

        for flight in model.flights where flight.isPlayer && flight.airborne {
            guard let (origin, destination) = catalogAirports(flight) else { continue }
            // The aircraft's own cull, before the interpolation it saves: a
            // trail lies on its flight's great circle, so a flight that cannot
            // be on screen has no trail on screen either. Trails used to skip
            // it and pay the slerps for every player flight in the world.
            guard worldOffsets.contains(where: {
                mayBeVisible(from: origin, to: destination, offset: $0)
            }) else { continue }
            let progress = interpolate(flight).progress
            guard progress > 0.01 else { continue }

            // Sampled rather than clipped from the route's own arc: the route
            // polyline is shared by every flight on it, and slicing it at a
            // per-flight fraction would land between vertices. The full-arc
            // samples are cached per (flight, revision) — they only change
            // when the flight does — so the per-frame cost is the moving tip's
            // single slerp rather than twenty-one (baseline §4).
            let steps = 20
            let full = cache.trailArc(for: flight.id, revision: revision) {
                (0...steps).map { step -> MapPoint in
                    MapPoint(coordinate: MapMath.greatCirclePoint(
                        from: origin, to: destination,
                        fraction: Double(step) / Double(steps)))
                }
            }
            let flownSteps = min(steps, Int(progress * Double(steps)))
            var flown = Array(full.prefix(flownSteps + 1))
            flown.append(MapPoint(coordinate: MapMath.greatCirclePoint(
                from: origin, to: destination, fraction: progress)))
            let unwrapped = MapGeodesy.unwrap(flown)
            guard unwrapped.count > 1 else { continue }

            let color = Vocab.liveryColor(flight.livery)
            for offset in MapGeodesy.copies(of: unwrapped, visible: worldOffsets) {
                let points = unwrapped.map {
                    projector.project(MapPoint(x: $0.x + offset, y: $0.y))
                }
                guard points.contains(where: { projector.isVisible($0, margin: 120) })
                else { continue }

                var path = Path()
                for (index, point) in points.enumerated() {
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(color.opacity(0.5)),
                               style: StrokeStyle(lineWidth: width, lineCap: .round,
                                                  lineJoin: .round))

                // The last fifth again, brighter. A single flat trail says
                // "this much is done"; a trail that intensifies toward the
                // aircraft also says which way it is going, which is the
                // difference between a progress bar and a moving thing.
                let tailStart = max(0, points.count - 1 - steps / 5)
                var tail = Path()
                for (index, point) in points[tailStart...].enumerated() {
                    if index == 0 { tail.move(to: point) } else { tail.addLine(to: point) }
                }
                context.stroke(tail, with: .color(color.opacity(0.95)),
                               style: StrokeStyle(lineWidth: width + 0.6,
                                                  lineCap: .round, lineJoin: .round))
            }
        }
    }

    /// Whether a flight between these endpoints can be on screen in world
    /// copy `offset` — the cull that runs before interpolating, because the
    /// slerp is the cost (450 flights at late-game scale —
    /// docs/MAP_RUNTIME_BASELINE.md §4). A flight lies on the great circle
    /// between its endpoints, whose deviation from the chord is bounded, so a
    /// bounding box over both projected endpoints padded by 20% of the world
    /// width safely contains it. At world zoom this culls nothing (all of it
    /// is visible), which is also correct.
    private func mayBeVisible(from origin: Coordinate, to destination: Coordinate,
                              offset: Double) -> Bool {
        let a = projector.project(MapPoint(coordinate: origin), offset: offset)
        let b = projector.project(MapPoint(coordinate: destination), offset: offset)
        let pad = projector.worldWidth * 0.2 + 60
        let box = CGRect(x: min(a.x, b.x) - pad, y: min(a.y, b.y) - pad,
                         width: abs(a.x - b.x) + pad * 2,
                         height: abs(a.y - b.y) + pad * 2)
        let viewport = CGRect(origin: .zero, size: projector.size)
            .insetBy(dx: -40, dy: -40)
        return box.intersects(viewport)
    }

    private mutating func drawFlights(_ context: inout GraphicsContext) {
        for flight in model.flights {
            // The selection always draws. A rival aircraft picked out of the
            // sky vanished when the clock went to 16× at world zoom, or the
            // Demand layer opened — its card still open, describing nothing
            // on the map.
            let isSelected = selection == .aircraft(flight.id)
            guard isSelected || flight.isPlayer
                    || policy.showsRivalAircraft(speed: speed) else { continue }
            guard isSelected || flight.isPlayer || overlay != .opportunity
            else { continue }

            let endpoints = catalogAirports(flight)
            // Interpolated once, lazily — only if some copy survives the cull.
            var interpolated: InterpolatedFlight?
            // Every world copy on screen, as the airports have.
            for offset in worldOffsets {
                if let (origin, destination) = endpoints,
                   !mayBeVisible(from: origin, to: destination, offset: offset) {
                    continue
                }
                let state = interpolated ?? interpolate(flight)
                interpolated = state
                let point = projector.project(state.position, offset: offset)
                guard projector.isVisible(point) else { continue }
                // Airborne only. A parked aircraft draws a 2pt dot *at its
                // airport's own position*, and a hit target there made its
                // airport permanently untappable, starting with the home base,
                // which almost always has one (tasks/BUGS.md BUG-020). Parked
                // aircraft are reachable through the airport card, which is
                // the better route to them anyway.
                if flight.airborne { geometry.flights.append((state, point)) }
                drawAircraft(flight, heading: state.heading, at: point,
                             isSelected: isSelected, into: &context)
            }
        }
    }

    private func drawAircraft(_ flight: MapModel.MapFlight, heading: Double,
                              at point: CGPoint, isSelected: Bool,
                              into context: inout GraphicsContext) {
        let size = policy.aircraftSize(isPlayer: flight.isPlayer)
        let color = flight.isPlayer
            ? Vocab.liveryColor(flight.livery)
            : Vocab.liveryColor(flight.livery).opacity(0.5)

        if isSelected {
            strokeCircle(&context, at: point, radius: size * 0.9,
                         color: .white, width: 1.4)
        }

        // Parked aircraft sit as a small dot at their stand rather than a
        // silhouette on the ground, which reads as flying.
        guard flight.airborne else {
            fillCircle(&context, at: point, radius: 2, color: color.opacity(0.8))
            return
        }

        let path = AircraftSilhouette.placed(
            flight.category, at: point, heading: heading,
            size: size, simplified: policy.simplifiedAircraft)
        // A dark outline keeps a light livery readable over land.
        context.stroke(path, with: .color(AETheme.mapBackground.opacity(0.85)),
                       lineWidth: 1.6)
        context.fill(path, with: .color(color))

        // A late flight carries a warning dot; the map should show trouble
        // where trouble is, not only in the feed.
        if flight.isPlayer, flight.delayMinutes > 20 {
            fillCircle(&context, at: CGPoint(x: point.x + size * 0.5,
                                             y: point.y - size * 0.5),
                       radius: 2.2, color: AETheme.caution)
        }
    }

    private func interpolate(_ flight: MapModel.MapFlight) -> InterpolatedFlight {
        guard let catalog = catalogAirports(flight) else {
            return InterpolatedFlight(flight: flight, position: flight.position,
                                      heading: flight.heading,
                                      progress: flight.progress)
        }
        return InterpolatedFlight.advance(flight, byGameMinutes: gameMinutes,
                                          origin: catalog.0, destination: catalog.1)
    }

    /// Endpoint coordinates for interpolation, from the model's own airports
    /// so the renderer never reaches into the content catalog.
    private func catalogAirports(_ flight: MapModel.MapFlight)
        -> (Coordinate, Coordinate)? {
        guard let from = airportsByCode[flight.origin],
              let to = airportsByCode[flight.destination] else { return nil }
        return (from.position.coordinate, to.position.coordinate)
    }

    // MARK: - Labels

    /// Which country names fit, and where.
    ///
    /// Deliberately subordinate: smaller than an airport code, dimmer than
    /// one, and yielding to every airport label and every airport marker. A
    /// player reads this map for airports and routes; the country name is
    /// there to answer "where am I", once, and then get out of the way.
    private func drawCountryLabels(_ context: inout GraphicsContext,
                                   avoiding airportLabels: [MapLabel]) {
        // What a country name must stay clear of: each airport label's box
        // grown by a few points, so the two never butt together into one
        // line of text, and each marker disc — a name used to run straight
        // through an airport's dot, because only the labels were blocked.
        // Built only when placement actually runs; a replayed frame keeps
        // the last decision and never reads it.
        var blocked: [CGRect] = []
        if labelsPlacedThisFrame {
            blocked.reserveCapacity(airportLabels.count + geometry.airports.count)
            for label in airportLabels {
                blocked.append(label.box.insetBy(dx: -4, dy: -3))
            }
            for (airport, point) in geometry.airports {
                let r = policy.radius(airport) + 3
                blocked.append(CGRect(x: point.x - r, y: point.y - r,
                                      width: r * 2, height: r * 2))
            }
        }
        // Decided with the airports, frozen with them between placements
        // (MapRenderCache.countryLabels).
        let metrics = cache.textMetrics
        let measuring = context
        let scale = labelScale
        let labels = cache.countryLabels(
            projector: projector, policy: policy, blocked: blocked,
            placedNow: labelsPlacedThisFrame, labelBounds: labelBounds,
            textWidth: { metrics.countryTextWidth($0, scale: scale, in: measuring) },
            scale: scale)
        for label in labels {
            // Uppercase and letterspaced, which is how an atlas says "this is
            // a region, not a place". It matters more now that airports carry
            // city names: two labels in the same case at the same weight read
            // as the same kind of thing, and a player scanning for Stockholm
            // should never stop on Sweden. The capitals are already in the
            // text (`CountryLabel.caption`), made once rather than per frame.
            context.draw(
                Text(label.text)
                    .font(.system(size: (policy.level == .local ? 10 : 9) * labelScale,
                                  weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(AETheme.mapCountryLabel),
                at: label.point)
        }
    }

    /// Whether the last label pass re-decided placement (true) or replayed
    /// the memory (false) — the country pass follows the same choice.
    private var labelsPlacedThisFrame = false

    /// - Parameter context: the frame's context, used only to measure text
    ///   (`MapTextMetrics`) — each string once, then from the cache.
    private mutating func placeAirportLabels(measuringIn context: GraphicsContext)
        -> [MapLabel] {
        // A statement rather than an `if case` expression: pattern-matching
        // conditions in expression position are the kind of thing that either
        // compiles or teaches you something, and this file has no business
        // finding out.
        var selectedCode: AirportCode?
        if case .airport(let code) = selection { selectedCode = code }
        let metrics = cache.textMetrics
        let scale = labelScale
        let result = cache.airportLabels(
            airports: { labelAnchors }, byCode: airportsByCode,
            projector: projector, policy: policy, selected: selectedCode,
            revision: revision, settle: settle,
            limit: policy.level == .world ? 10 : 32,
            labelBounds: labelBounds,
            markerRadius: { policy.radius($0) },
            textWidth: { metrics.airportTextWidth($0, scale: scale, in: context) },
            scale: scale)
        labelsPlacedThisFrame = result.placedNow
        return result.labels
    }

    private func draw(_ labels: [MapLabel], into context: inout GraphicsContext) {
        for label in labels {
            let color: Color = label.emphasis ? AETheme.ember
                : label.isPlayer ? playerColor.opacity(0.95)
                : .white.opacity(0.72)
            // Laid out once and drawn twice. Two `Text` draws — shadow, then
            // colour — laid the same string out twice per label per frame.
            // The text carries no colour of its own, so `shading` fills it.
            var text = context.resolve(
                Text(label.text)
                    .font(.system(size: (label.emphasis ? 11 : 10) * labelScale,
                                  weight: label.isPlayer ? .semibold : .medium)))

            // A hairline of the ocean colour underneath, offset a point.
            //
            // Cheap insurance that became necessary when these became city
            // names: "ARN" is three characters over one patch of ground, and
            // "Stockholm" is nine that can cross a coastline, a border and a
            // route on its way across. A shadow rather than a plate, because a
            // filled background behind every label is what makes a map look
            // like a diagram.
            text.shading = .color(AETheme.mapDeep.opacity(0.9))
            context.draw(text, at: CGPoint(x: label.point.x + 0.7,
                                           y: label.point.y + 0.7))
            text.shading = .color(color)
            context.draw(text, at: label.point)
        }
    }

    // MARK: - Primitives

    /// One pip per status past a station — a base shows one, a main base two —
    /// so the badge grows with the hub without the map learning each status's
    /// name. Up and to the right of the marker, clear of the rings around it.
    private func drawHubBadge(_ context: inout GraphicsContext, status: HubStatus,
                              at point: CGPoint, radius: CGFloat) {
        let steps = max(1, status.rawValue)
        let pip: CGFloat = 2.4
        let gap: CGFloat = 1.6
        let inset: CGFloat = 2
        let tab = CGRect(x: point.x + radius + 2, y: point.y - radius - pip * 2 - inset * 2,
                         width: CGFloat(steps) * pip * 2 + CGFloat(steps - 1) * gap + inset * 2,
                         height: pip * 2 + inset * 2)
        context.fill(Path(roundedRect: tab, cornerRadius: tab.height / 2),
                     with: .color(.black.opacity(0.55)))
        for step in 0..<steps {
            let centre = CGPoint(x: tab.minX + inset + pip + CGFloat(step) * (pip * 2 + gap),
                                 y: tab.midY)
            fillCircle(&context, at: centre, radius: pip, color: playerColor)
        }
    }

    private func fillCircle(_ context: inout GraphicsContext, at point: CGPoint,
                            radius: CGFloat, color: Color) {
        context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                            width: radius * 2, height: radius * 2)),
                     with: .color(color))
    }

    private func strokeCircle(_ context: inout GraphicsContext, at point: CGPoint,
                              radius: CGFloat, color: Color, width: CGFloat) {
        context.stroke(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                              width: radius * 2, height: radius * 2)),
                       with: .color(color), lineWidth: width)
    }
}

extension MapPoint {
    /// Back to latitude/longitude, for the interpolator.
    var coordinate: Coordinate {
        Coordinate(latitude: 90 - y * 180, longitude: x * 360 - 180)
    }
}
