import SwiftUI
import RealityKit
import os
import AirlineEmpireCore

/// Feature switch for the 1.1 Hub View (docs/HUB_VIEW_3D.md §8).
enum AEFeature {
    static let hubView3D = true
}

@available(iOS 18.0, *)
private struct HubSceneView: UIViewRepresentable {
    let scene: HubSceneController

    func makeUIView(context: Context) -> ARView { scene.arView }
    func updateUIView(_ view: ARView, context: Context) {}
}

/// The 3D hub: the player's airport as an isometric clay diorama under a
/// light glass dashboard (docs/HUB_VIEW_3D.md). On iPhone it holds the
/// phone in landscape (`AEOrientation`); the hub switcher swaps the airport
/// in place.
@available(iOS 18.0, *)
struct HubScreen: View {
    let airport: AirportCode
    @Environment(GameController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @Environment(\.feedback) private var feedback
    @State private var model: HubScreenModel?
    /// Another airport of the network, chosen in the hub switcher.
    @State private var switched: AirportCode?
    /// Bumped when game data arrives while the hub still waits for it, so
    /// the build runs again (`refresh`).
    @State private var attempt = 0
    /// The build under way, if any.
    @State private var building: BuildKey?

    private var code: AirportCode { switched ?? airport }

    /// What the build is for: the airport, and which try.
    private struct BuildKey: Equatable {
        let airport: AirportCode
        let attempt: Int
    }

    private static var isUITest: Bool {
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-AEUITest") }
    }

    var body: some View {
        ZStack {
            Color(uiColor: HubPalette.day.background).ignoresSafeArea()
            if let model {
                HubDashboard(model: model, dismiss: { dismiss() })
                    .id(model.airport)
                    // In, not out: the old airport's 3D view goes at once, so
                    // a hub switch never renders two scenes through a fade.
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            } else {
                HubLoadingView(dismiss: { dismiss() })
            }
        }
        .animation(HubMotion.screen, value: model?.airport)
        .environment(\.colorScheme, .light)
        .preferredColorScheme(.light)
        .statusBarHidden(false)
        .onAppear {
            AEOrientation.lockLandscape()
            model?.scene.pause(false)
        }
        // On appearing, on a hub switch, and again when data that was
        // missing arrives; cancelled if the hub closes first.
        .task(id: BuildKey(airport: code, attempt: attempt)) { await build(BuildKey(airport: code, attempt: attempt)) }
        .onChange(of: controller.snapshotReceivedAt) { refresh() }
        .onChange(of: controller.mapRevision) { refresh() }
        .onChange(of: controller.lastRejection) { _, rejection in
            if let rejection { model?.upgradeRejected(rejection.message) }
        }
        // The hubs panel's choice: a request on the model, not a closure
        // into this view (`HubScreenModel.requestedHub`).
        .onChange(of: model?.requestedHub) { _, next in
            if let next { switchTo(next) }
        }
        .onDisappear {
            model?.scene.pause(true)
            AEOrientation.unlock()
            // The map's bed comes back with the map.
            feedback.setHubSoundscape(nil)
            // The model cache outlives the visit so the next opens fast. A
            // small device does not keep all of it beside the map until a
            // memory warning: a 4 GB one drops the CPU geometry (rebuilt
            // at the next open), a 3 GB one the whole cache. 6 GB and up
            // keep it all, for the fast reopen.
            if HubDevice.isLowMemory {
                HubModelCache.shared.empty()
            } else if HubDevice.isReduced {
                HubModelCache.shared.trim()
            }
        }
    }

    /// Builds the hub after the spinner is on screen: the authored models
    /// are read asynchronously into the app-wide cache (instant on a later
    /// visit), then the scene is put together in stages that let the main
    /// thread breathe between them, so the loading screen's close button
    /// answers during the build (HUB-05).
    private func build(_ key: BuildKey) async {
        guard model == nil, controller.snapshot != nil, controller.catalog?.airport(code) != nil else { return }
        building = key
        defer { if building == key { building = nil } }
        await HubModelCache.shared.preload()
        // A frame or two for the spinner before the build starts.
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled, model == nil else { return }
        await make()
    }

    private func make() async {
        guard let state = controller.snapshot, let catalog = controller.catalog,
              let spec = catalog.airport(code) else { return }
        let hub = code
        // Opening the hub, measurable in Instruments and by an
        // `XCTOSSignpostMetric` ("HubBuild" in "Hub"). Now staged, the
        // interval spans the pauses between stages too.
        let signposter = OSSignposter(subsystem: "com.airlineempire.hub", category: "Hub")
        let interval = signposter.beginInterval("HubBuild")
        defer { signposter.endInterval("HubBuild", interval) }
        let facilities = state.playerAirline?.airportFacilities?[hub] ?? AirportFacilities()
        // Nil if the hub closed or switched airport while it was built: the
        // half-built scene was never in a window and is let go here.
        guard let made = await HubScreenModel.build(airport: hub, spec: spec, facilities: facilities,
                                                    uiTest: Self.isUITest),
              !Task.isCancelled, model == nil, code == hub else { return }
        // The game may have moved on while the scene was built: the first
        // read is of the latest state.
        guard let latest = controller.snapshot, let latestCatalog = controller.catalog else { return }
        // The inspector opens beside the scene where there is room for it;
        // in a phone-sized window it waits to be asked for (tap a jet or its
        // callout). The window, not the device: iPhone Duo's inner display
        // has an iPad's room, and an iPad in Split View has a phone's.
        made.showsInspector = HubChromeMode(size: AEOrientation.windowSize) == .regular
        // Nothing handed to the model may capture this view (`self`): the
        // view holds the `@State` box that holds the model, so a closure
        // over it would be a cycle that keeps the model, the `ARView` and the
        // whole scene alive after the hub closes (HUB-01). The hub switch is
        // observed instead (`requestedHub`); these capture only what they use.
        // Upgrades from the hub are the Airport Services screen's command,
        // with the one facility moved up a level.
        let game = controller
        made.requestUpgrade = { [weak game] kind, level in
            guard let game, let player = game.snapshot?.playerAirline else {
                return CommandRejection(code: "airport.unavailable", message: "Start an airline first.")
            }
            // Against the plan, so a building already going up stays ordered.
            let facilities = kind.service.setting(level, in: player.plannedFacilities(at: hub))
            return game.submit(ConfigureAirportFacilitiesCommand(airline: player.id, airport: hub,
                                                                 facilities: facilities))
        }
        made.onCue = { [feedback] cue in feedback.play(cue) }
        model = made
        made.refresh(state: latest, catalog: latestCatalog)
        updateSoundscape(latest)
        if let shot = Self.launchShot { made.select(shot) }
        if ProcessInfo.processInfo.arguments.contains("-AEUITestHubNight") { made.setLighting(.night) }
    }

    private func switchTo(_ next: AirportCode) {
        guard next != code else { return }
        model?.scene.pause(true)
        // The new airport's build follows (`task(id:)` sees the new code).
        switched = next
        model = nil
    }

    /// `-AEUITestHubShot gate` opens on a given shot, for the captures.
    private static var launchShot: HubShot? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-AEUITestHubShot"), i + 1 < args.count else { return nil }
        return HubShot(rawValue: args[i + 1])
    }

