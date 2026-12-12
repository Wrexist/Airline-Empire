import SwiftUI
import AirlineEmpireCore

struct RootView: View {
    @Environment(GameController.self) private var controller
    @Environment(Entitlements.self) private var entitlements
    /// Read only to publish it below, for the UI tests.
    @Environment(\.colorScheme) private var colorScheme

    /// The appearance the app is *actually* rendering in, as something a UI
    /// test can query.
    ///
    /// This exists because a UI test cannot otherwise tell. AE-032 set
    /// `XCUIDevice.shared.appearance = .dark`, captured five screens, named
    /// them "dark", and every one rendered light — the switch had not taken.
    /// The test still passed, because it only asserted that content existed.
    /// That is worse than no check: it manufactures evidence for a claim
    /// nobody verified.
    ///
    /// An identifier rather than a launch flag, because the question is what
    /// the app *did*, not what it was asked to do. Costs one identifier on a
    /// container that has no other, changes no behaviour, and makes
    /// "validated in dark mode" a statement a test can fail.
    private var appearanceIdentifier: String {
        colorScheme == .dark ? "ae-appearance-dark" : "ae-appearance-light"
    }

    var body: some View {
        // Crossfaded rather than swapped. These three are the only whole-screen
        // changes in the app — founding an airline, and losing one — and both
        // are moments. A hard cut makes them feel like a bug.
        ZStack {
            switch state {
            case .newGame:
                NewGameView().transition(.opacity)
            case .gameOver:
                GameOverView()
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            case .playing:
                GameShell().transition(.opacity)
            }
        }
        .aeAnimation(AEMotion.screen, value: state)
        // Setup uses the dusk theme. Set its window appearance here so
        // native interactive glass agrees with the white setup text.
        // Gameplay follows the device unless the UI-test override below is on.
        //
        // `XCUIDevice.shared.appearance = .dark` is the faithful way to test
        // dark mode — it switches the simulator, so what is captured is what a
        // player changing Appearance in Settings would get. On the CI runner
        // it does not take: three launches with up to six seconds of settle
        // each, and the shell still renders light.
        //
        // The choice was then between no dark coverage at all and coverage of
        // a slightly weaker claim. This is the weaker claim: it proves the app
        // *renders* correctly in dark, and says nothing about whether it
        // follows the system setting. `AEUITestCase` names every screenshot
        // taken this way `darkforced` rather than `dark`, so the weaker
        // evidence can never be read as the stronger.
        //
        // Reads a launch argument, not a build flag: the shipping binary is
        // the one under test, and no player will ever pass this.
        .preferredColorScheme(
            state == .newGame || ProcessInfo.processInfo.arguments.contains("-AEUITestDarkAppearance")
                ? .dark : nil)
        .accessibilityIdentifier(appearanceIdentifier)
        // The audio pipeline's state, as something a UI test can read.
        //
        // ~58 WAV files ship and none had ever been proven to reach a running
        // engine: `prepare()` swallows every failure by design (silence must
        // not crash the game), which also means a broken pipeline is
        // indistinguishable from a working one from the outside. This probe
        // is the one place the difference is visible to automation. Gated on
        // a launch argument so neither players nor VoiceOver ever meet it.
        .overlay(alignment: .topLeading) {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-AEUITestSunriseWeek") {
                Color.clear
                    .frame(width: 2, height: 2)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("ae-time-advance-requests")
                    .accessibilityValue(String(controller.manualAdvanceRequests))
                    .allowsHitTesting(false)
            }
            #endif
            if ProcessInfo.processInfo.arguments.contains("-AEUITestProbes") {
                Color.clear
                    .frame(width: 2, height: 2)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("ae-audio-status")
                    .accessibilityValue(
                        "engine \(controller.feedback.engineIsRunning ? "running" : "stopped"), "
                        + "\(controller.feedback.missingAssets.count) assets missing")
                    .allowsHitTesting(false)
            }
        }
        // Every presentation the whole app can raise lives here, above the
        // three screen states — a rejection alert mounted on the tab view
        // could not appear over a sheet, and could not appear on the menu at
        // all, which is how "could not open that save" reached nobody
        // (UIUX_FORENSIC_AUDIT UI-004).
        .alert(rejectionTitle, isPresented: rejectionPresented,
               presenting: controller.lastRejection.map(Rejections.present)) { _ in
            Button("OK", role: .cancel) { controller.clearRejection() }
        } message: { presentation in
            Text(presentation.body)
        }
        .alert("Could not start", isPresented: startupFailurePresented,
               presenting: controller.startupFailure) { _ in
            Button("OK", role: .cancel) { controller.clearStartupFailure() }
        } message: { message in
            Text(message)
        }
        // The paywall mounts here, above the three screen states, for the
        // same reason the alerts do: a sheet raised from a tab cannot appear
        // over another sheet, and a purchase that silently fails to be
        // offered is a purchase that silently fails to happen
        // (docs/MONETIZATION.md §6).
        .aePaywall()
        // Let the player complete a real flight before making an offer.
        // Keyed on the landing itself, not on the "firstFlight" milestone the
        // daily progression pass records at the next midnight.
        .onChange(of: (controller.snapshot?.progression.counters.flightsCompleted ?? 0) > 0) { _, completed in
            guard completed else { return }
            // At once, not after a pause. The offer's own headline is "Your
            // first flight has landed", so the sheet is the celebration; and a
            // modal raised a beat after the moment lands under whatever the
            // player is tapping by then — the delayed version was measured
            // swallowing a tap on the time controls (CI run 36146835502).
            //
            // In a task because the offer waits for any entitlement refresh
            // already in flight (MON-02): a hop onto the main actor, not a
            // delay.
            Task { await entitlements.offerOnFirstRunIfDue() }
        }
    }

    private enum Screen: Equatable { case newGame, gameOver, playing }

    private var state: Screen {
        if !controller.hasGame { return .newGame }
        if controller.snapshot?.progression.gameOver == true { return .gameOver }
        return .playing
    }

    /// The refusal's own title, so the alert names what was refused rather
    /// than announcing "Not possible" for everything from an empty wallet to a
    /// runway that is too short.
    private var rejectionTitle: String {
        controller.lastRejection.map { Rejections.present($0).title } ?? "Not possible"
    }

    private var rejectionPresented: Binding<Bool> {
        Binding(
            get: { controller.lastRejection != nil },
            set: { presented in if !presented { controller.clearRejection() } })
    }

    private var startupFailurePresented: Binding<Bool> {
        Binding(
            get: { controller.startupFailure != nil },
            set: { presented in if !presented { controller.clearStartupFailure() } })
    }
}

