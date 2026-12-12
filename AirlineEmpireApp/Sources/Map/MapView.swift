import SwiftUI
import UIKit
import AirlineEmpireCore

/// The world map, which is also the game's home screen
/// (docs/MAP_ARCHITECTURE.md; AE-048, docs/ROADMAP_DIRECTION_II.md Phase 27).
///
/// ## Home
///
/// Until AE-048 this was tab two and Home was a dashboard, which put the
/// game's atmosphere on one screen and its prompts on another. The map is now
/// the screen the game opens on: the world fills it, `MapHomeBriefing` puts
/// the airline's state and its one next move at the foot of it, and the
/// dashboard is a sheet behind that — `BriefingView`, reached in one tap,
/// with nothing removed from it.
///
/// ## Renderer
///
/// One `SwiftUI.Canvas` inside a `TimelineView`. Immediate-mode: the whole map
/// is a single view drawing a few thousand primitives per frame, rather than a
/// view per airport — which is what makes a SwiftUI map fall over. SpriteKit
/// would add a scene graph and a second run loop for objects that move every
/// frame anyway; Metal is a lot of machinery for ~3–5k path segments. Canvas
/// is the simplest thing that meets the requirement, and it composites on the
/// same path as the rest of the UI.
///
/// ## Layers, back to front
///
/// ocean → graticule → land → night → city lights → event regions →
/// opportunity arcs → rival routes → player routes → airports → flights →
/// labels
///
/// Order is the hierarchy: geography never draws over the network, and the
/// player's airline never draws under a rival's.
struct MapScreen: View {
    @Environment(GameController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.feedback) private var feedback
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Compact height is an iPhone on its side. The chrome there is laid out
    /// in a row, icon-only, so the map keeps a usable band (MAP-07).
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Where the player was looking, held by the shell rather than here — see
    /// `MapScreenMemory`. The four accessors below keep every use in this
    /// file reading as it did when these were this view's own `@State`.
    @Bindable var memory: MapScreenMemory
    private var camera: MapCamera { memory.camera }
    private var selection: MapHit? {
        get { memory.selection }
        nonmutating set { memory.selection = newValue }
    }
    private var overlay: MapOverlay {
        get { memory.overlay }
        nonmutating set { memory.overlay = newValue }
    }
    private var hasFramedHome: Bool {
        get { memory.hasFramedHome }
        nonmutating set { memory.hasFramedHome = newValue }
    }
    @State private var routeDraft: RouteDraft?
    @State private var airportDraft: AirportDraft?
    private struct AirportDraft: Identifiable {
        let airport: AirportCode
        var id: AirportCode { airport }
    }
    /// The dashboard, raised over the world. AE-048 moved Home *onto* the
    /// map; this is where everything the dashboard held went, and it is a
    /// sheet rather than a panel so the map keeps its whole surface
    /// (docs/ROADMAP_DIRECTION_II.md Phase 27).
    @State private var showingBriefing = false
    /// The aircraft market, which the first onboarding step opens directly.
    /// The same sheet the Airline tab presents — not a second market.
    @State private var showingAircraftMarket = false
    @State private var topChromeHeight: CGFloat = 0
    @State private var bottomChromeHeight: CGFloat = 0
    /// Frozen geometry from the last draw, so a tap resolves against exactly
    /// what the player saw rather than against a recomputed layout.
    @State private var hitGeometry = MapHitGeometry()
    /// Owned here, one per map screen: the cached geometry the frames replay.
    /// Plain state (not observable) — the draw reads and writes it without
    /// invalidating the view that is drawing.
    @State private var renderCache = MapRenderCache()
    /// Where the followed flight was last drawn. Plain state, written from
    /// inside the draw like `hitGeometry`, and read when the follow ends —
    /// see `MapFollowMemory`.
    @State private var followMemory = MapFollowMemory()
    /// A fixed epoch for the map's idle animations, so a breath or a ripple
    /// runs on its own steady clock rather than on the simulation's tick.
    @State private var animationEpoch = Date()
    /// Draw-cost and label-churn totals, collected only under
    /// `-AEUITestProbes` and published through the canvas's accessibility
    /// value so a UI test can drag the real map and read real numbers.
    @State private var drawStats = MapDrawStats()
    /// Read once per process. It was a scan of the launch arguments on every
    /// read — and it is read inside the draw, thirty times a second.
    private static let probesArgument =
        ProcessInfo.processInfo.arguments.contains("-AEUITestProbes")
    private var probesEnabled: Bool { Self.probesArgument }
    /// The last single tap, so a second one close behind it — within 0.3 s
    /// and 30 pt — reads as a double tap (`tapped(at:)`). iOS 17 only: iOS
    /// 18+ uses UIKit's recognizer (`mapDoubleTap`).
    @State private var lastTap: TapRecord?
    private struct TapRecord {
        let time: Date
        let location: CGPoint
    }
    /// Whether the layer picker's list is open. It grows the top chrome, and
    /// a transient menu must not re-fit the map under it.
    @State private var overlayPickerOpen = false

    private var presentsSheet: Bool {
        showingBriefing || showingAircraftMarket || routeDraft != nil || airportDraft != nil
    }

