# Audit: app-screens-mgmt

Covers: Briefing, Finance (+ LoanSheet), AirportDetail, AirportFacilityEditor, PassengerExperience, Progression, CampaignProgressViews, NewGame (+ HomeAirportPicker), AwayReport, RescueOfferCard, SettingsView (`OperationsView.swift:881`), DesignSystem/Advisories.swift, DesignSystem/FirstFlightGuide.swift. Checked against code at `81c2bdb`.

## Summary
- No P0 found. **1 P1, 5 P2, 22 P3.** The most visible defect: Finance tells an overdrawn, loss-making airline in green that "Last month made money."
- The other wrong numbers and copy: leverage reads 100 % with $0 debt; the service-tier list and the forecast give different targets; two descriptions of administration are out of date; the one-time rescue offer appears only on the Briefing sheet.
- The rest is polish: pluralisation and grouping, inconsistent "days until" maths, two VoiceOver gaps, and a few constants in copy that repeat Core values and can drift from them. The items already fixed from GAME_AUDIT_2026-10-18 §6 (RescueOfferCard terms, "1 days", briefing row IDs, Next Moves double scan, airport tab tap target) are confirmed fixed and not repeated here.

Paths: `App/` = `AirlineEmpireApp/Sources/`, `Core/` = `AirlineEmpireCore/Sources/AirlineEmpireCore/`.

---

## P1

### MGMT-01 · Finance runway card says "Last month made money" to an overdrawn, loss-making airline
- **Severity** P1 · **Confidence** High
- **Where:** `App/Screens/FinanceView.swift:418-441`; root cause in `Core/Session/ProgressionReadModels` → `GameState.solvencyModel` (`runway` closure: `guard let lastNet, lastNet.isNegative, cash > .zero else { return nil }`).
- **What:** `monthsOfRunway` is nil for three different reasons: no month has closed yet, last month was profitable, or **cash ≤ 0**. The view handles only the first two, so the third falls into `else`, which draws a green check mark and the text "Last month made money — there is no burn to run out of." This happens exactly when the player is in trouble (`stage == .watch` or `.danger`).
- **Repro:** Lose money in a closed month and let cash go below $0. Open Finance → "Cash runway & credit limits".
- **Fix:** Expose the reason in Core instead of a bare optional. For example, add `lastMonthNet: Money?` to `SolvencyModel`, or an enum `Runway { case noHistory, profitable, overdrawn, months(Double) }`. Then branch on it in `runwayCard`. In the overdrawn case show "Overdrawn: no runway left" in `AETheme.negative`.
- **Test:** Core: `SolvencyModelTests`. Overdrawn, with a negative last statement, must report the overdrawn reason and not "profitable". App: an `AccessibilitySurfaceReviewTests` capture of Finance in an overdrawn fixture, asserting the absence of "Last month made money".

## P2

### MGMT-02 · "Leverage 100 %" beside "Debt $0"
- **Severity** P2 · **Confidence** High
- **Where:** `App/Screens/FinanceView.swift:110-111`; root cause `Core/Domain/Loan.swift:91-97` (`CreditMath.debtRatio`).
- **What:** `assets()` floors cash at 0 and counts only *owned* airframes. An all-leased airline that is overdrawn has `assetBase == 0`, so `debtRatio` returns `1.0` even though `debt == 0`. The top card then reads "Debt $0 · Leverage 100%". The same value also feeds `offeredRateBasisPoints` (MGMT-17 is the LoanSheet side).
- **Fix:** In `CreditMath.debtRatio`, add `guard debt > 0 else { return 0 }` before the `assetBase` guard.
- **Test:** Core: `CreditMathTests.debtFreeAirlineWithNoAssetsHasZeroLeverage`.

### MGMT-03 · Service-tier list shows a different target from the forecast and drivers card (ground-experience bonus missing)
- **Severity** P2 · **Confidence** High
- **Where:** `App/Screens/PassengerExperienceView.swift:344,366,383` and `:198-202,413`.
- **What:** `tierChoice` reads `catalog.tuning.reputation.serviceTarget(tier)`. Every other figure on the screen goes through `ReputationSystem.serviceTarget(..., hasGroundExperience:)` (`Core/Systems/ReputationSystem.swift:97-105`, +0.08, clamped). With the Ground Experience capability built, a tier row says "service target 70%" while the forecast and the Service card say 78%.
- **Fix:** Compute the row target with `ReputationSystem.serviceTarget(for: tier, isPlayer: true, hasGroundExperience: snapshot.playerHasCapability(.groundExperience), tuning:)`. Pass `hasGroundExperience` into `tierPanel`.
- **Test:** App: a XCUITest or capture with the capability built, asserting that the `ae-service-tier-*` label and `ae-service-forecast` agree. Better still, move the row text into a Core read model and test it there.