/// The playing shell.
///
/// ## Six tabs, then five, now four
///
/// It was six — Home, Map, Routes, Fleet, Finance, World — and iOS shows four
/// plus an automatic *More* list once a tab bar passes five. Finance and World
/// therefore sat one level deeper than everything else, inside a system list
/// that looks nothing like the rest of the game, and the only route to saving
/// or quitting ran through it (UIUX_FORENSIC_AUDIT UI-001).
///
/// Routes and Fleet are the two halves of one question — what you fly, and
/// where you fly it — so they became one tab with a segmented switch. It was
/// titled **Network** first; players read that as an abstraction, and
/// **Airline** says what it holds — *your airline*: its routes and its
/// aircraft. Settings left the World hub for the Home toolbar, where a player
/// looks for settings. Nothing lost a level; two things gained one.
///
/// AE-048 removed the fifth. Home was a dashboard and Map was the world, and
/// the game's direction is a living world at the centre — so Home *is* the
/// world now (`MapScreen`), and the dashboard is the briefing raised over it
/// (`BriefingView`). Keeping both would have been the same screen twice under
/// two names, which is the duplication the phase was for; keeping a "open on
/// Map / open on Home" preference would have required exactly that duplicate
/// to preference between. Nothing became unreachable: every card, number and
/// destination that was on Home is one tap from the foot of the map.
///
/// Four tabs, three of them unchanged. No overflow, and none possible until
/// somebody adds two more.
struct GameShell: View {
    @Environment(GameController.self) private var controller
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selection: Tab = .home
    /// The map's camera, selection, layer and pushed screens, held here so
    /// they outlive the container swap below (`MapScreenMemory`). One per
    /// shell, so a new or loaded game starts from a fresh view of the world.
    @State private var mapMemory = MapScreenMemory()

