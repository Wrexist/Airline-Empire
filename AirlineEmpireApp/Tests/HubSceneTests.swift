import XCTest
import RealityKit
import simd
import AirlineEmpireCore
@testable import AirlineEmpire

/// The 3D hub's fixes from docs/audit app-hub (HUB-01, 04, 06, 10, 11, 13).
/// The hub needs iOS 18; on an older simulator these skip.
@MainActor
final class HubSceneTests: XCTestCase {
    // MARK: HUB-04 device tier

    func testFourGigabytePhonesGetTheReducedHub() {
        // iPhone XR / SE 2 (3 GB), XS / 11 (4 GB), 12 mini (4 GB): reduced.
        XCTAssertEqual(HubDevice.tier(physicalMemory: 3_000_000_000), .reduced)
        XCTAssertEqual(HubDevice.tier(physicalMemory: 3_900_000_000), .reduced)
        XCTAssertEqual(HubDevice.tier(physicalMemory: 4_100_000_000), .reduced)
        // 6 GB and up (iPhone 13 Pro, 14, every iPad Pro since 2020): full.
        XCTAssertEqual(HubDevice.tier(physicalMemory: 5_900_000_000), .full)
        XCTAssertEqual(HubDevice.tier(physicalMemory: 7_900_000_000), .full)
        XCTAssertEqual(HubDevice.tier(physicalMemory: 16_000_000_000), .full)
    }

    func testLowMemoryDevicesAreAlwaysInTheReducedTier() {
        if HubDevice.isLowMemory { XCTAssertTrue(HubDevice.isReduced) }
    }

    // MARK: HUB-01 the model and its scene go with the hub

