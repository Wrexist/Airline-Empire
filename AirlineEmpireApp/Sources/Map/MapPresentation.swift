import SwiftUI
import AirlineEmpireCore

/// Everything the map decides that is *not* a game rule
/// (docs/MAP_ARCHITECTURE.md §4): where a point lands on screen, what is worth
/// drawing at this zoom, which labels fit, what the finger hit, and where an
/// aircraft is between two simulation ticks.
///
/// It lives outside the view so it can be reasoned about — and, where it is
/// pure geometry, exercised — rather than being buried in a `Canvas` closure.
/// It reads `MapModel` and never `GameState`: the renderer's whole world is
/// the read model Core hands it.

// MARK: - Projection

/// Normalised map space → screen points.
///
/// Equirectangular, aspect 2:1, fitted to width. `zoom` is how many viewport
/// widths the whole world spans; `center` is the normalised point held at the
/// middle of the viewport.
struct MapProjector {
    let zoom: CGFloat
    let center: CGPoint
    let size: CGSize

    var worldWidth: CGFloat { size.width * zoom }
    var worldHeight: CGFloat { worldWidth / 2 }

    func project(_ point: MapPoint) -> CGPoint {
        CGPoint(x: (CGFloat(point.x) - center.x) * worldWidth + size.width / 2,
                y: (CGFloat(point.y) - center.y) * worldHeight + size.height / 2)
    }

    /// Screen point back to normalised map space — needed to zoom about the
    /// pinch anchor rather than about the centre, which is the difference
    /// between a map that follows your fingers and one that fights them.
    func unproject(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - size.width / 2) / worldWidth + center.x,
                y: (point.y - size.height / 2) / worldHeight + center.y)
    }

    /// `point` in world copy `offset`: the same place, `offset` worlds east.
    func project(_ point: MapPoint, offset: Double) -> CGPoint {
        project(MapPoint(x: point.x + offset, y: point.y))
    }

    /// The copy of `point` nearest the middle of the canvas, among the world
    /// copies in `offsets`. An airport's label is placed on, and rides with,
    /// this copy: zoomed out far enough to show the world twice, every copy
    /// of an airport draws, and exactly one of them is named.
    ///
    /// Offsets are tried in order and only a strictly nearer copy replaces
    /// the best so far — the same rule `MapFrame` uses to pick the copy it
    /// hands the placer, so the placement and its replay agree on a tie.
    func projectNearestCopy(_ point: MapPoint, among offsets: [Double]) -> CGPoint {
        var best: CGPoint?
        var bestDistance = CGFloat.infinity
        for offset in offsets {
            let candidate = project(point, offset: offset)
            let distance = abs(candidate.x - size.width / 2)
            if distance < bestDistance {
                best = candidate
                bestDistance = distance
            }
        }
        return best ?? project(point)
    }

    /// The world copies the viewport actually shows, as x offsets in map
    /// space.
    ///
    /// The camera's x wraps round the dateline (`MapCamera.clamp`), so the
    /// viewport routinely extends past the single [0, 1] world — at low zoom,
    /// and whenever the centre sits near the seam. Routes have always
    /// drawn one copy per offset; the geography did not, which left a Pacific
    /// route stroked across bare ocean with no coastline or grid beneath it.
    /// Bounded on both sides, because an extreme zoom-out must not ask for
    /// hundreds of copies of the coastline.
    var visibleWorldOffsets: [Double] {
        let left = unproject(CGPoint(x: 0, y: 0)).x
        let right = unproject(CGPoint(x: size.width, y: 0)).x
        guard left.isFinite, right.isFinite, right >= left else { return [0] }
        let first = max(Int(left.rounded(.down)), -2)
        let last = min(Int(right.rounded(.down)), 2)
        guard last >= first else { return [0] }
        return (first...last).map(Double.init)
    }

    /// Whether a projected point is worth drawing, with a margin so a marker
    /// straddling the edge is not clipped mid-symbol.
    func isVisible(_ point: CGPoint, margin: CGFloat = 40) -> Bool {
        point.x > -margin && point.x < size.width + margin
            && point.y > -margin && point.y < size.height + margin
    }
}

// MARK: - Zoom

/// What the map is being used for at this magnification
/// (docs/MAP_ARCHITECTURE.md §7). Information density follows this, not raw
/// scale — zooming in should reveal *different* things, not merely bigger
/// ones.
enum MapZoomLevel: Int, Comparable {
    /// The whole network as a shape. Major airports, player routes, events.
    case world = 0
    /// A continent. Regional airports appear, rival routes gain weight.
    case regional
    /// A market. Every airport, labels, richer aircraft.
    case local

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    init(zoom: CGFloat) {
        switch zoom {
        case ..<2.6: self = .world
        case 2.6..<6.0: self = .regional
        default: self = .local
        }
    }
}

// MARK: - Interpolated flight