    var body: some View {
        NavigationStack(path: $memory.path) {
            GeometryReader { geometry in
                if let snapshot = controller.snapshot, let model = controller.mapModel {
                    ZStack {
                        // The canvas bleeds past the bottom safe area so the
                        // world runs under the floating tab bar; the chrome
                        // deliberately does not. They used to share one
                        // `ignoresSafeArea` on this ZStack, and the tab bar
                        // was drawn straight over the idle hint — "Tap an
                        // airport, a route or an aircraft." was on screen and
                        // unreadable in every frame that had it (AE-033 audit
                        // §6.1). It hid for a whole phase because the taller
                        // "Your airline begins here" card clears the bar, and
                        // the short hint only appears once a player has routes.
                        canvas(model: model, snapshot: snapshot, size: geometry.size,
                               bottomOcclusion: geometry.safeAreaInsets.bottom)
                            .ignoresSafeArea(edges: .bottom)
                        chrome(model: model, snapshot: snapshot)
                    }
                    // Only the presented sheet is interactive. Exclude covered
                    // map content from assistive navigation and input; the
                    // sheet modifiers live outside this content subtree.
                    .accessibilityHidden(presentsSheet)
                    .allowsHitTesting(!presentsSheet)
                    // Every edge, deliberately. A bare `Color` background
                    // bleeds into the safe areas on its own; the moment it is
                    // wrapped in a modifier it stops, and run 75 photographed
                    // the consequence — a white status-bar strip above the
                    // near-black map, where run 74 had the map's own dark.
                    .background(AETheme.mapBackground.ignoresSafeArea())
                    // BUG-036. The canvas is fixed near-black in both
                    // appearances by design (docs/MAP_ARCHITECTURE.md §2), but
                    // the chrome over it is glass and system materials, which
                    // follow the *system* appearance. In light mode that put
                    // pale glass under text hardcoded to white: the "Your
                    // airline begins here" card — the only thing telling a new
                    // player what the dashed lines are — was white on near-white.
                    //
                    // Pinning the environment rather than restyling the chrome:
                    // the map is a dark surface, so the honest fix is to say so
                    // once, here, and let every material and semantic colour
                    // inside resolve against it. Sheets and pushed destinations
                    // are attached outside this ZStack and keep the system
                    // appearance, which is right — they are ordinary surfaces.
                    .environment(\.colorScheme, .dark)
                    .onAppear {
                        reportFocus()
                    }
                    // The camera cannot measure the chrome itself, so the
                    // screen tells it where the clear map region is, from the
                    // first layout on (`initial: true`).
                    .onChange(of: MapViewport(
                        size: CGSize(width: geometry.size.width,
                                     height: geometry.size.height + geometry.safeAreaInsets.bottom),
                        top: topChromeHeight,
                        bottom: bottomChromeHeight + geometry.safeAreaInsets.bottom),
                              initial: true) { _, viewport in
                        apply(viewport, model: model)
                    }
                    // The camera cannot read the environment itself, so the
                    // screen tells it. `initial: true` because the setting is
                    // usually already on when the screen appears — the same
                    // trap BUG-040 was.
                    .onChange(of: reduceMotion, initial: true) { _, value in
                        camera.prefersReducedMotion = value
                    }
                    // The soundscape follows the camera and the selection.
                    // Reported rather than applied: the bed is re-derived on
                    // the next snapshot, so a pinch does not touch the audio
                    // graph on every gesture frame
                    // (docs/AUDIO_ARCHITECTURE.md §6).
                    .onChange(of: MapZoomLevel(zoom: camera.zoom)) { _, _ in
                        reportFocus()
                    }
                    .onChange(of: selection) { _, _ in reportFocus() }
                    .onDisappear { feedback.clearMapFocus() }
                } else {
                    LoadingState(message: "Drawing the world")
                }
            }
            // A second observer of the same geometry. With the iPad's
            // sidebar-adaptable tab view on iOS 27, rotating from landscape
            // back to portrait left the camera on the landscape viewport
            // (usable 1320 x 515 on a portrait 13-inch iPad): the change
            // above never arrived, nothing re-fit, and 3 of 13 airports sat
            // off screen (MapCameraUITests iPad rotation, PR #59; the old
            // split-view shell passed the same test on the same toolchain).
            // `onGeometryChange` is driven by layout itself, so the new size
            // reaches the camera however the container re-hosts this tab.
            .onGeometryChange(for: MapViewport.self) { proxy in
                MapViewport(
                    size: CGSize(width: proxy.size.width,
                                 height: proxy.size.height + proxy.safeAreaInsets.bottom),
                    top: topChromeHeight,
                    bottom: bottomChromeHeight + proxy.safeAreaInsets.bottom)
            } action: { viewport in
                guard let model = controller.mapModel else { return }
                apply(viewport, model: model)
            }
            // The bar is hidden — the world is the screen — but the title is
            // still what the accessibility tree and the iPad sidebar call
            // this stack, and it is the airline's home, not "Map".
            .onChange(of: controller.mapRouteRequest, initial: true) { _, request in
                guard let request, let model = controller.mapModel,
                      model.routes.contains(where: { $0.id == request.routeID }) else { return }
                routeDraft = nil
                airportDraft = nil
                showingBriefing = false
                showingAircraftMarket = false
                memory.path = NavigationPath()
                camera.stopFollowing(landingAt: followMemory.lastPoint)
                followMemory.clear()
                camera.frameNetwork(model, animated: !reduceMotion)
                selection = .route(request.routeID)
                // Consumed. `initial: true` replays whatever is still set each
                // time this screen is built — on iPad, every return to Home —
                // so a handled request reselected its route and shut whatever
                // sheet the player had open, again and again. Cleared a turn
                // later, and only if it is still this request: the shell's tab
                // switch and an open route sheet's dismissal observe the same
                // value, and both ignore nil.
                let handled = request.id
                let gameController = controller
                Task { @MainActor in
                    if gameController.mapRouteRequest?.id == handled {
                        gameController.mapRouteRequest = nil
                    }
                }
            }
            .navigationTitle(controller.snapshot?.playerAirline?.name ?? "Airline Empire")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $routeDraft) { draft in
                OpenRouteSheet(suggestion: draft.suggestion)
            }
            .sheet(item: $airportDraft) { draft in
                OpenRouteSheet(airport: draft.airport)
            }
            // Attached out here, outside the ZStack that pins
            // `colorScheme: .dark` for the map's chrome: the briefing is an
            // ordinary surface and follows the system appearance, exactly as
            // the route sheet and the pushed destinations already do.
            .sheet(isPresented: $showingBriefing) {
                BriefingView(onClose: { showingBriefing = false })
            }
            .sheet(isPresented: $showingAircraftMarket) { AircraftShopSheet() }
            .navigationDestination(for: RouteID.self) { RouteDetailView(routeID: $0) }
            .navigationDestination(for: AircraftID.self) { AircraftDetailView(aircraftID: $0) }
        }
    }

    /// Hands the camera the clear map region, re-fitting a framed network
    /// when the canvas changes size. Called from two observers of the same
    /// geometry (see `body`); it is idempotent, so a value seen twice does
    /// nothing the second time.
    private func apply(_ viewport: MapViewport, model: MapModel) {
        guard topChromeHeight > 0, bottomChromeHeight > 0 else { return }
        let resized = camera.viewport.size != viewport.size
        camera.viewport = viewport
        if !hasFramedHome {
            hasFramedHome = true
            camera.frameNetwork(model, animated: false)
        } else if camera.isNetworkFramed, !overlayPickerOpen,
                  resized || (!hasLiveSelection(model)
                              && !camera.networkFits(model)) {
            // A framed network re-fits when the canvas itself
            // changes size — a rotation, a split view — and
            // otherwise only when chrome has actually covered
            // one of its airports, and then as a glide. It used
            // to re-fit, instantly, on every change of chrome:
            // the layer list opening, a banner, the briefing
            // growing a line, a card replacing it — the map
            // jumped under each. A size change is still
            // followed by chrome settling to the new width,
            // which this second test absorbs.
            camera.frameNetwork(model, animated: !reduceMotion)
        }
        // A card that has just risen over the selection moves
        // the camera the least distance that shows it again.
        revealSelection(selection, in: model)
    }

    // MARK: - The canvas

    private func canvas(model: MapModel, snapshot: GameState,
                        size: CGSize, bottomOcclusion: CGFloat) -> some View {
        // Paused stops the *world's* clock, so nothing in it animates and the
        // battery is left alone. Reduce Motion does the same: the map still
        // updates every snapshot, it just stops interpolating between them.
        let animating = controller.speed != .paused && !reduceMotion
        // The size the *canvas* is drawn at, which is not the size the
        // GeometryReader reports: the canvas bleeds past the bottom safe area
        // and is therefore that much taller. Every camera calculation that
        // involves the viewport's centre — the pinch anchor, the double-tap
        // anchor — has to use the same height the projector does, or the point
        // it holds fixed is not the point under the finger and the map slides
        // by half the safe-area inset as you pinch it. Gestures are attached
        // to the canvas and report locations in its space, so this is the
        // size they must be given.
        let gestureSize = CGSize(width: size.width,
                                 height: size.height + bottomOcclusion)
        // What the caches key on: it moves whenever the simulation hands over
        // a new world — a tick, or a command applied while paused
        // (docs/MAP_INTERACTION_ARCHITECTURE.md §3). Read here, in the body,
        // so the draw only ever sees a value that matches its model.
        let revision = controller.mapRevision
        // Labels follow the player's text size, within a cap; read here so
        // the draw sees one value per body pass.
        let labelScale = MapLabelLayout.scale(for: typeSize)
        // `isMoving` keeps the clock running through a camera move even with
        // the simulation paused: the world stops, the map still has to travel.
        // And the clock stops whenever nobody can see the map: under a sheet
        // (the briefing covered thirty frames a second of it) or with the
        // app not in the foreground. The map still redraws when its model
        // changes; it just stops interpolating for no one.
        let paused = (!animating && !camera.isMoving)
            || presentsSheet || scenePhase != .active
        return TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                       paused: paused)) { timeline in
            Canvas(opaque: true, rendersAsynchronously: false) { context, canvasSize in
                // The camera as of *this frame's* date: a move in flight is
                // evaluated here rather than stepped anywhere, which is what
                // lets a Canvas animate at all (MapCamera).
                let zoom = camera.liveZoom(at: timeline.date)
                // Riding with a flight: resolve where it is at this frame's
                // date, and hold the last known point when it stops existing
                // — a landed flight leaves the world, and the camera must
                // stay where it landed rather than snap back to wherever it
                // was when the follow began.
                let minutes = reduceMotion ? 0
                    : controller.predictedGameMinutes(at: timeline.date)
                let focus: CGPoint? = camera.followed.flatMap { id in
                    MapFollow.point(flight: id, model: model, gameMinutes: minutes)
                        ?? followMemory.lastPoint
                }
                followMemory.store(focus)
                let projector = MapProjector(
                    zoom: zoom,
                    center: camera.liveCenter(size: canvasSize, at: timeline.date,
                                              focus: focus),
                    size: canvasSize)
                let policy = MapDetailPolicy(level: MapZoomLevel(zoom: zoom),
                                             zoom: zoom)
                var frame = MapFrame(model: model, snapshot: snapshot,
                                     projector: projector, policy: policy,
                                     overlay: overlay, selection: selection,
                                     speed: controller.speed,
                                     elapsed: animating
                                        ? timeline.date.timeIntervalSince(animationEpoch)
                                        : 0,
                                     // Reduce Motion stops interpolating; a
                                     // paused game does not — the world holds
                                     // where the pause found it, which is a
                                     // fraction of a tick past the last one.
                                     gameMinutes: minutes,
                                     revision: revision,
                                     settle: camera.settleGeneration,
                                     bottomOcclusion: bottomOcclusion,
                                     cache: renderCache,
                                     labelScale: labelScale)
                let drawStart = probesEnabled ? DispatchTime.now() : nil
                frame.draw(into: &context, size: canvasSize)
                if let drawStart {
                    let mine = model.airports.filter { $0.servedByPlayer || $0.isPlayerHome }
                    // The copy nearest the camera, as `networkFits` reads it.
                    let visible = mine.filter {
                        let x = MapMath.nearestCopy(of: $0.position.x,
                                                    to: Double(projector.center.x))
                        return camera.viewport.usable.insetBy(dx: -1, dy: -1)
                            .contains(projector.project(MapPoint(x: x, y: $0.position.y)))
                    }.count
                    drawStats.framing = "framed \(visible)/\(mine.count)"
                    if let focus {
                        let point = projector.project(MapPoint(x: Double(focus.x), y: Double(focus.y)))
                        drawStats.framing += String(format: " focus %.5f %.5f focusError %.2f", focus.x, focus.y,
                            hypot(point.x - camera.viewport.usable.midX,
                                  point.y - camera.viewport.usable.midY))
                    }
                    let ms = Double(DispatchTime.now().uptimeNanoseconds
                                    - drawStart.uptimeNanoseconds) / 1e6
                    drawStats.record(drawMs: ms, labels: frame.placedLabels)
                }
                // Handing the drawn geometry back is what keeps hit-testing
                // honest — the tap resolves against the frame on screen.
                //
                // Stored straight from the draw, with no hop. `MapHitGeometry`
                // is a plain class and deliberately not `@Observable`, so
                // writing it cannot invalidate the view that is drawing; the
                // hop bought nothing and cost a frame of staleness.
                hitGeometry.store(frame.geometry)
            }
        }
        // Everything below hangs off the timeline rather than being built
        // inside it. Its closure runs thirty times a second, and every
        // modifier in it ran with it: the accessibility summary (three
        // filters and a formatted string), both gestures and the follow check
        // were rebuilt per frame to produce the same values. Out here they are
        // evaluated when the screen's body is.
        .contentShape(Rectangle())
        .gesture(SimultaneousGesture(dragGesture(size: gestureSize),
                                     zoomGesture(size: gestureSize)))
        // One tap recognizer, not two. With a double-tap recognizer beside
        // it, every single tap waited out the double-tap window (~0.3 s)
        // before selecting — at 16× an aircraft has moved well off the spot
        // the finger aimed at by then. A tap now selects at once, and a
        // second tap close behind it is the zoom (`tapped(at:)`).
        .onTapGesture { location in
            tapped(at: location, size: gestureSize, model: model)
        }
        // The double tap is UIKit's own on iOS 18+, timed between the
        // touches themselves. Timing it in `tapped(at:)` measured between
        // two handler calls, and on iOS 27 the first tap's selection work
        // pushed the second handler past the window: no zoom.
        .mapDoubleTap { location in
            doubleTapped(at: location, size: gestureSize)
        }
        .accessibilityElement()
        .accessibilityIdentifier("ae-map-canvas")
        .accessibilityLabel("World map")
        .modifier(MapFrameAccessibility(summary: accessibilitySummary(model),
                                        probesEnabled: probesEnabled,
                                        stats: drawStats, cache: renderCache))
        .accessibilityHint("Use the zoom controls to explore, or the actions to select one of your airports or flights. Browse airports in World and routes in Airline.")
        // VoiceOver's double tap must not reach the map. With only the tap
        // gesture, activating the element tapped its activation point — the
        // centre of the canvas — and selected whatever lay under it, or
        // cleared the selection. An explicit default action that does
        // nothing takes the activation instead.
        .accessibilityAction(.default) { }
        // What the canvas cannot offer a VoiceOver user by touch: the
        // player's own airports and airborne aircraft, each one action away,
        // selected exactly as a tap on it would.
        .accessibilityActions {
            ForEach(accessibleAirports(model), id: \.code) { airport in
                Button("Select \(airport.city)") { select(.airport(airport.code), in: model) }
            }
            ForEach(followCandidates(model), id: \.id) { flight in
                Button("Select flight \(followTitle(flight))") {
                    select(.aircraft(flight.id), in: model)
                }
            }
        }
        // A followed flight lands, and Core removes it from the world
        // after its turnaround. The camera must not keep chasing an id
        // that no longer resolves, and it must not fall back to the
        // centre it had when the follow began — an ocean away. It holds
        // where the aircraft last was, which is the airport it landed at.
        // Scanned only while following: `flights` is up to 450 entries
        // late-game and this is evaluated on every body pass, including
        // the ones a finger drives (baseline §2's multiplier).
        .onChange(of: camera.followed.map { id in
            model.flights.contains(where: { $0.id == id })
        } ?? true) { _, live in
            guard camera.followed != nil, !live else { return }
            camera.stopFollowing(landingAt: followMemory.lastPoint)
            followMemory.clear()
        }
        // The end of a camera move, signalled. `isMoving` is read from the
        // clock, so nothing observable changed when a move finished and the
        // timeline — unpaused for the move — ran on at 30fps over a paused
        // world until something else happened to redraw the screen. This
        // wakes at the move's deadline and lets go of the finished move,
        // which re-evaluates `paused` above. Restarted by every new move.
        .task(id: camera.moveDeadline) {
            guard let deadline = camera.moveDeadline else { return }
            let wait = deadline.timeIntervalSinceNow
            if wait > 0 {
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            }
            camera.settleMove()
        }
    }

    // MARK: - Chrome

    @ViewBuilder
    private func chrome(model: MapModel, snapshot: GameState) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                MapTopBar(model: model, snapshot: snapshot)
                    .padding(.horizontal, AETheme.spacingM)
                    .padding(.top, AETheme.spacingS)

                HStack(alignment: .top) {
                    // In a row on an iPhone on its side (compact height):
                    // stacked, the picker and two 44pt capsules took about
                    // 150pt of a 375pt-tall screen before the briefing took
                    // its share, and the network was framed into the 80pt
                    // strip `MapViewport` keeps as a floor (MAP-07).
                    let compactHeight = verticalSizeClass == .compact
                    let column = compactHeight
                        ? AnyLayout(HStackLayout(alignment: .top, spacing: AETheme.spacingS))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: AETheme.spacingS))
                    column {
                        MapOverlayPicker(selection: $memory.overlay,
                                         expanded: $overlayPickerOpen)
                        // `contains`, not a filtered copy: this is evaluated
                        // on every body pass, pinch frames included. The list
                        // itself is built inside the menu, capped.
                        if model.flights.contains(where: { $0.isPlayer && $0.airborne }) {
                            Menu {
                                ForEach(followCandidates(model), id: \.id) { flight in
                                    Button(followTitle(flight)) {
                                        follow(flight.id)
                                    }
                                    .accessibilityIdentifier("ae-follow-flight-\(flight.id.raw)")
                                }
                            } label: {
                                chromeLabel("Follow a flight", systemImage: "airplane",
                                            iconOnly: compactHeight)
                            }
                            .accessibilityLabel("Follow a flight")
                            .accessibilityIdentifier("ae-follow-flight-menu")
                        }
                        // The 3D hub, one tap from the world map: its only
                        // other door was the home airport's selection card,
                        // which players never found.
                        if #available(iOS 18.0, *), AEFeature.hubView3D,
                           let home = controller.snapshot?.playerAirline?.homeAirport {
                            Button { controller.openHub(home) } label: {
                                chromeLabel("3D hub", systemImage: "cube.transparent",
                                            iconOnly: compactHeight)
                            }
                            .buttonStyle(.aePress)
                            .accessibilityLabel("View \(home.raw) hub in 3D")
                            .accessibilityIdentifier("ae-map-open-hub")
                        }
                    }
                    Spacer()
                    MapZoomControls(
                        zoomIn: { camera.zoomBy(1.7) },
                        zoomOut: { camera.zoomBy(1 / 1.7) },
                        frame: {
                            camera.stopFollowing(landingAt: followMemory.lastPoint)
                            followMemory.clear()
                            camera.frameNetwork(model)
                        })
                }
                .padding(.horizontal, AETheme.spacingM)
                .padding(.top, AETheme.spacingS)

            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                topChromeHeight = height
            }

            Spacer(minLength: 0)

            // One bottom region, two occupants, never both (the roadmap's
            // requirement: the briefing and the selection panel must share
            // this space without fighting over it). Selecting something is an
            // *inspection*, and the card is the whole answer; letting go of
            // the selection returns the airline's own state and its next
            // move to the foot of the world.
            VStack(spacing: AETheme.spacingS) {
                if !hasLiveSelection(model) {
                    MapOverlayHint(model: model, overlay: overlay)
                    MapHomeBriefing(
                        snapshot: snapshot,
                        openBriefing: { showingBriefing = true },
                        openRoute: { routeDraft = RouteDraft(suggestion: $0) },
                        openAircraftMarket: { showingAircraftMarket = true },
                        followFlight: { follow($0) })
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    MapSelectionPanel(
                        selection: selection,
                        model: model,
                        snapshot: snapshot,
                        followed: camera.followed,
                        toggleFollow: { toggleFollow($0) },
                        dismiss: {
                            // Dismissing the card lets go of the flight too:
                            // the card is the only way back to "stop
                            // following", so leaving the camera locked with
                            // nothing to unlock it would be a trap.
                            camera.stopFollowing(landingAt: followMemory.lastPoint)
                            followMemory.clear()
                            withAnimation(reduceMotion ? nil : AEMotion.content) { selection = nil }
                        },
                        openAirportRoute: { airportDraft = AirportDraft(airport: $0) })
                }
            }
            // A readable column on a wide canvas. On a 13" iPad in landscape
            // the briefing's four facts spread across ~1,300pt and a
            // selection card was a screen-wide strip; a phone is narrower
            // than this and is unaffected.
            .frame(maxWidth: 560)
            .padding(.horizontal, AETheme.spacingM)
            .padding(.bottom, AETheme.spacingS)
            .aeAnimation(AEMotion.content, value: hasLiveSelection(model))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                bottomChromeHeight = height
            }
        }
    }

    /// Whether the selection still resolves to something the model has.
    ///
    /// Not `selection != nil`. A selected route can be closed from another
    /// screen and a followed flight lands and leaves the world — and the card
    /// for a selection that no longer resolves renders nothing, which used to
    /// leave the foot of the map simply empty. Home cannot afford that: the
    /// briefing is what tells the player where their airline is, and it has to
    /// come back when the thing being inspected stops existing.
    private func hasLiveSelection(_ model: MapModel) -> Bool {
        // `.some(...)` spelled out, as `MapSelectionPanel` does: this switches
        // over an *optional* `MapHit`, and naming the layer costs one word.
        switch selection {
        case .none: false
        case .some(.airport(let code)): model.airports.contains { $0.code == code }
        case .some(.route(let id)): model.routes.contains { $0.id == id }
        case .some(.aircraft(let id)): model.flights.contains { $0.id == id }
        }
    }

    /// A chrome capsule's label: icon and title, or the icon alone where the
    /// chrome is laid out in a row (compact height). The title stays the
    /// control's accessibility label either way, set by the caller.
    @ViewBuilder
    private func chromeLabel(_ title: String, systemImage: String,
                             iconOnly: Bool) -> some View {
        Group {
            if iconOnly {
                Image(systemName: systemImage)
                    .frame(minWidth: 44, minHeight: 44)
            } else {
                Label(title, systemImage: systemImage)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
            }
        }
        .font(.callout.weight(.semibold))
        .background(.regularMaterial, in: Capsule())
    }

    /// The flights "Follow a flight" offers: the player's airborne aircraft
    /// nearest the camera, at most twenty, in destination order. Every one
    /// used to be listed, unsorted — hundreds of rows late in a game, several
    /// of them the identical "ARN to LHR".
    private func followCandidates(_ model: MapModel) -> [MapModel.MapFlight] {
        let centre = camera.center
        func distance(_ flight: MapModel.MapFlight) -> Double {
            let x = MapMath.nearestCopy(of: flight.position.x, to: Double(centre.x))
            return hypot(x - Double(centre.x), flight.position.y - Double(centre.y))
        }
        let ranked: [(flight: MapModel.MapFlight, distance: Double)] = model.flights
            .filter { $0.isPlayer && $0.airborne }
            .map { (flight: $0, distance: distance($0)) }
        let nearest: [MapModel.MapFlight] = ranked
            .sorted { $0.distance < $1.distance }
            .prefix(20)
            .map { $0.flight }
        return nearest.sorted { a, b in
            if a.destination.raw != b.destination.raw {
                return a.destination.raw < b.destination.raw
            }
            if a.origin.raw != b.origin.raw { return a.origin.raw < b.origin.raw }
            return a.progress < b.progress
        }
    }

    /// "ARN to LHR · 40%": the progress tells apart two aircraft on one route.
    private func followTitle(_ flight: MapModel.MapFlight) -> String {
        let percent = Int((min(1, max(0, flight.progress)) * 100).rounded())
        return "\(flight.origin.raw) to \(flight.destination.raw) · \(percent)%"
    }

    // MARK: - Interaction

    private func dragGesture(size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                // Whatever the camera was doing, the finger now decides —
                // including riding with a flight. Handing back the last drawn
                // point is what makes taking over feel like taking over
                // rather than being thrown across the world.
                camera.stopFollowing(landingAt: followMemory.lastPoint)
                followMemory.clear()
                camera.interruptMove()
                camera.isNetworkFramed = false
                camera.panOffset = value.translation
            }
            .onEnded { value in
                // Reduce Motion means what it says: the map still goes where
                // the finger left it, it just stops there.
                camera.commitPan(size: size,
                                 translation: value.translation,
                                 predicted: value.predictedEndTranslation,
                                 glide: !reduceMotion)
            }
    }

    private func zoomGesture(size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                // The anchor is captured on the first change rather than in an
                // onBegan, because MagnifyGesture has no onBegan and the first
                // change still carries a magnification of very nearly 1.
                camera.stopFollowing(landingAt: followMemory.lastPoint)
                followMemory.clear()
                camera.beginPinch(at: value.startLocation, size: size)
                // Floored: a magnification of 0 (fingers meeting) made the
                // zoom 0 — an infinite world scale, and infinite line widths
                // once the replay divided by it.
                camera.pinch = max(0.05, value.magnification)
            }
            .onEnded { _ in camera.commitZoom(size: size) }
    }

    /// Start riding with a flight from somewhere other than its card — the
    /// briefing's "one of yours is in the air" row. Selects it first, so the
    /// card that can stop the follow arrives with the camera.
    private func follow(_ flight: FlightID) {
        guard camera.followed != flight else { return }
        toggleFollow(flight)
    }

    /// Ride with a flight, or stop. Selection follows the camera: a followed
    /// flight stays selected, so the card that offered to stop is still there.
    private func toggleFollow(_ flight: FlightID) {
        if camera.followed == flight {
            camera.stopFollowing(landingAt: followMemory.lastPoint)
            followMemory.clear()
        } else {
            followMemory.clear()
            camera.beginFollow(flight)
            selection = .aircraft(flight)
        }
        reportFocus()
    }

    /// A tap selects at once. A second tap within 0.3 s and 30 pt of it is
    /// a double tap, and zooms in about where it landed — the first has
    /// already selected whatever was under the finger, which a double tap on
    /// an airport is usually aiming at anyway.
    private func tapped(at location: CGPoint, size: CGSize, model: MapModel) {
        let now = Date()
        if !MapDoubleTap.isNative, let last = lastTap,
           now.timeIntervalSince(last.time) < 0.3,
           hypot(location.x - last.location.x, location.y - last.location.y) < 30 {
            lastTap = nil
            doubleTapped(at: location, size: size)
            return
        }
        lastTap = TapRecord(time: now, location: location)
        handleTap(at: location, model: model)
    }

    /// Zooms in about a double tap. The taps before it have already selected
    /// whatever was under the finger.
    private func doubleTapped(at location: CGPoint, size: CGSize) {
        camera.stopFollowing(landingAt: followMemory.lastPoint)
        followMemory.clear()
        camera.zoomIn(about: location, size: size)
    }

    private func handleTap(at location: CGPoint, model: MapModel) {
        select(hitGeometry.hit(at: location), in: model)
    }

    /// Selects `hit` (nil clears) as a tap on it would: from the canvas, or
    /// from one of its accessibility actions.
    private func select(_ hit: MapHit?, in model: MapModel) {
        // Selecting anything else lets go of a followed flight. The flight's
        // card is the only control that stops a follow, and a tap elsewhere
        // replaced the card while the camera kept riding — a locked camera
        // with nothing on screen to unlock it.
        if let followed = camera.followed, hit != .aircraft(followed) {
            camera.stopFollowing(landingAt: followMemory.lastPoint)
            followMemory.clear()
        }
        withAnimation(reduceMotion ? nil : AEMotion.content) { selection = hit }
        revealSelection(hit, in: model)
    }

    /// Keeps the selection out from under the chrome — the card rising over
    /// it, most often — by the smallest shift of the camera that shows it.
    /// Nothing moves while it is already clear, or while the camera is riding
    /// with a flight (which keeps that flight in the clear region itself).
    private func revealSelection(_ selected: MapHit?, in model: MapModel) {
        guard camera.followed == nil, let selected else { return }
        switch selected {
        case .airport(let code):
            guard let airport = model.airports.first(where: { $0.code == code })
            else { return }
            camera.reveal([CGPoint(x: airport.position.x, y: airport.position.y)])
        case .aircraft(let id):
            let minutes = reduceMotion ? 0
                : controller.predictedGameMinutes(at: Date())
            guard let point = MapFollow.point(flight: id, model: model,
                                              gameMinutes: minutes) else { return }
            camera.reveal([point])
        case .route(let id):
            // Any stretch of the route in the clear is enough; only a route
            // hidden end to end is brought back, by its nearest waypoint.
            guard let route = model.routes.first(where: { $0.id == id }) else { return }
            camera.reveal(route.arc.map { CGPoint(x: $0.x, y: $0.y) })
        }
    }

    /// Translates the renderer's zoom ladder into the one Core's soundscape
    /// policy speaks. Two enums rather than one because Core cannot know
    /// about `CGFloat` zoom, and the map cannot own audio policy.
    private func reportFocus() {
        let level = MapZoomLevel(zoom: camera.zoom)
        let focus: SoundscapeFocus = switch level {
        case .world: SoundscapeFocus.world
        case .regional: SoundscapeFocus.regional
        case .local: SoundscapeFocus.local
        }
        feedback.setMapFocus(focus, hasSelection: selection != nil)
    }

    /// The player's home and served airports, home first, for the canvas's
    /// accessibility actions.
    private func accessibleAirports(_ model: MapModel) -> [MapModel.MapAirport] {
        let mine = model.airports.filter { $0.servedByPlayer || $0.isPlayerHome }
        return mine.filter(\.isPlayerHome) + mine.filter { !$0.isPlayerHome }
    }

    /// "1 route", "3 routes" — the summary is read aloud, and "1 routes
    /// across 1 airports" is what it used to say.
    private static func counted(_ count: Int, _ singular: String,
                                _ plural: String) -> String {
        "\(count) \(count == 1 ? singular : plural)"
    }

    private func accessibilitySummary(_ model: MapModel) -> String {
        let mine = model.routes.filter(\.isPlayer).count
        let airborne = model.flights.filter { $0.isPlayer && $0.airborne }.count
        let served = model.airports.filter(\.servedByPlayer).count
        let events = model.events.filter(\.hasStarted).count
        var parts = [Self.counted(mine, "route", "routes") + " across "
                        + Self.counted(served, "airport", "airports"),
                     "\(airborne) aircraft in the air",
                     // The camera, so a gesture can be *proved* to have moved
                     // it. Run 59 photographed three "zoom levels" that were
                     // byte-identical: the pinch had done nothing, the test
                     // asserted only that the canvas existed, and the audit
                     // recorded zoom coverage the app never had (BUG-039).
                     // One decimal is enough to see every step of the 1.7×
                     // buttons and the clamps at either end.
                     String(format: "zoom %.1fx", camera.liveZoom)]
        if events > 0 {
            parts.append(Self.counted(events, "world event", "world events") + " active")
        }
        // Named, so a UI test can prove the follow camera engaged rather than
        // photographing a map and hoping — the same reason the zoom is here
        // (BUG-039).
        if let followed = camera.followed {
            let flight = model.flights.first { $0.id == followed }
            parts.append(flight.map {
                "following \($0.origin.raw) to \($0.destination.raw)"
            } ?? "following a flight")
        }
        if let hit = selection { parts.append(describe(hit, model: model)) }
        // The probe's totals ride the same channel as the zoom, and only
        // under the flag: the value a VoiceOver user hears never carries
        // engineering numbers.
        if probesEnabled {
            parts.append(String(format: "camera %.5f %.5f usable %.1f %.1f %.1f %.1f",
                                camera.center.x, camera.center.y,
                                camera.viewport.usable.minX, camera.viewport.usable.minY,
                                camera.viewport.usable.width, camera.viewport.usable.height))
        }
        return parts.joined(separator: ". ")
    }

    private func describe(_ hit: MapHit, model: MapModel) -> String {
        switch hit {
        case .airport(let code):
            "Selected \(model.airports.first { $0.code == code }?.city ?? code.raw)"
        case .route(let id):
            model.routes.first { $0.id == id }
                .map { "Selected route \($0.origin.raw) to \($0.destination.raw)" }
                ?? "Selected a route"
        case .aircraft(let id):
            model.flights.first { $0.id == id }
                .map { "Selected a flight to \($0.destination.raw)" }
                ?? "Selected an aircraft"
        }
    }
}

