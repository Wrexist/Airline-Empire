# Audit: core-rivals (CompetitorAISystem, competition read model, rival estimators, probes)

## Summary
- The 18 Oct item "global `rankingBasis` race" is **fixed**. `rankingBasis` is now an immutable stored `let` on `CompetitorAISystem` (`CompetitorAISystem.swift:12-16`). `shippedRankingBasis` is a `static let` (`:341`), and no test or tool mutates global state, so that race no longer exists. TD-035 and TD-036 are still open in the code, unchanged.
- I found and measured three new rival-behaviour bugs with a scratch probe (copy of the package under /tmp, nothing in the repo changed):
  - A rival's fare cut is **permanent**. After the player left, it stayed at 70% of reference for 180 days on all 3 seeds.
  - Rival frequency and aircraft decisions are driven by **lifetime** load factor.
  - A rival can lease an airframe it has nowhere to fly and keep it idle for years, paying the lease every month. The probe saw this with TerraLink's AV90 at CGK, idle more than 1,100 days at $315k/month.
- Other findings: rivals answer an "undercut" judged on the economy fare alone, ignoring cabin yield (exploitable); routes a rival's administration leaves without aircraft never close and hold their slots; small competition-read-model, test-determinism and setup issues.

Probe used for the measured items: `/tmp/rivals-pkg/Sources/AERivalEconomyProbe/main.swift` (modes `fare`, `world <seed>`, `idle`), entrepreneur scenario, player at ARN, 5 rivals.

## Findings