/// A flight's position for *this frame*.
///
/// `MapModel` gives a flight's progress at the tick it was built. The
/// simulation runs in whole 15-minute ticks, so at 1× a flight's own truth
/// moves once every 3.75 real seconds and would visibly hop between them.
///
/// So the renderer advances a *copy* of the fraction by the game minutes that
/// have passed since the snapshot, and re-syncs as each one arrives. Standard
/// client-side prediction: the simulation is never asked, never told, and
/// never affected.
///
/// The one rule that makes it look like flight rather than like a bug is that
/// the base and the prediction must measure the same clock. They did not
/// (BUG-058): the prediction ran on real time while `flight.progress` stepped
/// in whole ticks, and the gap between them — Core's fractional tick
/// accumulator — is not constant, so every tick that landed pulled the
/// aircraft *backwards* by however much the fraction had grown — at 16×,
/// where a single 250 ms pump carries more than a whole tick, up to a
/// quarter-hour of flying undone in one frame. So the caller passes game
/// minutes measured from `clock.now + pendingGameMinutes` — a clock that
/// only moves forwards — and
/// this interpolates, rather than predicts, between two consistent numbers.
struct InterpolatedFlight {
    let flight: MapModel.MapFlight
    let position: MapPoint
    let heading: Double
    let progress: Double

    static func advance(_ flight: MapModel.MapFlight,
                        byGameMinutes gameMinutes: Double,
                        origin: Coordinate,
                        destination: Coordinate) -> InterpolatedFlight {
        guard flight.airborne, flight.flightMinutes > 0 else {
            return InterpolatedFlight(flight: flight, position: flight.position,
                                      heading: flight.heading,
                                      progress: flight.progress)
        }
        // Never run past arrival: the simulation decides when a flight lands,
        // and a marker that reaches the airport early would be lying.
        //
        // Computed even with no minutes to add (a paused or Reduce Motion
        // frame): the heading below is the *drawn* one, and returning Core's
        // true course on those frames would turn the aircraft by up to 20°
        // whenever the clock stopped.
        let advanced = min(1, max(0, flight.progress
                                  + max(0, gameMinutes) / Double(flight.flightMinutes)))
        let position = MapMath.greatCirclePoint(from: origin, to: destination,
                                                fraction: advanced)
        let here = MapPoint(coordinate: position)
        // The direction the route is drawn in on screen, not the true course
        // (MapMath.drawnHeading): on an equirectangular map those differ by
        // 15–20° on the North Atlantic, and a silhouette turned by the course
        // visibly cut across its own line.
        //
        // Measured over the leg just flown once the fraction is clamped at
        // arrival. "A little ahead" of 1 is 1 again, and a heading between
        // two identical points has no direction — it came back as 0°, so
        // every arriving aircraft snapped to face north (or south) for its
        // last frames. Core's `drawnHeading(alongRouteFrom:)` has the same
        // rule; it is inlined here so the tip is not slerped twice per frame.
        let heading: Double
        if advanced >= 1 {
            let behind = MapMath.greatCirclePoint(from: origin, to: destination,
                                                  fraction: max(0, advanced - 0.02))
            heading = MapMath.drawnHeading(from: MapPoint(coordinate: behind), to: here)
        } else {
            let ahead = MapMath.greatCirclePoint(from: origin, to: destination,
                                                 fraction: min(1, advanced + 0.02))
            heading = MapMath.drawnHeading(from: here, to: MapPoint(coordinate: ahead))
        }
        return InterpolatedFlight(
            flight: flight, position: here,
            heading: heading,
            progress: advanced)
    }
}

// MARK: - Following a flight

/// Where a followed flight is *right now*, in map space.
///
/// The camera has to be built around this point, and the camera is built
/// before the frame exists — so this resolves the same interpolation
/// `MapFrame` will draw with, one flight's worth, ahead of it. One flight per
/// frame against ~90 airports is a rounding error next to the draw it
/// precedes; the alternative is handing the whole model to the camera, which
/// would make a camera that knows about airlines.
enum MapFollow {
    static func point(flight followed: FlightID, model: MapModel,
                      gameMinutes: Double) -> CGPoint? {
        guard let flight = model.flights.first(where: { $0.id == followed })
        else { return nil }
        guard flight.airborne,
              let from = model.airports.first(where: { $0.code == flight.origin }),
              let to = model.airports.first(where: { $0.code == flight.destination })
        else {
            // Parked: the aircraft is at an airport, and the map's own
            // position for it is already that airport.
            return CGPoint(x: CGFloat(flight.position.x),
                           y: CGFloat(flight.position.y))
        }
        let interpolated = InterpolatedFlight.advance(
            flight, byGameMinutes: gameMinutes,
            origin: from.position.coordinate,
            destination: to.position.coordinate)
        return CGPoint(x: CGFloat(interpolated.position.x),
                       y: CGFloat(interpolated.position.y))
    }
}

/// The last place a followed flight was drawn.
///
/// Deliberately *not* `@Observable`, for `MapHitGeometry`'s reason: it is
/// written from inside the draw and read when a gesture or an arrival ends
/// the follow. It is what stops the camera teleporting when the flight it was
/// following lands and leaves the world — the aircraft is gone, but where it
/// was is still the right place for the camera to be.
final class MapFollowMemory {
    private(set) var lastPoint: CGPoint?

