import RealityKit
import UIKit
import simd
import AirlineEmpireCore

/// Something that moves along a path forever: ambient air traffic, apron
/// vehicles, cars, the service cart.
///
/// Motion is what makes the diorama feel alive or cheap, so it is modelled
/// rather than interpolated: paths have their corners rounded; speed eases
/// towards each leg's target within an acceleration limit (a jet floats
/// down the approach, brakes on the runway, crawls along the taxiway);
/// heading steers towards a point a little ahead instead of snapping at
/// corners; jets pitch with the climb and bank into turns; back-and-forth
/// movers brake, pause and turn at the ends; one-way movers fade in and out
/// at the ends of their path instead of popping.
@available(iOS 18.0, *)
@MainActor
final class HubMover {
    enum Style { case ground, air }

    let entity: Entity
    let path: HubPath
    let style: Style
    let pingPong: Bool
    let height: Float
    private let speeds: [Float]
    /// Where each original leg ends, measured along the rounded path.
    private let legEnds: [Float]
    /// The rounded path's points and the distance along it to each, so a
    /// position is found by bisection rather than by measuring every leg
    /// twice a frame.
    private let points: [SIMD3<Float>]
    private let stops: [Float]
    private let length: Float
    private let closed: Bool
    private let accel: Float
    private var distance: Float
    private var direction: Float = 1
    private var speed: Float
    private var heading: Float?
    private var bank: Float = 0
    private var pitch: Float = 0
    private var dwell: Float = 0
    private var faded = false

    init(entity: Entity, path original: HubPath, speeds: [Float], start: Float = 0, pingPong: Bool = false,
         height: Float = 0, style: Style = .ground, corner: Double? = nil) {
        let path = original.rounded(radius: corner ?? (style == .air ? 70 : 9))
        self.entity = entity
        self.path = path
        self.style = style
        self.pingPong = pingPong
        self.height = height
        let resolved = speeds.isEmpty ? [Float(6)] : speeds
        self.speeds = resolved
        let points = path.points.map { SIMD3<Float>(Float($0.x), Float($0.y), Float($0.z)) }
        var stops: [Float] = [0]
        stops.reserveCapacity(points.count)
        for (a, b) in zip(points, points.dropFirst()) {
            stops.append(stops[stops.count - 1] + simd_distance(a, b))
        }
        self.points = points
        self.stops = stops
        let total = stops[stops.count - 1]
        length = total
        closed = path.points.count > 2 && path.points.first == path.points.last
        accel = style == .air ? 3.5 : 2.4
        // Leg boundaries of the original path, scaled onto the rounded one
        // (rounding shortens corners only slightly).
        var marks: [Float] = []
        var run: Float = 0
        let originalLength = Float(max(original.length, 0.001))
        for (a, b) in zip(original.points, original.points.dropFirst()) {
            let d = b - a
            run += Float((d.x * d.x + d.y * d.y + d.z * d.z).squareRoot())
            marks.append(run / originalLength * total)
        }
        legEnds = marks
        distance = total > 0 ? start.truncatingRemainder(dividingBy: total) : 0
        if distance < 0 { distance += total }
        speed = resolved[0]
    }

    private func targetSpeed() -> Float {
        let leg = legEnds.firstIndex { $0 >= distance } ?? (legEnds.count - 1)
        return speeds[min(max(0, leg), speeds.count - 1)]
    }

    private static func wrap(_ a: Float) -> Float {
        var x = a.truncatingRemainder(dividingBy: 2 * .pi)
        if x > .pi { x -= 2 * .pi }
        if x < -.pi { x += 2 * .pi }
        return x
    }

    func step(_ dt: Float) {
        guard length > 0 else { return }
        if dwell > 0 {
            dwell -= dt
            if dwell <= 0 { direction = -direction }
            pose(dt)
            return
        }
        var target = targetSpeed()
        if pingPong {
            // Brake to a stop at the end of the line.
            let remaining = direction > 0 ? length - distance : distance
            target = min(target, (2 * accel * max(0, remaining)).squareRoot() + 0.25)
        }
        speed += max(-accel * dt, min(accel * dt, target - speed))
        distance += speed * dt * direction
        if pingPong {
            if distance >= length { distance = length; speed = 0; dwell = 1.8 }
            if distance <= 0 { distance = 0; speed = 0; dwell = 1.8 }
        } else if distance >= length {
            distance -= length
        } else if distance < 0 {
            distance += length
        }
        pose(dt)
    }

    /// The point `d` along the path (wrapped round a closed one, clamped to
    /// the ends of an open one) — `HubPath.sample`, by bisection.
    private func at(_ d: Float) -> SIMD3<Float> {
        guard points.count > 1 else { return points.first ?? .zero }
        var x = d
        if closed {
            x = x.truncatingRemainder(dividingBy: length)
            if x < 0 { x += length }
        } else {
            x = max(0, min(length, x))
        }
        var lo = 0, hi = points.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if stops[mid] < x { lo = mid } else { hi = mid }
        }
        let span = stops[hi] - stops[lo]
        let t = span > 0 ? min(1, max(0, (x - stops[lo]) / span)) : 0
        return points[lo] + (points[hi] - points[lo]) * t
    }

    private func pose(_ dt: Float) {
        let here = at(distance)
        let lookahead: Float = style == .air ? 30 + speed * 0.8 : 3 + speed * 0.45
        let ahead = at(distance + lookahead * (dwell > 0 ? -direction : direction))
        let dx = ahead.x - here.x, dz = ahead.z - here.z
        let flat = (dx * dx + dz * dz).squareRoot()
        let wanted = flat > 0.05 ? atan2(-dz, dx) : (heading ?? 0)
        let previous = heading ?? wanted
        let turnRate: Float = style == .air ? 1.4 : 4.5
        let yaw = previous + Self.wrap(wanted - previous) * min(1, dt * turnRate)
        heading = yaw
        if style == .air {
            // Bank into the turn, pitch with the climb or descent.
            let yawRate = dt > 0 ? Self.wrap(yaw - previous) / dt : 0
            let wantBank = max(-0.5, min(0.5, -yawRate * 1.6))
            bank += (wantBank - bank) * min(1, dt * 2)
            let climb = flat > 0.5 ? (ahead.y - here.y) / flat : 0
            let wantPitch = here.y > 0.5 || climb > 0.01 ? max(-0.1, min(0.24, atan(climb))) : 0
            pitch += (wantPitch - pitch) * min(1, dt * 2.5)
        }
        entity.position = [here.x, here.y + height, here.z]
        entity.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0])
            * simd_quatf(angle: pitch, axis: [0, 0, 1])
            * simd_quatf(angle: bank, axis: [1, 0, 0])
        // One-way paths fade in and out at their ends rather than pop.
        if !closed && !pingPong {
            let edge = min(distance, length - distance)
            let fade: Float = style == .air ? 120 : 25
            let opacity = max(0, min(1, edge / fade))
            if opacity < 0.999 {
                entity.components.set(OpacityComponent(opacity: opacity * opacity * (3 - 2 * opacity)))
                faded = true
            } else if faded {
                entity.components.remove(OpacityComponent.self)
                faded = false
            }
        }
    }
}

/// How a world label is tinted.
enum HubTone: Equatable {
    case good, accent, warn, neutral
}

/// A player's stand, labelled over its jet in the overview.
struct HubStandTag: Equatable {
    let standIndex: Int
    let gate: Int
    let code: String
    let stage: String
    let systemImage: String
    let tone: HubTone
    /// Booked passengers and seats on the flight at the stand.
    var passengers: Int? = nil
    var seats: Int? = nil

    var load: Double? {
        guard let passengers, let seats, seats > 0 else { return nil }
        return Double(passengers) / Double(seats)
    }
}

/// A live figure pinned over a place in the overview.
struct HubStatTag: Equatable {
    let systemImage: String
    let title: String
    let value: String
    let detail: String
    /// A bar under the value, 0–1.
    let progress: Double?
    let tone: HubTone
}

/// What a departure carried and earned, floating up off its jet.
struct HubPopupTag: Equatable {
    let systemImage: String
    let title: String
    let detail: String?
    /// 0 when it appears … 1 when it is gone.
    let age: Double
}

/// A route of the fan, labelled part-way along its arc.
struct HubRouteTag: Equatable {
    let routeID: RouteID
    let code: String
    let detail: String
    /// Load-factor band, as `HubMaterialKey.routeArc`.
    let band: Int
    let highlighted: Bool
}