// MARK: - Memory

/// What the map remembers about where the player was looking: the camera,
/// the selection, the layer, the pushed screens, and whether the network has
/// been framed once.
///
/// Owned by `GameShell`, above the container that holds the map, because on
/// iPad the container itself changes. Resizing Split View or Slide Over
/// across the regular/compact line swaps `NavigationSplitView` for
/// `TabView`, and SwiftUI builds a new `MapScreen` for the new container —
/// with fresh `@State`, so the camera jumped back to the framed network, the
/// card the player was reading closed, and a pushed route detail was gone.
/// The iPhone keeps its tab bar through a rotation or a fold and never paid
/// this; the iPad paid it on every resize (audit 2026-10-18 §3 #4).
///
/// Only what describes the *world view* lives here. Sheets, chrome heights
/// and the render caches are per screen on purpose: a sheet cannot survive
/// its presenter, and the caches are rebuilt from the next frame anyway.
@Observable
final class MapScreenMemory {
    let camera = MapCamera()
    var selection: MapHit?
    var overlay: MapOverlay = .network
    var path = NavigationPath()
    var hasFramedHome = false
}

// MARK: - Camera

/// Pan and zoom, with the in-flight gesture kept separate from the committed
/// value so a drag never accumulates rounding error into the camera.
///
/// ## Why the camera animates itself
///
/// Every camera move used to be wrapped in `withAnimation` — the flick's
/// coast, the zoom buttons, the double tap, the springs at the world's edges,
/// framing the network. None of them animated. `withAnimation` interpolates a
/// view's *animatable data*; a `Canvas` has none. Its draw closure simply
/// reads whatever the camera says at the moment it runs, so a "0.32-second
/// smooth" change to `center` was a teleport in the next frame — six separate
/// camera intents, all of them arriving as a jump (tasks/BUGS.md BUG-057).
///
/// So the camera keeps its own move — a start value, a target, a start time
/// and a duration — and the draw asks what it should look like *at this
/// frame's date*. Evaluated, never stepped: reading is a pure function of the
/// date, so nothing is written from inside a draw and a frame can never
/// invalidate the view that is drawing it (the rule `MapRenderCache` and
/// `MapHitGeometry` are built on). `zoom` and `center` are always the
/// committed target — a gesture, a hit test and the audio focus all reason
/// about where the camera is *going*, which is the value they already used.
@Observable
final class MapCamera {
    var zoom: CGFloat = 2.2
    var center = CGPoint(x: 0.5, y: 0.42)
    var panOffset: CGSize = .zero
    var pinch: CGFloat = 1
    var viewport = MapViewport(size: CGSize(width: 390, height: 844), top: 0, bottom: 0)
    var isNetworkFramed = false
    /// Bumped whenever a camera *intent* completes — a drag or pinch
    /// commits, a zoom button or double tap fires, the network is framed.
    /// The label memory re-decides on this signal rather than per frame
    /// (docs/MAP_RUNTIME_BASELINE.md §3): during the gesture the choices
    /// are frozen and only move with the world.
    private(set) var settleGeneration = 0