    func testHubModelAndSceneAreReleasedWhenTheHubCloses() throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("The hub needs iOS 18") }
        let catalog = try ContentCatalog.loadBundled()
        let spec = try XCTUnwrap(catalog.airport("ARN"))
        weak var weakModel: HubScreenModel?
        weak var weakScene: HubSceneController?
        autoreleasepool {
            let model = HubScreenModel(airport: "ARN", spec: spec, facilities: AirportFacilities(), uiTest: true)
            // What the screen sets on the model captures nothing of the
            // screen; the hub switch is a request the screen observes.
            model.onCue = { _ in }
            model.requestHub("ARN")
            XCTAssertNil(model.requestedHub, "the hub already shown is not a switch")
            model.requestHub("LHR")
            XCTAssertEqual(model.requestedHub, "LHR")
            weakModel = model
            weakScene = model.scene
        }
        XCTAssertNil(weakModel, "the hub's model outlived it")
        XCTAssertNil(weakScene, "the hub's scene outlived it")
    }

    // MARK: HUB-06 the hall is built when the cutaway shows

    func testTerminalCrowdIsBuiltOnlyForTheCutaway() throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("The hub needs iOS 18") }
        let catalog = try ContentCatalog.loadBundled()
        let spec = try XCTUnwrap(catalog.airport("ARN"))
        let state = ScenarioBootstrap.newGame(scenario: "founder", worldSeed: 42, startYear: 2030)
        let layout = HubLayout.make(airport: spec)
        let scene = HubSceneController(layout: layout, idleDrift: false)
        let snapshot = try XCTUnwrap(state.hubSnapshot(airport: "ARN", catalog: catalog, layout: layout))
        scene.apply(snapshot, focus: snapshot.focusStand, groundServices: 0,
                    terminalLoad: snapshot.kpis.terminalLoad)
        scene.show(.overview, focus: snapshot.focusStand, animated: false)
        XCTAssertFalse(scene.hasInterior, "the hall was built before anyone looked inside")
        scene.show(.terminal, focus: snapshot.focusStand, animated: false)
        XCTAssertTrue(scene.hasInterior)
    }

    // MARK: HUB-05 the staged build makes the same scene, and stops when cancelled

    func testStagedBuildMakesTheSameSceneAsTheOneGoBuild() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("The hub needs iOS 18") }
        let catalog = try ContentCatalog.loadBundled()
        let spec = try XCTUnwrap(catalog.airport("ARN"))
        let layout = HubLayout.make(airport: spec)
        let whole = HubSceneController(layout: layout, idleDrift: false)
        let staged = await HubSceneController.build(layout: layout, idleDrift: false)
        let scene = try XCTUnwrap(staged, "an uncancelled build finishes")
        XCTAssertEqual(scene.layers.count, HubLayer.allCases.count)
        for layer in HubLayer.allCases {
            let a = try XCTUnwrap(whole.layers[layer]), b = try XCTUnwrap(scene.layers[layer])
            XCTAssertEqual(a.name, b.name)
            XCTAssertEqual(a.isEnabled, b.isEnabled, layer.rawValue)
            XCTAssertEqual(a.children.count, b.children.count, layer.rawValue)
            let ba = a.visualBounds(relativeTo: nil), bb = b.visualBounds(relativeTo: nil)
            XCTAssertEqual(ba.isEmpty, bb.isEmpty, layer.rawValue)
            if !ba.isEmpty, !bb.isEmpty {
                XCTAssertLessThan(simd_distance(ba.min, bb.min), 0.01, layer.rawValue)
                XCTAssertLessThan(simd_distance(ba.max, bb.max), 0.01, layer.rawValue)
            }
        }
        XCTAssertEqual(whole.dynamics.root.children.count, scene.dynamics.root.children.count)
        XCTAssertNotNil(scene.layers[.ground]?.parent, "the layers are in the scene once built")
    }

    func testCancelledBuildReturnsNoScene() async throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("The hub needs iOS 18") }
        let catalog = try ContentCatalog.loadBundled()
        let layout = HubLayout.make(airport: try XCTUnwrap(catalog.airport("ARN")))
        // Cancelled before its first stage runs: the hub closed at once.
        let task = Task { @MainActor in await HubSceneController.build(layout: layout, idleDrift: false) }
        task.cancel()
        let scene = await task.value
        XCTAssertNil(scene)
    }

    // MARK: HUB-12 a rising pop-up re-places no other label

    func testRisingPopupDoesNotPlaceTheLabelsAgain() throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("The hub needs iOS 18") }
        let catalog = try ContentCatalog.loadBundled()
        let spec = try XCTUnwrap(catalog.airport("ARN"))
        let state = ScenarioBootstrap.newGame(scenario: "founder", worldSeed: 42, startYear: 2030)
        let layout = HubLayout.make(airport: spec)
        let scene = HubSceneController(layout: layout, idleDrift: false)
        scene.arView.frame = CGRect(x: 0, y: 0, width: 1_080, height: 810)
        let snapshot = try XCTUnwrap(state.hubSnapshot(airport: "ARN", catalog: catalog, layout: layout))
        scene.apply(snapshot, focus: snapshot.focusStand, groundServices: 0,
                    terminalLoad: snapshot.kpis.terminalLoad)
        scene.show(.overview, focus: snapshot.focusStand, animated: false)
        var sent: [(items: [HubProjectedAnchor], changed: Bool)] = []
        scene.onProjected = { items, changed in sent.append((items, changed)) }
        // Placed, then placed once more for the labels now showing; then
        // nothing moves.
        for _ in 0..<10 {
            let before = scene.fullPlacements
            scene.publishProjections()
            if scene.fullPlacements == before { break }
        }
        let placements = scene.fullPlacements
        scene.publishProjections()
        XCTAssertEqual(scene.fullPlacements, placements, "a still scene is not placed again")

        let centre = SIMD3<Float>(Float(layout.bounds.center.x), 0, Float(layout.bounds.center.z))
        scene.dynamics.launchPopup(at: centre, title: "180 pax", detail: "+$42,000")
        XCTAssertTrue(scene.dynamics.hasMovingAnchors)
        sent.removeAll()
        for _ in 0..<60 {
            scene.dynamics.update(1.0 / 60)
            scene.publishProjections()
        }
        XCTAssertEqual(scene.fullPlacements, placements, "a rising pop-up re-placed every label")
        // A list with a pop-up in it is sent as changed: the store skips
        // comparing every label.
        for list in sent where list.items.contains(where: { $0.anchor.id.hasPrefix("popup") }) {
            XCTAssertTrue(list.changed)
        }
    }

    func testAnchorStoreSkipsTheComparisonOnlyWhenToldOfAChange() throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("The hub needs iOS 18") }
        let store = HubAnchorStore()
        let item = HubProjectedAnchor(anchor: HubAnchor(id: "a", position: .zero, kind: .callout), point: .zero)
        store.set([item])
        XCTAssertEqual(store.items, [item])
        store.set([])
        XCTAssertTrue(store.items.isEmpty)
        store.set([item], changed: true)
        XCTAssertEqual(store.items, [item])
    }

    // MARK: HUB-10 the first real layout is framed again

    func testFirstLayoutIsReframedEvenAtThePlaceholderShape() throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("The hub needs iOS 18") }
        let catalog = try ContentCatalog.loadBundled()
        let spec = try XCTUnwrap(catalog.airport("ARN"))
        let scene = HubSceneController(layout: HubLayout.make(airport: spec), idleDrift: false)
        // Framed before layout, for the 4:3 placeholder.
        scene.show(.overview, focus: nil, animated: false)
        // A 4:3 iPad window: the same shape as the placeholder.
        scene.arView.frame = CGRect(x: 0, y: 0, width: 1_080, height: 810)
        XCTAssertTrue(scene.needsReframe)
        scene.show(.overview, focus: nil, animated: false)
        XCTAssertFalse(scene.needsReframe)
    }

    // MARK: HUB-11 the callout's box is where it is drawn

    func testCalloutBoxStaysInsideTheFreeArea() throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("The hub needs iOS 18") }
        let frees = [CGRect(x: 12, y: 104, width: 520, height: 180),   // phone on its side
                     CGRect(x: 14, y: 214, width: 760, height: 560),   // iPad
                     CGRect(x: 12, y: 250, width: 300, height: 360)]   // narrow window
        let anchors = [CGPoint(x: -30, y: -30), CGPoint(x: 400, y: 300), CGPoint(x: 2_000, y: 2_000)]
        for (k, free) in frees.enumerated() {
            for p in anchors {
                let box = HubSceneController.calloutBox(p, compact: k == 0, in: free)
                XCTAssertTrue(free.insetBy(dx: -0.5, dy: -0.5).contains(box), "\(box) outside \(free)")
            }
        }
    }

    // MARK: HUB-13 the blueprint's breathing is quantised

    func testBlueprintOpacityChangesInSteps() throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("The hub needs iOS 18") }
        // Two frames a sixtieth of a second apart at the slow end of the
        // breath land on the same step: no new component.
        let peak = Float.pi / 2 / 2.4
        XCTAssertEqual(HubFacilityYard.ghostStep(peak), HubFacilityYard.ghostStep(peak + 1.0 / 60))
        // The range is the old one, 0.20 to 0.44.
        let steps = (0..<600).map { HubFacilityYard.ghostStep(Float($0) / 60) }
        XCTAssertEqual(steps.min(), 0)
        XCTAssertEqual(steps.max(), 15)
        XCTAssertEqual(HubFacilityYard.ghostOpacity(0), 0.20, accuracy: 0.001)
        XCTAssertEqual(HubFacilityYard.ghostOpacity(15), 0.44, accuracy: 0.001)
    }
}
