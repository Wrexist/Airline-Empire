import SwiftUI
import AirlineEmpireCore

/// Separates resuming an airline from configuring a new campaign.
struct NewGameView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(GameController.self) private var controller
    @Environment(Entitlements.self) private var entitlements
    @State private var showingSetup = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var airlineName = ""
    @State private var selectedStart = CuratedStart.all[0]
    /// A home chosen from the whole world rather than the three curated ones.
    @State private var customHome: AirportCode?
    @State private var showingAllAirports = false
    @State private var pendingDeletion: String?
    @State private var deletionFailure: String?
    @State private var livery: Livery = .default
    /// Seeded to Entrepreneur, then corrected on appear for a free player —
    /// see `defaultScenario`. A locked default would have meant the Found
    /// button refusing the selection the screen arrived showing.
    @State private var scenario: ScenarioCode = "entrepreneur"
    @State private var seedText = ""
    @State private var showsSeed = false
    @State private var showingImport = false
    @State private var importFailure: String?
    // Loaded once, off the main actor: content parsing and save-slot IO do
    // not belong in the render pass — and `onAppear` *is* the main actor,
    // which is where the catalog used to be parsed despite this comment.
    @State private var catalog: ContentCatalog?
    /// The catalog failed to load. The difficulty section used to show a
    /// spinner forever; it says so instead (MGMT-26).
    @State private var catalogFailed = false
    @State private var slots: [(slot: String, meta: SlotMeta?)] = []
    @FocusState private var nameFocused: Bool
    @Namespace private var airportSelection

    private var deletionPresented: Binding<Bool> {
        Binding(get: { pendingDeletion != nil },
                set: { presented in if !presented { pendingDeletion = nil } })
    }

    private var deletionFailurePresented: Binding<Bool> {
        Binding(get: { deletionFailure != nil },
                set: { presented in if !presented { deletionFailure = nil } })
    }

    private var trimmedName: String {
        airlineName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The name that will actually be used, so the button can show it rather
    /// than making the player wonder what an empty field does.
    private var effectiveName: String {
        trimmedName.isEmpty ? "Skyline Air" : trimmedName
    }

    var body: some View {
        ZStack {
            AEDuskBackdrop()

            if showingSetup {
                setupScreen.transition(reduceMotion ? .opacity
                    : .opacity.combined(with: .offset(y: 12)))
            } else {
                welcomeScreen.transition(reduceMotion ? .opacity
                    : .opacity.combined(with: .scale(scale: 0.985)))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showingSetup {
                foundBar.transition(reduceMotion ? .opacity
                    : .opacity.combined(with: .offset(y: 8)))
            }
        }
        .sheet(isPresented: $showingAllAirports) {
            HomeAirportPicker(catalog: catalog) { code in
                withAnimation(reduceMotion ? nil : AEMotion.selection) { customHome = code }
            }
        }
        // Held while an import is read, checked and written off the main
        // actor; a large save takes long enough that a menu which kept
        // answering taps would invite a second import over the first. The
        // same for opening a saved airline, which now also decodes off the
        // main actor (SHELL-04) instead of freezing the menu without a word.
        .allowsHitTesting(!controller.isImporting && !controller.isLoading)
        .overlay {
            if controller.isImporting {
                ProgressView("Importing campaign…")
                    .tint(.white)
                    .foregroundStyle(.white)
                    .padding(AETheme.spacingL)
                    .aeGlass(in: AETheme.cardShape)
                    .accessibilityIdentifier("ae-menu-importing")
            } else if controller.isLoading {
                ProgressView("Opening your airline…")
                    .tint(.white)
                    .foregroundStyle(.white)
                    .padding(AETheme.spacingL)
                    .aeGlass(in: AETheme.cardShape)
                    .accessibilityIdentifier("ae-menu-loading")
            }
        }
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .fileImporter(isPresented: $showingImport, allowedContentTypes: [.data]) { result in
            Task {
                do {
                    try await controller.importCampaign(from: result.get(),
                                                        access: entitlements.access)
                    slots = controller.availableSlots()
                } catch { importFailure = error.localizedDescription }
            }
        }
        .alert("Could not import campaign", isPresented: Binding(
            get: { importFailure != nil }, set: { if !$0 { importFailure = nil } })) {
            Button("OK", role: .cancel) { importFailure = nil }
        } message: { Text(importFailure ?? "") }
        .confirmationDialog("Delete this save?",
                            isPresented: deletionPresented,
                            titleVisibility: .visible,
                            presenting: pendingDeletion) { slot in
            Button("Delete", role: .destructive) {
                // `deleteSlot` records its failure in `lastSaveOutcome`, which
                // only the playing shell presents — so on this screen a failed
                // deletion set state nobody shows and the row simply stayed,
                // looking as though nothing had happened (the UI-004 defect
                // class again). Report it here instead.
                if !controller.deleteSlot(slot) {
                    deletionFailure = "That save could not be deleted."
                }
                slots = controller.availableSlots()
                pendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { _ in
            Text("That airline and its history are gone for good.")
        }
        .alert("Delete failed", isPresented: deletionFailurePresented,
               presenting: deletionFailure) { _ in
            Button("OK", role: .cancel) { deletionFailure = nil }
        } message: { message in
            Text(message)
        }
        .task {
            guard catalog == nil else { return }
            do {
                catalog = try await Task.detached(priority: .userInitiated) {
                    try GameController.bundledCatalog()
                }.value
                catalogFailed = false
            } catch {
                catalogFailed = true
            }
        }
        .onAppear {
            slots = controller.availableSlots()
            if !entitlements.access.allowsScenario(scenario) {
                scenario = defaultScenario
            }
            // Arrived from "Start a new airline" on the game-over screen:
            // straight to founding, with the collapsed world's seed filled in
            // and its field open, so replaying it is the default and changing
            // it is one edit.
            if let seed = controller.takeReplaySeed() {
                seedText = String(seed)
                showsSeed = true
                showingSetup = true
            }
        }
        // Buying Pro from this screen must make the locked pills usable
        // without a relaunch.
        .onChange(of: entitlements.access) { _, access in
            if !access.allowsScenario(scenario) { scenario = defaultScenario }
        }
    }

    // MARK: - Welcome

    private var welcomeScreen: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: AETheme.spacingL) {
                    HStack(spacing: 10) {
                        Image(systemName: "airplane")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(AETheme.ember)
                        Text("AIRLINE EMPIRE")
                            .font(.caption.weight(.bold))
                            .tracking(2.5)
                    }
                    .padding(.top, AETheme.spacingM)
                    .accessibilityElement(children: .combine)

                    Spacer(minLength: 0)
                    if let report = controller.lastSessionReport {
                        SessionReportCard(report: report, nextMove: controller.lastSessionNextMove)
                    } else {
                        MenuRouteAtlas()
                            .frame(height: geometry.size.width > 700 ? 280 : (slots.isEmpty ? 220 : 170))
                            .padding(.horizontal, -AETheme.spacingL)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text(slots.isEmpty ? "A world of possibility." : "Welcome back, Captain.")
                            .font(.largeTitle.weight(.bold))
                            .tracking(-1)
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(slots.isEmpty
                             ? "One aircraft. Your first route. An airline with your name on it."
                             : "Your airline. Your next destination.")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.65))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !slots.isEmpty { continueSection }

                    VStack(spacing: 12) {
                        Button {
                            withAnimation(reduceMotion ? nil : AEMotion.screen) { showingSetup = true }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "airplane.departure")
                                Text(slots.isEmpty ? "Start your airline" : "Found a new airline")
                                Spacer(minLength: 8)
                                Image(systemName: "arrow.right")
                            }
                            .font(.headline)
                        }
                        .buttonStyle(MenuLaunchStyle(prominent: slots.isEmpty))
                        .accessibilityIdentifier("ae-menu-new-airline")
                        if !canFoundAnother {
                            Text("Your current airline stays saved. Extra save slots require Pro.")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.6))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Button {
                            if canFoundAnother { showingImport = true }
                            else { entitlements.present(.saveSlot) }
                        } label: {
                            Label("Import a backup", systemImage: "square.and.arrow.down")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.65))
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.aePress)
                        .accessibilityIdentifier("ae-menu-import")
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 6) {
                        Image(systemName: "globe.europe.africa")
                        Text("BUILD CONNECTIONS. LEAVE A LEGACY.").tracking(1)
                    }
                    // Scales with Dynamic Type; a fixed 9 pt did not (MGMT-26).
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, AETheme.spacingM)
                }
                .padding(.horizontal, AETheme.spacingL)
                .frame(maxWidth: 600)
                .frame(minHeight: geometry.size.height, alignment: .top)
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityIdentifier("ae-menu-welcome")
    }

    // MARK: - Founding

    private var setupScreen: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    nameFocused = false
                    withAnimation(reduceMotion ? nil : AEMotion.screen) { showingSetup = false }
                } label: {
                    Label("Menu", systemImage: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .buttonStyle(.aePress)
                .accessibilityIdentifier("ae-setup-back")
                Spacer()
                Text("NEW AIRLINE")
                    .font(.caption2.weight(.semibold))
                    .tracking(1.8)
                    .foregroundStyle(.white.opacity(0.5))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, AETheme.spacingL)
            .frame(maxWidth: 640)
            ScrollView {
                VStack(alignment: .leading, spacing: AETheme.spacingL) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Make it yours.")
                            .font(.title.weight(.bold))
                            .foregroundStyle(.white)
                        Text("Choose a name and a home. The rest is your story.")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    nameField
                    homeSection
                    difficultySection
                    DisclosureGroup("Personalize your airline") {
                        liverySection.padding(.top, AETheme.spacingS)
                    }
                    .padding(AETheme.spacingM)
                    .background(.white.opacity(0.04), in: AETheme.cardShape)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("ae-setup-personalize")
                    DisclosureGroup("Advanced options & backups") {
                        Button {
                            if canFoundAnother { showingImport = true }
                            else { entitlements.present(.saveSlot) }
                        } label: {
                            Label("Import campaign backup", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.aeTertiary)
                        .accessibilityIdentifier("ae-import-campaign")
                        seedSection
                    }
                    .padding(AETheme.spacingM)
                    .background(.white.opacity(0.04), in: AETheme.cardShape)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("ae-setup-advanced")
                }
                .padding(AETheme.spacingL)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .clipped()
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 12)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: AETheme.spacingS) {
            SectionLabel("Your airline")
            TextField("", text: $airlineName, prompt: Text("Name your airline")
                .foregroundColor(.white.opacity(0.55)))
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($nameFocused)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .padding(AETheme.spacingM)
                .frame(minHeight: 56)
                .background(.white.opacity(0.06), in: AETheme.cardShape)
                .overlay(AETheme.cardShape.stroke(
                    nameFocused ? AETheme.ember.opacity(0.65) : .white.opacity(0.16), lineWidth: 1))
                .shadow(color: AETheme.ember.opacity(nameFocused ? 0.08 : 0), radius: 12)
                .aeAnimation(AEMotion.selection, value: nameFocused)
                .accessibilityLabel("Airline name")
                .accessibilityHint("Leave empty to be called Skyline Air")
                // Core refuses names over 40 characters, and a refused
                // founding returned to the menu with the whole setup — name,
                // home, colours — rebuilt from scratch. Capped as typed.
                .onChange(of: airlineName) { _, name in
                    if name.count > Self.maxNameLength {
                        airlineName = String(name.prefix(Self.maxNameLength))
                    }
                }
        }
    }

    /// Mirrors `FoundAirlineCommand`'s limit in Core.
    private static let maxNameLength = 40

    // MARK: - 1b · Colours
    //
    // `GAME_DESIGN` §4.1 lists "name/livery color" as the first decision a
    // player makes, and the app never had it (UIUX_FORENSIC_AUDIT UI-026). It
    // sits with the name because it is the same decision — who are you — and
    // it is one row, because it is not a decision with consequences.

    private var liverySection: some View {
        VStack(alignment: .leading, spacing: AETheme.spacingS) {
            SectionLabel("Your colours")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AETheme.spacingS) {
                    ForEach(Livery.allCases, id: \.self) { option in
                        Button {
                            withAnimation(reduceMotion ? nil : AEMotion.selection) { livery = option }
                        } label: {
                            Circle()
                                .fill(Vocab.liveryColor(option))
                                .frame(width: 34, height: 34)
                                .overlay {
                                    if livery == option {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                                .overlay {
                                    Circle().stroke(.white.opacity(livery == option ? 0.9 : 0.2),
                                                    lineWidth: livery == option ? 2 : 1)
                                }
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.aePress)
                        .accessibilityLabel(Vocab.livery(option))
                        .accessibilityAddTraits(livery == option
                                                ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.vertical, 2)
            }
            Text("\(Vocab.livery(livery)) — your routes and aircraft fly in this colour on the map.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
        }
        .aeFeedback(.uiSelect, on: livery)
    }

    // MARK: - 2 · Home airport

    private var homeSection: some View {
        VStack(alignment: .leading, spacing: AETheme.spacingS) {
            SectionLabel("Home airport")
            VStack(spacing: 0) {
                ForEach(CuratedStart.all) { start in
                    let selected = customHome == nil && start.id == selectedStart.id
                    Button {
                        withAnimation(reduceMotion ? nil : AEMotion.selection) {
                            selectedStart = start
                            customHome = nil
                        }
                    } label: {
                        HStack(spacing: 14) {
                            Text(start.home.raw)
                                .font(.subheadline.weight(.semibold).monospaced())
                                .foregroundStyle(selected ? AETheme.ember : .white.opacity(0.55))
                                .fixedSize()
                                .frame(minWidth: 42)
                            Text(start.city).font(.body.weight(selected ? .semibold : .regular))
                            Spacer(minLength: 0)
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected ? AETheme.ember : .white.opacity(0.25))
                                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        }
                        .foregroundStyle(.white)
                        .padding(AETheme.spacingM)
                        .frame(minHeight: 56)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(AETheme.ember.opacity(0.09))
                                    .matchedGeometryEffect(id: "home-selection", in: airportSelection)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.aePress)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    if start.id != CuratedStart.all.last?.id {
                        Divider().overlay(.white.opacity(0.05)).padding(.horizontal, 16)
                    }
                }
            }
            .background(.white.opacity(0.035), in: AETheme.cardShape)
            .clipShape(AETheme.cardShape)
            .overlay(AETheme.cardShape.stroke(.white.opacity(0.1), lineWidth: 1))
            Button { showingAllAirports = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "globe")
                    Text(customHome == nil ? "Somewhere else" : "\(homeCityName) · \(home.raw)")
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                .font(.subheadline)
                .foregroundStyle(customHome == nil ? .white.opacity(0.7) : AETheme.ember)
                .padding(.horizontal, AETheme.spacingM)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.aePress)
            .accessibilityIdentifier("ae-setup-other-airport")
            if let spec = catalog?.airport(home) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(customHome == nil ? selectedStart.blurb : "\(spec.city), \(spec.country)")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(Self.market(spec)) · \(Self.lean(spec)) · \(Vocab.weatherRisk(spec.weatherRisk))")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)
                .accessibilityElement(children: .combine)
                .id(home.raw)
                .transition(.opacity)
            }
        }
        .aeFeedback(.uiSelect, on: home.raw)
    }

    /// The chosen home, curated or not.
    private var home: AirportCode {
        customHome ?? selectedStart.home
    }

    /// Market size, rounded to something a person reads rather than parses.
    private static func market(_ spec: AirportSpec) -> String {
        let millions = Double(spec.demographics.populationThousands) / 1_000
        return millions >= 10
            ? "\(Format.decimal(millions, places: 0))M catchment"
            : "\(Format.decimal(millions, places: 1))M catchment"
    }

    /// Which half of the market is the bigger prize here.
    private static func lean(_ spec: AirportSpec) -> String {
        spec.demographics.businessIndex >= spec.demographics.leisureIndex
            ? "Business-led" : "Leisure-led"
    }

    // MARK: - 3 · Difficulty

    private var difficultySection: some View {
        VStack(alignment: .leading, spacing: AETheme.spacingS) {
            SectionLabel("Your challenge")
            if let catalog {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: AETheme.spacingS))
                    : AnyLayout(HStackLayout(spacing: AETheme.spacingS))
                layout {
                    ForEach(catalog.orderedScenarioCodes, id: \.self) { code in
                        if let spec = catalog.scenarios[code] {
                            difficultyPill(code: code, spec: spec)
                        }
                    }
                }
                if let spec = catalog.scenarios[scenario] {
                    scenarioDetail(spec)
                }
            } else if catalogFailed {
                Label("The game's content could not be loaded. Reinstalling the app usually fixes this.",
                      systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().tint(.white)
                    .accessibilityLabel("Loading scenarios")
            }
        }
        .aeFeedback(.uiSelect, on: scenario)
    }

    private func difficultyPill(code: ScenarioCode, spec: ScenarioSpec) -> some View {
        let isSelected = code == scenario
        let isLocked = !entitlements.access.allowsScenario(code)
        let shape = Capsule(style: .continuous)
        // A locked pill still selects nothing and still does something: it
        // raises the paywall naming the scenario gate. Silence here would be
        // the "control that exists and does nothing" defect again
        // (BUG-029/030/032), and greying it out would hide the reason.
        return Button {
            if isLocked {
                entitlements.present(.scenario)
            } else {
                withAnimation(reduceMotion ? nil : AEMotion.selection) { scenario = code }
            }
        } label: {
            HStack(spacing: 4) {
                Text(spec.name)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                if isLocked {
                    Image(systemName: "crown.fill")
                        .font(.caption2)
                        .foregroundStyle(AETheme.ember)
                }
            }
            .foregroundStyle(isSelected ? .white
                             : .white.opacity(isLocked ? 0.5 : 0.65))
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .contentShape(shape)
            .aeGlass(in: shape,
                     tint: isSelected ? AETheme.ember.opacity(0.22) : nil,
                     interactive: true)
            .overlay(shape.stroke(borderColor(isSelected: isSelected,
                                              isLocked: isLocked),
                                  lineWidth: 1))
        }
        .buttonStyle(.aePress)
        .accessibilityLabel(spec.name)
        .accessibilityHint(isLocked ? "Requires Pro" : "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func borderColor(isSelected: Bool, isLocked: Bool) -> Color {
        if isSelected { return AETheme.ember.opacity(0.6) }
        if isLocked { return AETheme.ember.opacity(0.35) }
        return .clear
    }

    /// The scenario a fresh screen should arrive showing: the player's
    /// preferred default if they can start it, the free one if they cannot.
    private var defaultScenario: ScenarioCode {
        entitlements.access.allowsScenario("entrepreneur")
            ? "entrepreneur" : ContentAccess.freeScenario
    }

    /// Whether founding another airline is allowed, given how many saves
    /// already exist. The free tier keeps one.
    private var canFoundAnother: Bool {
        entitlements.access.allowsNewSave(existingSaves: slots.count)
    }

    /// What the chosen difficulty actually changes, in its own numbers.
    private func scenarioDetail(_ spec: ScenarioSpec) -> some View {
        VStack(alignment: .leading, spacing: AETheme.spacingS) {
            Text(spec.blurb)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.62))
                .fixedSize(horizontal: false, vertical: true)
            AEChipRow {
                AEChip(icon: "banknote.fill", text: "\(Format.money(spec.playerStartingCash)) to start")
                AEChip(icon: "airplane.circle.fill", text: "\(spec.competitorCount) rivals")
                AEChip(icon: "calendar", text: String(spec.startYear))
            }
        }
        .padding(AETheme.spacingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .aeGlass(in: AETheme.cardShape)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 4 · The seed, for the people who want it

    private var seedSection: some View {
        VStack(alignment: .leading, spacing: AETheme.spacingS) {
            Button {
                withAnimation(reduceMotion ? nil : AEMotion.selection) { showsSeed.toggle() }
            } label: {
                HStack(spacing: AETheme.spacingXS) {
                    Text("World seed")
                        .font(.subheadline.weight(.medium))
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(showsSeed ? 90 : 0))
                    Spacer()
                    if !showsSeed && !seedText.isEmpty {
                        Text(seedText).font(.caption.monospaced())
                    }
                }
                .foregroundStyle(.white.opacity(0.7))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.aePress)
            .accessibilityLabel("World seed")
            .accessibilityHint(showsSeed ? "Collapse" : "Expand to set a seed")

            if showsSeed {
                VStack(alignment: .leading, spacing: AETheme.spacingS) {
                    TextField("", text: $seedText, prompt: Text("Random")
                        .foregroundColor(.white.opacity(0.35)))
                        .keyboardType(.numberPad)
                        .font(.body.monospaced())
                        .foregroundStyle(.white)
                        .frame(minHeight: 44)
                        .accessibilityLabel("Seed number")
                        // A pasted "12 345" or an over-long number used to
                        // start a different world without a word, which
                        // defeats sharing a seed (MGMT-24). Digits only, and
                        // no more than always fit a 64-bit seed.
                        .onChange(of: seedText) { _, text in
                            let cleaned = Self.cleanedSeed(text)
                            if cleaned != text { seedText = cleaned }
                        }
                    if !seedText.isEmpty && UInt64(seedText) == nil {
                        Text("Not a valid seed: a random world will be used.")
                            .font(.caption)
                            .foregroundStyle(AETheme.caution)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("The same seed always grows the same world — share one for a challenge run.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(AETheme.spacingM)
                .frame(maxWidth: .infinity, alignment: .leading)
                .aeGlass(in: AETheme.cardShape)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    /// Digits only, at most 19 of them: every 19-digit number is a valid
    /// `UInt64`, so a cleaned seed always parses.
    nonisolated static func cleanedSeed(_ text: String) -> String {
        String(text.filter(\.isASCII).filter(\.isNumber).prefix(19))
    }

    // MARK: - Continue an existing airline

    private var continueSection: some View {
        VStack(alignment: .leading, spacing: AETheme.spacingS) {
            SectionLabel("Your airlines")
            ForEach(slots, id: \.slot) { entry in
                Button {
                    controller.loadGame(slot: entry.slot)
                } label: {
                    HStack(spacing: AETheme.spacingM) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("CONTINUE")
                                .font(.caption2.weight(.bold))
                                .tracking(1.4)
                                .foregroundStyle(AETheme.ember)
                            // A slot whose meta is unreadable used to show
                            // "Save 3f2a9c…" — its UUID (CORE-10).
                            Text(entry.meta?.airlineName ?? GameController.slotLabel(entry.slot))
                                .font(.title3.weight(.semibold))
                                .lineLimit(2)
                                .foregroundStyle(.white)
                            if let meta = entry.meta {
                                Text("\(Self.menuDate(meta)) · \(GameController.slotLabel(entry.slot))")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                        }
                        Spacer()
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.title3)
                            .foregroundStyle(AETheme.ember)
                            .accessibilityHidden(true)
                    }
                    .padding(AETheme.spacingM)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(AETheme.cardShape)
                    .background(AETheme.ember.opacity(0.08), in: AETheme.cardShape)
                    .overlay(AETheme.cardShape.stroke(AETheme.ember.opacity(0.3), lineWidth: 1))
                }
                .buttonStyle(.aePress)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Resumes this airline")
                .accessibilityIdentifier("ae-menu-continue-\(entry.slot)")
                // The context menu is a long press VoiceOver users rarely
                // find; the same choice as a custom action (MGMT-25).
                .accessibilityAction(named: "Delete this save") {
                    pendingDeletion = entry.slot
                }
                .contextMenu {
                    Button("Delete this save", role: .destructive) {
                        pendingDeletion = entry.slot
                    }
                }
            }
        }
    }

    /// The saved game date as the rest of the game writes dates ("7 Apr
    /// 2031", `Format.longDate`), not the stored `2031-04-07`.
    nonisolated static func menuDate(_ meta: SlotMeta) -> String {
        guard let day = meta.gameDay else { return meta.gameDateDescription }
        return "\(day.day) \(Format.monthAbbreviation(day.month)) \(day.year)"
    }

    // MARK: - The one button that matters

    private var foundBar: some View {
        VStack(spacing: AETheme.spacingS) {
            // Said above the button, not discovered by pressing it. A free
            // player with a save already open needs to know why the button
            // is about to talk about Pro before they reach for it.
            if !canFoundAnother {
                Label("Extra airlines require Pro. Your current save stays safe.", systemImage: "crown.fill")
                    .font(AEType.secondary)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, AETheme.spacingM)
            }

            Button {
                nameFocused = false
                guard canFoundAnother else {
                    entitlements.present(.saveSlot)
                    return
                }
                let seed = UInt64(seedText) ?? UInt64.random(in: 1...UInt64.max / 2)
                controller.startNewGame(airlineName: effectiveName,
                                        home: home,
                                        seed: seed,
                                        scenario: scenario,
                                        livery: livery)
            } label: {
                HStack(spacing: AETheme.spacingS) {
                    Text(canFoundAnother ? "Found \(effectiveName)"
                         : "Found another airline")
                        .font(.headline)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: canFoundAnother
                          ? "airplane.departure" : "crown.fill")
                        .font(.headline)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(MenuLaunchStyle())
            .accessibilityLabel(canFoundAnother ? "Found \(effectiveName)"
                                : "Found another airline, requires Pro")
            .accessibilityHint(canFoundAnother
                               ? "Starts a new game at \(homeCityName)"
                               : "Opens the Pro options")
        }
        .padding(.horizontal, AETheme.spacingL)
        .padding(.vertical, 12)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
    }
}

/// A section heading: small, tracked, and quiet enough that the content is
/// what the eye lands on.
private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .tracking(1.2)
            .foregroundStyle(.white.opacity(0.6))
            .accessibilityAddTraits(.isHeader)
    }
}

private extension NewGameView {
    var homeCityName: String {
        customHome.flatMap { catalog?.airport($0)?.city } ?? selectedStart.city
    }
}

/// Any airport in the world as a home, searchable — the alternative to three
/// hardcoded openings.
struct HomeAirportPicker: View {
    @Environment(\.dismiss) private var dismiss
    let catalog: ContentCatalog?
    let select: (AirportCode) -> Void
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List(rows, id: \.self) { code in
                if let spec = catalog?.airport(code) {
                    Button {
                        select(code)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: AETheme.spacingS) {
                                Text(code.raw)
                                    .font(.subheadline.weight(.semibold)).monospaced()
                                Text(spec.city).font(.subheadline)
                            }
                            Text("\(spec.country) · \(Vocab.runwayDetail(spec.runwayClass)) · \(Vocab.weatherRisk(spec.weatherRisk))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.aePress)
                }
            }
            // Pinned in the navigation bar like every other search here. A
            // bare `.searchable` is the system's to place, and on iOS 27 a
            // sheet's search collapsed out of view: the field never appeared
            // (HorizonArrivalUITests on the Xcode 27.1 build, PR #59).
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "City, country or code")
            .navigationTitle("Choose a home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private var rows: [AirportCode] {
        guard let catalog else { return [] }
        return Self.filter(search, catalog: catalog)
    }

    /// The airports matching a search, case- and diacritic-insensitively:
    /// "Sao Paulo" finds São Paulo and "malaga" Málaga (MGMT-23).
    nonisolated static func filter(_ search: String, catalog: ContentCatalog) -> [AirportCode] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return catalog.orderedAirportCodes }
        return catalog.orderedAirportCodes.filter { code in
            guard let spec = catalog.airport(code) else { return false }
            return code.raw.localizedStandardContains(needle)
                || spec.city.localizedStandardContains(needle)
                || spec.country.localizedStandardContains(needle)
        }
    }
}

struct CuratedStart: Identifiable {
    let id: String
    let city: String
    let blurb: String
    let home: AirportCode

    static let all: [CuratedStart] = [
        CuratedStart(id: "safe", city: "Stockholm",
                     blurb: "A quiet Nordic market with loyal travellers, and room to make mistakes.",
                     home: "ARN"),
        CuratedStart(id: "balanced", city: "Barcelona",
                     blurb: "Sun-belt tourism that swings hard with the season, and real competition when it does.",
                     home: "BCN"),
        CuratedStart(id: "bold", city: "Singapore",
                     blurb: "A rich crossroads hub. Deep pockets fly here — and so do your rivals.",
                     home: "SIN"),
    ]
}