    /// Where the pinch started on screen, and the world point that was under
    /// it. Together they are what makes the map zoom about the fingers.
    private var pinchAnchor: CGPoint?
    private var pinchWorld: CGPoint?

    /// The flight the camera is riding with, if any.
    ///
    /// The camera holds the *identity*, never the position: where that flight
    /// is at this instant is a question only the frame can answer, and it
    /// answers it per frame (`MapFollow`). A camera that cached a position
    /// would be a camera that lags one frame behind the thing it is following,
    /// which is the one thing a follow camera must not do.
    private(set) var followed: FlightID?

    static let minZoom: CGFloat = 0.75
    static let maxZoom: CGFloat = 16

    // MARK: The move in flight

    /// A camera move being played out, held as where it came from rather than
    /// where it is going: the destination is `zoom`/`center` themselves, so
    /// the committed camera is never a lie about where the map will end up.
    private struct Move {
        let fromZoom: CGFloat
        let fromCenter: CGPoint
        let start: Date
        let duration: TimeInterval

        /// Ease-out cubic: fastest at the start, settling into the target.
        /// The shape a map should have — a flick that decelerates, a zoom
        /// that arrives rather than stops dead.
        func eased(at date: Date) -> CGFloat {
            let t = CGFloat(min(1, max(0, date.timeIntervalSince(start) / duration)))
            return 1 - pow(1 - t, 3)
        }