    enum Tab: Hashable, CaseIterable {
        case home, network, finance, world

        var title: String {
            switch self {
            case .home: "Home"
            case .network: "Airline"
            case .finance: "Finance"
            case .world: "World"
            }
        }

        var icon: String {
            switch self {
            // A globe, because that is what the tab now contains. `house`
            // over a world map would be the old hierarchy still speaking.
            case .home: "globe"
            case .network: "airplane"
            case .finance: "chart.bar"
            case .world: "bolt"
            }
        }
    }

    /// The container that holds the four tabs.
    ///
    /// iPad gets a sidebar rather than a phone tab bar
    /// (docs/UI_ARCHITECTURE.md §2 — the adaptive shell that was specified and
    /// never built, UI-013). How it gets one is the whole question, because
    /// swapping the container rebuilds every tab, and with it the navigation
    /// paths, open sheets and scroll positions inside them.
    enum ShellContainer: Equatable {
        /// A tab bar. Every iPhone, even at regular width: an iPhone changes
        /// width class mid-session — a Pro Max turning to landscape for the
        /// hub, and iPhone Duo on every fold, where Apple's own test is that
        /// context survives the fold. The tab bar is what the iOS 27.1 SDK
        /// lays out natively on the Duo's inner display (docs/IPHONE_DUO.md).
        /// Also an iOS 17 iPad at compact width.
        case tabBar
        /// An iOS 17 iPad at regular width: sidebar and detail. Split View
        /// resizing across the size-class line still swaps this for the tab
        /// bar there and rebuilds the other tabs; the map keeps its place
        /// because what it remembers lives in `mapMemory`, up here.
        case splitView
        /// An iPad on iOS 18 or later: one `TabView` in the sidebar-adaptable
        /// style, a tab bar or a sidebar as the window allows, and the same
        /// view either way — so a Split View resize changes how the tabs are
        /// shown and rebuilds none of them (SHELL-07).
        case adaptableTabs
    }

    /// A pure function of its inputs so the rule can be tested without a
    /// device of each kind: the size class may only choose the container
    /// where the system has no single container that adapts.
    static func container(isPhone: Bool, sizeClass: UserInterfaceSizeClass?,
                          adaptableTabsAvailable: Bool) -> ShellContainer {
        if isPhone { return .tabBar }
        // PROBE: old shell on the 27.1 toolchain
        _ = adaptableTabsAvailable
        return sizeClass == .regular ? .splitView : .tabBar
    }