    func store(_ point: CGPoint?) {
        if let point { lastPoint = point }
    }

    func clear() { lastPoint = nil }
}

// MARK: - The antimeridian

/// Antimeridian handling lives in `MapMath` (Core), because it is geometry
/// rather than drawing and because Core is where it can be tested. These
/// forward, so the renderer reads in screen-space terms.
enum MapGeodesy {
    /// Stays in `MapPoint` rather than converting to `CGPoint`: an unwrapped
    /// arc is still normalised map space — it just may run past 0…1 — and
    /// moving it into screen-space types early only invites mixing `CGFloat`
    /// with the `Double` offsets it has to be added to.
    static func unwrap(_ points: [MapPoint]) -> [MapPoint] {
        MapMath.unwrap(points)
    }

    static func worldOffsets(for points: [MapPoint]) -> [Double] {
        MapMath.worldOffsets(for: points)
    }

    /// Every world copy an unwrapped line should be drawn in: each copy the
    /// viewport shows (`MapProjector.visibleWorldOffsets`), shifted again by
    /// the seam copies the line itself runs into. With one world on screen
    /// this is exactly `worldOffsets(for:)`. Zoomed out far enough to see the
    /// world twice, or parked on the dateline, it is what keeps a route on
    /// every copy of the coastline the geography already draws — the network
    /// used to exist on one copy only, beside bare land on the others.
    ///
    /// The rule itself is `MapMath.copies(of:visible:)`, in Core so it is
    /// tested there.
    static func copies(of points: [MapPoint], visible: [Double]) -> [Double] {
        MapMath.copies(of: points, visible: visible)
    }
}

// MARK: - Opening a route

/// A route the player is about to open, identified so it can drive a sheet.
///
/// `FirstRouteSuggestion` lives in Core and conforming it to `Identifiable`
/// from the app would be a retroactive conformance — a warning, and CI builds
/// with warnings as errors. Lives here rather than in the map screen because
/// the airport browser presents the same sheet; it moved with the map files
/// once and vanished with them, which is how the whole module failed to
/// compile.
struct RouteDraft: Identifiable {
    let id = UUID()
    let suggestion: FirstRouteSuggestion
}

// MARK: - Level of detail

/// What the map shows at a given zoom, and how strongly.
///
/// One place, so "why did that airport disappear" has an answer, and so the
/// legend and the renderer cannot disagree about what is on screen.
struct MapDetailPolicy {
    let level: MapZoomLevel
    let zoom: CGFloat

    /// Airports below this tier are not drawn unless the player touches them.
    /// The player's own network is never hidden — at any zoom, on any level,
    /// their airline stays visible. That is the promise the map makes.
    var minimumTier: MapModel.AirportTier {
        switch level {
        case .world: MapModel.AirportTier.major
        case .regional: MapModel.AirportTier.regional
        case .local: MapModel.AirportTier.small
        }
    }

    func shows(_ airport: MapModel.MapAirport) -> Bool {
        airport.servedByPlayer || airport.isPlayerHome || airport.closed
            || airport.tier >= minimumTier
    }

    /// Marker radius in points. Tier drives most of it; a hub and the home
    /// base get a little more because they are the map's anchors.
    func radius(_ airport: MapModel.MapAirport) -> CGFloat {
        // Trimmed at the top after the tier fix (§6.11) put two dozen
        // airports in `.global` instead of ten: the same radii that read as a
        // hierarchy with ten big dots read as a crowd with twenty-three. The
        // *ratios* are what carry the hierarchy, so they are kept and the
        // whole ladder steps down.
        let base: CGFloat = switch airport.tier {
        case .global: 4.4
        case .major: 3.5
        case .regional: 2.6
        case .small: 2.0
        }
        let presence: CGFloat = airport.isPlayerHome ? 2.4
            : airport.isPlayerHub ? 1.6
            : airport.servedByPlayer ? 0.9 : 0
        // Grow gently with zoom so a local view does not look like a world
        // view with bigger empty space.
        let zoomGain = min(1.6, 1 + (zoom - 1) * 0.06)
        return (base + presence) * zoomGain
    }

    /// Rival routes fade out at world zoom, where they are noise, and gain
    /// presence as the player looks closer at a region.
    var rivalRouteOpacity: Double {
        switch level {
        case .world: 0.16
        case .regional: 0.30
        case .local: 0.42
        }
    }

    /// Aircraft are drawn as directional wedges when a planform would be a
    /// smudge, and as silhouettes once there is room for one.
    var simplifiedAircraft: Bool { level == .world }

    func aircraftSize(isPlayer: Bool) -> CGFloat {
        let base: CGFloat = switch level {
        case .world: 9
        case .regional: 13
        case .local: 18
        }
        return isPlayer ? base : base * 0.78
    }

    /// At 16× the world changes faster than a reader can follow. Rival
    /// aircraft are the first thing to go: they are the least informative
    /// moving objects on screen, and dropping them keeps the player's own
    /// fleet legible.
    func showsRivalAircraft(speed: SimSpeed) -> Bool {
        !(speed == .x16 && level == .world)
    }
}

