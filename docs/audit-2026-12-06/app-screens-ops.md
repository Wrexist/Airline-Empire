# Audit: app-screens-ops

Scope: `AirlineEmpireApp/Sources/Screens/{FleetView,RoutesView,RouteManagementView,NetworkView,OperationsView,AircraftConfigurationView,AirportBrowserView,ContractBoard,MenuRouteAtlas,MenuLaunchStyle}.swift`, `AirlineEmpireApp/Sources/DesignSystem/{PlanningFilters,Rejections}.swift`. Every finding was read against the current code. Items fixed by PRs #53-#56 are not repeated here: the dead RouteID link in OpenRouteSheet, raw Core text in RoutePlanEditor, route-row VoiceOver grouping, and the rejection-code mismatches.

## Summary
- 0 P0, 1 P1, 9 P2, 20 P3. No crash paths were found. Every array index, division and force-unwrap in scope is guarded.
- The worst issue is on the route screen: "Today's market" shows the player's own allocated demand as "People wanting to fly today", and the Rivals tab puts the real pair-wide total right under it with the same wording. The two numbers contradict each other.
- The other main themes: several buttons have tap targets under 44pt because `.frame(minHeight: 44)` sits outside the Button; refusal copy repeats itself; world-event day counts are off by a calendar day; sort, filter and search state is lost when switching the Network tab; and there are smaller copy, pluralisation, Dynamic Type and dead-code issues.

## Findings