### MGMT-04 · Administration copy describes the old fire-sale rule (idle aircraft only)
- **Severity** P2 · **Confidence** High
- **Where:** `App/DesignSystem/Advisories.swift:100` ("Administration sells your idle aircraft at fire-sale prices…"), `App/Screens/BriefingView.swift:1247` ("idle aircraft were sold to pay creditors"), and the doc comment at `Advisories.swift:9`.
- **What:** `SolvencySystem.administer` (`Core/Systems/EconomySystem.swift`, after the 18 Oct fix) first returns idle leases, then fire-sells idle owned aircraft, then removes aircraft from routes weakest-first until the balance is back at zero. A player who reads "only idle aircraft" expects their flying fleet to be safe, and it is not.
- **Fix:** Advisories: "Administration returns leases and fire-sells aircraft, idle ones first, then your weakest routes', and scars your reputation." Briefing feed: "…aircraft were sold or returned to pay creditors". Better: move both sentences into `Vocab` so they live in one place.
- **Test:** None needed for copy. Optionally, a Core test that pins the administration order, so a copy reviewer has an anchor.

### MGMT-05 · The one-time rescue offer is reachable only inside the Briefing sheet
- **Severity** P2 · **Confidence** High
- **Where:** `App/Screens/RescueOfferCard.swift` is only used at `App/Screens/BriefingView.swift:231`. `App/Screens/FinanceView.swift:52-54` shows `SolvencyBanner` but no `RescueOfferCard`. `App/Screens/AwayReportView.swift:223` says "Finance has your options."
- **What:** The offer exists only during the grace-day window (`daysInsolvent > 0`) and is offered once. A player who goes to Finance, where both the away report and the banner's advice ("…or borrow") send them, never sees it. Finance's Borrow sheet quotes an ordinary loan, usually refused when leverage is high. The offer then lapses at administration without the player ever seeing it.
- **Fix:** Render `RescueOfferCard()` directly under `SolvencyBanner` in `FinanceContent.body`. It already hides itself when the offer is unavailable. Optionally, make AwayReport's sentence "Finance has a rescue offer and your other options" when `RescueOffer.available` is non-nil.
- **Test:** App UITest. In an insolvent fixture, open Finance and assert `ae-rescue-offer` exists.

### MGMT-06 · Settings audio `onChange` handlers hang off a lazily built List section
- **Severity** P2 · **Confidence** Medium
- **Where:** `App/Screens/OperationsView.swift:976-983`
- **What:** The eight `.onChange(of: preferences.*)` modifiers that call `controller.audioSettingsChanged()` are attached to the **"Feel" Section**. In a `List`, Section modifiers apply to its rows, which are built only when on screen. On a small phone, a player adjusting Mute/Music in the Sound section may not have the Feel rows built yet, so `Feedback.settingsChanged()` (`App/Audio/Feedback.swift:307`) never runs. Muting music while paused then does not stop the music deck until the next snapshot re-derive. When the rows are visible, the handler fires once per row (twice).
- **Fix:** Move all eight `onChange` modifiers onto the `List` itself (after `.navigationTitle("Settings")`). Better: call `feedback.settingsChanged()` from `GameController.mutateAudio` (`App/App/GameController.swift:1598`) and delete the view-side handlers.
- **Test:** App unit test. Set `controller.preferences.muteAll = true` through the preferences façade and assert that `feedback` stopped music. This only works if the fix moves the call into `mutateAudio`.

## P3

### MGMT-07 · SolvencyBanner's VoiceOver label drops "Time is paused so you can act."
- **Severity** P3 · **Confidence** High
- **Where:** `App/DesignSystem/Advisories.swift:43-51`
- **What:** `.accessibilityElement(children: .combine)` followed by an explicit `.accessibilityLabel("\(title). \(subtitle). \(advice)")` replaces the combined text, so the `autoPaused` line is never spoken.
- **Fix:** Append `autoPaused ? " Time is paused so you can act." : ""` to the label.
- **Test:** App XCUITest. Auto-pause on danger, then assert the banner element's label contains "paused".