### RIV-01 · P1 · Rival fares only ever go down; a cut is never undone (exploit + world drift)
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/CompetitorAISystem.swift:518-534` (only price path); `AirlineEmpireCore/Sources/AirlineEmpireCore/Domain/AIProfile.swift:90-103`
- **What:** `manageRoutes` changes a fare only when a cheaper operating rival is more than 12% below it. No code path ever raises the fare back toward `reference × priceFactor` after that rival raises its fare or leaves. So anyone can drop a rival's fare permanently by undercutting it for one decision cycle with one aircraft, then leaving.
- **Measured:** seeds 42, 7 and 2039. Expansionist CGK–DPS started at $112.55 (0.95 of the reference fare). The player entered at 0.6×, flew 21 days, then closed the route. The rival's fare went to $82.93 and was **still $82.93 180 days after the player left**.
- **Fix:** in `manageRoutes`, compute a target fare `target = reference × profile.priceFactor`.
  - With no operating rival on the pair, set the fare to `target` when it is below it.
  - With rivals, set it to `min(target, profile.priceResponse(reference, cheapest))` when that is higher than the current fare. Only raise the fare when the gap is more than `undercutResponseThreshold`, so it does not oscillate.
  - Re-run the AE-041 rival scan (`ae-rival-scan`) and `BalanceTests` before keeping it.
- **Test:** `CompetitorAITests.aiRestoresFareAfterUndercutterLeaves`. Take the setup of `aiRespondsToUndercutting`, close the player route, advance 30 days, and expect the rival fare to be ≥ `reference × priceFactor × 0.97`.
- **Confidence:** High (measured).

### RIV-02 · P2 · Frequency and "hot route" decisions use the route's lifetime load factor
- **Where:** `CompetitorAISystem.swift:157` (employ, hot route), `:553-568` (push or trim frequency, close); `AirlineEmpireCore/Sources/AirlineEmpireCore/Domain/Route.swift:85-110` (`RouteStats`: lifetime counters, never reset)
- **What:** `route.stats.loadFactor` is passengers over seats since the route opened. On a mature route it barely moves, so:
  - a rival keeps adding rotations and airframes to a route whose demand has collapsed (for example after the player entered);
  - it never adds them to a route that has recently filled up;
  - the shrink and close branch (< 0.35) is effectively unreachable for any route that was once healthy.
- **Measured** (`world` mode, 5 years, comparing lifetime with the last 90 days):
  - seed 42, day 1080, IST–MUC: lifetime 0.92, last quarter 0.67. It is treated as hot and stays at 10 rotations a day; trips rose to 13 by day 1260.
  - seed 42, day 1530, CGK–SGN: lifetime 0.80, last quarter 0.95, so it is not treated as hot.
  - 1–4 routes per 90-day sample sat on the wrong side of the 0.82 line.
- **Fix:**
  - Add `seatsFlown` to `RouteMonthEconomics` (`Route.swift:128`). Decode it with `decodeIfPresent` defaulting to 0, so no save migration is needed. Increment it wherever `FlightOpsSystem` increments `economicsThisMonth.passengers`.
  - In `CompetitorAISystem`, use `economicsLastMonth.passengers / seatsFlown` when `seatsFlown > 0`, and the lifetime figure otherwise.
- **Test:** a fixture route with lifetime stats of 0.95 and a last month of 0.5. Expect the AI not to raise frequency, and an idle airframe not to be assigned to it.
- **Confidence:** High (code and measurement).

### RIV-03 · P2 · Rivals buy or lease airframes with no destination, then keep an unplaceable one idle forever
- **Where:** `CompetitorAISystem.swift:73-83` (growth gate), `:577-586` (cheapest type in the preferred categories, no market check), `:55-60` (idle airframe that `employ` cannot place)
- **What:**
  - `acquireAircraft` buys the cheapest type in the archetype's categories as soon as the airline is healthy. It never checks that this type has a servable hot route or a scored candidate market.
  - If `employ` then finds nothing, the airframe stays idle with its lease and payroll billing. Only `retrench` disposes of idle metal, and that runs only when the airline is short of cash and losing money.
  - The growth gate `allSatisfy { assignedRoute != nil }` also freezes all further growth while that one airframe sits idle.
- **Measured:** seed 42. TerraLink (expansionist) leased an AV90 regional jet at CGK and left it idle from about day 630 to day 1825 (still idle at the end of the run).
  - Lease: $315,000 a month.
  - Its 16-airport horizon: 5 markets already served, 11 out of range (`.ineligible`).
  - Its 5 routes were all at their rotation capacity. The airline was profitable, so retrench never fired.
- **Fix:**
  1. In `acquireAircraft`, choose the cheapest type that has a destination: a hot route with `routeNeedsAnotherAircraft` and `routeServableBy`, or a `.scored` entry in `candidateMarkets(from: homeAirport, …)` for that type. If no type has one, do not acquire.
  2. In `decide` step 2, when `employ` returns false and `candidateMarkets` has no scored entry, return the leased airframe or sell the owned one, using the same commands as `retrench`.
- **Test:** `CompetitorAITests.rivalNeverHoldsAnUnplaceableAirframe`. Over a 3-year world, no AI aircraft is unassigned for more than 60 consecutive days while its airline is active.
- **Confidence:** High (measured).

### RIV-04 · P2 · The undercut check compares economy fares and ignores cabin yield (exploitable)
- **Where:** `CompetitorAISystem.swift:522-524`; compare with `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/DemandSystem.swift:75,142`. Demand prices an offer at `ticketPrice/ref × cabinYield`, and revenue in `FlightOpsSystem.swift:101` is also multiplied by the yield.
- **What:** the AI compares raw `ticketPrice`. Yields go up to first 3.2, business 1.85 and premium economy 1.35 (`AircraftConfigurationTuning.swift:17`). A player with a business-heavy cabin can post an economy fare more than 12% under a rival while charging more in effective terms. The rival then dumps its fare to its floor (0.6–1.1 of reference) and, because of RIV-01, keeps it there.
- **Fix:** compare effective fares in `manageRoutes`: `cheapest = rivals.map { $0.ticketPrice.asDouble * DemandSystem.cabinYield(route: $0, …) }.min()`, and the same for the airline's own route. `cabinYield` is module-internal, so it is reachable.
- **Test:** the player route has an all-business cabin and a fare of 0.8 × the rival's. Expect the rival fare to be unchanged after 14 days.
- **Confidence:** Medium-High (code reading; not run).

### RIV-05 · P2 · Routes a rival's administration leaves without aircraft are never closed and hold slots for good
- **Where:**
  - `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/EconomySystem.swift:146-160,206-215`: administration takes airframes off routes and leaves the routes open.
  - `CompetitorAISystem.swift:122`: `retrench` considers only routes with `revenueCents > 0`.
  - `:545`: no frequency trim when capacity is 0.
  - `:553-567`: closing needs lifetime load factor < 0.35 and direct operating profit < 0, but an empty route's DOP is 0.
- **What:** an AI route with no aircraft attracts nobody (`isOperating`), but it keeps its daily slots at both ends and its route payroll. None of the AI's paths closes it. The only way back is the hot-route branch, which needs lifetime load factor > 0.82 and a spare idle airframe. This can block the player at slot-limited airports. In the read model it also shows as a "contested" rival (RIV-10).
- **Fix:** at the top of the `manageRoutes` loop, issue `CloseRouteCommand` for a route that has `!route.isOperating` and no servable idle airframe. Or make `retrench` take empty routes first.
- **Test:** call administration on an AI that has two routes. After the next decision, the AI's emptied routes are closed and their slots released.
- **Confidence:** Medium (code reading; my 5-year runs had no administrations, so `emptyAIRoutes` stayed 0).

### RIV-06 · P2 (known debt, still open) · TD-036 and TD-035: the estimator prices maximum rotations, every one flown
- **Where:** `CompetitorAISystem.swift:438-439` (rotations default to `roundTripsPerAircraftPerDay`), `:174-177` (the route opens at `initialRoundTrips` = 2), `:364-368` (the `flights` count assumes 100% completion).
- **What:** both items are unchanged in the code, with the gaps measured in `tasks/TECH_DEBT.md` (TD-036: the estimator agrees with the ledger on 4 of 12 markets; TD-035: 4–23% of scheduled rotations never fly). I am listing them for completeness, not as new findings.
- **Fix:** per the TD entries: pass the intended frequency, and apply a completion factor to `flights`. Needs its own balance phase.
- **Confidence:** High.

### RIV-07 · P3 · A premium rival can raise its fare in answer to being undercut
- **Where:** `AIProfile.swift:95-97`, used at `CompetitorAISystem.swift:522-533`.
- **What:** `max(ref × 1.1, c × 1.15)`. With its own fare at 1.25 × ref and a competitor at c ∈ (1.087, 1.10) × ref, the response is greater than 1.25 × ref. The same happens from a previously cut 1.1 × ref, for c between 0.957 and 0.968 × ref.
- **Fix:** in `manageRoutes`, apply the response only if `response < route.ticketPrice` (or clamp it to the current fare).
- **Test:** a unit test of the premium response at c = 1.09 × ref.
- **Confidence:** High.

### RIV-08 · P3 · `employ` looks only at the first hot route
- **Where:** `CompetitorAISystem.swift:156-159`.
- **What:** `first(where:)` picks the first route that is hot and needs an aircraft, and only then checks `routeServableBy`. If this airframe cannot serve that route, a second hot route it could serve is skipped and a new market is opened instead.
- **Fix:** move `routeServableBy(aircraft, route: $0, …)` into the `first(where:)` predicate.
- **Test:** two hot routes, where the first is out of the idle type's range. Expect the airframe on the second.
- **Confidence:** High.

### RIV-09 · P3 · Rivals hold one unflyable round trip of slots on every saturated route
- **Where:** `CompetitorAISystem.swift:545,555-558`.
- **What:** the design allows frequency up to capacity + 1 as a request for another airframe. When no airframe comes, because of the fleet cap (40), the growth gates or RIV-03, the extra rotation keeps 2 movements a day at each end indefinitely. It earns nothing: demand uses `flyableRoundTrips`. At slot-limited hubs this denies the player slots.
- **Fix:** trim back to `capacity` when the extra trip has gone unanswered for N decisions, or when the fleet is at `maxFleetPerAirline`.
- **Confidence:** Medium.

### RIV-10 · P3 · The competition read model counts a rival's route with no aircraft as contesting the player
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/Competition.swift:308-315,357-366,116`.
- **What:** `offers` does not filter `isOperating`. With only an empty rival route on the pair, `isContested` is true, there is 1 carrier, so `even` = 1 and `share` = 1, and the standing comes out `.even`. Home then headlines `.fighting(contested:)` against an absent rival, while the simulation and the AI already ignore empty routes (`GameState.operatingRoutes`). This is reachable through RIV-05.
- **Fix:** add `route.isOperating` to the guard at `:309-311`. The comment "on the list but not in the split" then needs updating, or keep such a route in `rivals` but exclude it from `isContested` and the headline.
- **Test:** `CompetitionTests`: a rival route with no assigned aircraft gives `standing == .alone` and no headline.
- **Confidence:** High.