        func isDone(at date: Date) -> Bool {
            date.timeIntervalSince(start) >= duration
        }
    }

    private var move: Move?

    /// Whether the player has asked the system for less movement.
    ///
    /// Set by the screen rather than read here: a `MapCamera` is not a `View`
    /// and cannot observe the environment. When it is on, a camera move
    /// arrives instantly — the target is already committed before the move
    /// begins, so skipping the move is exactly "go there without the
    /// travel". AE-045 made these moves animate at all, and animating them
    /// unconditionally would have taken a setting the rest of the app
    /// honours and quietly excluded the map from it (`AEMotionModifier`).

    /// Durations, in one place so the map's moves agree with each other.
    private enum MoveDuration {
        /// A flick's coast. Long enough to read as deceleration.
        static let glide: TimeInterval = 0.55
        /// Springing back from a limit — resistance released, so: brisk.
        static let recoil: TimeInterval = 0.28
        /// A deliberate step: the zoom buttons, a double tap.
        static let step: TimeInterval = 0.32
        /// Travelling somewhere: framing the network.
        static let travel: TimeInterval = 0.55
    }

    /// Whether the map still owes the player motion. Drives the timeline's
    /// `paused` flag, so a camera move animates even with the simulation
    /// paused — the world stops; the map does not have to.
    var isMoving: Bool {
        guard let move else { return false }
        return !move.isDone(at: Date())
    }