/// A facility site, labelled with its building and what comes next.
struct HubFacilityTag: Equatable {
    let kind: HubFacilityKind
    let title: String
    let levelName: String
    /// "Standard · $2.4M", "Fully built", "Crane up · 40% · 18 days", or
    /// the era it waits for.
    let next: String
    let canUpgrade: Bool
    let maxed: Bool
    /// Under construction (or its reveal is playing).
    let building: Bool
    /// Construction progress, 0–1, while building.
    var progress: Double? = nil
    /// Waiting for a later era.
    var locked: Bool = false
}

/// Anchors the SwiftUI overlay pins to the 3D world.
struct HubAnchor: Identifiable, Equatable {
    enum Kind: Equatable {
        case callout
        case pin(String)
        case pill(String, systemImage: String)
        case tag(HubStandTag)
        case route(HubRouteTag)
        case facility(HubFacilityTag)
        case stat(HubStatTag)
        case popup(HubPopupTag)
    }

    let id: String
    let position: SIMD3<Float>
    let kind: Kind
}

/// Merges static copies of models into one mesh per material: a parked
/// turnaround's vehicles, cones and crew, or a hall full of people, become
/// a dozen draws instead of hundreds of entities (docs/HUB_VIEW_3D.md §7).
@available(iOS 18.0, *)
@MainActor
struct HubStaticBatcher {
    private(set) var batches: [HubMaterialKey: HubMeshBatch] = [:]

    mutating func add(_ parts: [(HubMaterialKey, HubMeshBatch)], matrix: float4x4,
                      remap: (HubMaterialKey) -> HubMaterialKey = { $0 }) {
        for (key, batch) in parts {
            batches[remap(key), default: HubMeshBatch()].append(batch, matrix: matrix)
        }
    }

    func entity(materials: HubMaterials, name: String) -> Entity {
        let root = Entity()
        for (key, batch) in batches {
            guard let mesh = batch.resource(name: name) else { continue }
            let model = ModelEntity(mesh: mesh, materials: [materials[key]])
            model.components.set(HubMaterialTag(key: key))
            root.addChild(model)
        }
        return root
    }
}

/// Everything in the scene that follows the simulation or moves.
@available(iOS 18.0, *)
@MainActor
final class HubDynamics {
    let root = Entity()
    let layout: HubLayout
    private let models: HubModels
    private let materials: HubMaterials

    private var parked: [Int: (entity: Entity, occupant: HubStandOccupant)] = [:]
    private var standDressing: [Int: Entity] = [:]
    private var movers: [HubMover] = []
    private var crowd = Entity()
    private var interiorCrowd = Entity()
    private var overlays = Entity()
    private var pulse: [Entity] = []
    /// Each pulse ring's brightness step (`HubMaterials.pulseStep`), -1 before
    /// its additive material is first set.
    private var ringSteps: [Int] = []
    /// The same for the plain-opacity fallback, until the additive program
    /// exists: the opacity is set when its step changes, not every frame.
    private var ringFallbackSteps: [Int] = []
    /// The focused jet's engine on the camera side, in the jet's own frame.
    private var pulseEngine: SIMD3<Float> = .zero
    private var routeLine = Entity()
    /// Everything that circulates on its own: the circuit, apron and
    /// street traffic. One switch for the layers menu.
    private var traffic = Entity()
    /// The player's routes out of the hub (`updateRouteFan`).
    private var routeFan = Entity()
    private var routeArcs: [(link: HubRouteLink, points: [SIMD3<Float>])] = []
    private struct RoutePulse {
        let entity: Entity
        let arc: Int
        let offset: Float
        let speed: Float
        let outbound: Bool
        /// The opacity last set, so a light in full view is not given a
        /// new component every frame.
        var opacity: Float = -1
    }
    private var routePulses: [RoutePulse] = []
    /// What the fan was last built from, hashed: compared on every
    /// snapshot, so not a string joined over every route each tick.
    private var routeSignature: Int?
    /// The player's facility buildings and their construction.
    let yard: HubFacilityYard
    private var time: Float = 0
    private(set) var focusStand: Int?
    /// The labels built from the latest snapshot; `anchors` adds the
    /// departures' pop-ups, which move every frame.
    private var snapshotAnchors: [HubAnchor] = []
    /// Passengers queueing and crew pacing at each stand, and the travellers
    /// walking the hall.
    private var standCrowds: [Int: HubCrowd] = [:]
    private var hallCrowd: HubCrowd?
    /// How finely the crowds animate: 1 every frame, more when the camera
    /// is so far out that people are a few pixels tall.
    var crowdDetail = 1
    /// Set by the scene when frames run long (`adaptQuality`): the crowds
    /// cost what a reduced-tier device's do — only the focused stand's
    /// people walk, less often, and the hall is rebuilt smaller. The other
    /// stands are dressed again on the next snapshot, their people standing.
    var lowCPU = false {
        didSet {
            guard lowCPU != oldValue else { return }
            for e in standDressing.values { e.name = "" }
        }
    }
    /// The reduced tier's crowds: on a 3 or 4 GB device, or after a quality
    /// drop.
    private var reducedCrowds: Bool { HubDevice.isReduced || lowCPU }
    /// Departures floating up off their jets: what they carried and earned.
    private var popups: [(id: Int, position: SIMD3<Float>, title: String, detail: String?, born: Float)] = []
    private var popupSerial = 0
    /// Each player stand's stage at the last snapshot, to see a pushback start.
    private var lastStages: [Int: HubTurnaroundStage] = [:]

    /// Bumped whenever the labels change other than by moving with the
    /// camera, so the scene re-projects only when something did.
    private(set) var anchorsRevision = 0
    /// Labels that move by themselves (the departures' pop-ups): projected
    /// every frame while any show.
    var hasMovingAnchors: Bool { !popups.isEmpty }

    var anchors: [HubAnchor] {
        popups.isEmpty ? snapshotAnchors : snapshotAnchors + popupAnchors
    }

    /// The labels that change only with a snapshot, a focus or a site
    /// (`anchorsRevision`): the scene sorts them for placing once per
    /// revision, not every frame a pop-up is rising.
    var labelAnchors: [HubAnchor] { snapshotAnchors }

    /// The departures' pop-ups where they are this frame.
    var popupAnchors: [HubAnchor] {
        guard !popups.isEmpty else { return [] }
        let life: Float = 3.4
        return popups.map { popup in
            let age = min(1, max(0, (time - popup.born) / life))
            let rise = 8 + 22 * (1 - (1 - age) * (1 - age))
            return HubAnchor(id: "popup\(popup.id)", position: popup.position + [0, rise, 0],
                             kind: .popup(HubPopupTag(systemImage: "person.2.fill", title: popup.title,
                                                      detail: popup.detail, age: Double(age))))
        }
    }

    /// The terminal cutaway: the hall's people show, and the gates' crowds
    /// outside it — off to the side of the shot or behind the wall — stop.
    var showsInterior = false {
        didSet {
            interiorCrowd.isEnabled = showsInterior
            transferHall.isEnabled = showsInterior
            for crowd in standCrowds.values { crowd.entity.isEnabled = !showsInterior }
        }
    }

    var showsRoute = false {
        didSet { routeLine.isEnabled = showsRoute }
    }

    var showsRouteFan = false {
        didSet { routeFan.isEnabled = showsRouteFan }
    }

    var showsTraffic = true {
        didSet { traffic.isEnabled = showsTraffic }
    }

    /// The route drawn bright and thick, chosen in the insights panel or
    /// from search.
    var highlightedRoute: RouteID? {
        didSet {
            guard highlightedRoute != oldValue else { return }
            routeSignature = nil
            if let last = lastLinks { updateRouteFan(last) }
            // Its label lights up now, not at the next snapshot.
            if let snapshot = lastSnapshot { rebuildAnchors(snapshot) }
        }
    }
    private var lastLinks: [HubRouteLink]?

    init(layout: HubLayout, models: HubModels, materials: HubMaterials) {
        self.layout = layout
        self.models = models
        self.materials = materials
        yard = HubFacilityYard(layout: layout, models: models, materials: materials)
        root.name = "dynamics"
        root.addChild(yard.root)
        for e in [crowd, interiorCrowd, overlays, routeLine, traffic, routeFan] { root.addChild(e) }
        overlays.components.set(DynamicLightShadowComponent(castsShadow: false))
        interiorCrowd.isEnabled = false
        routeLine.isEnabled = false
        routeFan.isEnabled = false
        buildRouteLine()
        buildAmbientTraffic()
        buildApronTraffic()
        buildLandsideTraffic()
    }

    private static func f(_ v: HubVec) -> SIMD3<Float> { SIMD3(Float(v.x), Float(v.y), Float(v.z)) }

    private func entity(_ parts: [HubPart], remap: @escaping (HubMaterialKey) -> HubMaterialKey = { $0 }) -> Entity {
        models.entity(parts, materials: materials, remap: remap)
    }