    private static var adaptableTabsAvailable: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    var body: some View {
        Group {
            switch Self.container(isPhone: AEOrientation.isPhone, sizeClass: sizeClass,
                                  adaptableTabsAvailable: Self.adaptableTabsAvailable) {
            case .adaptableTabs:
                if #available(iOS 18.0, *) {
                    adaptableTabShell
                } else {
                    // Unreachable: `container` answers `.adaptableTabs` only
                    // on iOS 18. The compiler needs a branch for iOS 17.
                    tabBarShell
                }
            case .splitView:
                NavigationSplitView {
                    List(selection: sidebarSelection) {
                        ForEach(Tab.allCases, id: \.self) { tab in
                            Label(tab.title, systemImage: tab.icon).tag(tab)
                        }
                    }
                    .navigationTitle(airlineName)
                    .listStyle(.sidebar)
                } detail: {
                    screen(for: selection)
                }
            case .tabBar:
                tabBarShell
            }
        }
        .onChange(of: controller.mapRouteRequest) { _, request in
            if request != nil { selection = .home }
        }
        // The 3D Hub View (docs/HUB_VIEW_3D.md), over everything.
        .fullScreenCover(item: hubRequest) { request in
            if #available(iOS 18.0, *) {
                HubScreen(airport: request.airport)
                    .environment(controller)
            } else {
                // The hub needs iOS 18 and the app runs on 17. `openHub`
                // refuses there, but a cover that rose anyway would be blank
                // and have no way out, so it closes itself (HUB-08).
                Color.clear
                    .onAppear { controller.hubRequest = nil }
            }
        }
        // UI tests open the player's home hub directly: `-AEUITestOpenHub`.
        .task {
            // Once per launch: the shell reappears when the hub is closed,
            // and a second open would make "close" impossible to test.
            guard ProcessInfo.processInfo.arguments.contains("-AEUITestOpenHub"),
                  !GameShell.didAutoOpenHub else { return }
            GameShell.didAutoOpenHub = true
            // A minute: a cold first launch on a fresh simulator can take
            // longer than 20 s to load the save.
            for _ in 0..<300 {
                if #available(iOS 18.0, *), let home = controller.snapshot?.playerAirline?.homeAirport {
                    controller.openHub(home)
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        // Above whichever tab is open: a milestone should not depend on the
        // player happening to be on the Home screen when it lands.
        .overlay(alignment: .top) {
            ZStack {
                if let celebration = controller.celebration {
                    CelebrationOverlay(celebration: celebration)
                } else if controller.isCatchingUp {
                    // A long catch-up holds the session for a moment; say why
                    // the world has not moved yet (AE-050).
                    Label("Catching up on your time away…", systemImage: "clock.arrow.circlepath")
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, AETheme.spacingS)
                        .accessibilityIdentifier("ae-catching-up")
                }
            }
            .allowsHitTesting(false)
            // A banner transition must not put the entire game shell into
            // an animation transaction while the player uses its controls.
            .aeAnimation(AEMotion.content, value: controller.celebration)
        }
        // While you were away (AE-050). Held back while the hub is open — the
        // cover owns the screen — and raised the moment it closes.
        .sheet(isPresented: awayReportPresented) {
            if let report = controller.awayReport {
                AwayReportSheet(report: report)
                    .environment(controller)
            }
        }
        // The era wall. Docked to the bottom rather than raised as a sheet:
        // the airline is still there, still readable, still commandable — it
        // is the *clock* that has stopped, and a modal over the whole game
        // would say the opposite (docs/MONETIZATION.md §4).
        .safeAreaInset(edge: .bottom) {
            if controller.isBeyondEraCeiling {
                EraCeilingBar()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { SaveHealthBanner() }
        .aeAnimation(AEMotion.content, value: controller.isBeyondEraCeiling)
        // A save the player asked for must say whether it worked (UI-012).
        .alert("Save", isPresented: saveOutcomePresented,
               presenting: controller.lastSaveOutcome) { _ in
            Button("OK", role: .cancel) { controller.clearSaveOutcome() }
        } message: { outcome in
            switch outcome {
            case .saved: Text("Your airline is saved.")
            case .failed(let message): Text(message)
            }
        }
    }

    @ViewBuilder
    private func screen(for tab: Tab) -> some View {
        switch tab {
        case .home: MapScreen(memory: mapMemory)
        case .network: NetworkView()
        case .finance: FinanceView()
        case .world: OperationsView()
        }
    }

    /// The phone shell: four tabs in a tab bar.
    private var tabBarShell: some View {
        TabView(selection: $selection) {
            ForEach(Tab.allCases, id: \.self) { tab in
                screen(for: tab)
                    .tabItem { Label(tab.title, systemImage: tab.icon) }
                    .tag(tab)
            }
        }
        .tint(AETheme.accent)
    }

    /// The iPad shell from iOS 18 (SHELL-07). `SwiftUI.Tab` spelled out:
    /// this view's own `Tab` enum is the selection value.
    ///
    /// The airline's name heads the sidebar, where the split view's sidebar
    /// title used to carry it. The system shows the header only while the
    /// sidebar is out; in the top tab bar there is no room for it.
    @available(iOS 18.0, *)
    private var adaptableTabShell: some View {
        TabView(selection: $selection) {
            ForEach(Tab.allCases, id: \.self) { tab in
                SwiftUI.Tab(tab.title, systemImage: tab.icon, value: tab) {
                    screen(for: tab)
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabViewSidebarHeader {
            Text(airlineName)
                .font(.title2.weight(.bold))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
        }
        .tint(AETheme.accent)
    }

    private var airlineName: String {
        controller.snapshot?.playerAirline?.name ?? "Airline Empire"
    }

    @MainActor static var didAutoOpenHub = false

    private var awayReportPresented: Binding<Bool> {
        Binding(get: { controller.awayReport != nil && controller.hubRequest == nil },
                set: { if !$0 { controller.dismissAwayReport() } })
    }

    private var hubRequest: Binding<GameController.HubRequest?> {
        Binding(get: { controller.hubRequest }, set: { controller.hubRequest = $0 })
    }

    /// A sidebar binds an optional selection; the shell always has a tab, so
    /// clearing the sidebar selection simply keeps the current one.
    private var sidebarSelection: Binding<Tab?> {
        Binding(get: { selection },
                set: { newValue in if let newValue { selection = newValue } })
    }

    private var saveOutcomePresented: Binding<Bool> {
        Binding(
            get: { controller.lastSaveOutcome != nil },
            set: { presented in if !presented { controller.clearSaveOutcome() } })
    }
}

struct GameOverView: View {
    @Environment(GameController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState(for: .voiceOver) private var headingFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: AETheme.spacingL) {
                Image(systemName: "airplane.arrival")
                    .font(.system(size: 56))
                    .foregroundStyle(AETheme.mutedText)
                    .symbolEffect(.pulse, isActive: !reduceMotion)
                    .accessibilityHidden(true)
                Text("The airline has collapsed")
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($headingFocused)
                if let dashboard = controller.snapshot?.dashboardModel() {
                    Text("\(dashboard.airlineName) ceased operations in the \(Vocab.era(dashboard.era)) era.")
                        .foregroundStyle(AETheme.mutedText)
                        .multilineTextAlignment(.center)
                }

                // The post-mortem (docs/PLAYER_JOURNEY.md §6): what the run
                // was, and what ended it. One number was not a post-mortem.
                if let snapshot = controller.snapshot,
                   let player = snapshot.playerAirline {
                    RunSummaryCard(snapshot: snapshot, player: player)
                }

                // Without a way out this screen is a dead end (BUG-003).
                //
                // The collapsed airline's save goes with it. It can never be
                // continued — loading it only returns here — and on the free
                // tier it held the one save slot, so founding the next airline
                // opened the paywall instead of the setup screen.
                //
                // It also carries the seed: the founding screen opens with it
                // filled in, so "replays the same world" is one tap rather
                // than a number to copy by hand.
                Button("Start a new airline") {
                    if let seed = controller.snapshot?.meta.worldSeed {
                        controller.startAgain(fromCollapsed: seed)
                    } else {
                        let collapsed = controller.activeSaveSlot
                        controller.quitToMenu()
                        if let collapsed { controller.deleteSlot(collapsed) }
                    }
                }
                .buttonStyle(.aePrimary)
                .padding(.top, AETheme.spacingS)
                .accessibilityIdentifier("ae-game-over-restart")
                Text("This airline's save is cleared. Its seed, above, is filled in for the next airline — keep it to fly the same world again.")
                    .font(.caption)
                    .foregroundStyle(AETheme.mutedText)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, AETheme.spacingM)
            .padding(.vertical, AETheme.spacingL)
        }
        .background(AEGameBackdrop())
        .task { headingFocused = true }
    }
}

/// The run, told back to the player: how big it got, what it earned across its
/// whole life, the best month and the best route, what it achieved, and the
/// seed — so the world that beat them can be played again.
struct RunSummaryCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let snapshot: GameState
    let player: Airline

    var body: some View {
        VStack(spacing: AETheme.spacingM) {
            if let finance = snapshot.financeModel(for: player.id) {
                AECard {
                    VStack(alignment: .leading, spacing: AETheme.spacingS) {
                        AESectionHeader(text: "The run", systemImage: "flag.checkered")
                        summaryRow("Lifetime net profit") {
                            MoneyText(money: finance.lifetimeNetProfit)
                        }
                        if let best = bestMonth(finance) {
                            summaryRow("Best month") {
                                let layout = typeSize.isAccessibilitySize
                                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: AETheme.spacingXS))
                                    : AnyLayout(HStackLayout(spacing: AETheme.spacingXS))
                                layout {
                                    Text(String(format: "%04d-%02d", best.year, best.month))
                                        .font(.caption).foregroundStyle(AETheme.mutedText)
                                        .fixedSize()
                                    MoneyText(money: best.netProfit)
                                }
                            }
                        }
                        summaryRow("Airports served") {
                            Text(Format.count(Int64(snapshot.dashboardModel()?
                                .destinationCount ?? 0)))
                                .monospacedDigit()
                        }
                        summaryRow("Flights flown") {
                            Text(Format.count(snapshot.progression.counters.flightsCompleted))
                                .monospacedDigit()
                        }
                        summaryRow("Passengers carried") {
                            Text(Format.count(snapshot.progression.counters.passengersCarried))
                                .monospacedDigit()
                        }
                    }
                }
            }

            if !snapshot.progression.milestones.isEmpty
                || !snapshot.progression.achievements.isEmpty {
                AECard {
                    VStack(alignment: .leading, spacing: AETheme.spacingS) {
                        AESectionHeader(text: "What it did", systemImage: "star")
                        ForEach(snapshot.progression.milestones, id: \.self) { code in
                            Label(Vocab.milestone(code), systemImage: "star.fill")
                                .font(.subheadline)
                        }
                        ForEach(snapshot.progression.achievements, id: \.self) { code in
                            Label(Vocab.achievement(code), systemImage: "rosette")
                                .font(.subheadline)
                        }
                    }
                }
            }

            AECard {
                VStack(alignment: .leading, spacing: AETheme.spacingS) {
                    AESectionHeader(text: "This world", systemImage: "globe")
                    Text("Seed \(String(snapshot.meta.worldSeed))")
                        .font(.subheadline.monospaced())
                        // Selectable, so it can be copied and shared — the
                        // whole point of showing a seed.
                        .textSelection(.enabled)
                        .accessibilityIdentifier("ae-game-over-seed")
                    Text("Start a new airline with this seed to fly the same world again — the same markets, the same rivals, the same weather.")
                        .font(.caption)
                        .foregroundStyle(AETheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func bestMonth(_ finance: FinanceModel) -> FinanceModel.MonthPoint? {
        finance.monthlySeries.max { $0.netProfit.cents < $1.netProfit.cents }
    }

    private func summaryRow<Value: View>(_ label: String,
                                         @ViewBuilder value: () -> Value) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: AETheme.spacingXS))
            : AnyLayout(HStackLayout(spacing: AETheme.spacingS))
        return layout {
            Text(label).font(.subheadline)
            if !typeSize.isAccessibilitySize { Spacer() }
            value().font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