### RIV-11 · P3 · The competition "edge" and `fareRatioToPlayer` ignore cabin yield
- **Where:** `Competition.swift:329-330,380-381`.
- **What:** the code says it uses "the demand engine's own form", but the engine prices an offer at `ticketPrice × cabinYield`. A player with a premium cabin is told they have the fare edge, or are "20% under", when the engine sees them as dearer.
- **Fix:** multiply both fares by `DemandSystem.cabinYield(route:…)` in both places.
- **Test:** a player route with a business-heavy cabin at 0.9 × the rival's fare gives `edge != .fare(playerAhead: true)`.
- **Confidence:** High.

### RIV-12 · P3 · Retrench and close commands are silently refused while flights are airborne
- **Where:** `CompetitorAISystem.swift:126-127,565-566`; validator `AirlineEmpireCore/Sources/AirlineEmpireCore/Simulation/RouteCommands.swift:112-121`.
- **What:** the AI decides on the daily tick (midnight). The scheduler notes that full days of rotations run past midnight (`FlightSchedulingSystem.swift:70-77`), so a busy loss-making route can be "en route" and the close is refused. `retrench` then returns, and the retry comes 7 days later.
- **Fix:** if the close is refused, set the route to 1 rotation (always allowed) and retry the close on the next day, not the next weekly slot.
- **Confidence:** Medium.