### MGMT-08 · Runway and banner pluralisation: "1.0 months", "0 days left"
- **Severity** P3 · **Confidence** High
- **Where:** `App/DesignSystem/Advisories.swift:81-87`, `App/Screens/FinanceView.swift:423`
- **What:** The figure is always followed by "months" ("1.0 months"). `daysUntilAdministration == 0` (documented in Core as "due at the very next daily tick") renders "0 days left", while `Vocab.briefingAlertTitle` says "Administration tomorrow" for 1 day. The two surfaces show the same moment differently.
- **Fix:** Add a `Format.months(_ Double)` helper. In the banner, map `0` to "restructuring at midnight" and `1` to "1 day left", matching `Vocabulary.swift:1003-1006`.
- **Test:** App unit test on the new `Format` helper.

### MGMT-09 · "Coming up" says "today" for things that land tomorrow
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/BriefingView.swift:539-580`
- **What:** Days are `floor((target − now)/1440)`. Deliveries and maintenance are released by daily-cadence systems (`Core/Systems/FleetSystem.swift:9,25`) at the next midnight at or after the target. A delivery due at 14:00 tomorrow, viewed at 15:00 today, reads "today". Once the target time has passed it still says "today" until midnight. Core's own helper for builds uses calendar days (`AirportFacilities.swift:177`).
- **Fix:** Use `target.dayIndex − now.dayIndex`, plus 1 when the target is not at 00:00, for items released at the daily tick. Move this into one Core helper, e.g. `SimTime.daysUntilDailyTick(of:)`, and use it here, in AwayReport (MGMT-10) and in the editor.
- **Test:** Core unit test for the helper.

### MGMT-10 · The same construction is "opens in 0 days" in the editor and "opens in 1 day" in the away report
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/AirportServiceEditor.swift:163` (Core `daysLeft`, 0 on opening day) versus `App/Screens/AwayReportView.swift:100-104` (its own ceiling division, `max(1, …)`).
- **Fix:** Use `build.daysLeft(at:)` in both. When it is 0, say "opens today".
- **Test:** As MGMT-09.

### MGMT-11 · Briefing and next-move counts not grouped
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/BriefingView.swift:733,902`
- **What:** `"≈\(expectedDailyPassengers) passengers/day · \(distanceKm) km"` renders "≈1250 passengers/day · 2380 km". The map and Routes screens use `Format.count` (`App/Map/MapHomeBriefing.swift:290`, `App/Screens/RoutesView.swift:1326`).
- **Fix:** Wrap both values in `Format.count(Int64(…))`.
- **Test:** None.

### MGMT-12 · Operations feed lines show a clock time with no day
- **Severity** P3 · **Confidence** Medium
- **Where:** `App/Screens/BriefingView.swift:443` (14 newest), `:1133`
- **What:** At 4× or 16× the 14 lines span several days, but each line shows only "14:05". Yesterday's 23:50 sorts above today's 00:10 and reads as later.
- **Fix:** In `EventRow`, show "Yesterday 23:50" or a short date when `event.at.dayIndex != snapshot.clock.now.dayIndex`.
- **Test:** None.

### MGMT-13 · Aircraft names differ between the feed and "Coming up"
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/BriefingView.swift:1261-1264` (`typeCode.raw`, e.g. "A20N delivered") versus `:541-542` ("Airbus A320neo is delivered").
- **Fix:** Have `EventRow.aircraftName` use `catalog.aircraftType(code).model`. EventRow needs the catalog, so read `@Environment(GameController.self)` or pass it in.
- **Test:** None.

### MGMT-14 · Stat grid: Fuel is the only tile that leads nowhere, and Economy 1.00 shows an up arrow
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/BriefingView.swift:390-428`
- **What:** The doc comment says every number opens its explanation, but `Fuel /t` is a bare `StatTile`. The Economy trend is `>= 1 ? .up : .down`, so a neutral year (1.00) shows growth.
- **Fix:** Link Fuel to `DashboardRoute.economy`, which explains fuel and the economic index. Use `.neutral` for an index within ±0.02 of 1, the band `EconomyDetailView` calls "A normal year" (`OperationsView.swift:871`).
- **Test:** None.

### MGMT-15 · DigestCard badge row overflows at accessibility sizes
- **Severity** P3 · **Confidence** Medium
- **Where:** `App/Screens/BriefingView.swift:637-651` (and the identical row at `App/Screens/AwayReportView.swift:167-190`)
- **What:** An `HStack` with up to two badges and a 44 pt "Why?" button has no `ViewThatFits` or AX layout. At AX3 or larger on an SE-width screen, the badges truncate or squeeze.
- **Fix:** Use `AEChipRow` (already used elsewhere), or switch to a `VStack` when `typeSize.isAccessibilitySize`.
- **Test:** Add Briefing with a digest to the `AccessibilitySurfaceReviewTests` AX5 captures.

### MGMT-16 · Loan rate is formatted three ways
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/FinanceView.swift:636` ("15.0%"), `:764` ("x.y%" built by hand), `App/Screens/RescueOfferCard.swift:44` (`Format.percent` gives "15%").
- **Fix:** Add one `Format.rate(basisPoints:)` and use it in all three places.
- **Test:** App unit test on the formatter.