// MARK: - Labels

/// A label the renderer intends to draw.
struct MapLabel {
    let text: String
    let point: CGPoint
    let priority: Int
    let isPlayer: Bool
    let emphasis: Bool
    /// The box this label claimed, so a later pass can avoid it. Country
    /// labels are placed against these: the map is about airports, and
    /// geography that covers one has stopped being context and started being
    /// clutter (docs/MAP_ARCHITECTURE.md §2).
    let box: CGRect
    /// Which airport this label belongs to (nil for country labels), and the
    /// chosen centre's offset from the projected anchor — together, the
    /// placement *decision*, which is what the label memory keeps while the
    /// camera moves (docs/MAP_RUNTIME_BASELINE.md §3).
    var code: AirportCode? = nil
    var anchorOffset: CGSize = .zero
}

enum MapLabelLayout {
    /// The zoom at which an airport of this tier *earns* a label.
    ///
    /// This is the "reveal ladder": fully zoomed out the map is a shape, not
    /// a directory, so only the world's biggest airports (and the player's
    /// own network, always) carry text; each step in shows the next tier
    /// down. Thresholds sit just inside the level boundaries (2.6 regional,
    /// 6.0 local) so the reveal reads as gradual rather than as three cliffs.
    static func labelZoomThreshold(for tier: MapModel.AirportTier) -> CGFloat {
        switch tier {
        case .global: 0
        case .major: 2.8
        case .regional: 5.0
        case .small: 8.0
        }
    }

    /// How many labels the screen can carry, grown smoothly with zoom: ~6 at
    /// the world view, ~30 by street level. The fit rule still decides which
    /// candidates actually land; this only caps the attempt. Deliberately
    /// stingy at the top: fully zoomed out, the map is a command picture,
    /// and every label it does not need is noise it does not earn.
    static func labelBudget(zoom: CGFloat) -> Int {
        max(6, min(30, 6 + Int((zoom - 1) * 3.0)))
    }

    /// One prior placement decision, kept so the next placement can prefer
    /// it. Stability across deliberate re-placements is what stops a settle
    /// from reshuffling every label the player was reading.
    struct Remembered {
        let code: AirportCode
        let text: String
        let offset: CGSize
        let priority: Int
        let isPlayer: Bool
        let emphasis: Bool
        /// The box the label claimed, so replaying the memory between
        /// placements tests exactly the box the placer measured.
        let size: CGSize
        /// The text rung it was chosen under: the zoom level, and whether
        /// full airport names were on offer (`fullNameZoom`). Memory from
        /// another rung is ignored — a code remembered from the world view
        /// otherwise held a zoomed-in label on "BOM" long after "Mumbai"
        /// had room.
        let level: MapZoomLevel
        let fullNames: Bool
    }

    /// The zoom at which labels may carry an airport's full name. Below it
    /// a label is the city or the code: "Chhatrapati Shivaji (Mumbai)" at a
    /// continental zoom crowds out three neighbours to say what "Mumbai"
    /// already says.
    ///
    /// Not raised to 12: label boxes are tap targets, and at a framed home
    /// airport the full name's wider box is what a tap near the marker
    /// lands on. At 12, a tap beside Arlanda selected a neighbour instead
    /// (ShellAndMapUITests, CI run 36155847547).
    static let fullNameZoom: CGFloat = 8

    /// The texts an airport's label may carry at this zoom, fullest first;
    /// the placer takes the first that fits.
    ///
    /// The code alone at world zoom, where the map is read as a shape. The
    /// city, falling back to the code, everywhere else — so one view never
    /// mixes official names, cities and codes by whichever happened to fit.
    /// The full name only for the selected airport, which has earned the
    /// room, and at street-level zoom, where there is room to spare.
    static func texts(for airport: MapModel.MapAirport, level: MapZoomLevel,
                      zoom: CGFloat, selected: AirportCode?) -> [String] {
        if level == .world || airport.city.isEmpty { return [airport.code.raw] }
        if airport.code == selected || zoom >= fullNameZoom {
            return [Vocab.airportDisplay(name: airport.name, city: airport.city),
                    airport.city, airport.code.raw]
        }
        return [airport.city, airport.code.raw]
    }

    /// A label's box: its measured text, padded 3pt a side and 2pt above
    /// and below so neighbours keep a visible gap rather than touching. The
    /// text line is 12pt at the standard size and grows with `scale`.
    static func labelBox(centre: CGPoint, textWidth: CGFloat,
                         scale: CGFloat = 1) -> CGRect {
        let half = 6 * scale
        return CGRect(x: centre.x - textWidth / 2, y: centre.y - half,
                      width: textWidth, height: half * 2).insetBy(dx: -3, dy: -2)
    }

    /// How much larger than their standard 9-11pt the map's labels are drawn
    /// for the player's text size.
    ///
    /// They were fixed, so a player who had asked the system for larger text
    /// read every other screen at that size and the map's city names at nine
    /// points. Never smaller than standard — the labels are already the
    /// smallest text in the app — and capped at 1.4×: a label at world zoom
    /// sits over a country, and past that size the placer has room for so
    /// few that the map stops naming anything. What a label leaves out, the
    /// selection card says in full at any size.
    static func scale(for size: DynamicTypeSize) -> CGFloat {
        switch size {
        case .xLarge: 1.1
        case .xxLarge: 1.2
        case .xxxLarge: 1.3
        default: size.isAccessibilitySize ? 1.4 : 1
        }
    }

