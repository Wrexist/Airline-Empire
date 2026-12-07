import RealityKit
import UIKit
import simd
import AirlineEmpireCore

/// Groups the static scene is split into, so modes can show and hide them
/// (the terminal cutaway hides the shell and shows the interior).
enum HubLayer: String, CaseIterable {
    case ground, markings, airside, terminalShell, terminalRoof, landside, nature, interior, shadows, lamps
}

/// Turns a `HubLayout` into static RealityKit geometry
/// (docs/HUB_VIEW_3D.md §5). Repeated pieces are batched per layer and
/// material; only the gate signs (text) are separate entities.
@available(iOS 18.0, *)
@MainActor
struct HubSceneBuilder {
    let layout: HubLayout
    let materials: HubMaterials

    private var batches: [HubLayer: [HubMaterialKey: HubMeshBatch]] = [:]
    private var extras: [(HubLayer, Entity)] = []
    /// Each authored model's bounds in its own frame (`modelBounds`).
    private var boundsCache: [String: (lo: SIMD3<Float>, hi: SIMD3<Float>)] = [:]

    let library: HubAssetLibrary?

    init(layout: HubLayout, materials: HubMaterials, library: HubAssetLibrary? = nil) {
        self.layout = layout
        self.materials = materials
        self.library = library
    }

    // MARK: Authored models (docs/HUB_MODEL_LIST.md)

    /// How an authored model stands in for a piece: which files, which way
    /// its +X front should face, and how it is fitted to the footprint.
    private enum Fit { case footprint, height, none, stretchX }

    private func authored(_ p: HubPiece) -> (slots: [String], yaw: Float, fit: Fit, layer: HubLayer)? {
        // A building's authored front is +X; these turn it to face where the
        // layout needs it (north = apron, south = street).
        let faceNorth: Float = .pi / 2, faceSouth: Float = -.pi / 2
        switch p.kind {
        case .tree:
            let base = ["tree_round", "tree_tall", "tree_small"][p.variant % 3]
            return ([base, "tree_round"], 0, .height, .nature)
        case .house:
            let variants = ["house_villa", "house_villa_b", "house_villa_c"]
            let first = variants[p.variant % 3]
            return ([first] + variants.filter { $0 != first }, faceSouth, .footprint, .landside)
        case .gardenWall: return (["house_garden"], faceSouth, .footprint, .landside)
        case .pool: return (["pool"], 0, .footprint, .landside)
        case .hangar: return (["hangar"], faceNorth, .footprint, .airside)
        case .controlTower: return (["controlTower"], faceSouth, .height, .airside)
        case .cargoShed: return (["cargoShed"], faceNorth, .footprint, .airside)
        case .fuelTank: return (["fuelTank"], 0, .footprint, .airside)
        case .officeBlock:
            return (p.variant >= 4 ? ["midrise_apartment", "office_low"] : ["office_low", "midrise_apartment"],
                    faceSouth, .footprint, .landside)
        case .jetBridge: return (["jetBridge"], 0, .stretchX, .airside)
        case .gateSign: return (["gateSign"], 0.61, .none, .airside)
        case .terminalHall: return (["terminal_hall"], faceSouth, .footprint, .airside)
        // A bay is 4.6 m along z; the authored car is long along +X.
        case .parkedCar: return (["vehicle_car_sedan", "vehicle_car_suv"], .pi / 2, .none, .landside)
        case .kiosk: return (["kiosk_selfService"], faceSouth, .none, .interior)
        case .checkInDesk: return (["checkInDesk"], faceSouth, .none, .interior)
        case .securityLane: return (["eGate"], 0, .none, .interior)
        case .shopShelf: return (["shop_shelving"], faceSouth, .none, .interior)
        case .seatRow: return (["seatRow"], 0, .none, .interior)
        // Walked through along z; its +X walk direction turned to the front.
        case .metalDetector: return (["metalDetector"], faceSouth, .none, .interior)
        case .gondola: return (["shop_gondola"], 0, .none, .interior)
        // Customers' side (+X) to the hall's front; fitted to the counter's footprint.
        case .cafeCounter: return (["cafe_counter"], faceSouth, .footprint, .interior)
        case .luggageTrolley: return (["luggageTrolley"], 0, .none, .interior)
        case .electricCart: return (["electricCart"], 0, .none, .interior)
        default: return nil
        }
    }