    /// A moving vehicle with its contact shadow.
    private func vehicleEntity(_ v: HubModels.Vehicle, slots: [String]? = nil,
                               remap: (HubMaterialKey) -> HubMaterialKey = { $0 }) -> Entity {
        let e = models.make(slots ?? HubModels.slot(v), models.vehicle(v), materials: materials, remap: remap)
        let shadow = entity(models.blob())
        let shadowLength: Float = (v == .bus || v == .baggageTrain) ? 13 : 8
        shadow.scale = SIMD3<Float>(shadowLength, 1, 3.6)
        e.addChild(shadow)
        // Moving vehicles carry their own soft blob: no second draw each in
        // the sun's shadow pass.
        e.setCastsShadows(false)
        return e
    }

    /// A jet with an authored model also carries the procedural one, shown
    /// instead beyond about 900 m: there the authored detail is a pixel or
    /// two, and a hub's twenty-odd jets would otherwise spend most of the
    /// triangle budget on it (docs/GAME_AUDIT_2026-10-18.md §4).
    private final class JetLOD {
        let root: Entity
        let high: Entity
        let low: Entity
        var far = false

        init(root: Entity, high: Entity, low: Entity) {
            self.root = root
            self.high = high
            self.low = low
        }
    }

    private var jetLODs: [JetLOD] = []
    private var lodFrame = 0
    /// Where the camera is, set by the scene every frame, for the jets' LOD.
    var cameraPosition: SIMD3<Float> = .zero

    private func aircraftEntity(_ category: AircraftCategory, livery: Livery) -> Entity {
        let remap: (HubMaterialKey) -> HubMaterialKey = { key in
            switch key {
            case .livery: .livery(livery)
            case .liveryAccent: .liveryAccent(livery)
            default: key
            }
        }
        let procedural = entity(models.aircraft(category), remap: remap)
        let e: Entity
        if let authored = models.library.instance("aircraft_\(category.rawValue)", materials: materials, remap: remap) {
            e = Entity()
            e.addChild(authored)
            procedural.isEnabled = false
            e.addChild(procedural)
            jetLODs.append(JetLOD(root: e, high: authored, low: procedural))
        } else {
            e = procedural
        }
        let m = HubModels.metrics(category)
        let shadow = entity(models.blob())
        shadow.scale = [m.length * 1.15, 1, m.span * 1.05]
        shadow.position.y = -0.05
        e.addChild(shadow)
        return e
    }

    // MARK: Snapshot

    func apply(_ snapshot: HubSnapshot, focus: Int?, groundServices: Int) {
        let wanted = Dictionary(uniqueKeysWithValues: snapshot.occupants.map { ($0.standIndex, $0) })
        // Another aircraft on the stand is another jet, even of the same
        // type and livery: reusing the entity would glide the newcomer in
        // from where the last one's pushback left off, with its dressing.
        for (index, current) in parked where wanted[index] == nil
            || wanted[index]!.aircraftID != current.occupant.aircraftID
            || wanted[index]!.category != current.occupant.category
            || wanted[index]!.livery != current.occupant.livery {
            current.entity.removeFromParent()
            jetLODs.removeAll { $0.root === current.entity }
            standDressing[index]?.removeFromParent()
            standDressing[index] = nil
            standCrowds[index] = nil
            pushbackTugs[index] = nil
            parked[index] = nil
            parkTargets[index] = nil
        }
        noteDepartures(snapshot)
        for (index, occupant) in wanted {
            let stand = layout.stands[index]
            let e: Entity
            if let existing = parked[index] {
                e = existing.entity
            } else {
                e = aircraftEntity(occupant.category, livery: occupant.livery)
                e.name = "aircraft-\(index)"
                // Tappable.
                let m = HubModels.metrics(occupant.category)
                e.components.set(CollisionComponent(shapes: [.generateBox(size: [m.length, m.radius * 3, m.span * 0.5])
                        .offsetBy(translation: [0, m.axisY, 0])]))
                root.addChild(e)
            }
            parked[index] = (e, occupant)
            place(e, at: stand, occupant: occupant)
            let previous = standDressing[index]?.name
            let signature = "\(occupant.stage?.rawValue ?? -1)-\(groundServices)-\(index == focus)"
            if previous != signature {
                standDressing[index]?.removeFromParent()
                let dressing = dress(stand, occupant: occupant, level: groundServices, focused: index == focus)
                dressing.name = signature
                root.addChild(dressing)
                standDressing[index] = dressing
                attachPushbackTug(to: e, index: index, occupant: occupant)
            }
        }
        if focus != focusStand || (focus.map { parked[$0]?.occupant.category } ?? nil) != pulseCategory {
            focusStand = focus
            rebuildFocusOverlays()
        }
        // A hub's departures leave in banks: the fan's lights go out in
        // waves together rather than each on its own clock.
        banked = snapshot.insights.transfers != nil
        updateRouteFan(snapshot.insights.routes)
        if !snapshot.upgrades.isEmpty {
            yard.apply(offers: snapshot.upgrades, livery: snapshot.livery)
        }
        yard.setHubStatus(snapshot.status.status, livery: snapshot.livery)
        setTransfers(snapshot.insights.transfers?.passengersToday)
        rebuildAnchors(snapshot)
    }

    // MARK: Transfer hall

    /// Connecting travellers walking the mezzanine pier to pier in the
    /// terminal cutaway (`HubLayout.transferWalk`), along a glowing lane:
    /// the transfer hall. Nil without a transfer centre.
    private var transferHall = Entity()
    private var transferCrowd: HubCrowd?
    private var transferBucket: Int?
    private var banked = false

    /// About one walker per eight connecting travellers today, from twelve
    /// to fifty (24 on a reduced-tier device or after a quality drop);
    /// rebuilt only when that count moves by a step. Shown with the hall, in
    /// the cutaway.
    private func setTransfers(_ passengers: Int?) {
        let most = reducedCrowds ? 24 : 50
        let bucket = passengers.map { min(most, max(12, $0 / 8)) / 4 * 4 }
        guard bucket != transferBucket else { return }
        transferBucket = bucket
        transferHall.children.removeAll()
        transferCrowd = nil
        guard let count = bucket, let walk = layout.transferWalk else { return }
        if transferHall.parent == nil {
            transferHall.isEnabled = showsInterior
            root.addChild(transferHall)
        }
        // The lane: a soft cyan strip the length of the walk, like the
        // boarding queue's.
        var lane = HubMeshBatch()
        let a = Self.f(walk.points[0]), b = Self.f(walk.points[walk.points.count - 1])
        let length = simd_distance(a, b)
        lane.plane(center: (a + b) / 2 + [0, 0.05, 0], width: length, depth: 3.2)
        if let mesh = lane.resource(name: "transferLane") {
            let e = ModelEntity(mesh: mesh, materials: [materials[.queueGlow]])
            e.components.set(HubMaterialTag(key: .queueGlow))
            transferHall.addChild(e)
        }
        // Two lanes of walkers, one each way, spread along the walk; every
        // other one pulls a suitcase (figure 0 carries one).
        let east = HubPath([walk.points[0] + HubVec(0, 0, 0.8), walk.points[walk.points.count - 1] + HubVec(0, 0, 0.8)])
        let west = HubPath([walk.points[0] + HubVec(0, 0, -0.8), walk.points[walk.points.count - 1] + HubVec(0, 0, -0.8)])
        var walkers: [HubCrowd.Walker] = []
        for k in 0..<count {
            let outbound = k % 2 == 0
            walkers.append(HubCrowd.Walker(
                figure: k % 4 == 0 ? 0 : (k % 4 == 2 ? 2 : 1), scale: 2, cloth: (k * 3 + 1) % 8, skin: k % 4,
                motion: .loop(outbound ? east : west, offset: Float(k) / Float(count),
                              speed: (outbound ? 1 : -1) * (2.2 + Float(k % 5) * 0.18))))
        }
        let crowd = HubCrowd(figures: crowdFigures, walkers: walkers, materials: materials, name: "transferCrowd")
        transferHall.addChild(crowd.entity)
        transferCrowd = crowd
    }

    private var pulseCategory: AircraftCategory?