    private func refresh() {
        guard let model else {
            // Opened before the game's data was ready: try again now some
            // has arrived, unless a build is already under way.
            if building == nil { attempt += 1 }
            return
        }
        guard let state = controller.snapshot, let catalog = controller.catalog else { return }
        model.refresh(state: state, catalog: catalog)
        updateSoundscape(state)
    }

    /// The hub's bed (docs/HUB_PROGRESSION_PLAN.md §6, "Audio"): the works
    /// while a building goes up at this airport, the airport otherwise, and
    /// as busy as the player's traffic through it.
    private func updateSoundscape(_ state: GameState) {
        let building = (state.playerAirline?.facilityConstructions ?? []).contains { $0.airport == code }
        let kpis = model?.snapshot?.kpis
        feedback.setHubSoundscape(Feedback.HubSoundscape(
            constructionUnderWay: building,
            activity: (kpis?.activeFlights ?? 0) + (kpis?.aircraftOnGround ?? 0)))
    }
}

/// While the hub is built, or waits for the game's data: the spinner, and
/// a way back that does not depend on the build ever finishing.
@available(iOS 18.0, *)
private struct HubLoadingView: View {
    let dismiss: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            ProgressView()
                .tint(HubChromeStyle.accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button(action: dismiss) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(HubChromeStyle.ink)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.7), in: Circle())
            }
            .buttonStyle(HubPressStyle())
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .accessibilityLabel("Close hub view")
            .accessibilityIdentifier("ae-hub-loading-close")
        }
    }
}