### MGMT-17 · LoanSheet keeps a stale refusal after the slider moves
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/FinanceView.swift:695,787-797`
- **What:** `rejection` is set when submit fails and is never cleared. Changing amount or term leaves the red "xmark" message under a quote that would now be accepted.
- **Fix:** Add `.onChange(of: amountMillions)` and `.onChange(of: termMonths)` that set `rejection = nil`.
- **Test:** None.

### MGMT-18 · Settings copy repeats tuning constants by hand
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/OperationsView.swift:908` ("never more than a week": the cap is `OfflineCatchUpTuning.capGameDays = 7`, and AwayReport already reads the tuning value at `AwayReportView.swift:230`), `:947` ("Four slow beds … planning, operating, and trouble": four `MusicState`s but three are named, and `menu` is missing), `:964` ("1 sounds are missing").
- **Fix:** Interpolate `controller.catalog?.tuning.offline.capGameDays` through `Format.days`. Reword the music line to "Slow beds for the menu, planning, operating and trouble…". Pluralise the missing-sounds count.
- **Test:** None.

### MGMT-19 · PassengerExperience repeats Core's reputation weights and the +8 bonus by hand
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/PassengerExperienceView.swift:163,236` versus `Core/Domain/Reputation.swift:30-31` and `Core/Systems/ReputationSystem.swift:102`.
- **What:** The values match today, but copy and engine will drift silently the next time weights are retuned. The "+8 points" also ignores the `min(1, …)` clamp, so at the Premium tier the real gain is smaller.
- **Fix:** Expose `Reputation.weights` and `ReputationSystem.groundExperienceBonus` as public constants and build the sentence from them.
- **Test:** Core test pinning that the weights sum to 1. An App string test would then follow automatically.

### MGMT-20 · Airport "history" shows raw level numbers and unchanged Lounge and Ground rows
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/AirportManagementView.swift:227-230`
- **What:** The filter `… || $0 == .lounge || $0 == .ground` always lists Lounge and Ground, even "Lounge: 1 → 1". Values are ints, while the editor says "Standard → Premium" (`AirportServiceEditor.swift:56`, `service.levelName`).
- **Fix:** Drop the two `||` clauses and render with `$0.levelName(_:)`.
- **Test:** None.

### MGMT-21 · Airport copy: "8,900 thousand people" and "12,000 terminal capacity/day"
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/AirportManagementView.swift:122`, `App/Screens/AirportServiceEditor.swift:120,124`
- **Fix:** Reuse `NewGameView.market(_:)` ("8.9M catchment"), moved into `Format`. Change the second to "Terminal handles 12,000 passengers a day".
- **Test:** None.

### MGMT-22 · The "Open a route from home" button builds a Core suggestion inside the view
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/AirportManagementView.swift:178-181`
- **What:** It hand-builds `FirstRouteSuggestion(… expectedDailyPassengers: 0, referenceFare: DemandSystem.referenceFare(…))`. This is pricing logic in a view and a fake passenger count. If `OpenRouteSheet` ever shows `expectedDailyPassengers` the way the other suggestion lists do, it will print "≈0 passengers/day".
- **Fix:** Add a Core factory, e.g. `GameState.routeSuggestion(from:to:catalog:)`, that fills demand from the same estimator as `marketOpportunities`.
- **Test:** Core unit test that the factory returns a non-zero demand for a real pair.

### MGMT-23 · Home-airport search fails on accents
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/NewGameView.swift:836-843`
- **What:** `uppercased().contains` is used, and `airports.json` contains "São Paulo", "Málaga", "Düsseldorf", "Bogotá", "Cancún", "Reykjavík" and "Tromsø". Typing "Sao Paulo" or "Malaga" finds nothing.
- **Fix:** Use `localizedStandardContains` (case- and diacritic-insensitive).
- **Test:** App unit test on `HomeAirportPicker.rows`. Make it `static func filter(_:catalog:)` so it can be tested.

### MGMT-24 · An invalid seed is silently replaced with a random one
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/NewGameView.swift:736`
- **What:** `UInt64(seedText) ?? random`. A pasted "12 345", "abc" or an over-long number starts a different world without saying so. That defeats "share one for a challenge run."
- **Fix:** Filter `seedText` to digits in `onChange`, cap it at 19 characters, and show "Not a valid seed: a random world will be used" when parsing fails.
- **Test:** None.