    /// A player's jet that has just started its pushback floats up what it
    /// carries and what the tickets were worth.
    private func noteDepartures(_ snapshot: HubSnapshot) {
        var stages: [Int: HubTurnaroundStage] = [:]
        for occupant in snapshot.occupants where occupant.operatorKind == .player {
            guard let stage = occupant.stage else { continue }
            stages[occupant.standIndex] = stage
            guard let before = lastStages[occupant.standIndex], before < .pushback, stage >= .pushback,
                  let flight = occupant.flight, flight.passengers > 0 else { continue }
            let stand = layout.stands[occupant.standIndex]
            let m = HubModels.metrics(occupant.category)
            let fwd = SIMD3<Float>(Float(cos(stand.heading)), 0, Float(-sin(stand.heading)))
            let over = Self.f(stand.nose) - fwd * (m.length / 2 + 2) + [0, m.axisY + m.radius * 2, 0]
            let fare = snapshot.insights.routes.first { $0.routeID == occupant.routeID }?.fareCents ?? 0
            let revenue = fare > 0 ? "+" + Format.money(Money(cents: fare * Int64(flight.passengers))) : nil
            launchPopup(at: over, title: "\(flight.passengers) pax", detail: revenue)
        }
        lastStages = stages
    }

    /// Sends a figure floating up from `position` for 3.4 s (a departure's
    /// passengers and takings).
    func launchPopup(at position: SIMD3<Float>, title: String, detail: String?) {
        popupSerial += 1
        popups.append((popupSerial, position, title, detail, time))
    }

    private func place(_ e: Entity, at stand: HubStand, occupant: HubStandOccupant) {
        let m = HubModels.metrics(occupant.category)
        let fwd = SIMD3<Float>(Float(cos(stand.heading)), 0, Float(-sin(stand.heading)))
        var center = Self.f(stand.nose) - fwd * (m.length / 2 + 2)
        if occupant.stage == .pushback {
            center -= fwd * Float(occupant.stageProgress) * 24
        }
        // The snapshot moves a pushback in steps; the jet glides to each
        // new spot instead (`update`). A new arrival is placed outright.
        if parkTargets[stand.index] == nil { e.position = center }
        parkTargets[stand.index] = center
        e.orientation = simd_quatf(angle: Float(stand.heading), axis: [0, 1, 0])
    }

    private var parkTargets: [Int: SIMD3<Float>] = [:]
    /// The tug pushing each jet back, a child of the jet.
    private var pushbackTugs: [Int: Entity] = [:]

    /// During pushback the tug rides on the jet's nose — a child of the jet,
    /// in its own frame (+x forward, the nose `length / 2 + 2` ahead of its
    /// centre, as `place`) — so it backs out with the jet's glide instead of
    /// staying where the pushback began. Off again at any other stage.
    private func attachPushbackTug(to jet: Entity, index: Int, occupant: HubStandOccupant) {
        pushbackTugs[index]?.removeFromParent()
        pushbackTugs[index] = nil
        guard occupant.stage == .pushback else { return }
        let m = HubModels.metrics(occupant.category)
        let tug = vehicleEntity(.tug)
        tug.position = [m.length / 2 + 2 + 6, 0, 0]
        tug.orientation = simd_quatf(angle: .pi, axis: [0, 1, 0])
        jet.addChild(tug)
        pushbackTugs[index] = tug
    }

    /// Turnaround vehicles, crew and passengers around one stand. The
    /// vehicles and cones are merged into one batch per material; the crew
    /// and passengers walk, in one crowd per stand (`HubCrowd`).
    private func dress(_ stand: HubStand, occupant: HubStandOccupant, level: Int, focused: Bool) -> Entity {
        let group = Entity()
        var batch = HubStaticBatcher()
        var walkers: [HubCrowd.Walker] = []
        let m = HubModels.metrics(occupant.category)
        let fwd = SIMD3<Float>(Float(cos(stand.heading)), 0, Float(-sin(stand.heading)))
        let right = SIMD3<Float>(Float(cos(stand.heading - .pi / 2)), 0, Float(-sin(stand.heading - .pi / 2)))
        let nose = Self.f(stand.nose)
        let yaw = Float(stand.heading)
        func put(_ v: HubModels.Vehicle, _ p: SIMD3<Float>, _ angle: Float) {
            let slots = HubModels.slot(v)
            let at = HubMeshBatch.translation(p) * HubMeshBatch.yaw(angle)
            // Authored vehicles batch like procedural ones, unless a part keeps
            // its own material (then they stay an entity of their own).
            if models.hasAuthored(slots), !slots.contains(where: { models.library.raw($0) != nil }) {
                let e = models.make(slots, models.vehicle(v), materials: materials)
                e.position = p
                e.orientation = simd_quatf(angle: angle, axis: [0, 1, 0])
                group.addChild(e)
            } else {
                batch.add(models.rawVehicle(v), matrix: at)
            }
            let shadowLength: Float = (v == .bus || v == .baggageTrain) ? 13 : 8
            batch.add(models.rawBlob(), matrix: at * HubMeshBatch.scale(SIMD3<Float>(shadowLength, 1, 3.6)))
        }
        let stage = occupant.stage
        // The turnaround's vehicles, cones and crew stay round the jet until
        // it pushes back: at pushback it reverses about 24 m through where
        // they stood, so they are gone, and its tug moves with it
        // (`attachPushbackTug`).
        let busy = stage != nil && stage != .departed && stage != .pushback
        if busy {
            // Belt loader at the forward hold, baggage train behind it.
            put(.beltLoader, nose - fwd * (m.length * 0.22) + right * (m.radius + 3.2), yaw + .pi / 2 + 0.25)
            put(.baggageTrain, nose - fwd * (m.length * 0.38) + right * (m.radius + 10), yaw)
        } else if stage == nil {
            // Parked between rotations: tug at the nose, a van by the wing.
            put(.tug, nose + fwd * 5, yaw + .pi)
            put(.serviceVan, nose - fwd * (m.length * 0.5) + right * (m.span * 0.3 + 3), yaw)
        }
        if stage == .servicing || (stage == .boarding && level > 0) {
            put(.fuelTruck, nose - fwd * (m.length * 0.48) + right * (m.span * 0.28 + 2), yaw + .pi)
        }
        if stage == .servicing || stage == .deboarding {
            put(.cateringTruck, nose - fwd * (m.length * 0.78) + right * (m.radius + 4), yaw + .pi / 2)
        }
        if busy && (level > 0 || focused) {
            put(.serviceVan, nose - fwd * (m.length * 0.6) - right * (m.span * 0.45 + 4), yaw)
        }
        if level > 1 && busy {
            put(.tanker, nose - fwd * (m.length + 10) + right * 6, yaw + .pi / 2)
        }
        if stage == .boarding {
            put(.tug, nose + fwd * 6, yaw + .pi)
        }
        if !stand.hasBridge && busy {
            put(.bus, nose - fwd * (m.length * 0.3) - right * (m.radius + 12), yaw)
        }
        if busy {
            // Cones at the nose, the wingtips and the tail.
            let engineLine: SIMD3<Float> = nose - fwd * (m.length * 0.35)
            let conePositions: [SIMD3<Float>] = [nose + fwd * 2, engineLine + right * (m.span * 0.5 + 1),
                                                 engineLine - right * (m.span * 0.5 + 1), nose - fwd * (m.length + 2)]
            for p in conePositions {
                let at = HubMeshBatch.translation(p + [0, 0.1, 0])
                if models.hasAuthored(["cone"]) {
                    let c = models.make(["cone"], models.cone(), materials: materials)
                    c.position = p + [0, 0.1, 0]
                    group.addChild(c)
                } else {
                    batch.add(models.rawCone(), matrix: at)
                }
            }
            // Ground crew in hi-vis, pacing between the jobs round the jet:
            // the hold, the belt loader, the wing, the nose.
            for k in 0..<(focused ? 6 : 3) {
                let p = nose - fwd * (m.length * (0.18 + 0.12 * Float(k))) + right * (m.radius + 2 + Float(k % 2) * 3)
                let q = p - fwd * (4 + 2.5 * Float(k % 3)) + right * (k % 2 == 0 ? 1.5 : -1)
                walkers.append(HubCrowd.Walker(figure: 4, scale: 1.8, cloth: k % 8, skin: k % 4,
                                               motion: .pace(Self.path(p, q), offset: Float(k) * 0.37, speed: 2,
                                                             pause: 1.5 + Float(k % 3))))
            }
        }
        // Passengers on the walkway while boarding or deboarding: as many as
        // the flight has booked, in proportion — a full flight is a long queue.
        if stage == .boarding || stage == .deboarding {
            let booked = occupant.flight?.passengers ?? (focused ? 140 : 80)
            let count = focused ? min(26, max(6, booked / 7)) : min(10, max(3, booked / 16))
            // The queue runs from the door end outwards: boarding walks in.
            let speed: Float = stage == .boarding ? -2.4 : 2.4
            for k in 0..<count {
                walkers.append(HubCrowd.Walker(figure: k % 3 == 1 ? 2 : 0, scale: 1.8, cloth: (k * 3 + stand.index) % 8,
                                               skin: (k + stand.index) % 4,
                                               motion: .loop(stand.queue, offset: Float(k) / Float(count), speed: speed)))
            }
        }
        // A reduced-tier device, or one whose frames ran long, animates the
        // focused stand's people only (32 at most); the other stands' crew
        // and queues stand where they would start, merged into the stand's
        // batch, which costs nothing a frame.
        if reducedCrowds && !focused {
            for (k, walker) in walkers.enumerated() where walker.figure < crowdFigures.count {
                batch.add(crowdFigures[walker.figure], matrix: HubCrowd.startPose(walker, index: k)) { key in
                    switch key {
                    case .cloth: .cloth(walker.cloth)
                    case .skin: .skin(walker.skin)
                    default: key
                    }
                }
            }
            walkers.removeAll()
        }
        group.addChild(batch.entity(materials: materials, name: "stand\(stand.index)"))
        if !walkers.isEmpty {
            let crowd = HubCrowd(figures: crowdFigures, walkers: walkers, materials: materials,
                                 name: "standCrowd\(stand.index)")
            crowd.entity.isEnabled = !showsInterior
            group.addChild(crowd.entity)
            standCrowds[stand.index] = crowd
        } else {
            standCrowds[stand.index] = nil
        }
        return group
    }

