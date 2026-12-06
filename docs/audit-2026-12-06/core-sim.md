# core-sim audit — AirlineEmpireCore simulation (Systems, Simulation, Domain math, Commands)

## Summary
13 findings: 0 P0, 1 P1, 3 P2, 9 P3. Every P2/P3 simulation item in GAME_AUDIT_2026-10-18 §2/§6 is fixed in current code except one: administration fire sales and lease returns still never reach the player's feed. Two §2 items belong to other agents and I did not check them.
New problems I confirmed with scratch tests in a /tmp copy of the package (6 tests, all run): an aircraft can be assigned to a route it can never reach, the fare can be raised after the day's demand is booked to earn more, mixed-type routes fly every airframe at the first airframe's block time, and a lease signed near month end is billed twice.
No crash path found in scope. Every Double that becomes money or a passenger count is guarded against NaN, infinity and division by zero. The systems run in a deterministic order (sorted ids, labelled RNG streams, no unordered dictionary iteration).

Paths below are relative to the repo root; `Core/` = `AirlineEmpireCore/Sources/AirlineEmpireCore/`.

---

## Status of GAME_AUDIT_2026-10-18 simulation items

| Item | Status | Evidence |
|---|---|---|
| §2.1 Demand rewards requested frequency | **Fixed** (demand side). Demand now uses `flyableRoundTrips`. Anyone can still hold 20-trip slots with no aircraft for $15k/month, but that is a design question, and the AI half is CompetitorAI's area | `Core/Systems/DemandSystem.swift:214`, `Core/Systems/FlightSchedulingSystem.swift:166` |
| §2.2 Empty routes count as network | **Fixed** | `Core/Domain/EraGate.swift:77`, `Core/Systems/ReputationSystem.swift:54`, `Core/Systems/CompetitorAISystem.swift:519` |
| §2.3 Boom-rush progress drops when a route closes | **Fixed** (`bankedPassengers`) | `Core/Domain/MissionMath.swift:178`, `Core/Domain/Progression.swift:81-90`, `Core/Simulation/RouteCommands.swift:147` |
| §2.4 Queued commands not flushed on pause/save | **Fixed** (`submit` now applies immediately) | `Core/Session/GameSession.swift:318-322` |
| §2.5 Save loader: unknown codes, force-unwraps | **Fixed** in the loader (other agent to confirm) | `Core/Persistence/SaveEnvelope.swift:182-185` |
| §2.6 Global `rankingBasis` data race | **Fixed** (now a property on each instance) | `Core/Systems/CompetitorAISystem.swift:12-15` |
| §2.7 Shared 512/1,024 rings push out the player's events | **Fixed** (player feed ring plus per-airline ledger day windows) | `Core/Simulation/SimEvent.swift:99-185`, `Core/Domain/Ledger.swift:26,76-91` |
| §2.8 Rival estimator gaps | Not checked: CompetitorAI agent's area | — |
| §6 Flight contract $45k/aircraft for normal flying | **Fixed** (target is 110% of the last 4 weeks' pace) | `Core/Simulation/ContractCommands.swift:43-50` |
| §6 Loan charges a full month on day one | **Fixed** (`takenAt` skip + `heldFraction`) | `Core/Systems/EconomySystem.swift:44-55`, `Core/Domain/Loan.swift:47-58` |
| §6 Boom-rush target assumes 150 seats | **Fixed** (`dailySeatsOffered`). Reward size is a separate issue: CORESIM-08 | `Core/Domain/MissionMath.swift:217-228` |
| §6 `weatherProof` gamed by closing routes | **Fixed** (cancellations banked) | `Core/Systems/ProgressionSystem.swift:156-164` |
| §6 Cancelled flights keep sold demand | **Fixed** | `Core/Systems/FlightOpsSystem.swift:171-190` |
| §6 Storm breaks the regional-event cap | **Fixed** | `Core/Systems/WorldEventSystem.swift:89-90` |
| §6 Own sales/lease returns missing from feed | **Partly fixed**: commands fixed, administration path **still open** (CORESIM-05) | `Core/Simulation/FleetCommands.swift:284,333` vs `Core/Systems/EconomySystem.swift:178,183` |
| §6 BUG-061 "next morning" lands at 00:00 | **Fixed** | `Core/Session/GameSession.swift:237-244` |

---

## Findings

### CORESIM-01 · P1 · An aircraft can be assigned to a route it can never reach; it sits forever while billing
- **Where:** `Core/Simulation/RouteCommands.swift:268-307` (validate), `Core/Systems/FlightSchedulingSystem.swift:264-278` (ferry gives up silently), `Core/Systems/FlightSchedulingSystem.swift:149-156` (capacity still counts it)
- **What:** `AssignAircraftToRouteCommand.validate` checks range against the route's distance, but not whether the aircraft can get from where it stands to either end of the route. The scheduler's `scheduleFerry` returns with no event when neither end is within range (`// neither end in range; stays put`). The aircraft never flies, but its lease, payroll and checks keep billing. `rotationCapacity` still counts it (`!status.isOnOrder`), so `DemandSystem` books passengers on the route every day, taking share from rivals' logit split. The route also counts as `isOperating`, so it adds destinations and regions to era gates and fares to reputation. `AssignmentEligibility` has no matching blocker, so the picker shows it as eligible.
- **Repro (confirmed by test):** lease an NA70 (range 1,450 km, delivered at home ARN), open MAD–BCN, assign it (`.applied`), advance 10 days. Result: 0 flights completed, aircraft still at ARN, `demandOutboundToday` = 539, `operatingRoutes.count` = 1. The same happens when any aircraft is unassigned at a remote airport and reassigned far away.
- **Fix:** In `FlightSchedulingSystem`, extract the nearest-reachable-end choice into `static func ferryTarget(for aircraft:, route:, catalog:) -> (AirportCode, Int)?` and use it in `scheduleFerry`. In `AssignAircraftToRouteCommand.validate`, after the range check, reject with `route.unreachableFromLocation` when the aircraft is not at an endpoint and `ferryTarget` is nil. Add `Blocker.unreachable(from:)` in `Core/Session/AssignmentEligibility.swift` and the new code to the rejection-code contract.
- **Test:** `RouteTests`: `assignRejectsAircraftThatCannotFerryToTheRoute` (NA70 at ARN onto MAD–BCN gives `route.unreachableFromLocation`). `AssignmentEligibilityTests`: the same case shows a blocker. Add the code to `RejectionCodeContractTests`.
- **Confidence:** High

### CORESIM-02 · P2 · Fares can be raised after the day's demand is booked
- **Where:** `Core/Systems/DemandSystem.swift:75,91-98` (demand priced at the 00:00 tick), `Core/Systems/FlightOpsSystem.swift:43-51` (boarding sells from that pool without re-pricing), `Core/Systems/FlightOpsSystem.swift:100` (revenue uses the fare at departure), `Core/Simulation/RouteCommands.swift:193-195`
- **What:** Daily demand is allocated once, at midnight, at the fare in force then. `SetRoutePriceCommand` / `ApplyRoutePlanCommand` change `ticketPrice` at any moment, and every later departure sells the already-booked pool at the new fare. Since `submit` now applies commands immediately, even while running, the player can set a cheap fare before midnight and an expensive one after, and get cheap-fare volume at the expensive fare. `ReputationSystem` reads the price at the same midnight tick (`ReputationSystem.swift:62`), so value perception can be gamed the same way.
- **Repro (confirmed by test):** ARN–LHR, MR180, 2 round trips. Fare $300 all day: 441 pax booked, $132,300 ticket revenue. $80 at 23:30, then $300 from 00:30: 1,718 pax booked, $216,000 revenue (+63%, every seat full at $300).
- **Fix:** Fix the fare per booking day. Add `fareToday: Money?` to `Route` (optional, so old saves decode) and set it in `DemandSystem.allocate`. `FlightOpsSystem` revenue (`:100`) and `ReputationSystem` (`:62`) use `route.fareToday ?? route.ticketPrice`. A price change then applies from the next morning's bookings, and the UI can say so. The alternative (rescaling `remaining*Today` by the utility ratio inside `SetRoutePriceCommand.apply`) is more code and needs care with rounding.
- **Test:** `DemandTests.fareChangeAfterBookingDoesNotRepriceTodaysPassengers`: the scenario above; assert day revenue = passengers × booked fare.
- **Confidence:** High

### CORESIM-03 · P2 · Mixed-type routes fly every airframe at the first airframe's block time and rotations
- **Where:** `Core/Systems/FlightSchedulingSystem.swift:22-32,52-55,84-90,149-156,231-239`. Demand comfort/spec at `Core/Systems/DemandSystem.swift:201-203`. Read models use each aircraft's own spec at `FlightSchedulingSystem.swift:192-205` (callers: `Core/Session/FleetBoard.swift:226`, `Core/Session/AircraftConfigurationPreview.swift:41`, `Core/Session/HubUpgrades.swift:262`).
- **What:** `flightMinutes`, `turnaround`, `roundTripBlock` and `capacityPerAircraft` come from the route's lowest-id aircraft and are applied to every airframe. `arrive` charges crew and wear on `flight.flightMinutes` (`FlightOpsSystem.swift:208-210,241`). So a jet behind a turboprop flies turboprop block times, pays turboprop-length crew hours and gets turboprop rotation capacity. A turboprop behind a jet flies at jet speed and pays too little. The fleet board, refit quote and hub check estimates use each airframe's own spec, so they disagree with what the scheduler does. A code comment calls this a known limitation ("Phase 7+"), but the picker allows mixing freely.
- **Repro (confirmed by test):** lease NA70, then MR180, and assign both to ARN–CPH at 8 trips. Both airframes get `flightMinutes = 85` (NA70 timing); the MR180's own figure is 59.
- **Fix:** In `update`, compute `flightMinutes`, `turnaround` and `roundTripBlock` inside the per-aircraft loop from that aircraft's spec. Make capacity the sum of each usable airframe's `roundTripsPerAircraftPerDay`, and allocate trips round-robin capped per airframe. Make `rotationCapacity` the same sum. Keep the first-aircraft spec only for the demand "representative" terms, or seat-weight them as `cabinTerms` already does.
- **Test:** `RouteTests.mixedFleetEachAirframeFliesItsOwnBlockTime`: assert each flight's `flightMinutes` equals its own type's value, and that `rotationCapacity` equals the per-type sum.
- **Confidence:** High

### CORESIM-04 · P2 · A lease signed late in a month pays a second full month at the boundary
- **Where:** `Core/Simulation/FleetCommands.swift:226-235` (signing pays a full month), `Core/Systems/FleetSystem.swift:84-92` (next month boundary bills again)
- **What:** Signing posts a full `leaseMonthly` as "the term's first month", but billing is by calendar month. A lease signed on the 31st is billed again a few minutes or hours later. Loans were changed to prorate (`heldFraction`); leases were not. The overcharge is up to one month's rate per lease (~$2–3M for a widebody).
- **Repro (confirmed by test):** sign an NA70 lease at 23:00 on 31 Jan: two `.leasePayment` postings 60 minutes apart.
- **Fix:** Charge at signing only for the rest of the current month (`monthlyRate × remainingMinutesInMonth / monthMinutes`, the same arithmetic as `Loan.heldFraction`), and keep `termMonthsRemaining = termMonths`. Update the validation message (`fleet.insufficientFunds` still requires one month's rate) and the UI copy.
- **Test:** `FleetTests.leaseSignedOnMonthEndIsNotBilledTwice`: total lease paid over the term ≈ termMonths × rate, within one prorated month.
- **Confidence:** High

### CORESIM-05 · P3 · Administration's fire sales and lease returns never reach the player's feed (§6 item, still open on this path)
- **Where:** `Core/Systems/EconomySystem.swift:178` (`.aircraftSold(id:proceeds:)`), `:183` (`.leaseReturned(id:penalty:)`); aircraft deleted at `:218`
- **What:** The events are emitted without `airline:`, and `release` deletes the aircraft in the same tick. `subjectAirline` (`Core/Session/EventFeed.swift:47-49`) falls back to `aircraft[id]?.owner`, which is nil, so `isFeedEvent` treats it as an entity event with no owner and returns false. The player sees "entered administration" but not which aircraft were taken.
- **Repro (confirmed by test):** a player with an owned MR180 and an idle leased NA70, forced to −$10M, goes into administration. `eventLog.recent` has both events; `playerFeed` has neither.
- **Fix:** Pass `airline: airline.id` at both emit sites.
- **Test:** `EventFeedTests.administrationShedsReachThePlayerFeed`
- **Confidence:** High

### CORESIM-06 · P3 · Route economics leave out passenger service cost
- **Where:** `Core/Systems/FlightOpsSystem.swift:247-263`, `Core/Domain/Route.swift:124-147`
- **What:** Service cost ($4/$9/$18 per passenger by tier, plus cabin extras) is posted per flight but never added to `route.economicsThisMonth`, so `directOperatingProfit` overstates route profit. That figure drives the Regional era gate (`EraGate.swift:83-85`), the order in which administration sheds routes (`EconomySystem.swift:156-160`) and the route P&L screens. Route.swift defines "direct" costs as those that attach to specific flights, and this one does.
- **Fix:** Add `serviceCents: Int64?` to `RouteMonthEconomics` (optional, for old saves), fill it in `arrive`, and subtract it in `directOperatingProfit`.
- **Test:** `FinanceTests.routeDirectProfitIncludesServiceCost`: route P&L = ledger postings for that route's flights.
- **Confidence:** Medium. It may be a deliberate definition; TD-031 never reconciled the two.

### CORESIM-07 · P3 · `RepayLoanCommand` identifies the loan by its array position
- **Where:** `Core/Simulation/FinanceCommands.swift:70,81,84,96`
- **What:** `EconomySystem` drops paid-off loans (`EconomySystem.swift:74-78`) and the rescue appends one (`RescueCommands.swift:194`), so positions shift between the snapshot the UI drew and the moment the command applies. A stale index repays a different loan, possibly a larger one.
- **Fix:** Identify the loan by `takenAt` (unique per airline in practice), or add a `LoanID`. Reject with `finance.noSuchLoan` when it is not found.
- **Test:** `FinanceTests.repayTargetsTheLoanTheUserChose` (remove loan 0 via schedule, then repay with the old id).
- **Confidence:** Medium

### CORESIM-08 · P3 · Boom-rush reward has no cap and pays for normal flying
- **Where:** `Core/Systems/ProgressionSystem.swift:216-226`; tuning at `Core/Domain/Progression.swift:283-292`, `Core/Resources/tuning.json` (`boomRushTargetFactor` 0.6, $40/pax)
- **What:** The target is 0.6 × seats already on sale in the region × days, and the reward is $40 × target. Progress counts every passenger on routes touching the region. So any network averaging ≥ 60% load in the boom region completes the mission without the player changing anything, for a reward that grows with network size. The tuning comment says it is meant not to "swamp a month", but nothing enforces a ceiling.
- **Repro (scratch test):** 4 MR180 routes at ARN, Europe boom for 60 days: offered target 155,520 pax, reward **$6.22M**, against monthly ticket revenue of $7.2–8.3M. In that sample the load factor stayed under 0.6, so it did not complete; the reward size is the problem.
- **Fix:** Cap the reward (e.g. `min(scaled, boomRushRewardCap)`, a new tuning value of a few times the floor). Or measure growth: target = baseline daily passengers on region routes × days × (1 + boost) instead of seats × 0.6.
- **Test:** `ProgressionTests.boomRushRewardIsBounded`
- **Confidence:** Medium (balance judgement)

### CORESIM-09 · P3 · Parked and on-order aircraft count for comfort reputation, era gates and milestones
- **Where:** `Core/Systems/ReputationSystem.swift:42-46` (uses `state.fleet(of:)`), `Core/Domain/EraGate.swift:78,86-88,116,126`, `Core/Systems/ProgressionSystem.swift:81,86-88,102,136-142`; `fleet(of:)` includes `.ordered` at `Core/Domain/GameState.swift:68-70`
- **What:** One parked premium airframe raises the seat-weighted comfort of the whole airline, though no passenger ever sits in it. Undelivered orders count towards `fleetSize` (International 8 / Empire 20), `ownsAircraft`, `firstOwnedAircraft`, `fleet10` and `purist` before they exist.
- **Fix:** Use only aircraft that are assigned and not on order for the comfort target. Filter `!status.isOnOrder` in the gate, milestone and achievement fleet lists.
- **Test:** `ReputationTests.parkedAircraftDoNotLiftComfort`, `ProgressionTests.orderedAircraftDoNotPassFleetGate`
- **Confidence:** Medium (the comfort part is a design reading; the on-order part is clear)

### CORESIM-10 · P3 · Closing and reopening a route resets its operations record to perfect
- **Where:** `Core/Domain/Route.swift:110-120` (1.0 when no history), `Core/Systems/DemandSystem.swift:216`, `Core/Simulation/RouteCommands.swift:83-86,159`
- **What:** `completionRate` and `punctuality` are lifetime figures that start at 1.0. Closing a route with a poor record and reopening it the next day restores the best operations term (0.7 + 0.3 × 1.0). The pre-flight estimator credits a new service with only `unprovenOperationsScore` (0.8), so engine and estimate also disagree for every new route.
- **Fix:** In `offerQualityTerms(route:)`, use `unprovenOperationsScore` while `route.stats.totalFlights == 0`. If that is not enough, also seed new routes from the airline's `reputation.reliability`/`punctuality`. Re-run `BalanceTests`.
- **Test:** `DemandTests.reopenedRouteDoesNotStartWithPerfectOperations`
- **Confidence:** Medium

### CORESIM-11 · P3 · Administration leaves the routes it emptied open
- **Where:** `Core/Systems/EconomySystem.swift:161-186`
- **What:** Shedding route by route removes every aircraft from weak routes but keeps the routes. Each still holds its slots at both ends and draws `payrollPerRouteMonthly` ($15k/month) in the restructured airline, with nothing flying.
- **Fix:** After shedding, close every route of the airline left with no aircraft: release slots, bank progression (`bankClosingRoute`), record `marketLeft`. Or make this an explicit design decision in docs/GAME_DESIGN.md §5.
- **Test:** `FinanceTests.administrationClosesRoutesItEmptied`
- **Confidence:** Medium (behaviour confirmed; whether it is intended is not)

### CORESIM-12 · P3 · A maintenance check can start while the aircraft is still airborne
- **Where:** `Core/Systems/FleetSystem.swift:41-62`
- **What:** The check triggers on condition alone, at the 00:00 tick, without looking at `activeFlight`. Late legs regularly cross midnight (as the comment at `FlightSchedulingSystem.swift:67-75` notes), so the aircraft goes `.inMaintenance` mid-flight, lands and turns round "in the hangar". Its check clock started while it was still flying, so the check is effectively shorter than `maintenanceCheckDays`.
- **Fix:** In the `.active` branch, defer starting the check while `aircraft.activeFlight != nil` (it starts at the next daily tick). `fliesToday` already keeps new flights off it.
- **Test:** `FleetTests.checkDoesNotStartOnAnAirborneAircraft`
- **Confidence:** Medium

### CORESIM-13 · P3 · Several commands do not check that the airline is still active
- **Where:** `Core/Simulation/RouteCommands.swift:24,269`, `Core/Simulation/FleetCommands.swift:85,135,197`, `Core/Simulation/FinanceCommands.swift:78-83` (repay)
- **What:** `OpenRoute`, `AssignAircraft`, `BuyNew`, `BuyUsed`, `Lease` and `RepayLoan` accept a collapsed airline (`TakeLoan`, `SetServiceTier` and `StartCapability` do check). Today only the game-over screen stands between a collapsed player and ledger postings on a dead airline. An AI or tooling caller is not protected.
- **Fix:** Add `status == .active` to each `guard`, with the existing `*.unknownAirline` codes.
- **Test:** `AdversarialQATests.commandsRejectCollapsedAirline`
- **Confidence:** High (the risk itself is low)

---

## Checked and found sound
- No division by zero, NaN or infinity: `Money(rounding:)` preconditions finite values, and every ratio in Demand, Reputation, Loan and Scheduling has a positive or guarded denominator. `economicIndex` and fuel price are clamped.
- Determinism holds: all systems iterate sorted ids, RNG streams are labelled, and the only dictionary `first` is the single player lookup.
- Loan interest proration and early-payoff interest are correct. Annuity rounding residue settles on the final payment. The administration haircut recomputes the payment.
- The sale-value cap blocks buy-check-sell flipping. On-order aircraft no longer age or depreciate.
- Contract offers and deadlines line up with the daily resolver (exact midnight).

## Files touched by proposed fixes
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Simulation/RouteCommands.swift` (01, 13)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/FlightSchedulingSystem.swift` (01, 03)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/AssignmentEligibility.swift` (01)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Domain/Route.swift` (02, 06)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/DemandSystem.swift` (02, 03, 10)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/FlightOpsSystem.swift` (02, 06)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/ReputationSystem.swift` (02, 09)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Simulation/FleetCommands.swift` (04, 13)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/FleetSystem.swift` (04 billing, 12)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/EconomySystem.swift` (05, 11)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Simulation/FinanceCommands.swift` (07, 13)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Domain/Loan.swift` (07, if a LoanID is added)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Systems/ProgressionSystem.swift` (08, 09)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Domain/Progression.swift` + `Resources/tuning.json` (08 cap)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Domain/EraGate.swift` (09)
- Tests: `RouteTests`, `DemandTests`, `FleetTests`, `FinanceTests`, `EventFeedTests`, `ProgressionTests`, `ReputationTests`, `AssignmentEligibilityTests`, `RejectionCodeContractTests`, `AdversarialQATests` (all under `AirlineEmpireCore/Tests/AirlineEmpireCoreTests/`)

Scratch tests I used (not in the repo): `/tmp/coresim/AirlineEmpireCore/Tests/AirlineEmpireCoreTests/ZZAuditScratch.swift`.