### MGMT-25 · Main-menu save deletion is reachable only by context menu (VoiceOver discoverability)
- **Severity** P3 · **Confidence** Medium
- **Where:** `App/Screens/NewGameView.swift:702-709`
- **Fix:** Add `.accessibilityAction(named: "Delete this save") { pendingDeletion = entry.slot }`.
- **Test:** XCUITest: the custom action exists on `ae-menu-continue-*`.

### MGMT-26 · NewGame details that ignore Dynamic Type, plus a dead field
- **Severity** P3 · **Confidence** High
- **Where:**
  - `App/Screens/NewGameView.swift:233`: tagline fixed at `.system(size: 9)`.
  - `:556`: crown fixed at `.system(size: 9)`.
  - `:133`: `ContentCatalog.loadBundled()` parses synchronously on the main thread in `onAppear`, despite the comment above it. If it fails, the difficulty section shows a spinner forever.
  - `CuratedStart.title` (`:851,857-865`) is never read.
- **Fix:** Use `.caption2` with `relativeTo:` scaling. Load the catalog in a `.task` with `Task.detached`, and show an error row on failure. Remove `title`.
- **Test:** None.

### MGMT-27 · RouteFlightStatus scans every flight in the world three times per body
- **Severity** P3 · **Confidence** High
- **Where:** `App/DesignSystem/FirstFlightGuide.swift:49,85,97-109`
- **What:** `state.flights.values.filter { $0.route == routeID }` runs three times over all airlines' flights on every snapshot (several per second). The copy at `:110` also says "Your aircraft is in the air" when several are.
- **Fix:** Filter once into a `let routeFlights` and pass it to `title` and `detail`. Pluralise by the count of en-route flights.
- **Test:** None.

### MGMT-28 · Settings, pushed from the Briefing, shows both a Back button and "Done"
- **Severity** P3 · **Confidence** High
- **Where:** `App/Screens/OperationsView.swift:1053-1057`. Settings is only ever pushed (`BriefingView.swift:78-79,114-118`).
- **Fix:** Remove the `Done` toolbar item. The system Back button already pops.
- **Test:** None.

---

## Files touched by proposed fixes
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/` (the file defining `SolvencyModel` / `solvencyModel(for:)`): MGMT-01
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Domain/Loan.swift`: MGMT-02
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Domain/Reputation.swift`, `Systems/ReputationSystem.swift`: MGMT-19
- New Core helpers: `SimTime` day-until-tick (MGMT-09/10), route-suggestion factory (MGMT-22)
- `AirlineEmpireApp/Sources/Screens/FinanceView.swift`: MGMT-01, 05, 08, 16, 17
- `AirlineEmpireApp/Sources/Screens/PassengerExperienceView.swift`: MGMT-03, 19
- `AirlineEmpireApp/Sources/DesignSystem/Advisories.swift`: MGMT-04, 07, 08
- `AirlineEmpireApp/Sources/Screens/BriefingView.swift`: MGMT-04, 09, 11, 12, 13, 14, 15
- `AirlineEmpireApp/Sources/Screens/AwayReportView.swift`: MGMT-05 (copy), 10, 15
- `AirlineEmpireApp/Sources/Screens/OperationsView.swift` (SettingsView only, lines 881-1059): MGMT-06, 18, 28
- `AirlineEmpireApp/Sources/App/GameController.swift` (`mutateAudio` only): MGMT-06 (preferred variant)
- `AirlineEmpireApp/Sources/Screens/RescueOfferCard.swift`: MGMT-16
- `AirlineEmpireApp/Sources/Screens/AirportServiceEditor.swift`: MGMT-10, 21
- `AirlineEmpireApp/Sources/Screens/AirportManagementView.swift`: MGMT-20, 21, 22
- `AirlineEmpireApp/Sources/Screens/NewGameView.swift`: MGMT-23, 24, 25, 26
- `AirlineEmpireApp/Sources/DesignSystem/FirstFlightGuide.swift`: MGMT-27
- `AirlineEmpireApp/Sources/DesignSystem/Theme.swift` (`Format` helpers: months, rate, population): MGMT-08, 16, 21
- `AirlineEmpireApp/Sources/DesignSystem/Vocabulary.swift` (if the administration copy moves there): MGMT-04