    /// The figures every crowd draws from: passengers a–d, then the crew.
    private lazy var crowdFigures: [[(HubMaterialKey, HubMeshBatch)]] =
        (0..<4).map { self.models.rawPerson($0, crew: false) } + [self.models.rawPerson(0, crew: true)]

    private static func path(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> HubPath {
        HubPath([HubVec(Double(a.x), Double(a.y), Double(a.z)), HubVec(Double(b.x), Double(b.y), Double(b.z))])
    }

    // MARK: Focus overlays

    private func rebuildFocusOverlays() {
        overlays.children.removeAll()
        pulse.removeAll()
        ringSteps.removeAll()
        ringFallbackSteps.removeAll()
        pulseCategory = nil
        guard let index = focusStand, index < layout.stands.count else { return }
        let stand = layout.stands[index]
        // Pink safety outline.
        let outline = stand.safetyOutline.map(Self.f)
        var lines = HubMeshBatch()
        for (a, b) in zip(outline, outline.dropFirst()) {
            let mid = (a + b) / 2, d = b - a
            lines.box(center: [mid.x, 0.12, mid.z], size: [simd_length(d) + 0.5, 0.05, 0.6], yaw: atan2(-d.z, d.x))
        }
        if let mesh = lines.resource(name: "outline") {
            let e = ModelEntity(mesh: mesh, materials: [materials[.safety]])
            e.components.set(HubMaterialTag(key: .safety))
            overlays.addChild(e)
        }
        // Cyan queue glow under the walkway, in every shot.
        var strip = HubMeshBatch()
        let q = stand.queue.points.map(Self.f)
        for (a, b) in zip(q, q.dropFirst()) {
            let mid = (a + b) / 2, d = b - a
            strip.plane(center: [mid.x, 0.3, mid.z], width: simd_length(d) + 2, depth: 3.6, yaw: atan2(-d.z, d.x))
        }
        if let mesh = strip.resource(name: "queue") {
            let e = ModelEntity(mesh: mesh, materials: [materials[.queueGlow]])
            e.components.set(HubMaterialTag(key: .queueGlow))
            overlays.addChild(e)
        }
        // Pulse rings round the engine on the camera's side (reference
        // shot B): the side away from the terminal, as `HubLayout.frame`.
        let right = HubVec(cos(stand.heading - .pi / 2), 0, -sin(stand.heading - .pi / 2))
        let category = parked[index]?.occupant.category ?? stand.maxCategory
        pulseCategory = parked[index]?.occupant.category
        pulseEngine = HubModels.enginePosition(category, right: right.z < -1e-6)
        for _ in 0..<4 {
            let ring = entity(models.ring())
            ring.components.set(OpacityComponent(opacity: 0))
            overlays.addChild(ring)
            pulse.append(ring)
        }
        ringSteps = Array(repeating: -1, count: pulse.count)
        ringFallbackSteps = ringSteps
    }

    /// The scene repainted every material for the time of day, the rings'
    /// additive glow with it: set it again on the next frame.
    func repainted() {
        for k in ringSteps.indices { ringSteps[k] = -1 }
    }

    // MARK: Anchors

    private var lastSnapshot: HubSnapshot?

    private func rebuildAnchors(_ snapshot: HubSnapshot) {
        lastSnapshot = snapshot
        var list: [HubAnchor] = []
        if let index = focusStand, let current = parked[index] {
            let m = HubModels.metrics(current.occupant.category)
            list.append(HubAnchor(id: "callout", position: current.entity.position + [0, m.axisY + m.radius + 9, 0], kind: .callout))
        }
        // Terminal hotspots (visible in the cutaway).
        let labels = ["Security", "Check-in", "Retail"]
        for (k, spot) in layout.interior.hotspots.prefix(3).enumerated() {
            list.append(HubAnchor(id: "hot\(k)", position: Self.f(spot.position) + [0, 7, 0],
                                  kind: .pin(labels[k % labels.count])))
        }
        // District service stops.
        let stops = [("Maintenance", "wrench.and.screwdriver.fill"), ("Crew pickup", "person.2.fill"),
                     ("Waste pickup", "trash.fill")]
        for (k, stop) in layout.serviceStops.enumerated() {
            list.append(HubAnchor(id: "stop\(k)", position: Self.f(stop) + [0, 12, 0],
                                  kind: .pill(stops[k % stops.count].0, systemImage: stops[k % stops.count].1)))
        }
        // The player's stands, tagged over their jets.
        for occupant in snapshot.occupants where occupant.operatorKind == .player {
            guard parked[occupant.standIndex] != nil else { continue }
            let m = HubModels.metrics(occupant.category)
            let stage = occupant.stage
            let delayed = (occupant.flight?.delayMinutes ?? 0) > 0
            let tone: HubTone = delayed ? .warn : stage == .boarding || stage == .pushback ? .accent : .good
            let tag = HubStandTag(standIndex: occupant.standIndex, gate: occupant.gate,
                                  code: occupant.flight?.code ?? occupant.registration,
                                  stage: delayed ? "+\(occupant.flight?.delayMinutes ?? 0)m" : stage?.title ?? "Parked",
                                  systemImage: Self.symbol(stage), tone: tone,
                                  passengers: occupant.flight?.passengers, seats: occupant.flight?.seats)
            // Over the stand itself, not the jet: a pushback must not drag
            // the label across the screen.
            let stand = layout.stands[occupant.standIndex]
            let fwd = SIMD3<Float>(Float(cos(stand.heading)), 0, Float(-sin(stand.heading)))
            let above = Self.f(stand.nose) - fwd * (m.length / 2 + 2)
            list.append(HubAnchor(id: "tag\(occupant.standIndex)", position: above + [0, m.axisY + m.radius * 2 + 12, 0],
                                  kind: .tag(tag)))
        }
        // The terminal's passengers and how busy it is; the runways'
        // movements and slot use.
        let kpis = snapshot.kpis
        let t = layout.terminal
        let busy = Int((kpis.terminalLoad * 100).rounded())
        list.append(HubAnchor(id: "stat-terminal", position: [Float(t.center.x), Float(HubLayout.terminalRoofTop) + 30, Float(t.center.z)],
                              kind: .stat(HubStatTag(systemImage: "person.3.fill", title: "Terminal", value: "\(kpis.passengersToday.formatted()) pax today",
                                                     detail: "\(busy)% busy", progress: kpis.terminalLoad,
                                                     tone: kpis.terminalLoad > 0.85 ? .warn : .accent))))
        if let runway = layout.runways.first {
            let mid = (Self.f(runway.thresholdA) + Self.f(runway.thresholdB)) / 2
            let use = Int((kpis.slotUse * 100).rounded())
            list.append(HubAnchor(id: "stat-runway", position: mid + [0, 26, 0],
                                  kind: .stat(HubStatTag(systemImage: "airplane", title: "Runway",
                                                         value: "\(Int(snapshot.movementsPerHour.rounded())) movements/h",
                                                         detail: "\(use)% of slots", progress: kpis.slotUse,
                                                         tone: kpis.slotUse > 0.9 ? .warn : .good))))
        }
        // The player's facility sites: what stands there and what is next.
        for offer in snapshot.upgrades {
            guard let site = layout.site(offer.kind) else { continue }
            let next: String
            if let build = offer.construction {
                let days = build.daysLeft == 1 ? "1 day" : "\(build.daysLeft) days"
                next = "\(build.stage.title) · \(Int((build.progress * 100).rounded()))% · \(days)"
            } else if let era = offer.lockedUntil {
                next = "\(EraNames.title(era)) era"
            } else if let n = offer.next {
                next = offer.blocked == nil ? "\(n.levelName) · \(Format.money(Money(cents: n.installationCents)))"
                                            : "\(n.levelName) · locked"
            } else {
                next = "Fully built"
            }
            let title = offer.construction?.buildingName ?? (offer.level == 0 ? offer.title : offer.buildingName)
            let tag = HubFacilityTag(kind: offer.kind, title: title, levelName: offer.levelName, next: next,
                                     canUpgrade: offer.canUpgrade, maxed: offer.next == nil && offer.construction == nil,
                                     building: offer.isBuilding || yard.isRevealing(offer.kind),
                                     progress: offer.construction?.progress, locked: offer.isLocked)
            let top = HubFacilityYard.tagHeight(offer) + 9
            list.append(HubAnchor(id: "site-\(offer.kind.rawValue)", position: Self.f(site.center) + [0, top, 0],
                                  kind: .facility(tag)))
        }
        // The busiest routes, and the highlighted one, labelled part-way out.
        let ranked = routeArcs.enumerated().sorted {
            $0.element.link.dailyRoundTrips != $1.element.link.dailyRoundTrips
                ? $0.element.link.dailyRoundTrips > $1.element.link.dailyRoundTrips : $0.offset < $1.offset
        }
        for (rank, item) in ranked.enumerated() {
            let link = item.element.link
            let highlighted = link.routeID == highlightedRoute
            guard rank < 8 || highlighted else { continue }
            let load = link.loadFactor.map { "\(Int(($0 * 100).rounded()))%" } ?? "new"
            let tag = HubRouteTag(routeID: link.routeID, code: link.other.raw,
                                  detail: "\(load) · \(link.dailyRoundTrips)/day", band: Self.band(link.loadFactor),
                                  highlighted: highlighted)
            let points = item.element.points
            list.append(HubAnchor(id: "route\(link.routeID.raw)", position: points[points.count * 3 / 10] + [0, 8, 0],
                                  kind: .route(tag)))
        }
        snapshotAnchors = list
        anchorsRevision &+= 1
    }

    private static func symbol(_ stage: HubTurnaroundStage?) -> String {
        switch stage {
        case .deboarding: "figure.walk.departure"
        case .servicing: "fuelpump.fill"
        case .boarding: "figure.walk.arrival"
        case .pushback: "arrow.uturn.backward"
        case .departed: "airplane.departure"
        case nil: "parkingsign"
        }
    }

    /// Load-factor band: 0 no flights yet, 1 full (≥ 75 %), 2 fair, 3 thin
    /// (below 55 %, where the alerts start).
    static func band(_ loadFactor: Double?) -> Int {
        guard let lf = loadFactor else { return 0 }
        return lf >= 0.75 ? 1 : lf >= 0.55 ? 2 : 3
    }

    // MARK: Route fan

    /// The player's routes as arcs leaving the terminal on their real
    /// bearings (north up the screen), coloured by how full they fly, with
    /// a light for each daily round trip running out and back along them.
    private func updateRouteFan(_ links: [HubRouteLink]) {
        lastLinks = links
        var hasher = Hasher()
        hasher.combine(links.count)
        for link in links {
            hasher.combine(link.routeID.raw)
            hasher.combine(Self.band(link.loadFactor))
            hasher.combine(link.dailyRoundTrips)
        }
        hasher.combine(highlightedRoute?.raw ?? -1)
        hasher.combine(banked)
        let signature = hasher.finalize()
        guard signature != routeSignature else { return }
        routeSignature = signature
        routeFan.children.removeAll()
        routePulses.removeAll()
        routeArcs.removeAll()
        guard !links.isEmpty else { return }
        let t = layout.terminal
        let start = SIMD3<Float>(Float(t.center.x), 26, Float(t.center.z))
        let reach = Float(min(1_800, max(900, max(layout.bounds.width, layout.bounds.depth) * 0.45)))
        // Lights on the sixteen busiest routes and the highlighted one: four
        // a route over a big network would be hundreds of moving entities.
        let lit = Set(links.enumerated().sorted {
            $0.element.dailyRoundTrips != $1.element.dailyRoundTrips
                ? $0.element.dailyRoundTrips > $1.element.dailyRoundTrips : $0.offset < $1.offset
        }.prefix(16).map(\.element.routeID))
        var batches: [HubMaterialKey: HubMeshBatch] = [:]
        for link in links {
            let bearing = Float(link.bearing * .pi / 180)
            let dir = SIMD3<Float>(sin(bearing), 0, -cos(bearing))
            // Longer routes reach a little further out and climb higher.
            let length = reach * (0.75 + 0.25 * min(1, Float(link.distanceKm) / 6_000))
            // High and light: the arcs climb away like departures and end
            // in the air, so they never lie across the landside.
            let end = start + dir * length + [0, length * 0.1, 0]
            let control = start + dir * (length * 0.45) + [0, length * 0.55, 0]
            var points: [SIMD3<Float>] = []
            for i in 0...32 {
                let u = Float(i) / 32
                let a = (1 - u) * (1 - u), b = 2 * (1 - u) * u, c = u * u
                points.append(start * a + control * b + end * c)
            }
            let highlighted = link.routeID == highlightedRoute
            let key: HubMaterialKey = highlighted ? .routePulse : .routeArc(Self.band(link.loadFactor))
            var batch = batches.removeValue(forKey: key) ?? HubMeshBatch()
            Self.tube(&batch, points, thickness: highlighted ? 3.2 : 1.5)
            batches[key] = batch
            let arc = routeArcs.count
            routeArcs.append((link, points))
            let count = lit.contains(link.routeID) || highlighted ? max(1, min(4, link.dailyRoundTrips)) : 0
            for k in 0..<count {
                guard let mesh = pulseMesh else { break }
                let e = ModelEntity(mesh: mesh, materials: [materials[.routePulse]])
                e.components.set(HubMaterialTag(key: .routePulse))
                e.scale = SIMD3<Float>(repeating: highlighted ? 3.4 : 2.3)
                routeFan.addChild(e)
                // At a hub the lights leave in banks: every route's on one
                // clock, in waves a third of a cycle apart, so the departures
                // read as the waves of a banked schedule.
                let offset = banked ? Float(k % 3) / 3 : Float(k) / Float(count) + Float(arc) * 0.137
                routePulses.append(RoutePulse(entity: e, arc: arc, offset: offset,
                                              speed: banked ? 1 / 11 : 1 / (7 + length / 300), outbound: k % 2 == 0))
            }
        }
        for (key, batch) in batches {
            guard let mesh = batch.resource(name: "routeFan") else { continue }
            let e = ModelEntity(mesh: mesh, materials: [materials[key]])
            e.components.set(HubMaterialTag(key: key))
            routeFan.addChild(e)
        }
        routeFan.setCastsShadows(false)
    }

    private lazy var pulseMesh: MeshResource? = {
        var b = HubMeshBatch()
        b.sphere(center: .zero, radius: 1, segments: 12, rings: 8)
        return b.resource(name: "routePulse")
    }()

    /// A square tube through `points`, one box per segment, each turned
    /// to its segment.
    private static func tube(_ batch: inout HubMeshBatch, _ points: [SIMD3<Float>], thickness t: Float) {
        for (a, b) in zip(points, points.dropFirst()) {
            let d = b - a
            let length = simd_length(d)
            guard length > 0.01 else { continue }
            let turn = simd_quatf(from: [1, 0, 0], to: d / length)
            batch.transform = HubMeshBatch.translation((a + b) / 2) * simd_float4x4(turn)
            batch.box(center: [0, -t / 2, 0], size: [length + t * 0.5, t, t], bottom: true)
        }
        batch.transform = matrix_identity_float4x4
    }

    private static func sample(_ points: [SIMD3<Float>], _ u: Float) -> SIMD3<Float> {
        let x = max(0, min(1, u)) * Float(points.count - 1)
        let i = min(points.count - 2, Int(x))
        let f = x - Float(i)
        return points[i] + (points[i + 1] - points[i]) * f
    }

    // MARK: Ambient traffic

    /// A jet of the circuit: no draw in the sun's shadow pass. It is in the
    /// air or far down the runway most of the time, and on the ground its
    /// blob shadow goes with it.
    private func ambientJet(_ category: AircraftCategory, livery: Livery) -> Entity {
        let e = aircraftEntity(category, livery: livery)
        e.setCastsShadows(false)
        return e
    }

    private func buildAmbientTraffic() {
        guard let runway = layout.runways.first,
              let taxi = layout.pieces.first(where: { $0.kind == .taxiway && $0.variant == 0 }) else { return }
        let rwZ = runway.thresholdA.z, taxiZ = taxi.center.z
        let west = runway.thresholdA.x, east = runway.thresholdB.x
        // The airfield circuit: approach from the west, touch down, roll
        // out, turn off onto the taxiway, taxi back west, line up and take
        // off east. Three jets spaced round it; they fade in and out far
        // out in the sky where the loop restarts.
        let circuit = HubPath([
            HubVec(west - 1_600, 460, rwZ), HubVec(west - 500, 150, rwZ), HubVec(west + 140, 0, rwZ),
            HubVec(east - 160, 0, rwZ), HubVec(east - 60, 0, (rwZ + taxiZ) / 2), HubVec(east - 60, 0, taxiZ),
            HubVec(west + 60, 0, taxiZ), HubVec(west + 60, 0, (rwZ + taxiZ) / 2), HubVec(west + 90, 0, rwZ),
            HubVec(east - 260, 0, rwZ), HubVec(east + 500, 160, rwZ), HubVec(east + 2_600, 900, rwZ),
        ])
        // Approach, flare, roll-out braking, turn off, taxi, line up,
        // take-off roll, rotate, climb.
        let speeds: [Float] = [78, 64, 30, 9, 9, 10, 9, 7, 58, 82, 92]
        let categories: [AircraftCategory] = [.narrowbody, .widebody, .regionalJet]
        let liveries: [Livery] = [.slate, .crimson, .teal]
        let lap = Float(circuit.length)
        for k in 0..<3 {
            let e = ambientJet(categories[k], livery: liveries[k])
            traffic.addChild(e)
            movers.append(HubMover(entity: e, path: circuit, speeds: speeds, start: Float(k) * lap / 3,
                                   style: .air, corner: 45))
        }
        // Second runway gets departures only.
        if layout.runways.count > 1 {
            let r2 = layout.runways[1]
            let dep = HubPath([HubVec(r2.thresholdA.x + 60, 0, r2.thresholdA.z), HubVec(r2.thresholdB.x - 200, 0, r2.thresholdA.z),
                               HubVec(r2.thresholdB.x + 600, 260, r2.thresholdA.z),
                               HubVec(r2.thresholdB.x + 2_600, 900, r2.thresholdA.z)])
            let e = ambientJet(.largeWidebody, livery: .gold)
            traffic.addChild(e)
            movers.append(HubMover(entity: e, path: dep, speeds: [55, 80, 92], start: 400, style: .air))
        }
        // A departure that turns out over the district, so the residential
        // shot has a jet crossing its airside edge (reference shot D).
        if let stop = layout.serviceStops.first {
            let out = HubPath([
                HubVec(west + 60, 0, rwZ), HubVec(east - 420, 0, rwZ), HubVec(east - 120, 70, rwZ),
                HubVec(east + 260, 190, rwZ + 260), HubVec(stop.x + 260, 260, stop.z - 220),
                HubVec(stop.x + 1_600, 760, stop.z + 1_400),
            ])
            let e = ambientJet(.narrowbody, livery: .azure)
            traffic.addChild(e)
            movers.append(HubMover(entity: e, path: out, speeds: [45, 70, 78, 82, 92], start: Float(out.length) * 0.55,
                                   style: .air, corner: 120))
        }
    }

    /// Tugs, baggage trains, vans, bowsers and buses circulating on the
    /// apron's service roads — two-way loops with U-turns at the ends, so
    /// nothing ever reverses or pops (reference shot A: ~25 vehicles).
    private func buildApronTraffic() {
        let kinds: [HubModels.Vehicle] = [.baggageTrain, .serviceVan, .fuelTruck, .tug, .cateringTruck, .bus]
        let liveries: [Livery] = [.azure, .teal, .slate]
        var k = 0
        for lane in layout.serviceLanes {
            let loop = lane.roundTrip(lane: 2.4)
            let count = max(2, min(6, Int(lane.length / 45)))
            for i in 0..<count {
                let v = kinds[k % kinds.count]
                let e = vehicleEntity(v) { key in
                    key == .livery(.azure) ? .livery(liveries[k % 3]) : key
                }
                traffic.addChild(e)
                let cruise: Float = v == .baggageTrain || v == .tug ? 5 : 7
                movers.append(HubMover(entity: e, path: loop, speeds: [cruise + Float(k % 3) * 0.6],
                                       start: Float(i) / Float(count) * Float(loop.length) + Float(k * 13 % 40)))
                k += 1
            }
        }
    }

    private func buildLandsideTraffic() {
        let kerbZ = layout.terminal.maxZ + 16
        let roads = layout.pieces.filter { $0.kind == .road && max($0.size.x, $0.size.z) > 300 }
        var k = 0
        for road in roads {
            let alongX = road.size.x >= road.size.z
            let half = (alongX ? road.size.x : road.size.z) / 2 - 12
            let atKerb = alongX && abs(road.center.z - kerbZ) < 1
            let a = alongX ? HubVec(road.center.x - half, 0.12, road.center.z) : HubVec(road.center.x, 0.12, road.center.z - half)
            let b = alongX ? HubVec(road.center.x + half, 0.12, road.center.z) : HubVec(road.center.x, 0.12, road.center.z + half)
            // Both directions as one loop, keeping right.
            let loop = HubPath([a, b]).roundTrip(lane: 3.2)
            let count = atKerb ? 5 : 2 * (Int(half / 220) + 1)
            for i in 0..<count {
                let colour = k
                // The kerb gets buses and taxis; streets get cars and vans.
                let kind: HubModels.Vehicle = atKerb ? (i % 3 == 0 ? .bus : .car) : (i % 5 == 0 ? .serviceVan : .car)
                let car = vehicleEntity(kind) { key in
                    key == .cloth(0) ? .cloth(atKerb ? 3 : [0, 1, 5, 6, 7, 3][colour % 6]) : key
                }
                traffic.addChild(car)
                let cruise: Float = atKerb ? 6 : 13 + Float(k % 4) * 1.5
                movers.append(HubMover(entity: car, path: loop, speeds: [cruise],
                                       start: Float(i) * Float(loop.length) / Float(count) + Float(k * 37 % 90)))
                k += 1
            }
        }
        // The service cart towing its tank trailer round the district's
        // streets past the first stop's gate (reference shot D): one loop,
        // the trailer a few metres behind on the same path.
        let stop = layout.serviceStops.first ?? layout.focus.district
        let near = layout.serviceRoute.points.filter { $0.distance(to: stop) < 160 }.map { HubVec($0.x, 0, $0.z) }
        let street = near.count >= 2 ? HubPath(near) : layout.serviceRoute
        let loop = street.rounded(radius: 6).roundTrip(lane: 1.6)
        for (i, v) in [HubModels.Vehicle.golfCart, .tanker].enumerated() {
            // The cart tows the small tank trailer; elsewhere a tanker is a bowser.
            let e = vehicleEntity(v, slots: v == .tanker ? ["vehicle_tankTrailer", "vehicle_fuelTruck"] : nil)
            traffic.addChild(e)
            movers.append(HubMover(entity: e, path: loop, speeds: [4.5],
                                   start: Float(loop.length) * 0.2 - Float(i) * 6.5, corner: 4))
        }
    }

    /// The district's service route: a raised glowing ribbon with rounded
    /// joints and a soft halo on the road (reference shot D).
    private func buildRouteLine() {
        var core = HubMeshBatch(), halo = HubMeshBatch()
        let points = layout.serviceRoute.points.map(Self.f)
        for (a, b) in zip(points, points.dropFirst()) {
            let mid = (a + b) / 2, d = b - a
            let length = simd_length(SIMD3(d.x, 0, d.z))
            guard length > 0.01 else { continue }
            let yaw = atan2(-d.z, d.x)
            core.roundedBox(center: [mid.x, 0.16, mid.z], size: [length, 0.22, 0.8], yaw: yaw, bevel: 0.1)
            halo.plane(center: [mid.x, 0.3, mid.z], width: length + 1.5, depth: 4.6, yaw: yaw)
        }
        for p in points {
            core.cylinder(base: [p.x, 0.16, p.z], radius: 0.4, height: 0.22, segments: 12)
        }
        for (mesh, key) in [(core.resource(name: "route"), HubMaterialKey.routeGlow),
                            (halo.resource(name: "routeHalo"), HubMaterialKey.queueGlow)] {
            guard let mesh else { continue }
            let e = ModelEntity(mesh: mesh, materials: [materials[key]])
            e.components.set(HubMaterialTag(key: key))
            routeLine.addChild(e)
        }
    }

    // MARK: Interior crowd

    func populateInterior(load: Double) {
        interiorCrowd.children.removeAll()
        hallCrowd = nil
        var jitter = SplitMix(seed: 7)
        // ~34 people per bay of the hall at a quiet hour, ~84 when full —
        // the reference's hall holds about 28 in one bay's worth of floor.
        // A reduced-tier device (or one whose frames ran long) draws fewer
        // and animates at most 40 of them.
        let small = reducedCrowds
        let bays = max(1, layout.interior.bays)
        let count = min(small ? 180 : 300, bays * (34 + Int(50 * load)))
        let hotspots = layout.interior.hotspots
        guard !hotspots.isEmpty else { return }
        let total = hotspots.reduce(0) { $0 + $1.weight }
        var batch = HubStaticBatcher()
        let authored = models.hasAuthored(HubModels.personSlots(0, crew: false))
        // About two in five are on their way somewhere — kiosk to security,
        // security to the shops, the shops to the gates — and the rest
        // queue, browse and wait where they are.
        let walking = min(small ? 40 : 110, count * 2 / 5)
        // The standing figures merge into one batch, but every triangle is
        // still drawn: authored people are about a thousand each, and 190 of
        // them would take most of the terminal shot's 250 k budget
        // (docs/HUB_HANDOFF.md). Capped at about 150 k.
        let perFigure = max(1, models.rawPerson(0, crew: false).reduce(0) { $0 + $1.1.triangleCount })
        let standing = min(count - walking, 150_000 / perFigure)
        let spots = hotspots.map { SIMD3<Float>(Float($0.position.x), 1.7, Float($0.position.z)) }
        var walkers: [HubCrowd.Walker] = []
        for k in 0..<walking {
            walkers.append(HubCrowd.Walker(figure: k % 2 == 0 ? 0 : 2, scale: 2, cloth: (k * 5) % 8, skin: k % 4,
                                           motion: .wander(spots, spread: 9, speed: 2.6 + Float(k % 5) * 0.15, seed: 11)))
        }
        if !walkers.isEmpty {
            let crowd = HubCrowd(figures: crowdFigures, walkers: walkers, materials: materials, name: "hallCrowd")
            interiorCrowd.addChild(crowd.entity)
            hallCrowd = crowd
        } else {
            hallCrowd = nil
        }
        for k in walking..<(walking + standing) {
            var pick = jitter.unit() * total
            var spot = hotspots[0]
            for h in hotspots {
                pick -= h.weight
                if pick <= 0 { spot = h; break }
            }
            let spread = 5 + 8 * spot.weight
            let at = SIMD3<Float>(Float(spot.position.x + (jitter.unit() - 0.5) * spread * 2), 1.7,
                                  Float(spot.position.z + (jitter.unit() - 0.5) * spread))
            let yaw = Float(jitter.unit() * 6.28)
            let remap: (HubMaterialKey) -> HubMaterialKey = { key in
                switch key {
                case .cloth: .cloth(k % 8)
                case .skin: .skin(k % 4)
                default: key
                }
            }
            // Authored figures merge into the batch too: up to 300 people stay
            // one draw per material instead of 300 entities.
            let placed = HubMeshBatch.translation(at) * HubMeshBatch.yaw(yaw) * HubMeshBatch.scale([2, 2, 2])
            batch.add(models.rawPerson(k, crew: false), matrix: placed, remap: remap)
            // Every third traveller pulls a suitcase (authored figures carry their own).
            if k % 3 == 0 && !authored {
                batch.add(models.rawLuggage(), matrix: placed * HubMeshBatch.translation([0.05, 0, 0.45])) { key in
                    key == .cloth(1) ? .cloth([1, 4, 6, 3][k % 4]) : key
                }
            }
        }
        interiorCrowd.addChild(batch.entity(materials: materials, name: "crowd"))
    }

    // MARK: Frame

    func update(_ dt: Float) {
        time += dt
        // A finished construction changes its site's tag at once, not at
        // the next snapshot (which, paused, may be a long way off).
        if yard.update(dt), let snapshot = lastSnapshot { rebuildAnchors(snapshot) }
        // Every mover is traffic: with the layer off they wait where they
        // are instead of driving round unseen.
        if showsTraffic {
            for mover in movers { mover.step(dt) }
        }
        // Near jets in full, far ones procedural; a few times a second is
        // plenty, with a margin either side so a jet on the line does not
        // flicker between the two.
        lodFrame &+= 1
        if lodFrame % 6 == 0 {
            for lod in jetLODs {
                let d = simd_distance_squared(lod.root.position, cameraPosition)
                let far = lod.far ? d > 850 * 850 : d > 950 * 950
                guard far != lod.far else { continue }
                lod.far = far
                lod.high.isEnabled = !far
                lod.low.isEnabled = far
            }
        }
        // Parked jets glide to where the snapshot puts them (pushback).
        for (index, target) in parkTargets {
            guard let e = parked[index]?.entity else { continue }
            let gap = target - e.position
            if simd_length_squared(gap) > 0.0001 {
                e.position += gap * min(1, dt * 1.8)
            }
        }
        // People walking: queues to the door, crew round the jets, the hall.
        // After a quality drop, re-posed every third frame at most.
        let detail = lowCPU ? max(3, crowdDetail) : crowdDetail
        for crowd in standCrowds.values { crowd.update(dt, detail: detail) }
        hallCrowd?.update(dt, detail: lowCPU ? 3 : 1)
        transferCrowd?.update(dt, detail: lowCPU ? 3 : 1)
        if !popups.isEmpty {
            popups.removeAll { time - $0.born > 3.4 }
            // The last one gone: the labels drop it.
            if popups.isEmpty { anchorsRevision &+= 1 }
        }
        // Route lights run out along their arcs and back, easing in and
        // out of the terminal and fading at both ends.
        if showsRouteFan {
            for i in routePulses.indices {
                let pulse = routePulses[i]
                let points = routeArcs[pulse.arc].points
                var u = (pulse.offset + time * pulse.speed).truncatingRemainder(dividingBy: 1)
                if u < 0 { u += 1 }
                let eased = u * u * (3 - 2 * u) * 0.35 + u * 0.65
                pulse.entity.position = Self.sample(points, pulse.outbound ? eased : 1 - eased)
                let edge = min(u, 1 - u)
                let opacity = min(1, edge / 0.08)
                // Most of a light's run is in full view: no new component
                // each frame for an opacity that has not changed.
                if opacity < 1 || pulse.opacity < 1 {
                    pulse.entity.components.set(OpacityComponent(opacity: opacity))
                    routePulses[i].opacity = opacity
                }
            }
        }
        // Pulse rings round the focused jet's engine: stacked, tilted,
        // growing with an ease-out and fading as they go (reference shot B).
        if let index = focusStand, let current = parked[index] {
            let engine = current.entity.convert(position: pulseEngine, to: nil)
            let tilt = current.entity.orientation * simd_quatf(angle: 0.16, axis: [1, 0, 0])
            for (k, ring) in pulse.enumerated() {
                let phase = (time * 0.4 + Float(k) / Float(pulse.count)).truncatingRemainder(dividingBy: 1)
                let eased = 1 - (1 - phase) * (1 - phase) * (1 - phase)
                let size = 3 + 9 * eased
                ring.position = engine + [0, Float(k) * 0.5 - 0.3, 0]
                ring.orientation = tilt
                ring.scale = [size, 1, size]
                let fadeIn = min(1, phase / 0.12)
                let fade = fadeIn * (1 - phase) * (1 - phase) * 1.4
                if materials.additive != nil {
                    // Additive: brighten where rings overlap; fade by
                    // darkening. The material changes only when the ring's
                    // brightness reaches another of the cached steps.
                    let step = HubMaterials.pulseStep(fade)
                    guard k < ringSteps.count, step != ringSteps[k],
                          let glow = materials.additivePulse(brightness: fade) else { continue }
                    if ringSteps[k] < 0 { ring.components.set(OpacityComponent(opacity: 1)) }
                    ringSteps[k] = step
                    for part in ring.children {
                        guard var model = part.components[ModelComponent.self] else { continue }
                        model.materials = [glow]
                        part.components.set(model)
                    }
                } else {
                    let step = HubMaterials.pulseStep(fade)
                    guard k < ringFallbackSteps.count, step != ringFallbackSteps[k] else { continue }
                    ringFallbackSteps[k] = step
                    ring.components.set(OpacityComponent(opacity: Float(step) / 31))
                }
            }
        }
    }
}

/// Deterministic jitter for the app layer (crowds).
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