### RIV-13 · P3 · A player who takes a rival's name silently removes that rival and its archetype
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/WorldSetup.swift:44-55`; duplicate check at `AirlineEmpireCore/Sources/AirlineEmpireCore/Simulation/FleetCommands.swift:34`.
- **What:** if the player names their airline "SwiftJet" (or any of the 8 names), `FoundAirlineCommand` is rejected, the loop `continue`s, and the world has 4 rivals instead of 5. In this example the regional archetype is missing.
- **Fix:** keep a separate name cursor that skips taken names (there are 8 names for 5 slots), and keep the archetype by slot index.
- **Test:** `CompetitionTests.castIsCompleteWhenPlayerTakesARivalName`.
- **Confidence:** High.

### RIV-14 · P3 · `aiRespondsToUndercutting` picks a random route each run and can pass without testing anything
- **Where:** `AirlineEmpireCore/Tests/AirlineEmpireCoreTests/CompetitorAITests.swift:165-167,177,187`.
- **What:**
  - `routes.values.first(where:)` iterates a Swift `Dictionary` whose order is randomly seeded per process, so each run attacks a different rival route.
  - `guard open == .applied else { return }` and `if let after` pass silently.
  - `archetypesPriceDifferently` (`:153`) is also vacuous when either archetype has no route.
- **Fix:** use `state.orderedRouteIDs` to pick the route. Replace the silent returns with `try #require` (or `Issue.record`).
- **Confidence:** High.

### RIV-15 · P3 · Verified fixed: the global `rankingBasis` race (GAME_AUDIT_2026-10-18 §2 item 6)
- **Where:** `CompetitorAISystem.swift:12-16,341`; `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/FleetSystem.swift:112-123`; probes `AERivalScan/main.swift:67`, `AERivalProbe/main.swift:35`. `ServiceDemandTests.swift:497` pins the shipped basis.
- **What:** no remaining mutable global in the rival code. The only `nonisolated(unsafe)` global in Core targets is in the `AEDemand` tool (`AEDemand/main.swift:57`), which is outside the shipped library. Remaining wall-clock `.timeLimit` flakiness is TD-034 and outside this area.
- **Fix:** none needed.

## Files touched by proposed fixes
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/CompetitorAISystem.swift` (RIV-01, 02, 03, 04, 05, 07, 08, 09, 12)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Domain/AIProfile.swift` (RIV-07, only if the clamp goes in the profile)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Domain/Route.swift` (RIV-02: `RouteMonthEconomics.seatsFlown`)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/FlightOpsSystem.swift` (RIV-02: increment the monthly seats)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/Competition.swift` (RIV-10, 11)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/WorldSetup.swift` (RIV-13)
- `AirlineEmpireCore/Tests/AirlineEmpireCoreTests/CompetitorAITests.swift` (RIV-01, 03, 04, 05, 07, 08, 14)
- `AirlineEmpireCore/Tests/AirlineEmpireCoreTests/CompetitionTests.swift` (RIV-10, 11, 13)
- Balance re-measurement for RIV-01, 02 and 03: `ae-rival-scan`, `BalanceTests`, `RivalPressureCampaignTests`. These change rival behaviour, and the UI fixtures in TD-028 may need regenerating.