    /// Places the authored model for `p` if one ships. Returns false to fall
    /// back to the procedural builder.
    private mutating func placeAuthored(_ p: HubPiece, floor: Float = 0) -> Bool {
        guard let library, let spec = authored(p) else { return false }
        let colour = p.kind == .parkedCar ? HubMaterialKey.cloth([0, 1, 5, 6, 7, 5][p.variant % 6]) : nil
        let kiosk = p.kind == .kiosk
        // Trolleys carry blue suitcases, as the procedural ones do.
        let trolley = p.kind == .luggageTrolley
        // The tree's model comes from its variant (0–2), so its shade comes
        // from where it stands: every shape in every green, not each shape
        // always in the same one.
        let treeShade = p.kind == .tree ? Int(abs(p.center.x * 0.37 + p.center.z * 0.61)) % 3 : nil
        let remap: (HubMaterialKey) -> HubMaterialKey = { key in
            if let colour, case .cloth = key { return colour }
            if trolley, case .cloth = key { return .cloth(6) }
            // Trees vary their green per piece, as the procedural ones do.
            if let treeShade, case .tree = key { return .tree(treeShade) }
            // Kiosk screens glow like the procedural kiosks' (gap C4).
            if kiosk, key == .screen { return .kioskScreen }
            return key
        }
        if batchAuthored(p, spec: spec, library: library, remap: remap, floor: floor) {
            labelAuthored(p, floor: floor)
            return true
        }
        guard let e = library.instance(anyOf: spec.slots, materials: materials, remap: remap) else { return false }
        let c = Self.f(p.center)
        switch spec.fit {
        case .footprint:
            // Rotated a quarter turn the footprint's axes swap.
            let quarter = abs(sin(spec.yaw)) > 0.5
            HubAssetLibrary.fit(e, footprint: quarter ? [Float(p.size.z), Float(p.size.x)]
                                                      : [Float(p.size.x), Float(p.size.z)])
        case .height:
            HubAssetLibrary.fit(e, footprint: [1, 1], height: Float(p.size.y) * (p.kind == .tree ? 1.4 : 1))
        case .stretchX:
            if !Self.extendBridge(e, to: Float(p.size.x)) {
                let ext = e.visualBounds(relativeTo: e).extents
                if ext.x > 0.1 { e.scale = [Float(p.size.x) / ext.x, 1, 1] }
            }
        case .none:
            break
        }
        e.position = [c.x, c.y + floor, c.z]
        // The gate sign faces the default camera, as the procedural one does,
        // whatever the stand's heading; its panel is centred where that one was.
        let yaw = p.kind == .gateSign ? spec.yaw : Float(p.yaw) + spec.yaw
        e.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0])
        if p.kind == .gateSign { e.position.y -= 1.1 }
        if p.kind == .terminalHall {
            // Prims named `cutaway…` are the roof and street wall the
            // terminal shot lifts off. A loaded USDZ nests them under the
            // model's root prim, so look through every descendant.
            func cutaways(_ entity: Entity) -> [Entity] {
                entity.children.flatMap { child in
                    child.name.lowercased().hasPrefix("cutaway") ? [child] : cutaways(child)
                }
            }
            for child in cutaways(e) {
                let world = child.transformMatrix(relativeTo: nil)
                child.removeFromParent()
                child.setTransformMatrix(world, relativeTo: nil)
                extras.append((.terminalShell, child))
            }
        }
        if p.kind == .gateSign, let label = p.label {
            let number = label.replacingOccurrences(of: "Gate ", with: "")
            let text = ModelEntity(mesh: HubModelCache.shared.text(number, extrusionDepth: 0.05, size: 0.9, weight: .bold),
                                   materials: [materials[.lamp]])
            text.components.set(HubMaterialTag(key: .lamp))
            text.position = [0.4, 0.1, 0.25]
            e.addChild(text)
        }
        extras.append((spec.layer, e))
        if [.tree, .house, .hangar, .officeBlock, .terminalHall, .controlTower].contains(p.kind) {
            blob(c, w: Float(p.size.x) * 1.4, d: Float(p.size.z) * 1.4)
        }
        labelAuthored(p, floor: floor)
        return true
    }

    /// The shop name a procedural shelf or counter paints over itself, kept
    /// when an authored model stands in for it.
    private mutating func labelAuthored(_ p: HubPiece, floor: Float) {
        guard let label = p.label else { return }
        let c = Self.f(p.center)
        switch p.kind {
        case .shopShelf:
            let yaw = Float(p.yaw)
            let face = SIMD3<Float>(sin(yaw), 0, cos(yaw)) * (Float(p.size.z) / 2 + 0.1)
            sign(label, at: [c.x, floor + Float(p.size.y) + 0.5, c.z] + face, width: Float(p.size.x))
        case .cafeCounter:
            sign(label, at: [c.x, floor + Float(p.size.y) + 2.4, c.z - Float(p.size.z) / 2], width: Float(p.size.x) * 0.5)
        default:
            break
        }
    }

    /// Pieces whose authored model stays an entity: the app extends the
    /// bridge, writes on the sign and lifts the terminal's cutaway prims.
    private static let entityKinds: Set<HubPieceKind> = [.jetBridge, .gateSign, .terminalHall]

    /// Places an authored model by merging its geometry into the scene's
    /// batches — as the procedural pieces are — so hundreds of trees, cars
    /// and houses stay one draw per material instead of one entity each.
    /// False when the piece needs an entity or the model can't be batched
    /// (a part with its own authored material).
    private mutating func batchAuthored(_ p: HubPiece, spec: (slots: [String], yaw: Float, fit: Fit, layer: HubLayer),
                                        library: HubAssetLibrary, remap: (HubMaterialKey) -> HubMaterialKey,
                                        floor: Float) -> Bool {
        guard !Self.entityKinds.contains(p.kind),
              let slot = spec.slots.first(where: { library.has($0) }),
              let raw = library.raw(slot) else { return false }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for (_, batch) in raw {
            for v in batch.positions {
                lo = simd_min(lo, v)
                hi = simd_max(hi, v)
            }
        }
        let ext = hi - lo
        var s = SIMD3<Float>(1, 1, 1)
        switch spec.fit {
        case .footprint:
            // Same rule as HubAssetLibrary.fit: rotated a quarter turn the footprint's axes swap.
            let quarter = abs(sin(spec.yaw)) > 0.5
            let size: SIMD2<Float> = quarter ? [Float(p.size.z), Float(p.size.x)] : [Float(p.size.x), Float(p.size.z)]
            if ext.x > 0.01, ext.z > 0.01 {
                let k = min(size.x / ext.x, size.y / ext.z)
                s = [k, k, k]
            }
        case .height:
            if ext.y > 0.01 {
                // Trees are drawn 1.4× their layout height, the 9 m round tree
                // as the norm so tall and small ones keep their difference;
                // towers at their own height.
                let k = p.kind == .tree ? Float(p.size.y) * 1.4 / 9 : Float(p.size.y) / ext.y
                s = [k, k, k]
            }
        case .stretchX:
            if ext.x > 0.1 { s = [Float(p.size.x) / ext.x, 1, 1] }
        case .none:
            break
        }
        let c = Self.f(p.center)
        let matrix = HubMeshBatch.translation([c.x, c.y + floor, c.z]) * HubMeshBatch.yaw(Float(p.yaw) + spec.yaw)
            * HubMeshBatch.scale(s)
        for (key, batch) in raw {
            with(spec.layer, remap(key)) { $0.append(batch, matrix: matrix) }
        }
        if [.tree, .house, .hangar, .officeBlock, .controlTower].contains(p.kind) {
            blob(c, w: Float(p.size.x) * 1.4, d: Float(p.size.z) * 1.4)
        }
        return true
    }

    /// An authored jet bridge with `rotunda`, `tunnel` and `cab` prims
    /// (docs/HUB_MODEL_LIST.md §4.3) keeps its ends at their modelled size:
    /// the rotunda's centre sits on the root, the cab's face just past the
    /// tip, and only the tunnel stretches between them. False for a model
    /// without those prims, which is then stretched whole.
    static func extendBridge(_ e: Entity, to length: Float) -> Bool {
        guard let rotunda = e.findEntity(named: "rotunda"),
              let tunnel = e.findEntity(named: "tunnel"),
              let cab = e.findEntity(named: "cab") else { return false }
        let r = rotunda.visualBounds(relativeTo: e)
        let t = tunnel.visualBounds(relativeTo: e)
        let c = cab.visualBounds(relativeTo: e)
        let tunnelLength = t.max.x - t.min.x
        guard tunnelLength > 0.1 else { return false }
        // The prims' parents only turn the model about x (Z-up to Y-up), so
        // x offsets in their frames equal x offsets in the model's.
        let rootShift = -length / 2 - r.center.x
        let tipShift = length / 2 + 0.5 - c.max.x
        let k = max(0.2, (tunnelLength + tipShift - rootShift) / tunnelLength)
        rotunda.position.x += rootShift
        cab.position.x += tipShift
        tunnel.position.x = t.min.x + rootShift - (t.min.x - tunnel.position.x) * k
        tunnel.scale.x *= k
        return true
    }

    /// Whether an authored terminal interior ships (then the procedural
    /// shell furniture — floor, mezzanine, stairs, boards — steps aside).
    private var hasAuthoredInterior: Bool { library?.has("terminal_hall_interior") ?? false }

    private mutating func with(_ layer: HubLayer, _ key: HubMaterialKey, _ body: (inout HubMeshBatch) -> Void) {
        // Take the batch out while it grows: with the dictionary still
        // holding it, every append would copy the whole mesh (copy on
        // write), and the scene build would go quadratic.
        var batch = batches[layer]?.removeValue(forKey: key) ?? HubMeshBatch()
        body(&batch)
        batches[layer, default: [:]][key] = batch
    }

    /// Builds every layer in one go. Returns one entity per layer, named by
    /// the layer. The same steps as a staged build (`steps`, `run`, `fill`),
    /// in the same order, so the two make the same scene.
    mutating func build() -> [HubLayer: Entity] {
        for step in steps { run(step) }
        let roots = Self.roots()
        for layer in HubLayer.allCases { fill(layer, into: roots) }
        return roots
    }

    /// One piece of the static build, small enough that the hub can pause
    /// between two of them and let a tap through (HUB-05).
    enum Step: Equatable {
        case ground
        /// A run of `layout.pieces`: the terminal, piers, buildings, roads.
        case pieces(Range<Int>)
        case streets
        case interior
        /// Runway and stand markings, airfield lights, masts, stand kit.
        case airfield
        /// The district's extras, kerbside trucks, windsocks, the fence.
        case district
        /// The stand numbers' text.
        case labels
    }

    /// The layout's pieces go in runs of this many per step.
    static let piecesPerStep = 48

    /// Every step of the build, in the order `build` always ran them.
    var steps: [Step] {
        var list: [Step] = [.ground]
        let count = layout.pieces.count
        for start in stride(from: 0, to: count, by: Self.piecesPerStep) {
            list.append(.pieces(start..<min(count, start + Self.piecesPerStep)))
        }
        list += [.streets, .interior, .airfield, .district, .labels]
        return list
    }

    /// Runs one step: geometry goes into the batches and extras, nothing
    /// into a scene yet.
    mutating func run(_ step: Step) {
        switch step {
        case .ground:
            ground()
        case .pieces(let range):
            for piece in layout.pieces[range] { place(piece) }
        case .streets:
            streetCorners()
        case .interior:
            for piece in layout.interior.pieces { placeInterior(piece) }
            placeAuthoredInterior()
            hallExtras()
        case .airfield:
            runwayMarkings()
            standMarkings()
            airfieldLights()
            apronMasts()
            standEquipment()
        case .district:
            districtExtras()
            kerbTrucks()
            windsocks()
            perimeterFence()
        case .labels:
            standNumbers()
        }
    }

    /// One empty root per layer, named by the layer; the interior starts
    /// hidden (the terminal cutaway shows it).
    static func roots() -> [HubLayer: Entity] {
        var roots: [HubLayer: Entity] = [:]
        for layer in HubLayer.allCases {
            let root = Entity()
            root.name = layer.rawValue
            roots[layer] = root
        }
        roots[.interior]?.isEnabled = false
        return roots
    }

    /// Turns one layer's batches into meshes and puts them, then its
    /// separate entities, under the layer's root. The layer's CPU batches
    /// are let go once they are meshes.
    mutating func fill(_ layer: HubLayer, into roots: [HubLayer: Entity]) {
        guard let root = roots[layer] else { return }
        for (key, batch) in batches[layer] ?? [:] {
            guard let mesh = batch.resource(name: "\(layer.rawValue)") else { continue }
            let model = ModelEntity(mesh: mesh, materials: [materials[key]])
            model.components.set(HubMaterialTag(key: key))
            root.addChild(model)
        }
        batches[layer] = nil
        for (owner, entity) in extras where owner == layer { root.addChild(entity) }
    }

    /// Tiles the authored glass concourse module along a pier.
    private mutating func placeConcourse(_ p: HubPiece) -> Bool {
        guard let library, library.has("concourse_glass") else { return false }
        let c = Self.f(p.center)
        var length = Float(p.size.z)
        let width = Float(p.size.x)
        // The glass runs from the tip to the pier head, where there is one.
        let tip = c.z - length / 2
        if let head = pierHead(p) { length -= head }
        let count = max(1, Int((length / 30).rounded()))
        let module = length / Float(count)
        for i in 0..<count {
            let isTip = i == 0
            guard let e = library.instance(anyOf: isTip ? ["concourse_glass_end", "concourse_glass"] : ["concourse_glass"],
                                           materials: materials) else { continue }
            let ext = e.visualBounds(relativeTo: e).extents
            let sz = ext.z > 0.1 ? width / ext.z : 1
            e.scale = [ext.x > 0.1 ? module / ext.x : 1, sz, sz]
            // +X along the pier towards the apron (north).
            e.orientation = simd_quatf(angle: .pi / 2, axis: [0, 1, 0])
            let z = tip + module * (Float(i) + 0.5)
            e.position = [c.x, 0, z]
            extras.append((.airside, e))
        }
        blob([c.x, 0, tip + length / 2], w: width * 2.2, d: length * 1.1, y: 0.12)
        return true
    }

    /// The pier head where a pier meets the terminal (docs/HUB_MODEL_LIST.md
    /// §4.2): the authored pavilion across the pier root, its front (+X)
    /// along the pier towards the tip, a little wider than the pier and
    /// taller than the glass vault that butts into it. Returns the length
    /// of pier it takes; nil without one.
    private mutating func pierHead(_ p: HubPiece) -> Float? {
        guard let box = modelBounds("terminal_pavilion") else { return nil }
        let ext = box.hi - box.lo
        let r = p.groundBounds
        guard ext.z > 0.1, abs(r.maxZ - layout.terminal.minZ) < 2 else { return nil }
        let k = (Float(p.size.x) + 2.4) / ext.z
        guard Double(ext.x * k) < r.depth * 0.5 else { return nil }
        let at = SIMD3<Float>(Float(r.center.x), 0, Float(r.maxZ) - ext.x * k / 2)
        batchModel("terminal_pavilion", layer: .airside,
                   matrix: HubMeshBatch.translation(at) * HubMeshBatch.yaw(.pi / 2) * HubMeshBatch.scale([k, k, k]))
        blob(at, w: ext.z * k * 1.25, d: ext.x * k * 1.25, y: 0.12)
        return ext.x * k
    }

    private mutating func placeAuthoredInterior() {
        guard let library, let e = library.instance("terminal_hall_interior", materials: materials) else { return }
        let b = layout.interior.bounds
        let ext = e.visualBounds(relativeTo: e).extents
        // Authored front (+X) faces the street (south).
        if ext.x > 0.1, ext.z > 0.1 {
            let s = min(Float(b.width) / ext.z, Float(b.depth) / ext.x)
            e.scale = [s, s, s]
        }
        e.orientation = simd_quatf(angle: -.pi / 2, axis: [0, 1, 0])
        e.position = [Float(b.center.x), 0, Float(b.center.z)]
        extras.append((.interior, e))
    }

    // MARK: Ground

    private mutating func ground() {
        let b = layout.bounds
        let cx = Float(b.center.x), cz = Float(b.center.z)
        with(.ground, .grass) { $0.plane(center: [cx, 0, cz], width: 9_000, depth: 9_000) }
    }

    private static func f(_ v: HubVec) -> SIMD3<Float> { SIMD3(Float(v.x), Float(v.y), Float(v.z)) }

    private mutating func flat(_ layer: HubLayer, _ key: HubMaterialKey, _ p: HubPiece, top: Float, inset: Float = 0) {
        let c = Self.f(p.center)
        let w = Float(p.size.x) - inset * 2, d = Float(p.size.z) - inset * 2
        with(layer, key) { $0.box(center: [c.x, 0, c.z], size: [w, top, d], yaw: Float(p.yaw)) }
    }

    // MARK: Curved street corners (gap D3)

    /// Corner radius where two streets meet; lawn plinths round by the same.
    private static let streetCornerRadius: Float = 7

    /// A lawn plinth with rounded corners, so the streets curve round it.
    private mutating func roundedLawn(_ p: HubPiece, top: Float) {
        let c = Self.f(p.center)
        let w = Float(p.size.x), d = Float(p.size.z)
        guard p.yaw == 0, min(w, d) > 4 else {
            flat(.ground, .grassBright, p, top: top)
            return
        }
        let r = min(Self.streetCornerRadius, min(w, d) * 0.2)
        var outline: [SIMD2<Float>] = []
        for (cx, cz, a0) in [(w / 2 - r, d / 2 - r, Float(0)), (-w / 2 + r, d / 2 - r, .pi / 2),
                             (-w / 2 + r, -d / 2 + r, .pi), (w / 2 - r, -d / 2 + r, 3 * .pi / 2)] {
            for k in 0...4 {
                let a = a0 + Float(k) / 4 * .pi / 2
                outline.append([c.x + cx + r * cos(a), c.z + cz + r * sin(a)])
            }
        }
        with(.ground, .grassBright) { b in
            b.transform = HubMeshBatch.translation([0, top / 2, 0])
            b.slab(outline, thickness: top)
            b.transform = matrix_identity_float4x4
        }
    }

    /// Fills each inner corner where two streets cross or meet with a curve
    /// of asphalt, so junctions read rounded like the reference's district
    /// rather than square. A corner qualifies when the street runs on along
    /// both edges and the diagonal outside it is off-road (a lawn).
    private mutating func streetCorners() {
        let roads = layout.pieces.filter { $0.kind == .road && $0.yaw == 0 }.map(\.groundBounds)
        func onRoad(_ x: Double, _ z: Double) -> Bool {
            roads.contains { x > $0.minX && x < $0.maxX && z > $0.minZ && z < $0.maxZ }
        }
        let r = Self.streetCornerRadius, e = 0.5
        var done = Set<SIMD2<Int>>()
        for (i, a) in roads.enumerated() {
            for b in roads[(i + 1)...] {
                let minX = max(a.minX, b.minX), maxX = min(a.maxX, b.maxX)
                let minZ = max(a.minZ, b.minZ), maxZ = min(a.maxZ, b.maxZ)
                guard maxX - minX > 1, maxZ - minZ > 1 else { continue }
                for (px, sx) in [(minX, -1.0), (maxX, 1.0)] {
                    for (pz, sz) in [(minZ, -1.0), (maxZ, 1.0)] {
                        guard !onRoad(px + sx * e, pz + sz * e), onRoad(px + sx * e, pz - sz * e),
                              onRoad(px - sx * e, pz + sz * e) else { continue }
                        let key = SIMD2<Int>(Int((px * 2).rounded()), Int((pz * 2).rounded()))
                        guard done.insert(key).inserted else { continue }
                        fillet(at: [Float(px), Float(pz)], sx: Float(sx), sz: Float(sz), radius: r)
                    }
                }
            }
        }
    }

    /// The asphalt between two street edges meeting at `corner` and an arc
    /// of `radius` tangent to both, on the lawn side (`sx`, `sz`).
    private mutating func fillet(at corner: SIMD2<Float>, sx: Float, sz: Float, radius r: Float) {
        let centre = corner + [sx * r, sz * r]
        var arc: [SIMD2<Float>] = []
        for k in 0...6 {
            let t = Float(k) / 6 * .pi / 2
            arc.append(centre + [-sx * r * sin(t), -sz * r * cos(t)])
        }
        // The corner leads, so the slab's fan fans out from it; keep the
        // outline anticlockwise so the slab doesn't reverse it.
        var outline = [corner] + arc
        var area: Float = 0
        for i in outline.indices {
            let p = outline[i], q = outline[(i + 1) % outline.count]
            area += p.x * q.y - q.x * p.y
        }
        if area < 0 { outline = [corner] + arc.reversed() }
        with(.ground, .asphalt) { b in
            b.transform = HubMeshBatch.translation([0, 0.06, 0])
            b.slab(outline, thickness: 0.12)
            b.transform = matrix_identity_float4x4
        }
    }

    private mutating func blob(_ c: SIMD3<Float>, w: Float, d: Float, y: Float = 0.33, yaw: Float = 0) {
        with(.shadows, .blob) { $0.plane(center: [c.x, y, c.z], width: w, depth: d, yaw: yaw) }
    }

    // MARK: Pieces

    private mutating func place(_ p: HubPiece) {
        if placeAuthored(p) { return }
        if p.kind == .pier, placeConcourse(p) { return }
        let c = Self.f(p.center)
        let w = Float(p.size.x), h = Float(p.size.y), d = Float(p.size.z)
        let yaw = Float(p.yaw)
        switch p.kind {
        case .apron: flat(.ground, p.variant == 0 ? .concrete : .concreteLight, p, top: 0.1)
        case .taxiway: flat(.ground, .asphaltDark, p, top: 0.12)
        case .runway: flat(.ground, .asphalt, p, top: 0.14)
        case .road:
            flat(.ground, .asphalt, p, top: 0.12)
            laneDashes(p)
            streetLamps(p)
        case .sidewalk: flat(.ground, .concreteLight, p, top: 0.22)
        case .parking:
            flat(.ground, .asphaltDark, p, top: 0.13)
            parkingLines(p)
        case .lawn:
            roundedLawn(p, top: max(0.18, h))
        case .plaza: flat(.ground, .concreteLight, p, top: 0.15)
        case .roundabout: roundabout(p)
        case .apartmentBlock: apartments(p)
        case .crosswalk: crosswalk(p)
        case .standMarking: break // drawn from the stands themselves
        case .terminalHall: terminal(p)
        case .pier: pier(p)
        case .jetBridge: jetBridge(p)
        case .gateSign: gateSign(p)
        case .controlTower: tower(p)
        case .hangar: hangar(p)
        case .cargoShed:
            with(.airside, .buildingShade) { $0.roundedBox(center: c, size: [w, h, d], bevel: 0.5) }
            with(.airside, .roof) { $0.roundedBox(center: c + [0, h, 0], size: [w + 1.5, 0.8, d + 1.5], bevel: 0.3) }
            for i in 0..<4 {
                let x = c.x - w / 2 + w * (Float(i) + 0.5) / 4
                with(.airside, .darkMetal) { $0.box(center: [x, 0, c.z - d / 2 - 0.1], size: [w / 6, h * 0.6, 0.3]) }
            }
            blob(c, w: w * 1.35, d: d * 1.5)
        case .fuelTank:
            with(.airside, .white) {
                $0.cylinder(base: c, radius: w / 2, height: h, segments: 24)
                $0.sphere(center: c + [0, h, 0], radius: w / 2, scale: [1, 0.18, 1], segments: 20, rings: 6)
            }
            with(.airside, .darkMetal) { $0.box(center: c + [w / 2, 0, 0], size: [0.6, h, 0.6]) }
            blob(c, w: w * 1.6, d: w * 1.6)
        case .blastFence:
            with(.airside, .darkMetal) { $0.box(center: c, size: [w, h, d]) }
        case .officeBlock: office(p)
        case .house: house(p)
        case .gardenWall: gardenWall(p)
        case .pool:
            with(.landside, .white) { $0.box(center: c, size: [w + 1.2, 0.4, d + 1.2]) }
            with(.landside, .water) { $0.box(center: c, size: [w, 0.44, d]) }
        case .tree: tree(p)
        case .lampPost:
            if !streetLamp(at: c, arm: [0, 0, 1], height: h) {
                with(.landside, .darkMetal) {
                    $0.cylinder(base: c, radius: 0.16, height: h, segments: 6, caps: false)
                    $0.box(center: c + [0, h - 0.2, 0.9], size: [0.2, 0.2, 2])
                }
                with(.lamps, .lamp) { $0.box(center: c + [0, h - 0.45, 1.7], size: [0.7, 0.3, 1.0]) }
            }
            with(.lamps, .lampPool) { $0.plane(center: c + [0, 0.3, 1.7], width: 14, depth: 14) }
        case .parkedCar:
            let color = HubMaterialKey.cloth([0, 1, 5, 6, 7, 5][p.variant % 6])
            with(.landside, color) {
                $0.box(center: c + [0, 0.2, 0], size: [w, 0.7, d], yaw: yaw)
                $0.box(center: c + [0, 0.9, 0.3], size: [w * 0.85, 0.6, d * 0.5], yaw: yaw)
            }
            with(.landside, .windowDark) { $0.box(center: c + [0, 0.95, 0.3], size: [w * 0.88, 0.4, d * 0.52], yaw: yaw, top: false) }
        // Interior kinds never appear in `pieces`.
        default: break
        }
    }

    private mutating func laneDashes(_ p: HubPiece) {
        let c = Self.f(p.center)
        let alongX = p.size.x >= p.size.z
        let length = Float(alongX ? p.size.x : p.size.z)
        let width = Float(alongX ? p.size.z : p.size.x)
        guard width > 15 else { return }
        var t = -length / 2 + 6
        with(.markings, .marking) { batch in
            while t < length / 2 - 6 {
                if alongX {
                    batch.box(center: [c.x + t, 0.12, c.z], size: [4, 0.012, 0.35], top: true)
                } else {
                    batch.box(center: [c.x, 0.12, c.z + t], size: [0.35, 0.012, 4], top: true)
                }
                t += 10
            }
        }
    }

    private mutating func streetLamps(_ p: HubPiece) {
        let c = Self.f(p.center)
        let alongX = p.size.x >= p.size.z
        let length = Float(alongX ? p.size.x : p.size.z)
        let width = Float(alongX ? p.size.z : p.size.x)
        guard length > 60 else { return }
        var t = -length / 2 + 20
        var k = 0
        while t < length / 2 - 10 {
            let side: Float = k % 2 == 0 ? 1 : -1
            let off = side * (width / 2 + 1.5)
            let base: SIMD3<Float> = alongX ? [c.x + t, 0, c.z + off] : [c.x + off, 0, c.z + t]
            let arm: SIMD3<Float> = alongX ? [0, 0, -side * 1.6] : [-side * 1.6, 0, 0]
            if !streetLamp(at: base, arm: arm, height: 7.5) {
                with(.landside, .darkMetal) { $0.cylinder(base: base, radius: 0.14, height: 7.5, segments: 5, caps: false) }
                with(.lamps, .lamp) { $0.box(center: base + arm + [0, 7.3, 0], size: [0.9, 0.3, 0.9]) }
            }
            with(.lamps, .lampPool) { $0.plane(center: base + arm * 2 + [0, 0.36, 0], width: 12, depth: 12) }
            t += 42
            k += 1
        }
    }

    private mutating func parkingLines(_ p: HubPiece) {
        let r = p.groundBounds
        with(.markings, .marking) { batch in
            var x = Float(r.minX) + 4.7
            while x < Float(r.maxX) - 3 {
                for z in [Float(r.minZ) + 12, Float(r.minZ) + 30, Float(r.maxZ) - 30, Float(r.maxZ) - 12] {
                    batch.box(center: [x, 0.13, z], size: [0.15, 0.01, 5], top: true)
                }
                x += 3.4
            }
        }
    }

    private mutating func crosswalk(_ p: HubPiece) {
        let c = Self.f(p.center)
        let alongX = p.variant == 0
        with(.markings, .marking) { batch in
            for i in 0..<7 {
                let o = -7.2 + Float(i) * 2.4
                if alongX {
                    batch.box(center: [c.x + o, 0.12, c.z], size: [1.2, 0.014, 5.4], top: true)
                } else {
                    batch.box(center: [c.x, 0.12, c.z + o], size: [5.4, 0.014, 1.2], top: true)
                }
            }
        }
    }

    // MARK: Airside buildings

    private mutating func terminal(_ p: HubPiece) {
        let c = Self.f(p.center)
        let w = Float(p.size.x), d = Float(p.size.z), h = Float(p.size.y)
        let glassTop = h - 4
        // Plinth and floors.
        with(.airside, .buildingShade) { $0.roundedBox(center: c, size: [w, 1.6, d], bevel: 0.3) }
        // Side walls (solid, white) stay up in the cutaway: the doll's-house
        // frame of reference shot C.
        with(.airside, .building) {
            $0.roundedBox(center: [c.x - w / 2 + 2, 1.6, c.z], size: [4, glassTop - 1.6, d], bevel: 0.5)
            $0.roundedBox(center: [c.x + w / 2 - 2, 1.6, c.z], size: [4, glassTop - 1.6, d], bevel: 0.5)
        }
        with(.terminalShell, .building) {
            // Floor band between levels on the landside face.
            $0.box(center: [c.x, 9.5, c.z + d / 2 - 0.4], size: [w, 1.0, 1.0])
        }
        with(.airside, .building) {
            $0.box(center: [c.x, 9.5, c.z - d / 2 + 0.4], size: [w, 1.0, 1.0])
            // The roof's edge on the back and the ends: it stays when the
            // roof lifts off, framing the cutaway like the reference's.
            // Kept just inside the roof slab, so it never shows through it.
            $0.roundedBox(center: [c.x, glassTop, c.z - d / 2 + 0.8], size: [w + 2, 1.4, 1.6], bevel: 0.4)
            $0.roundedBox(center: [c.x - w / 2 + 0.8, glassTop, c.z], size: [1.6, 1.4, d + 3], bevel: 0.4)
            $0.roundedBox(center: [c.x + w / 2 - 0.8, glassTop, c.z], size: [1.6, 1.4, d + 3], bevel: 0.4)
        }
        // Curtain walls.
        with(.airside, .glass) { $0.box(center: [c.x, 1.6, c.z - d / 2 + 0.5], size: [w - 8, glassTop - 1.6, 0.4]) }
        with(.terminalShell, .glass) { $0.box(center: [c.x, 1.6, c.z + d / 2 - 0.5], size: [w - 8, glassTop - 1.6, 0.4]) }
        // Mullions every 8 m.
        var x = c.x - w / 2 + 8
        while x < c.x + w / 2 - 4 {
            let mx = x
            with(.airside, .white) { $0.box(center: [mx, 1.6, c.z - d / 2 + 0.2], size: [0.6, glassTop - 1.6, 0.6]) }
            with(.terminalShell, .white) { $0.box(center: [mx, 1.6, c.z + d / 2 - 0.2], size: [0.6, glassTop - 1.6, 0.6]) }
            x += 8
        }
        // Roof: a white slab carrying three glazed barrel vaults along the
        // hall, white ribs across them, and plant boxes (reference shot A).
        with(.terminalRoof, .roof) {
            $0.roundedBox(center: [c.x, glassTop, c.z], size: [w + 3, 1.6, d + 5], bevel: 0.6, bottom: true)
        }
        // The vaults run between the two roof sites (`HubLayout.facilitySites`):
        // the lounge's on the east end, the transfer centre's on the west.
        let west = layout.site(.transferCentre).map { Float($0.footprint.maxX) + 4 } ?? c.x - w * 0.43
        let east = layout.site(.lounge).map { Float($0.footprint.minX) - 4 } ?? c.x + w * 0.43
        let vaultLength = max(w * 0.4, east - west)
        let vaultX = west + vaultLength / 2
        let lanes: [Float] = [-d * 0.28, 0, d * 0.28]
        for dz in lanes {
            let frame = HubMeshBatch.translation([vaultX, glassTop + 1.6, c.z + dz]) * HubMeshBatch.yaw(.pi / 2)
            with(.terminalRoof, .skylight) { b in
                b.transform = frame
                b.vault(center: .zero, width: d * 0.2, depth: vaultLength, rise: 3.2, segments: 12, caps: false)
                b.transform = matrix_identity_float4x4
            }
            with(.terminalRoof, .white) { b in
                b.transform = frame
                var t = -vaultLength / 2
                while t <= vaultLength / 2 {
                    b.vault(center: [0, 0, t], width: d * 0.2 + 0.5, depth: 0.45, rise: 3.45, segments: 12, caps: false)
                    t += 9
                }
                b.transform = matrix_identity_float4x4
            }
        }
        with(.terminalRoof, .buildingShade) {
            for i in 0..<4 {
                $0.roundedBox(center: [c.x - w * 0.3 + Float(i) * w * 0.2, glassTop + 1.6, c.z + d * 0.42],
                              size: [7, 2.2, 3], bevel: 0.3)
            }
        }
        // Landside canopy on columns over the kerb; it lifts with the roof
        // so the cutaway sees the whole hall.
        with(.terminalShell, .roof) { $0.roundedBox(center: [c.x, 9, c.z + d / 2 + 6], size: [w * 0.6, 0.7, 12], bevel: 0.25) }
        with(.terminalShell, .white) {
            var cx = c.x - w * 0.28
            while cx <= c.x + w * 0.28 {
                $0.cylinder(base: [cx, 0, c.z + d / 2 + 11], radius: 0.4, height: 9, segments: 8, caps: false)
                cx += 18
            }
        }
        // City name on the landside roof edge.
        if let label = p.label {
            let text = ModelEntity(mesh: HubModelCache.shared.text(label, extrusionDepth: 0.3, size: 4, weight: .bold),
                                   materials: [materials[.houseRoof]])
            text.components.set(HubMaterialTag(key: .houseRoof))
            let bounds = text.visualBounds(relativeTo: nil)
            text.position = [c.x - bounds.extents.x / 2, glassTop + 0.1, c.z + d / 2 + 2.55]
            extras.append((.terminalRoof, text))
        }
        // Light from the glazed faces pooling on the kerb and the apron at
        // night.
        with(.lamps, .lampPool) {
            $0.plane(center: [c.x, 0.3, c.z + d / 2 + 9], width: w * 0.95, depth: 16)
            $0.plane(center: [c.x, 0.3, c.z - d / 2 - 7], width: w * 0.95, depth: 12)
        }
        blob(c, w: w * 1.2, d: d * 1.6, y: 0.24)
    }

    private mutating func pier(_ p: HubPiece) {
        let c = Self.f(p.center)
        let w = Float(p.size.x), d = Float(p.size.z)
        with(.airside, .building) { $0.roundedBox(center: c, size: [w, 4, d], bevel: 0.4) }
        with(.airside, .glass) { $0.box(center: c + [0, 4, 0], size: [w - 0.6, 5.2, d - 0.6]) }
        with(.airside, .white) {
            var z = c.z - d / 2 + 6
            while z < c.z + d / 2 - 2 {
                $0.box(center: [c.x - w / 2 + 0.2, 4, z], size: [0.5, 5.2, 0.5])
                $0.box(center: [c.x + w / 2 - 0.2, 4, z], size: [0.5, 5.2, 0.5])
                z += 7
            }
            // Eave beams the vault springs from.
            $0.roundedBox(center: [c.x - w / 2 - 0.2, 9.2, c.z], size: [1.4, 0.9, d + 1.4], bevel: 0.25)
            $0.roundedBox(center: [c.x + w / 2 + 0.2, 9.2, c.z], size: [1.4, 0.9, d + 1.4], bevel: 0.25)
        }
        // The glazed barrel vault along the pier, white ribs every 7 m
        // (reference shot A: the piers are glass, not boxes).
        with(.airside, .skylight) {
            $0.vault(center: c + [0, 10.1, 0], width: w + 0.6, depth: d + 1.2, rise: 5.2, segments: 16, caps: false)
        }
        with(.airside, .white) {
            var z = c.z - d / 2 - 0.4
            while z <= c.z + d / 2 + 0.5 {
                $0.vault(center: [c.x, 10.1, z], width: w + 1.0, depth: 0.5, rise: 5.45, segments: 16, caps: false)
                z += 7
            }
            // Gable ends of the vault, filled.
            $0.vault(center: [c.x, 10.1, c.z - d / 2 - 0.6], width: w + 0.6, depth: 0.3, rise: 5.2, segments: 16)
        }
        blob(c, w: w * 2.2, d: d * 1.1, y: 0.12)
    }

    private mutating func jetBridge(_ p: HubPiece) {
        let c = Self.f(p.center)
        let len = Float(p.size.x), yaw = Float(p.yaw)
        let frame = HubMeshBatch.translation(c) * HubMeshBatch.yaw(yaw)
        let tubeY: Float = 4.4, r: Float = 1.55
        // A glazed tube with white rib rings every 3 m and a white floor —
        // the reference's glass bridge, not a box (shot B).
        with(.airside, .glass) { b in
            b.transform = frame
            b.lathe([(-len / 2 + 1.6, r, tubeY), (len / 2 - 1.6, r, tubeY)], segments: 16, squash: 0.95)
            b.transform = matrix_identity_float4x4
        }
        with(.airside, .white) { b in
            b.transform = frame
            var t = -len / 2 + 2
            while t < len / 2 - 2 {
                b.lathe([(t, r + 0.12, tubeY), (t + 0.35, r + 0.12, tubeY)], segments: 16, squash: 0.95)
                t += 3
            }
            b.roundedBox(center: [0, tubeY - r - 0.1, 0], size: [len - 2.4, 0.5, 3.0], bevel: 0.15)
            // Rotunda at the root, cab at the tip.
            b.cylinder(base: [-len / 2, 2.6, 0], radius: 2.3, height: 3.9, segments: 16)
            b.roundedBox(center: [len / 2 - 1.2, 2.7, 0], size: [3.4, 3.5, 4.0], bevel: 0.3)
            b.transform = matrix_identity_float4x4
        }
        with(.airside, .darkMetal) { b in
            b.transform = frame
            // Drive column and bogie near the tip; root column; cab canopy.
            b.box(center: [len * 0.3, 0, 0], size: [0.6, tubeY - r, 2.4])
            b.roundedBox(center: [len * 0.3, 0.3, 0], size: [1.4, 0.7, 3.6], bevel: 0.15)
            b.cylinder(base: [-len / 2, 0, 0], radius: 0.8, height: 2.6, segments: 8, caps: false)
            b.box(center: [len / 2 - 0.2, 2.8, 0], size: [0.5, 3.2, 3.0])
            b.transform = matrix_identity_float4x4
        }
        blob(c, w: len * 1.1, d: 6, y: 0.12, yaw: yaw)
    }

    private mutating func gateSign(_ p: HubPiece) {
        let c = Self.f(p.center)
        let sign = Entity()
        let panel = ModelEntity(mesh: .generateBox(width: 6.4, height: 2.6, depth: 0.35, cornerRadius: 0.25),
                                materials: [materials[.darkMetal]])
        panel.components.set(HubMaterialTag(key: .darkMetal))
        sign.addChild(panel)
        if let label = p.label {
            let text = ModelEntity(mesh: HubModelCache.shared.text(label, extrusionDepth: 0.05, size: 1.1, weight: .semibold),
                                   materials: [materials[.lamp]])
            text.components.set(HubMaterialTag(key: .lamp))
            let bounds = text.visualBounds(relativeTo: nil)
            text.position = [-bounds.extents.x / 2, -bounds.extents.y / 2 - 0.1, 0.2]
            sign.addChild(text)
        }
        sign.position = c
        // Face the default camera (south-west).
        sign.orientation = simd_quatf(angle: 0.61, axis: [0, 1, 0])
        extras.append((.airside, sign))
    }

    private mutating func tower(_ p: HubPiece) {
        let c = Self.f(p.center)
        let h = Float(p.size.y)
        with(.airside, .building) {
            $0.cylinder(base: c, radius: 4.2, topRadius: 3.0, height: h - 10, segments: 18)
            $0.cylinder(base: c + [0, h - 10, 0], radius: 5.0, topRadius: 7.0, height: 2.5, segments: 18)
        }
        with(.airside, .glass) { $0.cylinder(base: c + [0, h - 7.5, 0], radius: 7.0, topRadius: 7.6, height: 4.5, segments: 18) }
        with(.airside, .roof) { $0.cylinder(base: c + [0, h - 3, 0], radius: 8.0, topRadius: 6.0, height: 1.2, segments: 18) }
        with(.airside, .darkMetal) { $0.cylinder(base: c + [0, h - 1.8, 0], radius: 0.18, height: 8, segments: 6) }
        blob(c, w: 22, d: 22)
    }

    private mutating func hangar(_ p: HubPiece) {
        let c = Self.f(p.center)
        let w = Float(p.size.x), d = Float(p.size.z)
        let wall: Float = 15
        with(.airside, .building) {
            $0.roundedBox(center: c, size: [w, wall, d], bevel: 0.6)
        }
        with(.airside, .roof) { $0.vault(center: c + [0, wall, 0], width: w + 1, depth: d + 1, rise: 11, segments: 18) }
        // Ribs over the vault, as on the reference's barrel-roofed pair.
        with(.airside, .white) {
            var z = c.z - d / 2
            while z <= c.z + d / 2 {
                $0.vault(center: [c.x, wall, z], width: w + 1.6, depth: 0.6, rise: 11.35, segments: 18, caps: false)
                z += d / 6
            }
        }
        // Big doors on the apron (north) face, window band above.
        with(.airside, .darkMetal) {
            for i in 0..<4 {
                let x = c.x - w * 0.38 + Float(i) * w * 0.253
                $0.box(center: [x, 0.1, c.z - d / 2 - 0.15], size: [w * 0.23, wall * 0.78, 0.4])
            }
        }
        with(.airside, .glass) { $0.box(center: [c.x, wall * 0.84, c.z - d / 2 - 0.1], size: [w * 0.9, 1.6, 0.3]) }
        with(.airside, .windowDark) {
            for i in 0..<6 {
                $0.box(center: [c.x - w / 2 - 0.1, 3, c.z - d / 2 + 8 + Float(i) * (d - 16) / 5], size: [0.3, 2, 4])
            }
        }
        blob(c, w: w * 1.3, d: d * 1.3)
    }

    // MARK: Landside buildings

    /// Window bands on every face of a block, one row per floor, split
    /// into panes so the night lights some and not others: the lit ones use
    /// the window material that glows warm after dusk, the rest stay dark
    /// (reference night: grids of lit windows on every building).
    private mutating func windowBands(_ c: SIMD3<Float>, w: Float, d: Float, base: Float, floors: Int, storey: Float,
                                      seed: Int) {
        let faces: [(normal: SIMD3<Float>, along: SIMD3<Float>, length: Float, offset: Float)] = [
            (SIMD3<Float>(0, 0, 1), SIMD3<Float>(1, 0, 0), w, d / 2),
            (SIMD3<Float>(0, 0, -1), SIMD3<Float>(1, 0, 0), w, d / 2),
            (SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 0, 1), d, w / 2),
            (SIMD3<Float>(-1, 0, 0), SIMD3<Float>(0, 0, 1), d, w / 2),
        ]
        for f in 0..<floors {
            let y = base + Float(f) * storey + storey * 0.3
            for (k, face) in faces.enumerated() {
                let panes = max(2, Int(face.length / 9))
                let pitch = (face.length - 2) / Float(panes)
                for i in 0..<panes {
                    let lit = (seed &+ f &* 7 &+ k &* 13 &+ i &* 5) % 5 != 0
                    let along = -face.length / 2 + 1 + (Float(i) + 0.5) * pitch
                    let at = c + face.normal * (face.offset + 0.06) + face.along * along + SIMD3<Float>(0, y, 0)
                    let size: SIMD3<Float> = face.normal.x != 0 ? [0.12, storey * 0.45, pitch - 1.4]
                                                                : [pitch - 1.4, storey * 0.45, 0.12]
                    with(.landside, lit ? .windowDark : .windowUnlit) { $0.box(center: at, size: size) }
                }
            }
        }
    }

    private mutating func office(_ p: HubPiece) {
        let c = Self.f(p.center)
        let w = Float(p.size.x), h = Float(p.size.y), d = Float(p.size.z)
        let floors = max(1, min(8, p.variant))
        with(.landside, .building) { $0.box(center: c + [0, 0.6, 0], size: [w, h, d], top: false) }
        windowBands(c, w: w, d: d, base: 0.6, floors: floors, storey: h / Float(floors), seed: Int(abs(c.x * 3 + c.z)))
        with(.landside, .roof) {
            $0.roundedBox(center: c + [0, h + 0.6, 0], size: [w + 0.8, 0.9, d + 0.8], bevel: 0.3)
            $0.roundedBox(center: c + [w * 0.15, h + 1.5, -d * 0.1], size: [w * 0.3, 2.2, d * 0.3], bevel: 0.3)
        }
        with(.landside, .buildingShade) { $0.box(center: c, size: [w + 1, 0.6, d + 1]) }
        blob(c, w: w + 14, d: d + 14)
    }

    /// Mid-rise apartments behind the villas (reference shot D): window
    /// bands, a white balcony slab per floor on the street face, a roof
    /// with plant.
    private mutating func apartments(_ p: HubPiece) {
        let c = Self.f(p.center)
        let w = Float(p.size.x), h = Float(p.size.y), d = Float(p.size.z)
        let floors = max(1, min(8, p.variant))
        let storey = h / Float(floors)
        with(.landside, .building) { $0.box(center: c + [0, 0.6, 0], size: [w, h, d], top: false) }
        windowBands(c, w: w, d: d, base: 0.6, floors: floors, storey: storey, seed: Int(abs(c.x * 5 + c.z)))
        with(.landside, .white) {
            for f in 1..<floors {
                let y = 0.6 + Float(f) * storey - 0.2
                $0.roundedBox(center: c + [0, y, d / 2 + 0.9], size: [w * 0.92, 0.3, 1.8], bevel: 0.1)
                $0.box(center: c + [0, y + 0.3, d / 2 + 1.75], size: [w * 0.92, 0.9, 0.1])
            }
        }
        with(.landside, .houseWood) {
            // Wood-clad end bays.
            $0.box(center: c + [-w / 2 - 0.05, 0.6, 0], size: [0.2, h, d * 0.5])
        }
        with(.landside, .roof) {
            $0.roundedBox(center: c + [0, h + 0.6, 0], size: [w + 1, 0.8, d + 1], bevel: 0.3)
            $0.roundedBox(center: c + [-w * 0.2, h + 1.4, 0], size: [w * 0.25, 2.4, d * 0.4], bevel: 0.3)
        }
        with(.landside, .buildingShade) { $0.box(center: c, size: [w + 1, 0.6, d + 1]) }
        with(.lamps, .lampPool) { $0.plane(center: c + [0, 0.32, d / 2 + 6], width: w + 8, depth: 12) }
        blob(c, w: w + 16, d: d + 16)
    }

    /// The reference's modern villa: two storeys, flat roofs with a navy
    /// fascia, big dark-framed glazing, wood cladding, a terrace by the
    /// pool. Three variants mirror and shuffle the volumes.
    private mutating func house(_ p: HubPiece) {
        let c = Self.f(p.center)
        let w = Float(p.size.x), d = Float(p.size.z)
        let storey: Float = 3.6
        let v = p.variant
        let m: Float = v == 1 ? -1 : 1 // mirror
        // Ground floor: a solid white volume at the back, a glazed living
        // wing to the front.
        let back = c + [0, 0, -d * 0.22]
        let wing = c + [m * w * 0.18, 0, d * 0.24]
        let wingW = w * 0.62, wingD = d * 0.48
        // Upper floor cantilevers over the wing.
        let upper = c + [-m * w * 0.08, storey, v == 2 ? d * 0.02 : -d * 0.08]
        let upperW = w * 0.7, upperD = d * 0.6
        with(.landside, .building) {
            $0.roundedBox(center: back, size: [w, storey, d * 0.56], bevel: 0.18)
            $0.roundedBox(center: upper, size: [upperW, storey, upperD], bevel: 0.18)
        }
        with(.landside, .glass) {
            $0.box(center: wing, size: [wingW - 0.3, storey - 0.3, wingD - 0.3])
            // The upper floor's long window band on the garden face.
            $0.box(center: upper + [m * upperW * 0.08, 0.7, upperD / 2 + 0.02], size: [upperW * 0.7, storey * 0.55, 0.12])
        }
        with(.landside, .darkMetal) {
            // Window frames: posts around the glazed wing and the band.
            for k in 0...4 {
                let x = wing.x - wingW / 2 + Float(k) * wingW / 4
                $0.box(center: [x, 0, wing.z + wingD / 2 - 0.1], size: [0.16, storey - 0.3, 0.16])
            }
            for side: Float in [-1, 1] {
                $0.box(center: [wing.x + side * (wingW / 2 - 0.1), 0, wing.z], size: [0.16, storey - 0.3, wingD])
            }
            $0.box(center: upper + [m * upperW * 0.08, 0.6, upperD / 2 + 0.05], size: [upperW * 0.72, 0.12, 0.16])
            $0.box(center: upper + [m * upperW * 0.08, 0.7 + storey * 0.55, upperD / 2 + 0.05], size: [upperW * 0.72, 0.12, 0.16])
        }
        with(.landside, .houseWood) {
            // Wood cladding on one end of the upper floor and beside the door.
            $0.box(center: upper + [-m * (upperW / 2 + 0.06), 0, 0], size: [0.18, storey, upperD * 0.96])
            for k in 0..<8 {
                $0.box(center: back + [-m * (w * 0.45 - Float(k) * 0.42), 0, d * 0.28 + 0.06], size: [0.2, storey * 0.92, 0.2])
            }
            // Terrace deck in front of the wing, towards the pool.
            $0.box(center: wing + [0, 0, wingD / 2 + 2.2], size: [wingW * 0.9, 0.25, 4.4])
        }
        // Flat roofs: a white slab over a navy fascia, overhanging.
        with(.landside, .houseRoof) {
            $0.box(center: wing + [0, storey - 0.05, 0], size: [wingW + 1.2, 0.35, wingD + 1.4])
            $0.box(center: upper + [0, storey - 0.05, 0], size: [upperW + 1.2, 0.35, upperD + 1.2])
        }
        with(.landside, .roof) {
            $0.roundedBox(center: wing + [0, storey + 0.3, 0], size: [wingW + 1.1, 0.2, wingD + 1.3], bevel: 0.08)
            $0.roundedBox(center: upper + [0, storey + 0.3, 0], size: [upperW + 1.1, 0.2, upperD + 1.1], bevel: 0.08)
        }
        with(.landside, .windowDark) {
            $0.box(center: back + [m * w * 0.3, 0.8, -d * 0.28 - 0.02], size: [w * 0.25, storey * 0.5, 0.15])
            $0.box(center: upper + [0, 0.8, -upperD / 2 - 0.02], size: [upperW * 0.4, storey * 0.5, 0.15])
        }
        // Window light spilling onto the terrace and lawn at night.
        with(.lamps, .lampPool) {
            $0.plane(center: wing + [0, 0.42, wingD / 2 + 3], width: wingW + 6, depth: 9)
        }
        // A car on the drive.
        let car = c + [w * 0.25, 0.3, d / 2 + 6]
        with(.landside, .cloth(v * 3)) {
            $0.roundedBox(center: car, size: [1.9, 0.75, 4.4], bevel: 0.2)
            $0.roundedBox(center: car + [0, 0.75, -0.3], size: [1.7, 0.6, 2.4], bevel: 0.2)
        }
        with(.landside, .windowDark) { $0.box(center: car + [0, 0.8, -0.3], size: [1.74, 0.42, 2.44], top: false) }
        blob(c, w: w * 1.5, d: d * 1.5, y: 0.34)
    }

    private mutating func gardenWall(_ p: HubPiece) {
        let c = Self.f(p.center)
        let w = Float(p.size.x), h = Float(p.size.y), d = Float(p.size.z)
        let t: Float = 0.45
        with(.landside, .white) {
            $0.box(center: c + [0, 0, -d / 2], size: [w, h, t])
            $0.box(center: c + [-w / 2, 0, 0], size: [t, h, d])
            $0.box(center: c + [w / 2, 0, 0], size: [t, h, d])
            // Front wall with a gate gap.
            $0.box(center: c + [-w * 0.3, 0, d / 2], size: [w * 0.4, h, t])
            $0.box(center: c + [w * 0.3, 0, d / 2], size: [w * 0.4, h, t])
        }
        with(.landside, .concreteLight) { $0.box(center: c + [0, 0, d / 2 - 6], size: [6, 0.32, 12]) }
        // Clipped hedges inside the side walls.
        with(.landside, .tree(1)) {
            $0.roundedBox(center: c + [-w / 2 + 1.4, 0, 2], size: [1.6, 1.5, d * 0.7], bevel: 0.5)
            $0.roundedBox(center: c + [w / 2 - 1.4, 0, -4], size: [1.6, 1.5, d * 0.5], bevel: 0.5)
        }
    }

    /// A roundabout at the avenue's terminal junctions: an asphalt ring,
    /// a white kerb, a planted island with a tree.
    private mutating func roundabout(_ p: HubPiece) {
        let c = Self.f(p.center)
        let r = Float(p.size.x) / 2
        // Above the crossing roads' lane dashes (0.13), so none show through.
        with(.ground, .asphalt) { $0.cylinder(base: c, radius: r, height: 0.16, segments: 40) }
        with(.markings, .marking) {
            // Dashed lane line round the ring.
            for k in 0..<18 {
                let a = Float(k) / 18 * 2 * .pi
                let mid = (r + 11) / 2
                $0.box(center: c + [cos(a) * mid, 0.16, -sin(a) * mid], size: [0.35, 0.012, 2.6], yaw: a)
            }
        }
        with(.landside, .white) { $0.cylinder(base: c, radius: 11, height: 0.42, segments: 32) }
        with(.landside, .grassBright) { $0.cylinder(base: c, radius: 10.3, height: 0.5, segments: 32) }
        tree(HubPiece(.tree, center: p.center, size: HubVec(9, 12, 9), variant: 1))
        with(.landside, .tree(2)) {
            for k in 0..<6 {
                let a = Float(k) / 6 * 2 * .pi
                $0.sphere(center: c + [cos(a) * 6.5, 0.9, -sin(a) * 6.5], radius: 1.3, segments: 8, rings: 5)
            }
        }
    }

    private mutating func tree(_ p: HubPiece) {
        let c = Self.f(p.center)
        let s = Float(p.size.x) / 8 * 1.45, h = Float(p.size.y) * 1.4
        with(.nature, .trunk) { $0.cylinder(base: c + [0, 0.15, 0], radius: 0.32 * s, topRadius: 0.22 * s, height: h * 0.45, segments: 6, caps: false) }
        with(.nature, .tree(p.variant)) {
            $0.sphere(center: c + [0, h * 0.62, 0], radius: 3.4 * s, scale: [1, 1.08, 1], segments: 12, rings: 8)
            $0.sphere(center: c + [1.4 * s, h * 0.52, 1.1 * s], radius: 2.4 * s, segments: 10, rings: 6)
            $0.sphere(center: c + [-1.3 * s, h * 0.5, -0.8 * s], radius: 2.2 * s, segments: 10, rings: 6)
        }
        blob(c + [1.5 * s, 0, 1.5 * s], w: 9 * s, d: 9 * s)
    }

    // MARK: Markings

    private mutating func runwayMarkings() {
        for runway in layout.runways {
            let a = Self.f(runway.thresholdA), b = Self.f(runway.thresholdB)
            let length = simd_distance(a, b)
            let dir = simd_normalize(b - a)
            let yaw = atan2(-dir.z, dir.x)
            let width = Float(runway.width)
            with(.markings, .marking) { batch in
                batch.transform = HubMeshBatch.translation(a) * HubMeshBatch.yaw(yaw)
                // Centreline.
                var t: Float = 120
                while t < length - 120 {
                    batch.box(center: [t, 0.14, 0], size: [30, 0.012, 0.9])
                    t += 50
                }
                // Edges.
                batch.box(center: [length / 2, 0.14, width / 2 - 1], size: [length - 8, 0.012, 0.9])
                batch.box(center: [length / 2, 0.14, -width / 2 + 1], size: [length - 8, 0.012, 0.9])
                // Thresholds (piano keys) and aiming points at both ends.
                for end: Float in [0, 1] {
                    let base = end == 0 ? Float(12) : length - 42
                    for k in 0..<12 where k != 5 && k != 6 {
                        let z = -width / 2 + 3 + Float(k) * (width - 6) / 11
                        batch.box(center: [base + 15, 0.14, z], size: [30, 0.012, 1.8])
                    }
                    let aim = end == 0 ? Float(300) : length - 300
                    for side: Float in [-1, 1] {
                        batch.box(center: [aim, 0.14, side * width * 0.22], size: [45, 0.012, 6])
                    }
                }
                batch.transform = matrix_identity_float4x4
            }
        }
        // Taxiway centrelines.
        for p in layout.pieces where p.kind == .taxiway {
            let c = Self.f(p.center)
            let alongX = p.size.x >= p.size.z
            with(.markings, .taxiLine) {
                $0.box(center: [c.x, 0.12, c.z], size: alongX ? [Float(p.size.x) - 4, 0.012, 0.45]
                       : [0.45, 0.012, Float(p.size.z) - 4])
            }
        }
    }

    private mutating func standMarkings() {
        for stand in layout.stands {
            let nose = Self.f(stand.nose)
            let fwd = SIMD3<Float>(Float(cos(stand.heading)), 0, Float(-sin(stand.heading)))
            let yaw = Float(stand.heading)
            let len = Float(HubAircraftEnvelope.length(stand.maxCategory))
            with(.markings, .taxiLine) { b in
                // Lead-in line from the taxilane to the stop bar.
                let mid = nose - fwd * (len / 2 + 14)
                b.box(center: [mid.x, 0.1, mid.z], size: [len + 28, 0.012, 0.4], yaw: yaw)
            }
            with(.markings, .marking) { b in
                // Stop bar and a tail-clearance line.
                b.box(center: [nose.x, 0.1, nose.z], size: [0.5, 0.012, 6], yaw: yaw)
                let tail = nose - fwd * (len + 6)
                b.box(center: [tail.x, 0.1, tail.z], size: [0.4, 0.012, Float(HubAircraftEnvelope.span(stand.maxCategory))], yaw: yaw)
            }
        }
    }

    // MARK: Airfield furniture

    /// Edge, threshold and approach lights on every runway, blue edge
    /// lights on the taxiways. Matte fittings by day; after dusk they glow
    /// and the bloom pass turns them into the reference's strings of light.
    /// A little over scale, as everything in the diorama is.
    private mutating func airfieldLights() {
        for runway in layout.runways {
            let a = Self.f(runway.thresholdA), b = Self.f(runway.thresholdB)
            let length = simd_distance(a, b)
            guard length > 1 else { continue }
            let dir = simd_normalize(b - a)
            let yaw = atan2(-dir.z, dir.x)
            let half = Float(runway.width) / 2
            let frame = HubMeshBatch.translation(a) * HubMeshBatch.yaw(yaw)
            with(.lamps, .runwayLight) { batch in
                batch.transform = frame
                var t: Float = 20
                while t < length - 20 {
                    for side: Float in [-1, 1] {
                        batch.box(center: [t, 0, side * (half + 2.5)], size: [1.4, 0.7, 1.4])
                    }
                    t += 60
                }
                // Approach lights: a centreline of bars out from each end,
                // with a crossbar 150 m out.
                for end: Float in [0, 1] {
                    let out: Float = end == 0 ? -1 : 1
                    let base: Float = end == 0 ? 0 : length
                    var d: Float = 30
                    while d <= 300 {
                        batch.box(center: [base + out * d, 0, 0], size: [1.2, 0.9, d == 150 ? 30 : 6])
                        d += 30
                    }
                }
                batch.transform = matrix_identity_float4x4
            }
            with(.lamps, .thresholdLight) { batch in
                batch.transform = frame
                for x: Float in [-3, length + 3] {
                    var z = -half
                    while z <= half + 0.01 {
                        batch.box(center: [x, 0, z], size: [1.2, 0.7, 1.2])
                        z += 4.5
                    }
                }
                batch.transform = matrix_identity_float4x4
            }
        }
        for p in layout.pieces where p.kind == .taxiway {
            let c = Self.f(p.center)
            let alongX = p.size.x >= p.size.z
            let length = Float(alongX ? p.size.x : p.size.z), width = Float(alongX ? p.size.z : p.size.x)
            with(.lamps, .taxiEdgeLight) { batch in
                var t = -length / 2 + 15
                while t < length / 2 - 15 {
                    for side: Float in [-1, 1] {
                        let off = side * (width / 2 + 1.5)
                        let at: SIMD3<Float> = alongX ? [c.x + t, 0, c.z + off] : [c.x + off, 0, c.z + t]
                        batch.box(center: at, size: [1.0, 0.6, 1.0])
                    }
                    t += 45
                }
            }
        }
    }

    /// Floodlight masts along the apron's open edge: tall poles with a lamp
    /// head, and a wide pool of light on the concrete at night.
    private mutating func apronMasts() {
        let terminalZ = Float(layout.terminal.minZ)
        for p in layout.pieces where p.kind == .apron && p.variant == 0 {
            let r = p.groundBounds
            // The edge away from the terminal faces the taxiway.
            let farZ = Float(abs(r.minZ - Double(terminalZ)) > abs(r.maxZ - Double(terminalZ)) ? r.minZ : r.maxZ)
            let inward: Float = farZ < Float(r.center.z) ? 1 : -1
            let count = max(2, Int(r.width / 170) + 1)
            for i in 0..<count {
                let x = Float(r.minX) + 20 + (Float(r.width) - 40) * Float(i) / Float(max(1, count - 1))
                let base = SIMD3<Float>(x, 0, farZ + inward * 6)
                if let mast = modelBounds("apronMast") {
                    // The authored mast at the same 32 m, its lamps (+X) turned to the apron.
                    let k = 32 / max(1, mast.hi.y - mast.lo.y)
                    batchModel("apronMast", layer: .airside,
                               matrix: HubMeshBatch.translation(base) * HubMeshBatch.yaw(-inward * .pi / 2)
                                   * HubMeshBatch.scale([k, k, k]))
                } else {
                    with(.airside, .darkMetal) {
                        $0.cylinder(base: base, radius: 0.55, topRadius: 0.35, height: 32, segments: 8)
                        $0.box(center: base + [0, 31.4, 0], size: [5.4, 0.4, 0.6])
                    }
                    with(.lamps, .lamp) { $0.box(center: base + [0, 31.8, inward * 0.5], size: [5.0, 1.0, 1.0]) }
                }
                with(.lamps, .lampPool) {
                    $0.plane(center: base + [0, 0.26, inward * 26], width: 64, depth: 56)
                }
                blob(base, w: 3, d: 3)
            }
        }
    }

    /// A striped windsock beside each runway's first threshold.
    private mutating func windsocks() {
        for runway in layout.runways {
            let a = Self.f(runway.thresholdA), b = Self.f(runway.thresholdB)
            guard simd_distance(a, b) > 1 else { continue }
            let dir = simd_normalize(b - a)
            let side = SIMD3<Float>(-dir.z, 0, dir.x)
            let base = a + dir * 260 + side * (Float(runway.width) / 2 + 55)
            with(.airside, .darkMetal) { $0.cylinder(base: base, radius: 0.2, height: 9, segments: 6) }
            // The sock streams downwind: four bands narrowing away from the
            // mast, alternating orange and white.
            let wind = simd_normalize(dir * 0.7 + side * 0.7)
            let yaw = atan2(-wind.z, wind.x)
            for k in 0..<4 {
                let along = 0.9 + Float(k) * 1.3
                let size = 1.25 - Float(k) * 0.18
                let key: HubMaterialKey = k % 2 == 0 ? .cone : .white
                with(.airside, key) {
                    $0.box(center: base + wind * along + [0, 8.2 - Float(k) * 0.12 - size / 2, 0],
                           size: [1.3, size, size], yaw: yaw)
                }
            }
            with(.markings, .marking) { $0.cylinder(base: base + [0, 0.1, 0], radius: 7, height: 0.05, segments: 20) }
        }
    }

    /// The airside fence: posts and two rails round the far three sides of
    /// the airfield, the terminal and its kerb closing the fourth.
    private mutating func perimeterFence() {
        let airside = layout.pieces.filter { [.runway, .taxiway, .apron].contains($0.kind) }.map(\.groundBounds)
        guard var r = airside.first else { return }
        for b in airside.dropFirst() { r = r.union(b) }
        let minX = Float(r.minX) - 60, maxX = Float(r.maxX) + 60, minZ = Float(r.minZ) - 60
        let maxZ = Float(layout.terminal.minZ) - 5
        guard maxZ > minZ + 20 else { return }
        let runs: [(SIMD3<Float>, SIMD3<Float>)] = [
            ([minX, 0, maxZ], [minX, 0, minZ]), ([minX, 0, minZ], [maxX, 0, minZ]), ([maxX, 0, minZ], [maxX, 0, maxZ]),
        ]
        with(.airside, .darkMetal) { batch in
            for (a, b) in runs {
                let length = simd_distance(a, b)
                let d = simd_normalize(b - a)
                let yaw = atan2(-d.z, d.x)
                let mid = (a + b) / 2
                for y: Float in [1.2, 2.6] {
                    batch.box(center: mid + [0, y, 0], size: [length, 0.14, 0.14], yaw: yaw)
                }
                var t: Float = 0
                while t <= length {
                    batch.box(center: a + d * t, size: [0.22, 3, 0.22])
                    t += 14
                }
            }
        }
    }

    /// Stand numbers painted at the head of each lead-in line, reading from
    /// the taxilane towards the gate.
    private mutating func standNumbers() {
        for stand in layout.stands {
            let fwd = SIMD3<Float>(Float(cos(stand.heading)), 0, Float(-sin(stand.heading)))
            let len = Float(HubAircraftEnvelope.length(stand.maxCategory))
            // Beside the lead-in line, not on it.
            let right = SIMD3<Float>(fwd.z * -1, 0, fwd.x)
            let at = Self.f(stand.nose) - fwd * (len + 18) + right * 7
            let mesh = HubModelCache.shared.text("\(stand.gate)", extrusionDepth: 0.02, size: 6, weight: .heavy)
            let text = ModelEntity(mesh: mesh, materials: [materials[.marking]])
            text.components.set(HubMaterialTag(key: .marking))
            let b = mesh.bounds
            text.position = [-b.center.x, -b.center.y, 0]
            let holder = Entity()
            holder.addChild(text)
            // Lay the text flat (its up becomes −z), then turn it so its up
            // points along the lead-in towards the nose.
            holder.orientation = simd_quatf(angle: Float(stand.heading) - .pi / 2, axis: [0, 1, 0])
                * simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
            holder.position = [at.x, 0.13, at.z]
            extras.append((.markings, holder))
        }
    }

    // MARK: Interior (cutaway)

    private mutating func placeInterior(_ p: HubPiece) {
        if hasPharmacy {
            // The authored pharmacy brings its own shelves and counter: the
            // bay's first three shelves and its unnamed counter stand behind
            // its front.
            if (p.kind == .shopShelf && p.variant < 3) || (p.kind == .cafeCounter && p.label == nil) { return }
            if p.kind == .shopFront, placePharmacy(p) { return }
        }
        if p.kind == .queueBarrier, placeStanchions(p) { return }
        if placeAuthored(p, floor: 1.7) { return }
        if hasAuthoredInterior, [.floorSlab, .mezzanine, .escalator, .flightBoard].contains(p.kind) { return }
        let c = Self.f(p.center)
        let w = Float(p.size.x), h = Float(p.size.y), d = Float(p.size.z)
        let yaw = Float(p.yaw)
        let fl: Float = 1.7 // floor level inside the hall
        let base = SIMD3<Float>(c.x, fl, c.z)
        switch p.kind {
        case .floorSlab:
            with(.interior, .concreteLight) { $0.box(center: c + [0, 1.6, 0], size: [w, 0.1, d]) }
            // Walkway strips, slightly darker, as in the reference's floor.
            with(.interior, .concrete) {
                $0.box(center: c + [0, 1.7, d * 0.18], size: [w - 4, 0.02, 3])
                $0.box(center: c + [0, 1.7, -d * 0.12], size: [w - 4, 0.02, 3])
            }
        case .mezzanine:
            with(.interior, .building) {
                $0.box(center: c, size: [w, 0.6, d], bottom: true)
                // Back wall up to the roof, where the departure board hangs.
                $0.box(center: c + [0, -c.y + fl, -d / 2 - 0.2], size: [w, 14, 0.4])
            }
            with(.interior, .glass) { $0.box(center: c + [0, 0.6, d / 2 - 0.1], size: [w, 1.1, 0.12]) }
            with(.interior, .darkMetal) { $0.box(center: c + [0, 1.7, d / 2 - 0.1], size: [w, 0.08, 0.16]) }
            // Along an authored pharmacy's frontage its shop units carry the
            // deck; a column there would stand inside a shop.
            let shops: [ClosedRange<Float>] = hasPharmacy
                ? layout.interior.pieces.filter { $0.kind == .shopFront }.map { shop in
                    Float(shop.center.x - shop.size.x / 2 - 0.5)...Float(shop.center.x + shop.size.x / 2 + 0.5)
                }
                : []
            with(.interior, .white) {
                var x = c.x - w / 2 + 6
                while x < c.x + w / 2 {
                    if !shops.contains(where: { span in span.contains(x) }) {
                        $0.box(center: [x, fl, c.z + d / 2 - 1], size: [0.7, c.y - fl, 0.7])
                    }
                    x += 12
                }
            }
        case .escalator:
            // A straight stair with glass sides, rising from the hall floor
            // (front, +z) to the mezzanine (back, -z).
            let rise: Float = 4.9, run = d // hall floor (1.7) to mezzanine deck (6.6)
            let steps = 18
            with(.interior, .white) { b in
                for i in 0..<steps {
                    let t = Float(i) / Float(steps)
                    b.box(center: [c.x, fl + rise * t - 0.05, c.z + run / 2 - run * t - run / Float(steps) / 2],
                          size: [w, rise / Float(steps) + 0.05, run / Float(steps)])
                }
            }
            with(.interior, .glass) { b in
                for side: Float in [-1, 1] {
                    b.transform = HubMeshBatch.translation([c.x + side * (w / 2 + 0.05), fl, c.z])
                        * HubMeshBatch.roll(atan2(rise, run))
                    b.box(center: [0, 0.4, 0], size: [0.1, 1.1, sqrt(rise * rise + run * run)])
                    b.transform = matrix_identity_float4x4
                }
            }
        case .checkInDesk:
            with(.interior, .white) { $0.box(center: base, size: [w, h, d], yaw: yaw) }
            with(.interior, .darkMetal) { $0.box(center: base + [0, h, 0], size: [w + 0.2, 0.08, d + 0.2], yaw: yaw) }
        case .kiosk:
            // White rounded pedestal with a tilted blue screen.
            with(.interior, .white) {
                $0.box(center: base, size: [0.55, 1.1, 0.45])
                $0.box(center: base + [0, 1.1, -0.05], size: [0.7, 0.55, 0.3])
            }
            with(.interior, .kioskScreen) { b in
                b.transform = HubMeshBatch.translation(base + [0, 1.38, 0.12]) * HubMeshBatch.roll(-0.45)
                b.box(center: [0, -0.22, 0], size: [0.6, 0.44, 0.04])
                b.transform = matrix_identity_float4x4
            }
        case .securityLane:
            // An e-gate: white pedestal with glass flaps.
            with(.interior, .white) { $0.box(center: base, size: [0.35, h, d]) }
            with(.interior, .glass) {
                $0.box(center: base + [0.5, 0.5, 0], size: [0.7, 0.8, 0.06])
            }
            with(.interior, .screen) { $0.box(center: base + [0, h, d / 2 - 0.3], size: [0.3, 0.25, 0.05]) }
        case .metalDetector:
            with(.interior, .white) {
                $0.box(center: base + [-w / 2, 0, 0], size: [0.25, h, d])
                $0.box(center: base + [w / 2, 0, 0], size: [0.25, h, d])
                $0.box(center: base + [0, h, 0], size: [w + 0.25, 0.3, d])
            }
        case .queueBarrier:
            with(.interior, .darkMetal) {
                let rows = max(2, Int(d / 2.4))
                for r in 0...rows {
                    let z = c.z - d / 2 + Float(r) * d / Float(rows)
                    // Alternate gaps at the ends make the maze.
                    let shift: Float = r % 2 == 0 ? 0.8 : -0.8
                    $0.box(center: [c.x + shift, fl + 0.9, z], size: [w - 1.6, 0.06, 0.05])
                    for k in 0...3 {
                        $0.cylinder(base: [c.x + shift - (w - 1.6) / 2 + Float(k) * (w - 1.6) / 3, fl, z],
                                    radius: 0.05, height: 0.95, segments: 5, caps: false)
                    }
                }
            }
        case .shopShelf:
            with(.interior, .houseWood) {
                $0.box(center: base, size: [w, h, d], yaw: yaw)
            }
            // Rows of stock on the front face: small boxes in mixed colours
            // and heights, so the shelves read stocked (reference shot C).
            let colours = [2, 3, 4, 6, 0, 1, 5]
            let face = SIMD3<Float>(sin(yaw), 0, cos(yaw)) * (d / 2 + 0.02)
            let along = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
            let perRow = max(3, Int(w * 0.9 / 0.5))
            let rowH = (h - 0.5) / 4
            for k in 0..<4 {
                for i in 0..<perRow {
                    let n = i * 7 + k * 3 + p.variant
                    let key = HubMaterialKey.cloth(colours[n % colours.count])
                    let x = -w * 0.45 + (Float(i) + 0.5) * (w * 0.9 / Float(perRow))
                    let tall = rowH * (0.45 + 0.25 * Float(n % 3))
                    with(.interior, key) {
                        $0.box(center: base + face + along * x + [0, 0.3 + Float(k) * rowH, 0],
                               size: [w * 0.9 / Float(perRow) * 0.8, tall, 0.2], yaw: yaw)
                    }
                }
            }
            if let label = p.label { sign(label, at: base + [0, h + 0.5, d / 2 + 0.1], width: w) }
        case .shopFront:
            // Dark fascia band with the shop's name, over an open front.
            with(.interior, .darkMetal) {
                $0.box(center: base + [0, h - 1.1, 0], size: [w, 1.1, d])
                $0.box(center: base + [-w / 2, 0, 0], size: [0.4, h, d])
                $0.box(center: base + [w / 2, 0, 0], size: [0.4, h, d])
            }
            if let label = p.label { sign(label, at: base + [0, h - 0.95, d / 2 + 0.05], width: w * 0.5) }
        case .gondola:
            with(.interior, .white) { $0.box(center: base, size: [w, h, d]) }
            for k in 0..<3 {
                with(.interior, .cloth([3, 5, 2, 6][(k + p.variant) % 4])) {
                    $0.box(center: base + [0, 0.25 + Float(k) * 0.4, 0], size: [w + 0.15, 0.25, d * 0.92])
                }
            }
        case .cafeCounter:
            with(.interior, .houseWood) { $0.box(center: base, size: [w, h, d]) }
            with(.interior, .white) { $0.box(center: base + [0, h, 0], size: [w + 0.2, 0.08, d + 0.2]) }
            with(.interior, .glass) { $0.box(center: base + [-w * 0.25, h + 0.08, 0], size: [w * 0.4, 0.45, d * 0.8]) }
            with(.interior, .darkMetal) { $0.box(center: base + [w * 0.3, h + 0.08, -d * 0.2], size: [0.7, 0.6, 0.5]) }
            if let label = p.label { sign(label, at: base + [0, h + 2.4, -d / 2], width: w * 0.5) }
        case .luggageTrolley:
            with(.interior, .white) {
                $0.box(center: base + [0, 0.25, 0], size: [w, 0.1, d])
                $0.box(center: base + [-w / 2, 0.25, 0], size: [0.08, 1.0, d])
            }
            with(.interior, .cloth(6)) {
                $0.box(center: base + [0.1, 0.35, 0], size: [w * 0.7, 0.45, d * 0.8])
                $0.box(center: base + [0.1, 0.8, 0], size: [w * 0.55, 0.35, d * 0.7])
            }
            with(.interior, .tyre) { $0.box(center: base, size: [w * 0.9, 0.25, d * 0.9]) }
        case .electricCart:
            with(.interior, .white) {
                $0.box(center: base + [0, 0.3, 0], size: [w, 0.5, d])
                $0.box(center: base + [w * 0.35, 0.8, 0], size: [0.4, 0.6, d * 0.9])
            }
            with(.interior, .darkMetal) {
                $0.box(center: base + [-w * 0.15, 0.8, 0], size: [w * 0.35, 0.15, d * 0.85])
                $0.box(center: base + [-w * 0.32, 0.95, 0], size: [0.12, 0.45, d * 0.85])
            }
            with(.interior, .tyre) { $0.box(center: base, size: [w * 0.85, 0.3, d * 0.95]) }
        case .wayfindingSign:
            with(.interior, .darkMetal) {
                $0.box(center: c + [0, fl, 0], size: [w, h, d])
                $0.box(center: c + [0, fl + h, 0], size: [0.06, 8 - c.y, 0.06])
            }
            with(.interior, .hiVis) { $0.box(center: c + [-w * 0.3, fl + h * 0.2, d / 2 + 0.01], size: [w * 0.3, h * 0.6, 0.02]) }
        case .seatRow:
            with(.interior, .darkMetal) { $0.box(center: base, size: [w, 0.45, d]) }
            with(.interior, .cloth(0)) {
                $0.box(center: base + [0, 0.45, 0.1], size: [w, 0.12, d * 0.7])
                $0.box(center: base + [0, 0.45, -d / 2 + 0.15], size: [w, 0.6, 0.15])
            }
        case .flightBoard:
            // Two big screens side by side on a dark frame (reference shot C).
            with(.interior, .darkMetal) { $0.box(center: c + [0, fl, 0], size: [w + 0.6, h + 0.6, d]) }
            with(.interior, .screen) {
                $0.box(center: c + [-w / 4 - 0.1, fl + 0.3, d / 2], size: [w / 2 - 0.3, h, 0.05])
                $0.box(center: c + [w / 4 + 0.1, fl + 0.3, d / 2], size: [w / 2 - 0.3, h, 0.05])
            }
            with(.interior, .grassBright) {
                for r in 0..<5 {
                    let y = fl + 0.6 + Float(r) * h / 5.5
                    $0.box(center: c + [-w / 4 - 0.1, y, d / 2 + 0.03], size: [w / 2 - 0.9, 0.12, 0.02])
                }
            }
            with(.interior, .marking) {
                for r in 0..<5 {
                    let y = fl + 0.6 + Float(r) * h / 5.5
                    $0.box(center: c + [w / 4 + 0.1, y, d / 2 + 0.03], size: [w / 2 - 0.9, 0.12, 0.02])
                }
            }
        case .bayPartition:
            // Glazed partition between bays: glass panes in a white frame,
            // so the next bay shows through (doll's-house rooms, shot C).
            with(.interior, .glass) { $0.box(center: base, size: [w * 0.4, h, d]) }
            with(.interior, .white) {
                $0.box(center: base + [0, h - 0.4, 0], size: [w, 0.4, d])
                $0.box(center: base, size: [w, 0.5, d])
                var z = c.z - d / 2
                while z <= c.z + d / 2 + 0.01 {
                    $0.box(center: [c.x, fl, z], size: [w, h, 0.3])
                    z += 6
                }
            }
        case .loungeBlock:
            with(.interior, .houseWood) { $0.box(center: c, size: [w, 0.3, d]) }
            with(.interior, .glass) { $0.box(center: c + [0, 0.3, d / 2], size: [w, h, 0.2]) }
            with(.interior, .cloth(4)) {
                for k in 0..<4 { $0.box(center: c + [-w / 2 + 4 + Float(k) * (w - 8) / 3, 0.3, 0], size: [3, 0.8, 2]) }
            }
        default: break
        }
    }

    /// A text label for shop fronts and counters.
    private mutating func sign(_ text: String, at position: SIMD3<Float>, width: Float) {
        let mesh = HubModelCache.shared.text(text, extrusionDepth: 0.04, size: 0.7, weight: .bold)
        let label = ModelEntity(mesh: mesh, materials: [materials[.white]])
        label.components.set(HubMaterialTag(key: .white))
        let bounds = label.visualBounds(relativeTo: nil)
        label.position = position + [-bounds.extents.x / 2, -bounds.extents.y / 2, 0]
        extras.append((.interior, label))
    }

    // MARK: Authored props without a procedural piece (docs/HUB_MODEL_LIST.md §2.8, §3, §5–§7)

    /// An authored model's bounds in its own frame; nil when it doesn't ship
    /// or can't be batched (the caller then keeps its procedural stand-in,
    /// or draws nothing where there never was one).
    private mutating func modelBounds(_ slot: String) -> (lo: SIMD3<Float>, hi: SIMD3<Float>)? {
        if let hit = boundsCache[slot] { return hit }
        guard let raw = library?.raw(slot) else { return nil }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for (_, batch) in raw {
            for v in batch.positions {
                lo = simd_min(lo, v)
                hi = simd_max(hi, v)
            }
        }
        guard lo.x <= hi.x else { return nil }
        boundsCache[slot] = (lo, hi)
        return (lo, hi)
    }

    /// Merges an authored model into the static batches at `matrix`, as the
    /// procedural pieces are: one draw per material however many copies.
    /// Outside the hall its lamp parts join the lamp layer, as the
    /// procedural lamp heads do. False when no file ships.
    @discardableResult
    private mutating func batchModel(_ slot: String, layer: HubLayer, matrix: float4x4,
                                     remap: (HubMaterialKey) -> HubMaterialKey = { $0 }) -> Bool {
        guard let raw = library?.raw(slot) else { return false }
        for (key, batch) in raw {
            let mapped = remap(key)
            let target: HubLayer = mapped == .lamp && layer != .interior ? .lamps : layer
            with(target, mapped) { $0.append(batch, matrix: matrix) }
        }
        return true
    }

    /// Fin barriers and the boom's stripes are red (the clothes palette's).
    nonisolated private static func red(_ key: HubMaterialKey) -> HubMaterialKey {
        if case .cloth = key { return .cloth(1) }
        return key
    }

    /// A street lamp: pole at `base`, its head reaching along `arm`, scaled
    /// to `height`. False when no authored lamp ships.
    private mutating func streetLamp(at base: SIMD3<Float>, arm: SIMD3<Float>, height: Float) -> Bool {
        guard let box = modelBounds("streetLamp") else { return false }
        let k = height / max(0.1, box.hi.y - box.lo.y)
        let dir = simd_normalize(SIMD3<Float>(arm.x, 0, arm.z))
        // The pole stands at the model's -X end; its base is 0.2 m in radius.
        let pole = (box.lo.x + 0.2) * k
        return batchModel("streetLamp", layer: .landside,
                          matrix: HubMeshBatch.translation(base - dir * pole) * HubMeshBatch.yaw(atan2(-dir.z, dir.x))
                              * HubMeshBatch.scale([k, k, k]))
    }

    private var hasPharmacy: Bool { library?.has("shop_pharmacy") ?? false }

    /// The pharmacy under the mezzanine: authored shop units side by side
    /// across its frontage, each stretched a little to fill its share,
    /// their fronts on the shop front's line and the name on the fascia.
    private mutating func placePharmacy(_ p: HubPiece) -> Bool {
        guard let box = modelBounds("shop_pharmacy") else { return false }
        let ext = box.hi - box.lo
        guard ext.z > 0.1 else { return false }
        let c = Self.f(p.center), fl: Float = 1.7
        let width = Float(p.size.x)
        let count = max(1, Int((width / ext.z).rounded()))
        let unit = width / Float(count)
        // On the shop front's line, just under the mezzanine's edge, where
        // the fascia shows; the units carry the deck there (`mezzanine`
        // leaves out its columns along the frontage).
        let front = c.z + Float(p.size.z) / 2
        for i in 0..<count {
            let x = c.x - width / 2 + unit * (Float(i) + 0.5)
            // Open front (+X) to the hall (+z); the unit's width runs along x.
            let m = HubMeshBatch.translation([x, fl, front - box.hi.x]) * HubMeshBatch.yaw(-.pi / 2)
                * HubMeshBatch.scale([1, 1, unit / ext.z])
            batchModel("shop_pharmacy", layer: .interior, matrix: m)
            if i == 0 {
                // The pharmacist behind the first unit's counter.
                let at = m * SIMD4<Float>(-0.1, 0, -2.6, 1)
                staff(at: [at.x, at.y, at.z], yaw: -.pi / 2)
            }
        }
        if let label = p.label {
            // On the middle unit's fascia, clear of the pilasters between units.
            let x = c.x - width / 2 + unit * (Float((count - 1) / 2) + 0.5)
            sign(label, at: [x, fl + box.hi.y - 0.5, front + 0.06], width: unit * 0.5)
        }
        return true
    }

    /// The kiosks' queue maze from authored belt segments: rows across the
    /// maze, open at alternate ends, each row tiled with segments stretched
    /// a little so their posts (2 m apart in the model) meet.
    private mutating func placeStanchions(_ p: HubPiece) -> Bool {
        guard modelBounds("stanchion_belt") != nil else { return false }
        let c = Self.f(p.center), fl: Float = 1.7
        let w = Float(p.size.x), d = Float(p.size.z)
        let rows = max(2, Int(d / 2.4))
        let run = w - 1.6
        let n = max(1, Int((run / 2).rounded()))
        let stretch = run / Float(n) / 2
        for r in 0...rows {
            let z = c.z - d / 2 + Float(r) * d / Float(rows)
            let shift: Float = r % 2 == 0 ? 0.8 : -0.8
            for i in 0..<n {
                let x = c.x + shift - run / 2 + (Float(i) + 0.5) * run / Float(n)
                batchModel("stanchion_belt", layer: .interior,
                           matrix: HubMeshBatch.translation([x, fl, z]) * HubMeshBatch.scale([stretch, 1, 1]))
            }
        }
        return true
    }

    /// Terminal staff, drawn twice life size as the hall's travellers are,
    /// their front (+X) turned to `yaw`.
    private mutating func staff(at p: SIMD3<Float>, yaw: Float) {
        batchModel("person_staff", layer: .interior,
                   matrix: HubMeshBatch.translation(p) * HubMeshBatch.yaw(yaw) * HubMeshBatch.scale([2, 2, 2]))
    }

    /// Staff behind the counters, beside the security arches and at the end
    /// of each e-gate row; potted plants at the seat rows and either side of
    /// the café.
    private mutating func hallExtras() {
        let fl: Float = 1.7
        let seatHalf = modelBounds("seatRow").map { ($0.hi.x - $0.lo.x) / 2 }
        for p in layout.interior.pieces {
            let c = Self.f(p.center)
            let w = Float(p.size.x), d = Float(p.size.z)
            switch p.kind {
            case .cafeCounter:
                // The pharmacy's own counter brought its pharmacist (`placePharmacy`).
                if hasPharmacy && p.label == nil { continue }
                // Behind the counter (airside), facing the customers.
                let spots: [Float] = p.label == nil ? [0.15] : [-0.22, 0.22]
                for dx in spots {
                    staff(at: [c.x + dx * w, fl, c.z - d / 2 - 0.9], yaw: -.pi / 2)
                }
                guard p.label != nil else { continue }
                for side: Float in [-1, 1] {
                    batchModel("plant_pot", layer: .interior,
                               matrix: HubMeshBatch.translation([c.x + side * (w / 2 + 0.9), fl, c.z]))
                }
            case .metalDetector:
                // An officer beside each arch, turned towards it.
                staff(at: [c.x + w / 2 + 0.9, fl, c.z + 0.6], yaw: .pi)
            case .securityLane where p.variant == 5:
                staff(at: [c.x + 2.2, fl, c.z], yaw: .pi)
            case .seatRow:
                let half = seatHalf ?? w / 2
                for side: Float in [-1, 1] {
                    batchModel("plant_pot", layer: .interior,
                               matrix: HubMeshBatch.translation([c.x + side * (half + 0.6), fl, c.z]))
                }
            default:
                break
            }
        }
    }

    /// At every stand, on the starboard side clear of the turnaround: a
    /// ground power unit beside the nose with its chocks, and red fin
    /// barriers along the boarding walkway. Nothing on a service lane or
    /// inside the terminal and piers.
    private mutating func standEquipment() {
        let lanes = layout.serviceLanes.map { $0.points.map(Self.f) }
        func nearLane(_ p: SIMD3<Float>, _ clearance: Float) -> Bool {
            for points in lanes {
                for (a, b) in zip(points, points.dropFirst()) {
                    let ab = SIMD2<Float>(b.x - a.x, b.z - a.z), ap = SIMD2<Float>(p.x - a.x, p.z - a.z)
                    let t = max(0, min(1, simd_dot(ap, ab) / max(simd_length_squared(ab), 0.001)))
                    if simd_length(ap - ab * t) < clearance { return true }
                }
            }
            return false
        }
        let buildings = [layout.terminal] + layout.pieces.filter { $0.kind == .pier }.map(\.groundBounds)
        func indoors(_ p: SIMD3<Float>) -> Bool {
            buildings.contains { r in
                Double(p.x) > r.minX - 1 && Double(p.x) < r.maxX + 1 && Double(p.z) > r.minZ - 1 && Double(p.z) < r.maxZ + 1
            }
        }
        // A 3 GB device (`HubDevice.isLowMemory`) keeps the power units but
        // leaves out the fins and chocks: hundreds of copies few would miss.
        let decor = !HubDevice.isLowMemory
        let fins = decor && modelBounds("barrier_fin") != nil
        for stand in layout.stands {
            let h = Float(stand.heading)
            let fwd = SIMD3<Float>(cos(h), 0, -sin(h))
            let right = SIMD3<Float>(cos(h - .pi / 2), 0, -sin(h - .pi / 2))
            let nose = Self.f(stand.nose)
            let gpu = nose - fwd * 2 + right * 7
            if !nearLane(gpu, 4.5) {
                batchModel("gpu", layer: .airside, matrix: HubMeshBatch.translation(gpu) * HubMeshBatch.yaw(h))
                if decor {
                    // Small and flat: no shadow worth a draw.
                    batchModel("wheelChock", layer: .markings,
                               matrix: HubMeshBatch.translation(nose + fwd * 0.4 + right * 7) * HubMeshBatch.yaw(h + .pi / 2))
                }
            }
            guard fins else { continue }
            let points = stand.queue.points.map { SIMD3<Float>(Float($0.x), 0, Float($0.z)) }
            var s: Float = 5 // clear of the bridge's rotunda
            for (a, b) in zip(points, points.dropFirst()) {
                let seg = b - a, len = simd_length(seg)
                guard len > 0.1 else { continue }
                let dir = seg / len
                // On the walkway's apron side, away from the building the jet faces.
                var side = SIMD3<Float>(dir.z, 0, -dir.x)
                if simd_dot(side, fwd) > 0 { side = -side }
                while s < len {
                    let at = a + dir * s + side * 2.4
                    if !indoors(at) && !nearLane(at, 4) {
                        // In line along the walkway; flat enough to skip the shadow pass.
                        batchModel("barrier_fin", layer: .markings,
                                   matrix: HubMeshBatch.translation(at) * HubMeshBatch.yaw(atan2(-dir.z, dir.x)),
                                   remap: Self.red)
                    }
                    s += 3.2
                }
                s -= len
            }
        }
    }

    /// The district's entrance guardhouse and its kerbs lined with path
    /// lights, the night shot's rows of points of light. Its streets are
    /// the narrow ones: 12 m, where avenues and connectors are 20 m and more.
    private mutating func districtExtras() {
        let roads = layout.pieces.filter { $0.kind == .road && $0.yaw == 0 }
        let streets = roads.filter { min($0.size.x, $0.size.z) < 13 }
        var keepClear: [HubRect] = roads.map(\.groundBounds)
        // The guardhouse on the south kerb at the west end of the district's
        // first street: booth facing the road (north), the boom across its
        // inbound half, the sliding gate to the west.
        if let box = modelBounds("guardhouse"),
           let entrance = streets.filter({ $0.size.x > $0.size.z && $0.center.x > 0 })
               .min(by: { $0.center.z < $1.center.z }) {
            let r = entrance.groundBounds
            let ext = box.hi - box.lo
            let centre = SIMD3<Float>(Float(r.minX) + 9, 0, Float(r.maxZ) + 3.5 - ext.x / 2)
            batchModel("guardhouse", layer: .landside,
                       matrix: HubMeshBatch.translation(centre) * HubMeshBatch.yaw(.pi / 2), remap: Self.red)
            keepClear.append(HubRect(minX: Double(centre.x - ext.z / 2), minZ: Double(r.maxZ),
                                     maxX: Double(centre.x + ext.z / 2), maxZ: Double(r.maxZ) + 3.6))
        }
        // A 3 GB device skips the path lights' few hundred copies.
        guard !HubDevice.isLowMemory, modelBounds("pathLight") != nil else { return }
        func clear(_ x: Float, _ z: Float) -> Bool {
            !keepClear.contains { Double(x) > $0.minX - 0.3 && Double(x) < $0.maxX + 0.3 && Double(z) > $0.minZ - 0.3 && Double(z) < $0.maxZ + 0.3 }
        }
        for street in streets {
            let r = street.groundBounds
            let alongX = r.width >= r.depth
            let length = Float(alongX ? r.width : r.depth)
            var t: Float = 6
            while t < length - 6 {
                for edge in 0..<2 {
                    let out: Float = edge == 0 ? -0.8 : 0.8
                    let x = alongX ? Float(r.minX) + t : Float(edge == 0 ? r.minX : r.maxX) + out
                    let z = alongX ? Float(edge == 0 ? r.minZ : r.maxZ) + out : Float(r.minZ) + t
                    if clear(x, z) {
                        batchModel("pathLight", layer: .lamps, matrix: HubMeshBatch.translation([x, 0, z]))
                    }
                }
                t += 9
            }
        }
    }

    /// Two lorries in the drop-off bay along the terminal kerb, between the
    /// pavement and the canopy's columns, facing the way the near lane runs.
    private mutating func kerbTrucks() {
        guard modelBounds("vehicle_boxTruck") != nil else { return }
        let t = layout.terminal
        let kerbZ = Float(t.maxZ) + 16
        for f: Float in [0.17, -0.42] {
            let at = SIMD3<Float>(Float(t.center.x) + Float(t.width) * f, 0.12, kerbZ - 7.6)
            batchModel("vehicle_boxTruck", layer: .landside,
                       matrix: HubMeshBatch.translation(at) * HubMeshBatch.yaw(.pi))
            blob(at, w: 9.5, d: 3.4, y: 0.16)
        }
    }
}