    /// Chooses which airport labels to draw.
    ///
    /// The old rule was `zoom > 2.5 || servedByPlayer`, which is either
    /// nothing or every label in Europe on top of each other. This ranks by
    /// what the player needs to read — the selection, then their own network,
    /// then the biggest airports — and then refuses any label whose box
    /// overlaps one already placed. Greedy by priority, which is the standard
    /// answer and is stable frame to frame because the ranking is.
    ///
    /// - Parameter bounds: the viewport, so a label pushed sideways off the
    ///   screen is refused instead of drawn half-visible. Run 78 put
    ///   "Charles de Gaulle (Paris)" to the left of its marker and off the
    ///   edge, reading "…s de Gaulle (Paris)".
    /// - Parameter markerRadius: the drawn radius of an airport's marker, so
    ///   labels can dodge the discs as well as each other. Without it a label
    ///   avoids only other labels, which was survivable while most markers
    ///   were small dots and stopped being so the moment the tier fix
    ///   (§6.11) gave two dozen airports their true size: run 76 photographed
    ///   "Charles de Gaulle (Paris)" with two marker discs sitting in the
    ///   middle of the words.
    /// - Parameter textWidth: the drawn width of a label's text
    ///   (`MapTextMetrics`). It was estimated at 6.4pt a character plus
    ///   10pt, which is generous for "Lille" and short for "Mumbai" — boxes
    ///   that did not match their text either overlapped or wasted room.
    static func place(_ airports: [(MapModel.MapAirport, CGPoint)],
                      level: MapZoomLevel,
                      zoom: CGFloat,
                      selected: AirportCode?,
                      limit: Int,
                      bounds: CGRect,
                      markerRadius: (MapModel.MapAirport) -> CGFloat,
                      textWidth: (String) -> CGFloat,
                      remembered: [Remembered] = [],
                      scale: CGFloat = 1) -> [MapLabel] {
        let cap = min(limit, labelBudget(zoom: zoom))
        // Hysteresis at the edges (docs/MAP_PERFORMANCE_TARGETS.md L4): a
        // new label must clear the stricter rect, a remembered one is kept
        // until it leaves the looser rect — so nothing flickers over a
        // one-point threshold. The 8/12pt margins are ~one text-line height,
        // small enough to be invisible, large enough that a settle two
        // pixels from the last one changes nothing.
        let enterBounds = bounds.insetBy(dx: 8, dy: 8)
        let keepBounds = bounds.insetBy(dx: -12, dy: -12)
        // Explicit steps and an explicit tuple type: the chained version of
        // this expression blew the type-checker's budget on CI (run 68).
        typealias Candidate = (airport: MapModel.MapAirport,
                               point: CGPoint, priority: Int)
        var scored: [Candidate] = []
        for (airport, point) in airports {
            let score = priority(airport, selected: selected,
                                 level: level, zoom: zoom)
            if score > 0 { scored.append((airport, point, score)) }
        }
        scored.sort { lhs, rhs in
            lhs.priority != rhs.priority
                ? lhs.priority > rhs.priority
                : lhs.airport.code.raw < rhs.airport.code.raw
        }
        let ranked = scored.prefix(cap * 3)

        // Every marker on screen, as a box to keep text out of. Built once
        // from the same radius the renderer draws with, so the two can never
        // disagree about how big a dot is. An airport's own disc is exempt —
        // its label sits directly above it by design.
        var discs: [(code: AirportCode, rect: CGRect)] = []
        for (airport, point) in airports {
            let r = markerRadius(airport) + 1.5
            discs.append((airport.code,
                          CGRect(x: point.x - r, y: point.y - r,
                                 width: r * 2, height: r * 2)))
        }

        var placed: [CGRect] = []
        var labels: [MapLabel] = []
        var kept = Set<AirportCode>()

        // Pass 1 — the memory. Every label from the previous placement keeps
        // its text rung and its side while it still fits: same anchor, same
        // offset, looser bounds, and a 0.4-zoom grace on its reveal
        // threshold so a hair of zoom drift cannot evict it.
        //
        // Only memory from this rung, and only text this rung still offers
        // (`texts(for:)`). The selected airport is always placed afresh, so
        // selecting one shows its full name rather than whatever it was
        // wearing before. Colour is re-derived rather than remembered: an
        // airport that stopped being selected kept its ember highlight.
        let fullNames = zoom >= fullNameZoom
        let anchors = Dictionary(airports.map { ($0.0.code, ($0.0, $0.1)) },
                                 uniquingKeysWith: { first, _ in first })
        for memory in remembered.sorted(by: { $0.priority > $1.priority }) {
            guard labels.count < cap,
                  memory.level == level, memory.fullNames == fullNames,
                  memory.code != selected,
                  let (airport, point) = anchors[memory.code] else { continue }
            let score = priority(airport, selected: selected, level: level,
                                 zoom: zoom + 0.4)
            guard score > 0,
                  texts(for: airport, level: level, zoom: zoom,
                        selected: selected).contains(memory.text) else { continue }
            let centre = CGPoint(x: point.x + memory.offset.width,
                                 y: point.y + memory.offset.height)
            let box = labelBox(centre: centre, textWidth: textWidth(memory.text),
                               scale: scale)
            guard keepBounds.contains(box),
                  !placed.contains(where: { $0.intersects(box) }),
                  !discs.contains(where: {
                      $0.code != memory.code && $0.rect.intersects(box)
                  }) else { continue }
            placed.append(box)
            kept.insert(memory.code)
            labels.append(MapLabel(
                text: memory.text, point: centre,
                priority: score,
                isPlayer: airport.servedByPlayer || airport.isPlayerHome,
                emphasis: airport.isPlayerHome || airport.code == selected,
                box: box, code: memory.code, anchorOffset: memory.offset))
        }

        for (airport, point, priority) in ranked where !kept.contains(airport.code) {
            guard labels.count < cap else { break }
            // The city if it fits, the code if it does not.
            //
            // A code is a lookup; a city is a place. "Stockholm" is what a
            // player recognises, and "ARN" is what they have to learn — so the
            // city wins wherever there is room, and the code is the graceful
            // degradation rather than the default.
            //
            // Not at world zoom: a world view with a full city name on every
            // marker is a wall of text, and at that scale the map is being
            // read as a shape rather than searched.
            //
            // Choosing per airport rather than per zoom level is what makes it
            // self-tuning. The placer already knows what "fits" — it refuses
            // any box overlapping one already placed — so a dense corner
            // quietly falls back to codes while an empty one keeps its cities,
            // with no threshold to guess at.
            //
            // The full name is offered only where `texts(for:)` says it has
            // earned the room. Offered first everywhere, it won wherever it
            // happened to fit, so one view mixed "Chhatrapati Shivaji
            // (Mumbai)" with bare codes a few hundred kilometres away.
            let candidates = texts(for: airport, level: level, zoom: zoom,
                                   selected: selected)

            // Four placements per candidate, tried in that order: above the
            // marker, below it, then out to the right and the left.
            //
            // Above only is what this used to offer, and in a dense corner it
            // meant a label was *refused* rather than moved: run 77 cleared
            // every text-over-dot collision and left London and Paris — the
            // two largest airports in the view — as anonymous rings, because
            // the space above each was taken by a neighbour's disc. Offering
            // the other three sides is the ordinary cartographic answer and
            // costs three rectangle tests.
            let r = markerRadius(airport)
            var chosen: (text: String, centre: CGPoint, box: CGRect)?
            search: for text in candidates {
                // Measured once per string (`MapTextMetrics`), not per frame:
                // placement runs on a settle, and the widths are cached.
                let width = textWidth(text)
                let half = width / 2 + 3
                // Above and below keep the same gap to the marker at any
                // text size: at the standard size, -13 and r + 9.
                let centres = [
                    CGPoint(x: point.x, y: point.y - 7 - 6 * scale),
                    CGPoint(x: point.x, y: point.y + r + 3 + 6 * scale),
                    CGPoint(x: point.x + r + 4 + half, y: point.y),
                    CGPoint(x: point.x - r - 4 - half, y: point.y),
                ]
                for centre in centres {
                    let box = labelBox(centre: centre, textWidth: width, scale: scale)
                    guard enterBounds.contains(box) else { continue }
                    let hitsLabel = placed.contains { $0.intersects(box) }
                    let hitsMarker = discs.contains {
                        $0.code != airport.code && $0.rect.intersects(box)
                    }
                    if !hitsLabel, !hitsMarker {
                        chosen = (text, centre, box)
                        break search
                    }
                }
            }
            guard let chosen else { continue }

            placed.append(chosen.box)
            labels.append(MapLabel(
                text: chosen.text, point: chosen.centre,
                priority: priority,
                isPlayer: airport.servedByPlayer || airport.isPlayerHome,
                emphasis: airport.isPlayerHome || airport.code == selected,
                box: chosen.box, code: airport.code,
                anchorOffset: CGSize(width: chosen.centre.x - point.x,
                                     height: chosen.centre.y - point.y)))
        }
        return labels
    }