    /// When the move in flight lands, or nil with none in flight. The screen
    /// waits on it (`settleMove`), because `isMoving` is read from the clock
    /// and nothing observable changes by itself when a move ends.
    var moveDeadline: Date? {
        move.map { $0.start.addingTimeInterval($0.duration) }
    }

    /// Lets go of a move that has played out. It draws nothing different —
    /// a finished move already evaluates to its target — but clearing it is
    /// an observable change, and that is what lets the timeline pause again.
    func settleMove(at date: Date = Date()) {
        guard let move, move.isDone(at: date) else { return }
        self.move = nil
    }

    var prefersReducedMotion = false

    private func beginMove(fromZoom: CGFloat, fromCenter: CGPoint,
                           duration: TimeInterval) {
        guard !prefersReducedMotion else {
            move = nil
            return
        }
        move = Move(fromZoom: fromZoom, fromCenter: fromCenter,
                    start: Date(), duration: duration)
    }

    /// The zoom a move is currently showing, target if none is in flight.
    private func movedZoom(at date: Date) -> CGFloat {
        guard let move else { return zoom }
        return move.fromZoom + (zoom - move.fromZoom) * move.eased(at: date)
    }

    private func movedCenter(at date: Date) -> CGPoint {
        guard let move else { return center }
        return Self.travel(from: move.fromCenter, to: center, by: move.eased(at: date))
    }