### APP-OPS-01 · P1 · "People wanting to fly today" is the player's share, not the market, and contradicts the Rivals tab
- **Where:** `AirlineEmpireApp/Sources/Screens/RoutesView.swift:447-475` (labels at :456, :467), shown on Overview (:286) and Competition (:295). The other number is at :718.
- **What:** `offered = route.demandOutboundToday + route.demandInboundToday`. That is the bookable demand allocated to *this route* (Core `Domain/Route.swift:21-23`; `Session/Competition.swift:307-313` sums it with the rivals' figures to get `marketDemandToday`). The panel is titled "Today's market" and labels it "People wanting to fly today". On the Competition tab it sits directly above "Today's passengers: you 35% · 1,200 wanted to fly this pair" (:718), which uses the pair-wide total. So the same tab shows two different "wanted to fly" numbers. When `left == 0` the copy says "You are carrying everyone this market offers today" (:467), which is false in a contested market.
- **Repro:** Open a route that a rival also flies → Rivals tab. The first card says, for example, 420 people want to fly; the next card says 1,200 wanted to fly this pair.
- **Fix:** In `demandSection`, rename to "Booking with you today" / "Seats sold today". Change the left==0 sentence to "You are carrying every passenger who chose you today." When `controller.catalog.flatMap { snapshot.marketCompetition(for:) }?.isContested == true`, add "of N on this pair" from `marketDemandToday`.
- **Test:** UITest in `RouteManagementUITests`: on a contested fixture route, assert the Competition tab contains no two different numbers both labelled "wanted to fly" (look up the elements by identifier: add `ae-route-demand-mine`).
- **Confidence:** High

### APP-OPS-02 · P2 · Tap targets under 44pt: `.frame(minHeight: 44)` is applied outside the Button, so it adds layout space but not hit area
- **Where:**
  - `AirlineEmpireApp/Sources/Screens/RoutesView.swift:567-572`: Unassign, `.bordered` + `.font(.caption)`, so about 28pt.
  - `AirlineEmpireApp/Sources/Screens/FleetView.swift:833-837`: Unassign, `.bordered`.
  - `AirlineEmpireApp/Sources/Screens/FleetView.swift:241-243`: fleet filter Reset.
  - `AirlineEmpireApp/Sources/Screens/RouteManagementView.swift:292`: the ±% fare buttons, `.bordered`.
  - `AirlineEmpireApp/Sources/Screens/RouteManagementView.swift:324`: Discard Changes, a plain text button.
  - `AirlineEmpireApp/Sources/Screens/AircraftConfigurationView.swift:259-262`: Reset to Default (padding, frame and background are all outside the `.plain` button).
  - `AirlineEmpireApp/Sources/Screens/AircraftConfigurationView.swift:307`: Discard Changes.
- **What:** SwiftUI hit-tests a Button on its styled label. A frame or padding added after the Button enlarges the layout box, but the extra area does not respond to taps. Elsewhere in the same files the right pattern is used, with the frame inside the label (for example `RouteManagementView.swift:96`, `FleetView.swift:1669`).
- **Fix:** Move `.frame(minHeight: 44)` (and padding/background/`contentShape`) inside each `label:` closure. For the `.bordered` caption buttons, add `.controlSize(.large)` or put the frame inside the label.
- **Test:** Extend `AccessibilitySurfaceReviewTests` / a UITest to assert `frame.height >= 44` for `ae-route-unassign`, `ae-aircraft-unassign`, `ae-cabin-reset`, `ae-route-fare-±N` and the Discard buttons (add identifiers where they are missing).
- **Confidence:** High

### APP-OPS-03 · P2 · Refusal copy repeats itself: "No free slots. No free slots for the added frequency"
- **Where:** `AirlineEmpireApp/Sources/Screens/RoutesView.swift:1583-1584` (`RefusalNote.Detail.reason`), used by `RouteManagementView.swift:322`. The copy comes from `AirlineEmpireApp/Sources/DesignSystem/Rejections.swift:178-182`.
- **What:** `.reason` renders `title + ". " + explanation`. For `route.noSlots` the explanation is Core's message ("No free slots for the added frequency", `RouteCommands.swift:226`). Raising a route's frequency without free slots therefore shows the phrase twice. The suggestion, "fly from a less congested airport", also does not apply to an existing route. `.reason` also skips `RejectionPresentation.sentence`, so the text lacks a closing full stop ("Fare not valid. A ticket price must be above zero" is fine; "Not possible. Ticket price must be positive" has no full stop).
- **Repro:** On a route at a slot-capped airport, Plan → raise frequency.
- **Fix:** In `Rejections.present` for `route.noSlots`, write the explanation in-app: "One of the airports cannot fit more departures." Choose the suggestion by context: either add a `"route.noSlots"` variant check on the message, or keep it neutral ("Lower the frequency, or invest in slots at that airport"). Make `.reason` reuse `RejectionPresentation.inline` minus the suggestion, so it gets `sentence()`.
- **Test:** App XCTest `RejectionsTests` (new, in `AirlineEmpireApp/Tests`): for each code, the `.reason`/`.summary` text must not contain its title twice and must end in `.`/`!`/`?`.
- **Confidence:** High

### APP-OPS-04 · P2 · World-event day counts are floored durations, not calendar days: "Starts today" for an event that starts tomorrow
- **Where:** `AirlineEmpireApp/Sources/Screens/OperationsView.swift:399-410`
- **What:** `days = (beginsAt - now) / minutesPerDay`, rounded down. At 20:00, an event that begins at 06:00 the next day is 10 hours away, so the card says "Starts today". An event ending tomorrow at 02:00 says "Ends today". One ending in 47 hours says "1 day left" next to an end date two calendar days out.
- **Fix:** Compare `event.beginsAt.dayIndex - now.dayIndex` and `event.endsAt.dayIndex - now.dayIndex` (the same `dayIndex` that `RoutesView.swift:1031` uses), so "today", "tomorrow" and "N days" match the printed date.
- **Test:** Extract `timing` into a static `WorldEventsView.timingText(beginsAt:endsAt:now:startYear:)` and add XCTest cases for 20:00 → next-day 06:00 ("Starts tomorrow"), and ends-in-47h.
- **Confidence:** High

### APP-OPS-05 · P2 · Switching Routes⇄Fleet loses sort, search and filter
- **Where:** `AirlineEmpireApp/Sources/Screens/NetworkView.swift:29-34`. The state is held at `RoutesView.swift:15-16` and `FleetView.swift:14-15`.
- **What:** The `switch section` removes the other list, which destroys its `@State` (sort, search text, `FleetFilter`). A player who filters Fleet to "Idle", checks Routes, and comes back finds the filter reset. NetworkView's own comment says players cross between the two "constantly".
- **Fix:** Move `RouteSort`/search and `FleetSort`/`FleetFilter` into `NetworkView` `@State` and pass them as bindings. As an alternative, keep both lists mounted (ZStack with opacity/`allowsHitTesting`).
- **Test:** UITest: set the fleet status filter, switch to Routes and back, and assert `ae-fleet-status-filter` still has the value "Idle".
- **Confidence:** High

### APP-OPS-06 · P2 · Open-route / market / plan / refit "pending" states can trap the player
- **Where:**
  - `RoutesView.swift:990-991, 1529-1534, 1046-1051` (`opening`)
  - `FleetView.swift:1589-1605, 1719-1737` (`acquiring`)
  - `RouteManagementView.swift:302, 349, 351` (`pending`)
  - `AircraftConfigurationView.swift:194, 207-212` (`pending`)
- **What:** These screens set a pending flag when `controller.submit` returns nil, then wait for either a snapshot change or `onChange(of: controller.lastRejection)`. `submit` also returns nil when `session == nil` (`GameController.swift:1183`), and it drops a result whose session changed (:1190). `onChange` also does not fire if the new rejection equals an earlier one that was never cleared. That can happen while a sheet is up, because the root alert cannot present over the sheet, so `lastRejection` is left set. When that happens, OpenRouteSheet and AircraftShopSheet stay `.disabled` with `interactiveDismissDisabled` and a disabled Cancel/Done, and the player cannot leave without force-quitting. The plan and refit editors stay disabled.
- **Fix:** Have `GameController.submit` return a richer result: either `.queued(id)` with a per-command completion, or an `async` result the screens await. Short of that, clear `lastRejection` before setting a pending flag, and add a timeout (for example two ticks or 5 s) that clears the flag and shows "That did not go through — try again".
- **Test:** XCTest with a `GameController` whose session is nil: `submit` must return a rejection, not nil. A UITest for OpenRouteSheet that injects a duplicate rejection and asserts that Cancel is enabled.
- **Confidence:** Medium

### APP-OPS-07 · P2 · Event-card route links: only the text is tappable
- **Where:** `AirlineEmpireApp/Sources/Screens/OperationsView.swift:364-375`
- **What:** The `NavigationLink` in `eventCard` uses the default style, and its HStack(Text, Spacer, chevron) has `.frame(minHeight: 44)` but no `.contentShape`. The Spacer and the vertical padding do not respond to taps. The exposure card links (:282-296) have `.contentShape(Rectangle())` and `.buttonStyle(.aePress)`. The rows also show raw codes, while the exposure card uses `Vocab.pair`.
- **Fix:** Add `.contentShape(Rectangle())` and `.buttonStyle(.aePress)`, use `Vocab.pair`, and add `.accessibilityIdentifier("ae-event-route")`.
- **Test:** In the `WorldAndCompetitionUITests` storm fixture, tap the row's trailing area and assert that Route Detail is pushed.
- **Confidence:** High

### APP-OPS-08 · P2 · Aircraft detail tabs: "History" is off-screen on iPhone with no scroll cue
- **Where:** `AirlineEmpireApp/Sources/Screens/AircraftConfigurationView.swift:4-37`
- **What:** The five full-length captions ("Cabin Layout", "Upgrades", "Operations", "Condition", "History") plus 16pt padding come to about 390pt. That is more than the card width on iPhone SE (≈343) and on standard phones (≈361). `.scrollIndicators(.hidden)` leaves no hint that a fifth tab exists. `RouteManagementTabs` solved this with `shortTitle` + `ViewThatFits` (`RouteManagementView.swift:12-33`).
- **Fix:** Reuse that pattern: short titles ("Cabin", "Upgrades", "Ops", "Condition", "History"), full names via `.accessibilityLabel`, and `ViewThatFits` falling back to the scrolling row.
- **Test:** UITest on the iPhone SE simulator: `ae-aircraft-tab-History` must be hittable without scrolling.
- **Confidence:** Medium

### APP-OPS-09 · P2 · Route search and market/airport search miss on trailing spaces and diacritics
- **Where:** `RoutesView.swift:99-107`, `RoutesView.swift:1262, 1275-1277`, `AirportBrowserView.swift:159-165`
- **What:** `search.uppercased()` + `contains`, with no trimming and no diacritic folding. iOS autocorrect leaves "London " with a trailing space, which matches nothing. "Sao" does not find "São Paulo", and "Zurich" does not find "Zürich".
- **Fix:** Use `let needle = search.trimmingCharacters(in: .whitespaces)` and `localizedStandardContains` (case- and diacritic-insensitive) in all three places, preferably through one shared helper.
- **Test:** XCTest on the extracted matcher: `"zurich "` matches city `"Zürich"`; `"lhr"` matches code `LHR`.
- **Confidence:** High

### APP-OPS-10 · P2 · Acquisition review shows a stale "leaving $X" while time runs
- **Where:** `AirlineEmpireApp/Sources/Screens/FleetView.swift:1507-1511, 1651, 2425-2443`
- **What:** `Acquisition.facts` captures `cash`, used price and terms when the CTA is tapped. The review panel renders `request.facts.dialogMessage`, so with the clock running the "leaving $X" figure stays frozen while the wallet changes. The disable check (`precheck`, :1632) uses live state, so the button and the sentence can disagree.
- **Fix:** In `acquisitionReview`, rebuild the facts from the current snapshot (`facts(spec, catalog:, snapshot:, player:)`) and keep only `spec.code`, `deal` and `routeID` in `Acquisition`.
- **Test:** XCTest on `ShopDealFacts.dialogMessage` is already pure. Add a UI test that opens the review with time running at 4×, waits one month and asserts that the text matches `ae-market-wallet`.
- **Confidence:** High

### APP-OPS-11 · P3 · Rejections: unmapped codes in scope fall through to "Not possible" with no advice; dead mapped codes
- **Where:** `AirlineEmpireApp/Sources/DesignSystem/Rejections.swift:73-74, 178, 302-331`
- **What:**
  - `aircraft.refitFunds` and `airport.insufficientFunds` are cash refusals. They get "Not possible" and no suggestion, unlike `fleet.insufficientFunds`. The refit commit panel shows them inline (`AircraftConfigurationView.swift:305`).
  - `aircraft.notOwned` is an internal invariant, but `isInternal` does not catch it, so it reads "Not possible. Choose an aircraft in your fleet."
  - `route.originSlots` and `route.destinationSlots` are mapped but no Core command emits them; the Core grep shows only `route.noSlots`.
  - `progression.eraLocked` and the copy use "programs" (Core) while the app uses "programmes" (:263, `OperationsView.swift:915`). Elsewhere the app also says "programs" (`OperationsView.swift:32, 846`).
- **Fix:** Add `aircraft.refitFunds` and `airport.insufficientFunds` to the "Not enough cash" case (with suggestion text tuned for refits), add `notOwned` to `isInternal`, delete the two dead codes, and pick one spelling.
- **Test:** An app XCTest that walks every code `RejectionCodeContractTests` provokes and asserts that no cash code maps to "Not possible".
- **Confidence:** High

### APP-OPS-12 · P3 · Plural and copy errors
- **Where:**
  - `OperationsView.swift:964`: "1 sounds are missing".
  - `RoutesView.swift:466`: "1 are still looking".
  - `RoutesView.swift:438`: "1 passengers this month".
  - `ContractBoard.swift:34`: the empty text says "Finish the active contract" when none is active, for example after this month's contract was completed or failed. Core's condition is at `ContractCommands.swift:22-31`.
  - `OperationsView.swift:125-126`: "0 flying" badge when every rival has collapsed.
- **Fix:** Use `count == 1` branches. For ContractBoard, branch on whether `state.progression.missions` contains a contract: if yes, "Finish your active contract first"; otherwise "Next offers arrive on 1 <next month>".
- **Test:** XCTest on extracted string helpers, or a snapshot UITest.
- **Confidence:** High

### APP-OPS-13 · P3 · Contract deadline "<date>, 00:00" reads as "during <date>"
- **Where:** `AirlineEmpireApp/Sources/Screens/ContractBoard.swift:16, 21, 24`
- **What:** The deadline is midnight at the *start* of the printed date (`ContractCommands.swift:51-52`). "Deadline: 5 Mar 2031, 00:00" invites the player to keep flying through 5 March, which does not count.
- **Fix:** Print the previous day: "Complete by the end of 4 Mar 2031" (`GameCalendar.date(at: deadline - 1 minute)`).
- **Test:** XCTest on the formatted string.
- **Confidence:** High

### APP-OPS-14 · P3 · Fuel unit inconsistency: "fuel per ton" vs "Price per tonne"
- **Where:** `OperationsView.swift:70` vs `OperationsView.swift:841`
- **Fix:** Use "tonne" in both places (Core's field is `fuelPricePerTon`; this is display only).
- **Confidence:** High

### APP-OPS-15 · P3 · "Needs attention" sort ranks never-flown routes as "thin loads"
- **Where:** `AirlineEmpireApp/Sources/Screens/RoutesList` `RoutesView.swift:128-133`; same for `.load` at :112-113
- **What:** `loadFactor < 0.5` is true for a route with aircraft that has not flown yet (loadFactor 0). It ranks above healthy routes, even though RouteRow itself shows "load —" for it (:198-203).
- **Fix:** `if !card.hasFlown { return 3 }` before the load check. In `.load`, sort unflown routes last.
- **Test:** Extract `attentionRank`/`sorted` into a static function and add an XCTest with a flown 80% route and an unflown route.
- **Confidence:** High

### APP-OPS-16 · P3 · Open-route fare carries over a touched long-haul fare past the new slider range
- **Where:** `AirlineEmpireApp/Sources/Screens/RoutesView.swift:1315, 1396-1409`
- **What:** `fareTouched` survives a change of destination, but the slider's upper bound is recomputed from the new reference. Set $1,500 on a long-haul route, then pick a 600 km destination: the label still says $1,500, the slider thumb is pinned at $800, and the first drag snaps the fare down.
- **Fix:** Reset `fareTouched = false` and set `fare = referenceFare` when `destination` changes (as the origin binding already does at :1196). If the touched fare must be kept, clamp it to the new range.
- **Confidence:** High

### APP-OPS-17 · P3 · Route aircraft comparison keeps a stale selection
- **Where:** `AirlineEmpireApp/Sources/Screens/RouteManagementView.swift:419, 440-451`
- **What:** If the selected aircraft is sold, assigned elsewhere or leaves `candidates`, `selected` keeps its value. The Picker then has no matching tag (SwiftUI logs a warning and shows a blank selection). The seat map and "Open cabin & upgrades" (:448-451) still show the old aircraft, and the forecast quotes it.
- **Fix:** `.onChange(of: candidates.map(\.id))` → `if let selected, !ids.contains(selected) { self.selected = nil }`.
- **Confidence:** High

### APP-OPS-18 · P3 · Forecast placeholders conflate "still calculating" with "unavailable"
- **Where:** `RouteManagementView.swift:393-396`, `AircraftConfigurationView.swift:335-338, 342-346`
- **What:** `quote`/`preview` is nil for the first 180 ms and again after any plan change, so the card flashes "A forecast requires … an operational assigned aircraft". The aircraft card flashes "A forecast is available when this aircraft is operational" and "· 0 rotations/day" in its subtitle while it calculates.
- **Fix:** Track `isCalculating` (set before the sleep, cleared after) and show a `ProgressView` in that state. Show the "requires" copy only when `make` actually returned nil.
- **Confidence:** High

### APP-OPS-19 · P3 · Fleet health rows have no disclosure affordance
- **Where:** `AirlineEmpireApp/Sources/Screens/FleetView.swift:371-381, 404`
- **What:** The comment says "No chevron of its own: the List draws one for the link". The links are nested inside an `AEPanel` within one List row, and they use `.buttonStyle(.aePress)`, so the List draws no disclosure indicator. Nothing tells the player the rows are tappable.
- **Fix:** Add a trailing `chevron.right` (accessibility-hidden) to `FleetHealthRow`, as `hubLink` does (`OperationsView.swift:181-184`).
- **Confidence:** Medium

### APP-OPS-20 · P3 · FleetRow and rival-card badges do not adapt to accessibility text sizes
- **Where:** `FleetView.swift:495-500` (HStack: 40pt icon, name, status badge); `OperationsView.swift:724-730` (a bare HStack of three `AEBadge`s)
- **What:** At AX3+ on iPhone SE the type name is squeezed to a few characters per line beside the icon and badge. The rival badges wrap mid-word because `AEBadge` is only vertically fixed. `FleetHealthRow` (:405) and `AEChipRow` already handle AX sizes.
- **Fix:** Give FleetRow a VStack branch for `typeSize.isAccessibilitySize` (name on its own line). Replace the rival-card HStack with `AEChipRow`.
- **Test:** `AccessibilitySurfaceReviewTests` snapshot at `.accessibility3` on SE.
- **Confidence:** Medium

### APP-OPS-21 · P3 · Route tabs: Voice Control cannot use the visible names
- **Where:** `AirlineEmpireApp/Sources/Screens/RouteManagementView.swift:42, 52`
- **What:** The visible text is "Plan" / "Rivals", but `accessibilityLabel` is "Pricing & Schedule" / "Competition". A Voice Control user who says "Tap Plan" gets no match.
- **Fix:** Add `.accessibilityInputLabels([item.shortTitle, item.rawValue])`.
- **Confidence:** High

### APP-OPS-22 · P3 · AirportBrowser rows: the gap beside the chevron is not tappable, and VoiceOver reads the chevron
- **Where:** `AirlineEmpireApp/Sources/Screens/AirportBrowserView.swift:94-102`
- **What:** The Button uses `.buttonStyle(.plain)` and its label HStack contains a `Spacer` with no `.contentShape`. Plain buttons in a List hit-test their content only. The chevron image is not accessibility-hidden. The "12/40 slots" badge is read as "12 slash 40 slots".
- **Fix:** Add `.contentShape(Rectangle())` on the HStack, `.accessibilityHidden(true)` on the chevron, and an accessibility label of "12 of 40 daily slots used" on the slots badge.
- **Confidence:** Medium

### APP-OPS-23 · P3 · AirportBrowser "Reachable" empty state with no aircraft blames reachability
- **Where:** `AirlineEmpireApp/Sources/Screens/AirportBrowserView.swift:135-137, 167`
- **What:** `reachable` is false for every airport when the fleet is empty, and the message says "…with the aircraft you own", even though the player owns none.
- **Fix:** If `snapshot.fleet(of:).isEmpty`, say "You own no aircraft yet — acquire one to see where it can fly."
- **Confidence:** High

### APP-OPS-24 · P3 · Event-free "Competitors" and "World" hub badges on an empty world
- **Where:** `AirlineEmpireApp/Sources/Screens/OperationsView.swift:117-127`
- **What:** With no active rivals, the hub shows a muted "0 flying" badge. That is noise, and the screen behind it says "No rivals".
- **Fix:** Return nil when `alive == 0`.
- **Confidence:** High

### APP-OPS-25 · P3 · Age shows as "0y" / "Average age 0 y" for new aircraft
- **Where:** `FleetView.swift:284, 502`
- **What:** `Format.decimal(age, places: 0)` turns a 4-month-old aircraft into "0y". The VoiceOver text already says "less than a year old" (:552).
- **Fix:** Show "<1y" when `ageYears < 1`, in both places.
- **Confidence:** High

### APP-OPS-26 · P3 · "Change Aircraft" range spec and market range are not grouped
- **Where:** `FleetView.swift:2151` (`"\(spec.rangeKm) km"` → "12000 km"), `RouteManagementView.swift:444` (`#\(aircraft.id.raw)` exposes an internal ID in the comparison picker)
- **Fix:** Use `Format.count(Int64(spec.rangeKm))`. Identify the aircraft by location or assigned route, as `changeAircraftSubtitle` does (`FleetView.swift:779-793`), not by its raw ID.
- **Confidence:** High

### APP-OPS-27 · P3 · `exactMoney` hand-formats currency
- **Where:** `AirlineEmpireApp/Sources/Screens/AircraftConfigurationView.swift:433-435`
- **What:** `"$" + Format.decimal(...)` produces "$-12.00" for negatives and mixes a locale's decimal separator with a hard-coded "$" ("$1 234,56" in sv_SE). The rest of the app uses `Format.money`.
- **Fix:** Add `Format.moneyExact(_:)` using `.currency(code: "USD").precision(.fractionLength(2))` and use it here.
- **Confidence:** High

### APP-OPS-28 · P3 · Passenger-happiness figure is always green
- **Where:** `AirlineEmpireApp/Sources/Screens/AircraftConfigurationView.swift:389-390`
- **What:** `.foregroundStyle(AETheme.positive)` is applied even at 20% happiness, so the colour contradicts the value. The gradient bar beside it already encodes good versus bad.
- **Fix:** Tint by thresholds, as `AEMeter` does (`FleetView.swift:956-959`).
- **Confidence:** High

### APP-OPS-29 · P3 · Per-render O(world) work on screens that re-render every tick
- **Where:**
  - `RoutesView.swift:1459-1476`: `canServe` scans fleet and catalogue on every body pass.
  - `RouteManagementView.swift:426`: `snapshot.aircraft.values` across *all* airlines, sorted, every pass.
  - `FleetView.swift:1757` (`aircraftFits` runs a demand pool when observed demand is 0) and :1417/:1421 (`fleetNeeds` twice).
  - `RouteManagementView.swift:315/317`, `AircraftConfigurationView.swift:302/304`: `precheck` twice.
- **Fix:** Cache by `controller.mapRevision`-style revision (as `AirportBrowserView.RowCache` does), use `snapshot.fleet(of: route.airline)`, and compute `precheck` once into a `let`.
- **Confidence:** High (cost is real; impact on frame time not measured)

### APP-OPS-30 · P3 · Dead code
- **Where:** `RoutesView.swift:374-380` (`RouteDetailView.cityPair`, no callers), `RoutesView.swift:854-859` (`FleetCardModel.seats(in:)`, no callers)
- **Fix:** Delete both.
- **Confidence:** High

## Checked and clean (no finding)
- MenuRouteAtlas and MenuLaunchStyle: Reduce Motion, Reduce Transparency and Increase Contrast are respected; decorative elements are accessibility-hidden.
- PlanningFilters: tap targets of 44pt or more, `isSelected` trait present.
- `AircraftUpgrade.levels` indexing is safe because `cabin(for:)` validates levels to 0...2.
- `RouteAirportDiagram` uses fixed indices into a 49-point path.
- All share/ratio divisions are guarded.
- Rival-move orientation is already corrected in Core (`Competition.swift:486-494`).
- The navigation stacks that push `RouteDetailView` all declare `AircraftID` as well (BUG-030 holds).

## Files touched by proposed fixes
- `AirlineEmpireApp/Sources/Screens/RoutesView.swift` (01, 02, 03 RefusalNote, 06, 09, 15, 16, 29, 30)
- `AirlineEmpireApp/Sources/Screens/RouteManagementView.swift` (02, 06, 17, 18, 21, 26, 29)
- `AirlineEmpireApp/Sources/Screens/FleetView.swift` (02, 06, 10, 19, 20, 25, 26, 29)
- `AirlineEmpireApp/Sources/Screens/OperationsView.swift` (04, 07, 12, 14, 20, 24)
- `AirlineEmpireApp/Sources/Screens/AircraftConfigurationView.swift` (02, 06, 08, 18, 27, 28, 29)
- `AirlineEmpireApp/Sources/Screens/AirportBrowserView.swift` (09, 22, 23)
- `AirlineEmpireApp/Sources/Screens/ContractBoard.swift` (12, 13)
- `AirlineEmpireApp/Sources/Screens/NetworkView.swift` (05)
- `AirlineEmpireApp/Sources/DesignSystem/Rejections.swift` (03, 11)
- `AirlineEmpireApp/Sources/DesignSystem/Theme.swift` (27: new `Format.moneyExact`, which is outside this area; coordinate with that file's owner)
- `AirlineEmpireApp/Sources/App/GameController.swift` (06: submit result, outside this area; coordinate)
- Tests: `AirlineEmpireApp/Tests/RejectionsTests.swift` (new), `AirlineEmpireApp/Tests/ScreenAuditFixTests.swift`, `AirlineEmpireApp/UITests/RouteManagementUITests.swift`, `AirlineEmpireApp/UITests/WorldAndCompetitionUITests.swift`, `AirlineEmpireApp/UITests/FleetHealthUITests.swift`