    /// Chooses which country labels to draw, around the airport labels.
    ///
    /// Same greedy-by-priority rule as the airports, with two differences.
    /// The boxes already claimed by airport labels are passed in and treated
    /// as taken, so a country name can never sit on top of the thing the map
    /// is for. And priority is Natural Earth's own `MIN_LABEL` inverted — the
    /// countries a cartographer would print at the widest scale win ties, so
    /// when Belgium and France collide it is France that survives.
    /// - Parameter bounds: the legible viewport. Country labels never had a
    ///   bounds check at all, and run 84/85 frames photographed the result —
    ///   "BELA…" cut at the right edge. A truncated country name is noise; a
    ///   country whose anchor sits at the edge simply waits for the camera.
    /// - Parameter textWidth: the drawn width of a caption, flag, capitals
    ///   and letterspacing included (`MapTextMetrics`).
    static func placeCountries(_ countries: [(CountryLabel, CGPoint)],
                               blocked: [CGRect],
                               limit: Int,
                               bounds: CGRect,
                               textWidth: (String) -> CGFloat,
                               scale: CGFloat = 1) -> [MapLabel] {
        let ranked = countries.sorted { lhs, rhs in
            lhs.0.minZoom != rhs.0.minZoom
                ? lhs.0.minZoom < rhs.0.minZoom
                : lhs.0.name < rhs.0.name
        }

        var placed = blocked
        var labels: [MapLabel] = []
        for (country, point) in ranked {
            guard labels.count < limit else { break }
            // Measured rather than estimated. The estimate (5.4pt a letter
            // and 22 for the flag) was a lowercase figure for a label drawn
            // in tracked capitals, so a box was narrower than its own text
            // and two countries could overlap without either noticing.
            let width = textWidth(country.caption) + 6
            let box = countryBox(centre: point, width: width, scale: scale)
            guard bounds.insetBy(dx: 2, dy: 2).contains(box) else { continue }
            guard !placed.contains(where: { $0.intersects(box) }) else { continue }
            placed.append(box)
            labels.append(MapLabel(text: country.caption, point: point,
                                   priority: 0, isPlayer: false,
                                   emphasis: false, box: box))
        }
        return labels
    }