    /// A point `t` of the way from `a` to `b`, the short way round the
    /// dateline. x wraps (`clamp`), so a glide from 0.98 to 0.03 is a
    /// twentieth of a world east — not nineteen twentieths of one west,
    /// which is what a plain lerp would sweep the camera across. The result
    /// may sit just outside 0…1; `centre` and `clamp` bring it back.
    private static func travel(from a: CGPoint, to b: CGPoint, by t: CGFloat) -> CGPoint {
        let bx = CGFloat(MapMath.nearestCopy(of: Double(b.x), to: Double(a.x)))
        return CGPoint(x: a.x + (bx - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    /// Where the camera is while riding with `focus`: centred on it, or — in
    /// the first moments of a follow, while `beginFollow`'s move plays —
    /// travelling there from where the camera was.
    ///
    /// It used to be the focus from the first frame, whatever the move said,
    /// so following a flight an ocean away teleported there and only then
    /// eased the zoom (BUG-057's rule is that camera intents travel). Once
    /// the move has played out this is exactly the focus, so the camera never
    /// trails the aircraft it has arrived at.
    private func followCenter(_ focus: CGPoint, zoom zoomValue: CGFloat,
                              at date: Date) -> CGPoint {
        let target = viewport.center(placing: focus, zoom: zoomValue)
        guard let move, !move.isDone(at: date) else { return target }
        return Self.travel(from: move.fromCenter, to: target, by: move.eased(at: date))
    }

    /// A finger on the glass outranks anything the camera was doing: fold the
    /// move into the committed camera where it currently *looks*, so the
    /// gesture starts from what is on screen rather than snapping to a
    /// destination the player has already changed their mind about.
    func interruptMove() {
        guard move != nil else { return }
        let now = Date()
        let landedZoom = movedZoom(at: now)
        let landedCenter = movedCenter(at: now)
        move = nil
        zoom = landedZoom
        center = Self.wrapped(landedCenter)
    }

    // MARK: What this frame draws

    /// Zoom for a frame drawn at `date`: the move, then the live pinch,
    /// resisting rather than stopping at the limits.
    ///
    /// A hard clamp is what makes a map feel broken at the ends: the fingers
    /// keep moving and nothing happens, so the gesture reads as dropped. The
    /// exponent turns overshoot into resistance — it still moves, just less —
    /// and `commitZoom` springs it back.
    func liveZoom(at date: Date) -> CGFloat {
        resisted(movedZoom(at: date) * pinch)
    }

    /// The settled zoom under the live pinch, with no move applied — what the
    /// camera *is*, for everything that is not a frame: the audio focus, the
    /// accessibility summary, a gesture's own arithmetic.
    var liveZoom: CGFloat { resisted(zoom * pinch) }

    private func resisted(_ raw: CGFloat) -> CGFloat {
        if raw > Self.maxZoom { return Self.maxZoom * pow(raw / Self.maxZoom, 0.30) }
        if raw < Self.minZoom { return Self.minZoom * pow(raw / Self.minZoom, 0.30) }
        return raw
    }

    /// The centre for a frame drawn at `date`, riding with `focus` when the
    /// camera is following something.
    ///
    /// `focus` replaces the committed centre rather than animating toward it:
    /// the aircraft is already moving smoothly (its own interpolation), so
    /// easing the camera toward it as well would produce a camera that trails
    /// its target and never catches up.
    /// …except while `beginFollow`'s own move is still playing, when the
    /// camera travels to the flight rather than appearing on it
    /// (`followCenter`).
    func liveCenter(size: CGSize, at date: Date, focus: CGPoint? = nil) -> CGPoint {
        let zoomValue = liveZoom(at: date)
        let base = focus.map { followCenter($0, zoom: zoomValue, at: date) }
            ?? movedCenter(at: date)
        return centre(at: zoomValue, base: base, size: size, pan: panOffset)
    }

    func liveCenter(size: CGSize) -> CGPoint {
        centre(at: liveZoom, base: center, size: size, pan: panOffset)
    }

    /// The camera centre for a given zoom, holding the pinch anchor fixed.
    ///
    /// The whole of "zoom about the fingers" is the second branch: solve
    /// `project(world) == anchor` for the centre. `MapProjector.unproject`
    /// was written for this and then never called — the map had the arithmetic
    /// to follow a pinch and zoomed about the screen centre anyway, which is
    /// why the thing under your fingers slid away as you pinched it.
    private func centre(at zoomValue: CGFloat, base settled: CGPoint,
                        size: CGSize, pan: CGSize) -> CGPoint {
        let worldWidth = max(1, size.width * zoomValue)
        let worldHeight = max(1, worldWidth / 2)
        var base = settled
        if let anchor = pinchAnchor, let world = pinchWorld {
            base = CGPoint(x: world.x - (anchor.x - size.width / 2) / worldWidth,
                           y: world.y - (anchor.y - size.height / 2) / worldHeight)
        }
        let target = CGPoint(x: base.x - pan.width / worldWidth,
                             y: base.y - pan.height / worldHeight)
        // The finger keeps a say past the vertical clamp. The y limits used
        // to be a hard stop: a pan at the world's edge was silently absorbed
        // while x kept moving (baseline §4, TD-023/EXP-07). Same treatment
        // the zoom limits get in `liveZoom`: diminishing overshoot while the
        // finger is down, and `commitPan` springs the camera back.
        //
        // x wraps. It used to be hard-clamped to 0…1 while this comment
        // claimed it "wraps conceptually": at zoom 6 a player looking at
        // Tokyo could pan about half a screen past 180° and then the finger
        // was eaten, and Los Angeles was reachable only by panning back west
        // across the whole world. Every layer already draws each world copy
        // the viewport shows (`visibleWorldOffsets`), so a centre past the
        // seam needs nothing but to be counted from the other edge — the
        // caches see a new offset set and rebuild once.
        return CGPoint(x: CGFloat(MapMath.wrapX(Double(target.x))),
                       y: softClampY(target.y))
    }

    /// y past its limit moves at a diminishing fraction — resistance the
    /// hand can feel *as geometry on screen*; whether it feels right in the
    /// hand is a device question, not a simulator claim.
    private func softClampY(_ y: CGFloat) -> CGFloat {
        let lower: CGFloat = 0.05, upper: CGFloat = 0.95
        // How far past the edge the camera may be dragged, in world-height
        // fraction: enough to read as give, never enough to show the void.
        let give: CGFloat = 0.04
        if y < lower { return lower - give * (1 - 1 / (1 + (lower - y) * 12)) }
        if y > upper { return upper + give * (1 - 1 / (1 + (y - upper) * 12)) }
        return y
    }

    // MARK: Gestures

    /// Remember what the fingers landed on, in world space, before the
    /// magnification starts changing the projection under them.
    func beginPinch(at anchor: CGPoint, size: CGSize) {
        guard pinchAnchor == nil else { return }
        isNetworkFramed = false
        interruptMove()
        // Unprojected at the camera *without* the live drag. `centre` solves
        // the anchor from `pinchWorld` and then applies `panOffset` itself;
        // measured with the pan already in it, a pinch that joined a drag in
        // progress counted that drag twice and the map jumped by it on the
        // first pinch frame. Unprojected without it, the solved centre at
        // pinch 1 is exactly the centre the drag was showing.
        let projector = MapProjector(
            zoom: liveZoom,
            center: centre(at: liveZoom, base: center, size: size, pan: .zero),
            size: size)
        pinchAnchor = anchor
        pinchWorld = projector.unproject(anchor)
    }

    // MARK: Following

    /// Ride with a flight.
    ///
    /// Eases in to a zoom where an aircraft is worth watching, unless the
    /// player is already closer in than that — arriving *at* the flight is
    /// part of the gesture, and a follow that also yanked the zoom out would
    /// undo the player's own framing.
    func beginFollow(_ flight: FlightID) {
        isNetworkFramed = false
        settleGeneration += 1
        followed = flight
        // Any other move is folded in where it is showing first: while a move
        // plays, the follow camera travels *from that move's start*
        // (`followCenter`), and a glide's start is not where the map is.
        interruptMove()
        guard zoom < Self.followZoom else { return }
        let from = zoom
        zoom = Self.followZoom
        beginMove(fromZoom: from, fromCenter: center,
                  duration: MoveDuration.travel)
    }

    /// Stop following, leaving the camera where the flight left it.
    ///
    /// `landingAt` is the last point the frame actually drew the followed
    /// flight at. Without it the camera would fall back to the centre it had
    /// when the follow began — which, after riding an aircraft across an
    /// ocean, is an ocean away.
    func stopFollowing(landingAt point: CGPoint?) {
        guard followed != nil else { return }
        followed = nil
        settleGeneration += 1
        if let point {
            let now = Date()
            if let move, !move.isDone(at: now) {
                // Let go mid-travel (a drag in the first half-second of a
                // follow): hold what is on screen — part-way to the flight,
                // part-way through the zoom — rather than finishing the
                // journey in one frame.
                let shownZoom = movedZoom(at: now)
                let shown = followCenter(point, zoom: shownZoom, at: now)
                self.move = nil
                zoom = shownZoom
                center = clamp(shown)
            } else {
                interruptMove()
                center = clamp(viewport.center(placing: point, zoom: zoom))
            }
            panOffset = .zero
        }
    }

    /// Close enough that an aircraft and the coast under it are both worth
    /// looking at; still wide enough to see where the flight is going.
    static let followZoom: CGFloat = 6

    /// Fold a finished drag into the camera, and let it coast.
    ///
    /// `predictedEndTranslation` is UIKit's own estimate of where the finger
    /// was heading, which is what a flick expects to do on any map made in the
    /// last fifteen years — but it is measured from where the drag *started*,
    /// exactly like `translation`, so the coast is the difference between the
    /// two and never the prediction itself.
    ///
    /// It was the prediction itself (tasks/BUGS.md BUG-057). Every release
    /// therefore added 45% of the whole drag to a drag that had already been
    /// applied: let go after dragging a continent's width and the map jumped
    /// half a continent further, in a single frame because nothing here
    /// animated either. A slow, deliberate drag — no flick, no momentum,
    /// prediction ≈ translation — was the worst case, because the whole of
    /// that 45% is error.
    ///
    /// Damped to 45% of the *momentum*: the full prediction overshoots badly
    /// on a small screen, and a map that sails past what you flicked at is
    /// worse than one that does not coast at all.
    func commitPan(size: CGSize, translation: CGSize? = nil,
                   predicted: CGSize? = nil, glide: Bool = true) {
        isNetworkFramed = false
        settleGeneration += 1
        // The gesture's own final translation, where it was given: the last
        // `onChanged` is not guaranteed to have carried it.
        let finalPan = translation ?? panOffset
        // The drag ended while a pinch is still down (two fingers landed
        // staggered, the first lifted first). While a pinch is active the
        // centre is solved from its anchor, not from `center`, so folding the
        // pan into `center` dropped it — the map jumped back by the whole
        // drag — and `commitZoom` then rebuilt `center` from the anchor
        // anyway, discarding any glide. Fold it into the anchor's world point
        // instead: the live centre does not move, and the pinch commits from
        // there. No coast: the fingers are still on the glass.
        if pinchAnchor != nil, let world = pinchWorld {
            let worldWidth = max(1, size.width * liveZoom)
            let worldHeight = max(1, worldWidth / 2)
            pinchWorld = CGPoint(x: world.x - finalPan.width / worldWidth,
                                 y: world.y - finalPan.height / worldHeight)
            panOffset = .zero
            return
        }
        panOffset = finalPan
        let landed = liveCenter(size: size)
        let settled = clamp(landed)
        // A release past the vertical edge springs home, exactly as an
        // over-pinched zoom does in `commitZoom`.
        if abs(settled.y - landed.y) > 0.0005 {
            panOffset = .zero
            center = settled
            beginMove(fromZoom: zoom, fromCenter: landed,
                      duration: MoveDuration.recoil)
            return
        }
        center = settled
        panOffset = .zero
        guard glide, let predicted else { return }
        // liveZoom, not zoom: during a combined pinch-drag the pinch may not
        // have committed yet, and a coast scaled by the wrong world width
        // overshoots by the pinch factor (baseline §4).
        let worldWidth = max(1, size.width * liveZoom)
        let worldHeight = max(1, worldWidth / 2)
        let momentum = CGSize(width: predicted.width - finalPan.width,
                              height: predicted.height - finalPan.height)
        let coast = CGSize(width: momentum.width * 0.45,
                           height: momentum.height * 0.45)
        let target = clamp(CGPoint(x: landed.x - coast.width / worldWidth,
                                   y: landed.y - coast.height / worldHeight))
        guard hypot(target.x - landed.x, target.y - landed.y) > 0.0004 else { return }
        center = target
        beginMove(fromZoom: zoom, fromCenter: landed, duration: MoveDuration.glide)
    }

    /// Fold a finished pinch in, springing back if it was pushed past a limit.
    func commitZoom(size: CGSize) {
        settleGeneration += 1
        let settled = min(Self.maxZoom, max(Self.minZoom, zoom * pinch))
        let shown = liveZoom
        let overshot = abs(settled - shown) > 0.001
        // Resolve the anchored centre at the zoom we are actually keeping,
        // so releasing a pinch does not shift what is under the fingers.
        let landed = centre(at: shown, base: center, size: size, pan: .zero)
        let target = centre(at: settled, base: center, size: size, pan: .zero)
        pinchAnchor = nil
        pinchWorld = nil
        pinch = 1
        zoom = settled
        center = target
        if overshot {
            beginMove(fromZoom: shown, fromCenter: landed,
                      duration: MoveDuration.recoil)
        }
    }

    func zoomBy(_ factor: CGFloat) {
        isNetworkFramed = false
        settleGeneration += 1
        interruptMove()
        let from = zoom
        zoom = min(Self.maxZoom, max(Self.minZoom, zoom * factor))
        beginMove(fromZoom: from, fromCenter: center, duration: MoveDuration.step)
    }

    /// Double tap: in by a step, about the point tapped.
    ///
    /// The step is the same 1.7 the on-screen buttons use, so the two ways of
    /// zooming agree. Anchored for the same reason the pinch is — a double tap
    /// on Tokyo should end up looking at Tokyo.
    func zoomIn(about point: CGPoint, size: CGSize) {
        isNetworkFramed = false
        settleGeneration += 1
        interruptMove()
        let fromZoom = zoom, fromCenter = center
        let target = min(Self.maxZoom, zoom * 1.7)
        let projector = MapProjector(zoom: zoom, center: center, size: size)
        let world = projector.unproject(point)
        let worldWidth = max(1, size.width * target)
        let worldHeight = max(1, worldWidth / 2)
        let settled = clamp(CGPoint(
            x: world.x - (point.x - size.width / 2) / worldWidth,
            y: world.y - (point.y - size.height / 2) / worldHeight))
        zoom = target
        center = settled
        beginMove(fromZoom: fromZoom, fromCenter: fromCenter,
                  duration: MoveDuration.step)
    }

    /// Fit the player's airports into the measured space between the controls
    /// and bottom panel. A network clustered across the dateline is framed
    /// the short way round (`MapViewport.fit`); the camera's x wraps, so that
    /// is a frame it can hold.
    func frameNetwork(_ model: MapModel, animated: Bool = true) {
        frame(points: Self.networkPoints(model), animated: animated)
    }

    /// The airports `frameNetwork` fits: every one the player serves, and home.
    static func networkPoints(_ model: MapModel) -> [CGPoint] {
        model.airports.filter { $0.servedByPlayer || $0.isPlayerHome }
            .map { CGPoint(x: $0.position.x, y: $0.position.y) }
    }

    /// Whether every airport `frameNetwork` fits still lands in the clear
    /// region at the committed camera — the test a chrome change has to fail
    /// before it may move a framed map. Same 1pt tolerance as the framing
    /// probe the UI tests read.
    func networkFits(_ model: MapModel) -> Bool {
        let projector = MapProjector(zoom: zoom, center: center, size: viewport.size)
        let clear = viewport.usable.insetBy(dx: -1, dy: -1)
        // The copy nearest the camera: a Pacific network is framed across
        // the dateline, so half of it is drawn one world east of its raw x.
        return Self.networkPoints(model).allSatisfy {
            clear.contains(projector.project(nearestCopy(of: $0)))
        }
    }

    /// Brings a selection out from under the chrome by the smallest shift of
    /// the centre that does it, or does nothing when any of `points` (map
    /// space) is already in the clear region. With several — a route's
    /// waypoints — the one nearest the clear region is the one brought in.
    ///
    /// Never while a gesture or a follow owns the camera. The move starts
    /// from wherever the camera is showing now, so it can take over from a
    /// move in flight without a jump; the committed zoom is kept.
    func reveal(_ points: [CGPoint]) {
        guard followed == nil, pinchAnchor == nil, panOffset == .zero,
              !points.isEmpty else { return }
        let projector = MapProjector(zoom: zoom, center: center, size: viewport.size)
        let usable = viewport.usable
        // Brought a little inside the edge rather than onto it, where a
        // marker's rings and label would still be under the chrome.
        let inset = min(16, usable.width / 4, usable.height / 4)
        let target = usable.insetBy(dx: inset, dy: inset)
        let tolerance = usable.insetBy(dx: -1, dy: -1)
        var shift: CGSize?
        for point in points where point.x.isFinite && point.y.isFinite {
            // The copy of the point nearest the camera, so a selection just
            // across the dateline is measured where it is drawn.
            var x = point.x
            while x - center.x > 0.5 { x -= 1 }
            while center.x - x > 0.5 { x += 1 }
            let screen = projector.project(MapPoint(x: Double(x), y: Double(point.y)))
            if tolerance.contains(screen) { return }
            let dx = screen.x < target.minX ? screen.x - target.minX
                : screen.x > target.maxX ? screen.x - target.maxX : 0
            let dy = screen.y < target.minY ? screen.y - target.minY
                : screen.y > target.maxY ? screen.y - target.maxY : 0
            if let best = shift,
               hypot(best.width, best.height) <= hypot(dx, dy) { continue }
            shift = CGSize(width: dx, height: dy)
        }
        guard let shift else { return }
        let destination = clamp(CGPoint(x: center.x + shift.width / projector.worldWidth,
                                        y: center.y + shift.height / projector.worldHeight))
        guard abs(destination.x - center.x) > 0.000_01
                || abs(destination.y - center.y) > 0.000_01 else { return }
        let now = Date()
        let fromZoom = movedZoom(at: now), fromCenter = movedCenter(at: now)
        isNetworkFramed = false
        settleGeneration += 1
        center = destination
        beginMove(fromZoom: fromZoom, fromCenter: fromCenter,
                  duration: MoveDuration.step)
    }

    func frame(points: [CGPoint], animated: Bool = true) {
        settleGeneration += 1
        interruptMove()
        let fromZoom = zoom, fromCenter = center
        followed = nil
        panOffset = .zero
        pinch = 1
        pinchAnchor = nil
        pinchWorld = nil
        isNetworkFramed = true
        let fit = viewport.fit(points: points)
        zoom = fit.zoom
        center = clamp(fit.center)
        guard animated else { return }
        beginMove(fromZoom: fromZoom, fromCenter: fromCenter,
                  duration: MoveDuration.travel)
    }

    /// Keeps the camera inside the world, and — because the viewport is
    /// shorter than the world is tall at low zoom — lets y breathe a little
    /// rather than pinning the poles to the screen edge. x wraps round the
    /// dateline instead of stopping at it (see `centre`).
    private func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: CGFloat(MapMath.wrapX(Double(point.x))),
                y: min(0.95, max(0.05, point.y)))
    }

    /// x brought back into the one world, y untouched — for a centre that is
    /// already a legitimate place for the camera to be, such as a move
    /// interrupted mid-way.
    private static func wrapped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: CGFloat(MapMath.wrapX(Double(point.x))), y: point.y)
    }

    /// The copy of a map-space point nearest the camera — where a point is
    /// actually seen once the centre can sit either side of the dateline.
    func nearestCopy(of point: CGPoint) -> MapPoint {
        MapPoint(x: MapMath.nearestCopy(of: Double(point.x), to: Double(center.x)),
                 y: Double(point.y))
    }
}