@available(iOS 18.0, *)
private struct HubDashboard: View {
    @Bindable var model: HubScreenModel
    let dismiss: () -> Void

    var body: some View {
        GeometryReader { geo in
            let mode = HubChromeMode(size: geo.size)
            ZStack(alignment: .topLeading) {
                HubSceneView(scene: model.scene)
                    .ignoresSafeArea()

                // World-anchored callouts, tags, labels, pins and pills, in
                // the scene's own full-screen coordinates.
                HubAnchorOverlay(model: model, store: model.anchors, mode: mode)

                switch mode {
                case .regular: regular(geo.size)
                case .landscape: landscape(geo.size)
                case .portrait: portrait()
                }

                panels(mode)

                // Confirmation that something was built.
                if let toast = model.toast {
                    // Below the KPI row, in the scene's free band.
                    HubToastView(toast: toast)
                        .padding(.top, mode.topBarHeight + (mode == .regular ? 132 : mode == .landscape ? 58 : 150))
                        // Centred in the space a side panel leaves.
                        .padding(.trailing, model.sidePanelOpen && mode != .portrait ? (mode == .landscape ? 384 : 432) : 0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .animation(HubMotion.panel, value: model.showsInspector)
            .animation(HubMotion.panel, value: model.focus)
            .animation(HubMotion.panel, value: model.panel)
            .animation(HubMotion.panel, value: model.toast)
            // The camera frames for the right column only while something
            // is in it; the labels keep out of it.
            .onChange(of: inspectorShown, initial: true) { _, shown in
                model.scene.setInspector(shown: shown)
            }
        }
    }

    /// The inspector, or a side panel in its place, has the right column.
    private var inspectorShown: Bool {
        (model.showsInspector && model.focusedOccupant != nil) || model.sidePanelOpen
    }

    // MARK: Layouts

    /// iPad: the reference's layout. KPI cards and shots top left, the
    /// inspector top right, timeline and board along the bottom.
    private func regular(_ size: CGSize) -> some View {
        VStack(spacing: 0) {
            HubTopBar(model: model, mode: .regular, dismiss: dismiss)
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 10) {
                    HubKPIRow(model: model)
                    HubShotPicker(model: model)
                }
                Spacer(minLength: 0)
                HubControls(model: model)
                if model.showsInspector, !model.sidePanelOpen, let occupant = model.focusedOccupant {
                    HubInspector(model: model, occupant: occupant)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            Spacer(minLength: 0)

            HStack(alignment: .bottom, spacing: 12) {
                // The reference's timeline runs most of the way across a
                // wide screen.
                HubTimeline(model: model, compact: size.width < 1_000)
                    .frame(maxWidth: max(640, size.width * 0.58))
                Spacer(minLength: 0)
                if model.panel != .insights {
                    HubBoard(model: model)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .padding(14)
        }
    }

    /// iPhone on its side: one slim bar with the shots in it, compact KPI
    /// chips, the controls down the right, a slim timeline, and the board
    /// behind a button.
    private func landscape(_ size: CGSize) -> some View {
        VStack(spacing: 0) {
            HubTopBar(model: model, mode: .landscape, narrow: size.width < 790, dismiss: dismiss)
            HStack(alignment: .top, spacing: 8) {
                HubKPIRow(model: model, compact: true)
                Spacer(minLength: 0)
                if model.showsInspector, !model.sidePanelOpen, let occupant = model.focusedOccupant {
                    ScrollView(.vertical, showsIndicators: false) {
                        HubInspector(model: model, occupant: occupant, compact: true)
                    }
                    .frame(maxHeight: max(160, size.height - HubChromeMode.landscape.topBarHeight - 24))
                    .fixedSize(horizontal: true, vertical: false)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                HubControls(model: model, compact: true)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            Spacer(minLength: 0)

            HStack(alignment: .bottom, spacing: 10) {
                HubTimeline(model: model, compact: true, slim: true)
                    .frame(maxWidth: min(520, size.width * 0.56))
                Spacer(minLength: 0)
                if model.panel != .insights {
                    flightsButton.transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }

    /// A narrow window (iPad split view): stacked.
    private func portrait() -> some View {
        VStack(spacing: 0) {
            HubTopBar(model: model, mode: .portrait, dismiss: dismiss)
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HubKPIRow(model: model).padding(.horizontal, 2).padding(.vertical, 6)
                    }
                    HubShotPicker(model: model, compact: true)
                }
                Spacer(minLength: 0)
                HubControls(model: model)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            Spacer(minLength: 0)

            VStack(spacing: 10) {
                if model.showsInspector, !model.sidePanelOpen, let occupant = model.focusedOccupant {
                    HubInspector(model: model, occupant: occupant)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                HubTimeline(model: model, compact: true)
            }
            .padding(12)
        }
    }

    private var flightsButton: some View {
        Button {
            withAnimation(HubMotion.snap) { model.toggle(.board) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.rectangle").font(.system(size: 13, weight: .semibold))
                Text("Flights").font(.system(size: 12, weight: .semibold))
                Text("\(model.count(.departures) + model.count(.arrivals))")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 16)
                    .background(HubChromeStyle.accent, in: Capsule())
                if model.count(.delays) > 0 {
                    Text("\(model.count(.delays)) late")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .frame(minHeight: 16)
                        .background(HubChromeStyle.warn, in: Capsule())
                }
            }
            .foregroundStyle(model.panel == .board ? HubChromeStyle.accent : HubChromeStyle.ink)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .hubGlass(radius: 19, padding: 0)
        }
        .buttonStyle(HubPressStyle())
        .accessibilityIdentifier("ae-hub-flights")
    }

    // MARK: Panels

    @ViewBuilder
    private func panels(_ mode: HubChromeMode) -> some View {
        if let panel = model.panel {
            if case .upgrade(let kind) = panel {
                if mode == .portrait {
                    // A narrow window has no room beside the site: the card
                    // runs along the bottom and the camera frames the site
                    // in the room above it, measured as laid out.
                    HubUpgradeCard(model: model, kind: kind, mode: mode)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            model.scene.setFacilityCard(height: height)
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    // The upgrade card beside its site: the scene stays live
                    // so the construction can be watched.
                    HubUpgradeCard(model: model, kind: kind, mode: mode)
                        .padding(.top, mode.topBarHeight + 10)
                        .padding(.trailing, mode == .landscape ? 60 : 64)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            } else if panel == .insights {
                // A side panel: the scene stays live and touchable beside it.
                HubInsightsPanel(model: model, mode: mode)
                    .padding(.top, mode.topBarHeight + 10)
                    .padding(.bottom, mode == .landscape ? 8 : 14)
                    .padding(.trailing, mode == .landscape ? 60 : 64)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                // A dropdown: a tap anywhere else closes it. Not under the
                // iPad's search field, which stays live while results show.
                if !(panel == .search && mode == .regular) {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture { withAnimation(HubMotion.snap) { model.panel = nil } }
                }
                HubDropdown(model: model, panel: panel, mode: mode)
                    .padding(.top, panel == .board ? 0 : mode.topBarHeight + 8)
                    .padding(.bottom, panel == .board ? 56 : 0)
                    .padding(.leading, panel == .search && mode == .regular ? 210 : 14)
                    .padding(.trailing, panel == .layers ? (mode == .landscape ? 60 : 64) : 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment(panel, mode))
                    .transition(.scale(scale: 0.94, anchor: anchor(panel, mode)).combined(with: .opacity))
            }
        }
    }

    private func alignment(_ panel: HubPanel, _ mode: HubChromeMode) -> Alignment {
        switch panel {
        case .search: mode == .regular ? .topLeading : .topTrailing
        case .board: .bottomTrailing
        default: .topTrailing
        }
    }

    private func anchor(_ panel: HubPanel, _ mode: HubChromeMode) -> UnitPoint {
        switch panel {
        case .search: mode == .regular ? .top : .topTrailing
        case .board: .bottomTrailing
        default: .topTrailing
        }
    }
}

/// The labels pinned to the world: callouts, stand tags, route labels,
/// facility and stat tags, pins, pills and the figures that float up when a
/// flight leaves. It reads only the anchor store, so the per-frame
/// re-projection redraws these and none of the dashboard. Positions change
/// without animation — a label that eased towards its anchor would trail
/// the building it names — and each label fades in on its own when it
/// first appears.
@available(iOS 18.0, *)
private struct HubAnchorOverlay: View {
    let model: HubScreenModel
    let store: HubAnchorStore
    let mode: HubChromeMode

    var body: some View {
        GeometryReader { _ in
            ForEach(store.items) { item in
                // A callout's point is already held clear of the chrome by
                // the scene (`HubSceneController.calloutBox`), the one rule
                // both the label placing and this drawing follow.
                HubAnchorAppear {
                    anchored(item, mode: mode)
                }
                .position(x: item.point.x, y: item.point.y)
                .allowsHitTesting(isTappable(item.anchor.kind))
            }
        }
        .ignoresSafeArea()
    }

    private func isTappable(_ kind: HubAnchor.Kind) -> Bool {
        switch kind {
        case .callout, .tag, .route, .facility, .stat: true
        case .pin, .pill, .popup: false
        }
    }

    @ViewBuilder
    private func anchored(_ item: HubProjectedAnchor, mode: HubChromeMode) -> some View {
        switch item.anchor.kind {
        case .callout:
            if let occupant = model.focusedOccupant {
                HubCallout(occupant: occupant, compact: mode == .landscape)
                    .onTapGesture { withAnimation(HubMotion.panel) { model.showsInspector = true } }
            }
        case .pin(let label):
            HubPin(label: label).offset(y: -24)
        case .pill(let label, let image):
            HubPill(label: label, systemImage: image)
        case .tag(let tag):
            // The stem's tip on the anchor, over the jet.
            HubStandTagView(tag: tag)
                .offset(y: -(HubStandTagView.height / 2 + HubStandTagView.stem))
                .onTapGesture {
                    withAnimation(HubMotion.panel) {
                        model.setFocus(tag.standIndex)
                        model.select(.gate)
                        model.showsInspector = true
                    }
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Gate \(tag.gate), \(tag.code), \(tag.stage)")
        case .route(let tag):
            HubRouteLabel(tag: tag)
                .onTapGesture { withAnimation(HubMotion.panel) { model.highlight(tag.routeID) } }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Route to \(tag.code), \(tag.detail)")
        case .facility(let tag):
            HubFacilityTagView(tag: tag)
                .offset(y: -(HubFacilityTagView.height(tag) / 2 + HubFacilityTagView.stem))
                .onTapGesture { withAnimation(HubMotion.panel) { model.openUpgrade(tag.kind) } }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("\(tag.title), \(tag.levelName). \(tag.next)")
                .accessibilityIdentifier("ae-hub-site-\(tag.kind.rawValue)")
        case .stat(let tag):
            HubStatTagView(tag: tag)
                .offset(y: -(HubStatTagView.height / 2 + HubStatTagView.stem))
                .onTapGesture { withAnimation(HubMotion.panel) { model.toggle(.insights) } }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("\(tag.title), \(tag.value), \(tag.detail)")
        case .popup(let tag):
            HubPopupView(tag: tag)
        }
    }
}

/// Scales and fades a label in the first time it shows, leaving its
/// position to follow the world frame by frame. With Reduce Motion on it
/// only fades.
private struct HubAnchorAppear<Content: View>: View {
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .scaleEffect(shown || reduceMotion ? 1 : 0.7)
            .opacity(shown ? 1 : 0)
            .onAppear {
                withAnimation(HubMotion.snap) { shown = true }
            }
    }
}