    /// A country caption's box: 16pt tall at the standard size, grown with
    /// the text. One definition, because the placement and the replay
    /// between placements (`MapRenderCache.countryLabels`) must agree.
    static func countryBox(centre: CGPoint, width: CGFloat,
                           scale: CGFloat = 1) -> CGRect {
        let half = 6 * scale + 2
        return CGRect(x: centre.x - width / 2, y: centre.y - half,
                      width: width, height: half * 2)
    }

    /// Zero means "never label this one".
    private static func priority(_ airport: MapModel.MapAirport,
                                 selected: AirportCode?,
                                 level: MapZoomLevel,
                                 zoom: CGFloat) -> Int {
        if airport.code == selected { return 1000 }
        if airport.isPlayerHome { return 900 }
        if airport.closed { return 850 }
        if airport.isPlayerHub { return 800 }
        if airport.servedByPlayer { return 700 }
        // Everything else earns its label by size, and only once the camera
        // is close enough for its tier — Heathrow labels before Billund, and
        // Billund not at all until the player is looking at Denmark.
        // Prominence (population share) breaks ties inside a tier, so the
        // biggest airports of a tier claim the budget first.
        guard zoom >= labelZoomThreshold(for: airport.tier) else { return 0 }
        return 200 + airport.tier.rawValue * 100
            + Int(airport.prominence * 90)
    }
}

/// Label widths, measured with the text the map actually draws and kept per
/// string.
///
/// The boxes used to be estimated from a character count, which is wrong
/// both ways — "MUMBAI" in tracked capitals is far wider than six average
/// letters, "Lille" narrower than five — and a box that is not its text
/// either lets labels overlap or turns away labels there was room for. The
/// strings a label can carry are a small, stable set (codes, cities, names,
/// country captions), so each is measured once, by resolving it in the
/// frame's own `GraphicsContext` with the font it is drawn in.
///
/// A plain class, read and written only from inside the draw, for
/// `MapRenderCache`'s reason.
final class MapTextMetrics {
    private var airportWidths: [String: CGFloat] = [:]
    private var countryWidths: [String: CGFloat] = [:]
    private let unbounded = CGSize(width: 10_000, height: 200)
    /// The label scale the widths were measured at. A text-size change
    /// re-measures everything rather than mixing two sizes in one cache.
    private var measuredScale: CGFloat = 1

    private func use(_ scale: CGFloat) {
        guard scale != measuredScale else { return }
        airportWidths.removeAll(keepingCapacity: true)
        countryWidths.removeAll(keepingCapacity: true)
        measuredScale = scale
    }

    /// Measured in the widest face an airport label is drawn in — 11pt
    /// semibold, the emphasised size (`MapFrame`), times the label scale —
    /// so a box is never narrower than its text.
    func airportTextWidth(_ text: String, scale: CGFloat = 1,
                          in context: GraphicsContext) -> CGFloat {
        use(scale)
        if let width = airportWidths[text] { return width }
        let resolved = context.resolve(
            Text(text).font(.system(size: 11 * scale, weight: .semibold)))
        let width = resolved.measure(in: unbounded).width.rounded(.up)
        airportWidths[text] = width
        return width
    }

    /// A country caption at its larger (local-zoom) size, with the 1.4pt
    /// tracking it is drawn with.
    func countryTextWidth(_ text: String, scale: CGFloat = 1,
                          in context: GraphicsContext) -> CGFloat {
        use(scale)
        if let width = countryWidths[text] { return width }
        let resolved = context.resolve(
            Text(text).font(.system(size: 10 * scale, weight: .semibold)).tracking(1.4))
        let width = resolved.measure(in: unbounded).width.rounded(.up)
        countryWidths[text] = width
        return width
    }
}