/// The geometry the last frame actually drew, so a tap hits what was seen.
///
/// Deliberately *not* `@Observable`: it is written from inside the draw and
/// read only on a tap. Observing it would let a frame's own output invalidate
/// the view that produced it, which is a redraw loop nobody would enjoy
/// finding at 30 frames a second.
final class MapHitGeometry {
    private var airports: [(MapModel.MapAirport, CGPoint)] = []
    private var flights: [(InterpolatedFlight, CGPoint)] = []
    private var routes: [MapRenderCache.CachedRouteHit] = []
    private var routeTransform: CGAffineTransform = .identity
    private var selectedRoute: (MapModel.MapRoute, [CGPoint])?
    private var labels: [(AirportCode, CGRect)] = []

    func store(_ geometry: MapFrame.Geometry) {
        airports = geometry.airports
        flights = geometry.flights
        routes = geometry.routes
        routeTransform = geometry.routeTransform
        selectedRoute = geometry.selectedRoute
        labels = geometry.labels
    }

    func hit(at location: CGPoint) -> MapHit? {
        // Route polylines live in the route cache's screen space; the tap is
        // carried to them through the inverse of the transform they are
        // displayed under — the same agreement as before ("hit what was
        // drawn"), tested from the other side. The tolerance is a screen
        // quantity, so it is scaled into cache space alongside the point.
        let inverse = routeTransform.inverted()
        let scale = max(0.0001, sqrt(abs(routeTransform.a * routeTransform.d)))
        var cacheRoutes = routes.map { ($0.route, $0.points) }
        if let selectedRoute {
            // The selected route was drawn per frame in current screen
            // space; bring it into the same space as the rest.
            cacheRoutes.append((selectedRoute.0,
                                selectedRoute.1.map { $0.applying(inverse) }))
        }
        return MapHitTester.hit(at: location, airports: airports,
                                flights: flights,
                                routes: cacheRoutes,
                                labels: labels,
                                routeLocation: location.applying(inverse),
                                routeTolerance: 26 / scale)
    }
}


/// Read diagnostic snapshots outside the draw. A paused TimelineView does not
/// refresh an eager accessibility String after its first Canvas render. This
/// modifier updates only test accessibility; it never changes camera/game state
/// or writes observable state from a draw callback. Normal gameplay has no timer.
private struct MapFrameAccessibility: ViewModifier {
    let summary: String
    let probesEnabled: Bool
    let stats: MapDrawStats
    let cache: MapRenderCache
    @State private var rendered = ""

    func body(content: Content) -> some View {
        content
            .accessibilityValue(summary + (probesEnabled ? ". " + rendered : ""))
            .task(id: probesEnabled) {
                guard probesEnabled else { return }
                while !Task.isCancelled {
                    rendered = [stats.summary, stats.framing, cache.counterSummary]
                        .joined(separator: ". ")
                    do { try await Task.sleep(for: .milliseconds(250)) }
                    catch { return }
                }
            }
    }
}

// MARK: - Double tap

/// Whether the map's double tap comes from UIKit (iOS 18+) rather than from
/// timing single taps in `tapped(at:)`.
enum MapDoubleTap {
    static let isNative: Bool = {
        if #available(iOS 18.0, *) { return true }
        return false
    }()
}

/// A UIKit double-tap recognizer that runs beside SwiftUI's single tap
/// without delaying it: single taps still select at once, and the double
/// tap is recognised from the touches' own timestamps.
@available(iOS 18.0, *)
private struct MapDoubleTapRecognizer: UIGestureRecognizerRepresentable {
    let action: (CGPoint) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let recognizer = UITapGestureRecognizer()
        recognizer.numberOfTapsRequired = 2
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer,
                                         context: Context) {
        guard recognizer.state == .ended else { return }
        action(context.converter.localLocation)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }
    }
}

extension View {
    /// Adds the map's double tap where UIKit provides it (iOS 18+). On iOS
    /// 17 `tapped(at:)` still recognises it from two single taps.
    @ViewBuilder
    func mapDoubleTap(_ action: @escaping (CGPoint) -> Void) -> some View {
        if #available(iOS 18.0, *) {
            self.gesture(MapDoubleTapRecognizer(action: action))
        } else {
            self
        }
    }
}