// MARK: - Hit testing

/// What the player just tapped.
/// Hashable, not merely Equatable: `aeAnimation(value:)` takes `some Hashable`
/// (it erases to `AnyHashable`), and the selection panel animates on the
/// selection. Same lesson `Celebration` taught this project earlier today.
enum MapHit: Hashable {
    case airport(AirportCode)
    case route(RouteID)
    case aircraft(FlightID)
}

enum MapHitTester {
    /// An aircraft's reach, and how far a near-tie leans its way. A moving
    /// silhouette a few points across is the hardest target on the map, so
    /// it reaches further than a marker and wins when the two are about
    /// equally close — but only about: a finger on an airport now selects
    /// the airport even with a flight passing overhead.
    static let aircraftReach: CGFloat = 34
    static let aircraftLean: CGFloat = 6
    /// A tap inside an airport's label counts as this close to the airport:
    /// the text is a deliberate target, so it beats a marker that is merely
    /// in reach, and loses to one under the finger.
    static let labelScore: CGFloat = 8

    /// Resolves a tap: the nearest thing within reach, then routes.
    ///
    /// **Aircraft, airports and their labels in one nearest-wins pass, then
    /// routes.** It used to be aircraft first outright: any flight within
    /// 26pt took the tap before an airport was even considered, so a busy
    /// hub under its own departures could not be selected at all. Routes
    /// stay last, on a tighter tolerance: a line passes under hundreds of
    /// pixels and would otherwise swallow every tap near it.
    /// `routeLocation`/`routeTolerance` exist because route polylines are
    /// now tested in the render cache's own screen space (MapHitGeometry):
    /// the tap and the tolerance are carried there, airports and flights
    /// stay in current screen space. Defaults keep the old single-space
    /// behaviour for tests and callers that have no cache.
    static func hit(at location: CGPoint,
                    airports: [(MapModel.MapAirport, CGPoint)],
                    flights: [(InterpolatedFlight, CGPoint)],
                    routes: [(MapModel.MapRoute, [CGPoint])],
                    labels: [(AirportCode, CGRect)] = [],
                    tolerance: CGFloat = 26,
                    routeLocation: CGPoint? = nil,
                    routeTolerance: CGFloat? = nil) -> MapHit? {
        var best: (MapHit, CGFloat)?

        for (flight, point) in flights {
            let distance = hypot(point.x - location.x, point.y - location.y)
            let score = distance - aircraftLean
            if distance < aircraftReach, score < (best?.1 ?? .infinity) {
                best = (.aircraft(flight.flight.id), score)
            }
        }
        for (airport, point) in airports {
            let distance = hypot(point.x - location.x, point.y - location.y)
            if distance < tolerance, distance < (best?.1 ?? .infinity) {
                best = (.airport(airport.code), distance)
            }
        }
        for (code, box) in labels where box.contains(location) {
            if labelScore < (best?.1 ?? .infinity) {
                best = (.airport(code), labelScore)
            }
        }
        if let best { return best.0 }

        // Routes last, and on a tighter tolerance: a line is a big target.
        let routePoint = routeLocation ?? location
        let routeReach = (routeTolerance ?? tolerance) * 0.5
        for (route, points) in routes {
            guard points.count >= 2 else { continue }
            for index in 0..<(points.count - 1) {
                let distance = distanceToSegment(routePoint, points[index],
                                                 points[index + 1])
                if distance < routeReach, distance < (best?.1 ?? .infinity) {
                    best = (.route(route.id), distance)
                }
            }
        }
        return best?.0
    }

    /// Perpendicular distance from a point to a line segment.
    static func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        // Clamped projection: the nearest point on the segment, not the line.
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

// MARK: - Overlays

/// What the map is being asked to explain (docs/MAP_ARCHITECTURE.md §8).
///
/// One at a time, deliberately. Every overlay answers one strategic question,
/// and stacking them answers none of them.
enum MapOverlay: String, CaseIterable, Identifiable, Hashable {
    case network
    case opportunity
    case profitability
    case competition
    case disruption

    var id: String { rawValue }

    var title: String {
        switch self {
        case .network: "Network"
        case .opportunity: "Demand"
        case .profitability: "Profit"
        case .competition: "Rivals"
        case .disruption: "Risk"
        }
    }

    var icon: String {
        switch self {
        case .network: "point.topleft.down.to.point.bottomright.curvepath"
        case .opportunity: "sparkle.magnifyingglass"
        case .profitability: "chart.line.uptrend.xyaxis"
        case .competition: "person.2.fill"
        case .disruption: "exclamationmark.triangle.fill"
        }
    }

    /// The question it exists to answer. Shown on the layer control, because
    /// an overlay whose purpose has to be guessed will not be used.
    var question: String {
        switch self {
        case .network: "What does my airline look like?"
        case .opportunity: "Where should I fly next?"
        case .profitability: "Which routes are making money?"
        case .competition: "Where am I fighting someone?"
        case .disruption: "Where are operations at risk?"
        }
    }
}
