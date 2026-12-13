# Airline Empire — TODO

## Release 1.3 - December 2026

1.3 (build 18) is approved and live. It carries Phase D + E (long haul, dedicated pier, transfer centre; save v18), the lounge comfort change, the 6 December audit fixes and the iOS 27 fixes.

- [x] Build 1.3.0 (18) uploaded and processed; listing and release notes (PR #64); READY_FOR_SALE (App Store Connect read, 13 December 2026).
- [x] iOS 27 fixes on main (PR #65); Xcode 27.1 release toolchain and the iPad sidebar-adaptable tab view (PR #59, full validation green).
- [ ] Hub view review flake: PR #66 (Simulator skips bloom, gets the device render cap).
- [ ] iPhone Duo store screenshots (required April 2027): outer set from `store-screenshots.yml` with `duo: true`; inner set and upload type still open (`docs/IPHONE_DUO.md` step 4).
- [ ] Hub Step 5: SSAO. (Step 4 is done in practice: 64 of the 65 manifest models are in `Resources/HubModels`; the terminal hall stays procedural by decision, `docs/HUB_HANDOFF.md`.)

## Whole-game audit and fixes - 6 December 2026

Ten audits, 166 findings, no P0. Record: [GAME_AUDIT_2026-12-06.md](../docs/GAME_AUDIT_2026-12-06.md); reports in `docs/audit-2026-12-06/`. Branch `claude/full-audit-fixes`, PR #57.

- [x] Audit every area; fix every P1/P2 and almost every P3 (partials listed in the record).
- [x] Fix the red `Launch safety` on main (CI-01 StoreKit flake) and the CI gaps (CI-02..13).
- [x] Owner decisions on MON-10 (keep) and SHELL-07 (adopt) — delegated, recorded in DECISIONS.md D-018.
- [ ] Owner: device checks listed at the end of the record (offline renewal, hub memory graph, XS/11 frame time, AirPods on the menu, map VoiceOver).
- [ ] Re-capture store screenshots after merge if the light-mode colour change is wanted in the listing.
- [ ] Hub view review: the simulator's Metal host (SimMetalHost) aborts on "excessive GPU errors" in about half the runs since late November (PRs #57-#59, iPhone and iPad), taking the app with it. `claude/hub-sim-gpu`: the Simulator now skips the bloom pass (which only copied the frame there) and gets the device render cap (3.6 Mpx instead of 5.7 on the iPad). Close after several clean runs; if it still aborts, move the iPad capture to an iPad 11-inch.

## Whole-game audit and iPhone Duo - 18 October 2026

The complete, ranked list of what to fix and build is [GAME_AUDIT_2026-10-18.md](../docs/GAME_AUDIT_2026-10-18.md). iPhone Duo support: [IPHONE_DUO.md](../docs/IPHONE_DUO.md), merged in PR #52. Audit fixes wave 1 (simulation, saves, screens, 3D hub performance, purchases, privacy, CI): PR #53, merged with every iPhone, iPad and Duo lane green.

- [x] Do-first (audit §0) code items: `ubuntu-24.04` pin, zero-rotation assignment guard, administration fix — PR #53.
- [ ] Owner: physical-device acceptance session (purchases, restore, grace, offline relaunch, hub performance) and the RevenueCat dashboard check.
- [x] Audit §2–§6 fixes (all P2 and most P3) — PR #53. Not done: rival estimator TD-035/036 (needs its own measured balance phase).
- [x] Wave 2 features: long-haul multi-day rotations + dedicated pier (Phase D) and transfer centre + connecting passengers (Phase E), save v18 — PR #60, shipped in 1.3. Offline catch-up (AE-050), hub moments, TD-027 and TD-034 were already done. The hub models were done too.
- [x] iPhone Duo: app compiles with Xcode 27.1 / iOS 27.1 SDK; hub and shell survive folds; Duo CI lane green on the Duo simulator (iOS 27.1) — PR #52.
- [x] Release toolchain moved to Xcode 27.1 on `xcode-27` (branch `claude/xcode-27-ipad-shell`): `ios-testflight.yml` defaults to 27.1 and always runs the Duo lane; CI phone and iPad jobs, launch safety, store screenshots, launch clips, map camera and release performance build with 27.1 on the iOS 27.1 runtime. Hub review stays on Xcode 26.2. `xcode: 26.6` is the fallback on `macos-26`.
- [x] SHELL-07 (same branch): iPad on iOS 18+ uses one sidebar-adaptable `TabView`, airline name in the sidebar header; iPhone, Duo and iOS 17 unchanged.
- [x] CI on macOS: full validation with iPad and Duo on Xcode 27.1 and launch safety, green on PR #59 (13 December 2026).
- [ ] iPhone Duo: manual fold test, Duo store screenshots (required April 2027), then the release (27.1 is now the default toolchain; the owner uploads).

## Release 1.2.1 - 14 October 2026

1.2.0 is approved and live. 1.2.1 carries the hub stand tag fix (PR #50) and the full 3D hub screenshot set.

- [x] Build 1.2.1 (17) from main `0b7809f`: [iOS TestFlight run 38585734176](https://github.com/Wrexist/Airline-Empire/actions/runs/38585734176), full release validation green, processed.
- [x] Six gameplay shots re-captured ([Store screenshots run 38585649823](https://github.com/Wrexist/Airline-Empire/actions/runs/38585649823)); 60 screenshots uploaded and verified ([run 38596711693](https://github.com/Wrexist/Airline-Empire/actions/runs/38596711693)).
- [x] Version 1.2.1 created with release notes, Game Center linked; build 17 attached and submitted ([run 38597819835](https://github.com/Wrexist/Airline-Empire/actions/runs/38597819835)): WAITING_FOR_REVIEW. Approved purchases stay out of the submission.
- [x] Owner asked for an all-portrait set: rebuilt with `scripts/store-art/showcase.cjs` (hub shots in a landscape device over hub cut-aways; gameplay in a device frame with a callout). 1.2.1 withdrawn ([run 38610040008](https://github.com/Wrexist/Airline-Empire/actions/runs/38610040008)), 60 portrait screenshots uploaded and verified ([run 38610408531](https://github.com/Wrexist/Airline-Empire/actions/runs/38610408531)), resubmitted with build 17 ([run 38610939454](https://github.com/Wrexist/Airline-Empire/actions/runs/38610939454)): WAITING_FOR_REVIEW.
- [x] After approval: release the version in App Store Connect — live since 16 October 2026 (public lookup).

## 3D Hub View (1.1) - 9 October 2026

PR #42 (`feature/hub-view-3d`). Handoff, gap list and the step-by-step plan: [HUB_HANDOFF.md](../docs/HUB_HANDOFF.md). Each step is one PR, closed by a `Hub view review` comparison sheet.

- [x] H1-H4: Core layout + snapshot, procedural RealityKit scene, glass dashboard, five shots, night, capture workflow, USDZ drop-in seam, model list.
- [x] Step 1: composition (cameras, tighter apron, doll's-house walls, callout placement) — PRs #43–#48.
- [x] Step 2: density (vehicles, queues, kiosks, FIDS, heatmap, route line, curved roads) — PRs #43–#48.
- [x] Step 3: procedural glass and night palette — PRs #43–#48.
- [x] Step 4: authored USDZ models (Blender Python, `scripts/hub-models/procedural/`): 64 of 65 manifest models shipped; the terminal hall stays procedural by decision.
- [ ] Step 5: SSAO post-process (bloom is in, `HubPostProcess`).
- [ ] Step 6: physical-device performance pass.
- [ ] Step 7: owner approves the comparison sheet; enable for 1.1.
- [x] Upgrades step 1: lounge and ground services bought, built and seen inside the hub (`HUB_HANDOFF.md` §0c).
- [x] Upgrades step 2, first wave: buildings take game days, maintenance hangar, crew base, hub status (Station/Base/Main base), locked plots, construction stages, blueprint preview, ceremonies, hub story (D-017, `HUB_HANDOFF.md` §0d).
- [x] Upgrades step 2, next: dedicated pier (Phase D), then hub designation and transfer centre (Phase E) — [HUB_PROGRESSION_PLAN.md](../docs/HUB_PROGRESSION_PLAN.md) §5. PR #60, shipped in 1.3.
- [x] Owner decisions §9.5, §9.7, §9.8 settled in D-018: no congestion for now, hub moments stay in-game; the lounge feeds comfort reputation (done on `claude/lounge-comfort`, ships after D + E).

## Whole-game audit - 25 September 2026

Branch `claude/game-audit-optimize-a28480` (development line `codex/ae049-aircraft-configuration` + `main`). Six audits and their fixes are recorded in [GAME_AUDIT_2026-09-25.md](../docs/GAME_AUDIT_2026-09-25.md). The approved 1.1.0 (13) binary is unchanged; these fixes ship in the next signed build.

- [x] Audit core simulation, app shell, monetization, first session, screens and map.
- [x] Fix the P0 audio crash, the four P1 simulation bugs, paywall timing, first-flight flow and the IPA privacy gate.
- [x] CI: compile and Core tests on the branch; then the onboarding, acquisition and full UI suites — branch merged; `main` CI green.
- [ ] Follow-ups listed at the end of the audit record (pipeline reorder baselines, launch colour key, Swift 6 mode, import off the main thread).

## Current pre-TestFlight work - 14 September 2026

Current app source: `eeb0bc7` (steps 1/2 and portrait map framing implemented; production app code identical to `df7a45c`). Distributed build: **1.0.22 (11)**. **No new TestFlight build or upload until the user explicitly approves.**
The [six-part current audit](../docs/PRE_TESTFLIGHT_AUDIT_2026-09-14.md) is the source of priorities and acceptance criteria. Historical phases below are not an accurate open-feature queue.

- [x] AUD-08: Fix informative badge contrast in light/dark appearances.
- [x] AUD-05: Keep a concise next-departure/readiness line visible on route details.
- [x] AUD-10: Show actual version/build in Settings.
- [x] AUD-02: Compact Fleet/Routes summaries and filters; show useful rows sooner.
- [x] AUD-03: Unify aircraft-market model and purchase-row surfaces.
- [x] AUD-01: Improve portrait map framing; verify fit, pan, zoom, follow and iPad rotation behavior.
- [ ] AUD-07/09: Review fresh-game and secondary screens, large text, VoiceOver, motion/transparency/contrast settings and older supported iOS fallback.
- [ ] AUD-12/14: Compare affected-screen performance; run full exact-source iPhone/iPad journeys and safety/tooling checks after fixes.
- [ ] Present final previews and obtain explicit TestFlight build/upload approval.
- [ ] After approved upload: verify processing, existing Tester group and build notes, then perform physical upgrade/save/purchase/performance acceptance before App Store changes.

Next polish: AUD-04 shorter briefing/rival explanations and AUD-06 faster access to route management are both in the code (audit 18 Oct). AUD-13 audit/navigation cleanup is completed; historical Apple/account statements still require a fresh account check before future actions.

---

Active task list. Format follows the Master Task Rule (see
`/tasks/MASTER_PLAN.md`). Completed tasks move to `/tasks/COMPLETED.md`.

**Release priority, 10 September 2026:** follow [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md)
and the [release plan](../docs/RELEASE_PLAN.md). PRs #22 and #23 are merged. The historical
phase entries below are not a current list of unimplemented features; #22
already delivered rescue financing, contracts and the launch trust fixes.

---


## AE-047 — Airports that breathe, weather you can see (2026-09-06)

**Purpose.** Phase 26 of Direction II: stop the map being a diagram. Three
layers, each driven by a number the simulation already had and no layer had
ever drawn — and nothing that moves without meaning something.

### Done
- **City lights.** Airports lit on the night side by
  `SolarGeometry.darkness`, sized by `prominence`. Warm, dim, and gone by day.
- **`SolarGeometry`, in Core.** The terminator had the solar maths inlined in
  the render cache; city lights need the same answer per airport, and two
  copies of a declination formula is how a map ends up with lights on the
  daylight side of its own night. Moved to Core for `MapMath`'s stated reason
  — geometry belongs where it can be tested — and both layers now read it.
- **Airports that breathe.** A steady halo from `slotPressure` (Core has
  always computed it; nothing displayed it) plus an expanding ring when a
  movement is actually happening, derived from the flights the frame is
  already drawing: first 7% of a leg is a departure at the origin, last 7% an
  arrival at the destination. No new state, nothing remembered between frames.
  Tinted by whose traffic it is.
- **Weather with a size.** `severity` was ignored — a mild storm and a severe
  one drew the same circle. Radius and strength both carry it now, the field
  drifts on a slow seeded wander, and an airport inside a started storm gets a
  ring: the same airport whose late flights AE-046's tracker names it over.
- **The idle clock, fixed.** `MapFrame.elapsed` was measured from the
  snapshot, so it reset every tick — four times a minute at 1×, mid-fade — and
  anything periodic reading it stuttered on the simulation's cadence. It now
  runs from when the screen appeared. This was a live flaw in the selection
  breath before the ripple inherited it.

### Tests
Four new Core tests (`Solar geometry` suite): the sun is overhead at the
subsolar point, the antipode is fully dark, every equatorial place gets both a
day and a night, and — the one that matters — **darkness begins exactly at the
terminator the map draws**, checked at 24 longitudes against the render
cache's own boundary construction. That is the test that makes "lights on the
wrong side" impossible rather than unlikely.

### Not verified
Everything about how it *looks*. No simulator here: whether the lights read as
inhabited or as noise, whether the ripple is a pulse or a distraction, whether
the storm drift is felt or seen, and whether the whole layer stays inside the
draw budget on a real device. The draw-cost probe
(`PerformanceBaselineUITests`) measures the last one on the CI runner and has
not been run for this change.

**Status.** AUTHORED 2026-09-06 — Core half tested, app half awaiting a device.

---

## AE-046 — Follow a flight (2026-09-06)

**Purpose.** The first phase of Direction II (`docs/GAME_DIRECTION.md`,
`docs/ROADMAP_DIRECTION_II.md` Phase 25): make the map worth watching by
letting the player ride with an aircraft. The cheapest delight in the plan,
on the warmest seam — AE-045 has just rebuilt the camera as a pure function
of the frame's date and flight motion on a continuous game clock.

**Dependencies.** AE-045 (shipped): the date-evaluated camera and the
continuous flight clock. None outstanding.

**Implementation notes.**
1. `MapCamera` gains `followed: FlightID?` and a per-frame centre override
   that resolves the followed flight's interpolated position at the frame's
   date. Evaluated, never stepped — the rule the move already obeys, so no
   frame writes camera state.
2. Any drag or pinch clears the follow target, in the `interruptMove()` calls
   that already exist on both gestures.
3. Core read model: `MapModel.MapFlight` gains `passengers`,
   `scheduledArrival`, `distanceKm` and a **derived** `delayCause`.
   `FlightOpsSystem` already boosts disruption from
   `state.world.activeStorm(in:at:)` over either endpoint; the cause is
   derivable at read-model build time from the same call. No new state, no
   migration.
4. `MapFlightCard` becomes the tracker: progress, ETA on the game clock,
   passengers aboard, delay with its cause, a Follow toggle, existing link
   into the aircraft.
5. Entering follow eases to regional zoom unless the camera is already closer.
6. Arrival, cancellation and disappearance of a followed flight are handled
   explicitly: hold at the destination and say so; never follow a ghost.

**Acceptance criteria.**
- Tapping an aircraft and pressing Follow locks the camera to it; the world
  moves under the aircraft and the aircraft stays put on screen.
- Any touch on the map returns control immediately.
- The card states passengers aboard, arrival time on the game clock, and —
  when late — the reason.
- Reduce Motion: following works without easing.
- The draw-cost probe shows no regression against the AE-045 baseline.

**Tests.**
- Core: `MapPresentationTests` — passengers and scheduled arrival match the
  `Flight` they derive from; a ferry reports zero passengers; a flight whose
  endpoint is under an active storm reports the cause; one that is not
  reports none.
- App: the UI-test map journey gains a follow step asserting the canvas
  accessibility value names a followed flight (same probe channel as
  `zoom %.1fx`).

### Done (2026-09-06)
- **Core read model.** `MapModel.MapFlight` carries `passengers`,
  `distanceKm`, `arrival` and a derived `delayContext`
  (`MapModel.DelayContext`: an endpoint closed, or a storm over one, and only
  for a flight that is actually late). No new state, no save migration.
- **BUG-060, found while building it.** `.turnaround` — the phase *after*
  arrival — was drawn at the origin, so every aircraft sat at the wrong
  airport for the length of its turn. It is now its own case at the
  destination, and the map test that had asserted the bug now distinguishes
  the two parked phases.
- **The follow camera.** `MapCamera.followed` holds the flight's identity;
  `MapFollow.point` resolves its position per frame with the same
  interpolation the frame draws with; `liveCenter(size:at:focus:)` rides it.
  Any drag or pinch releases it through `stopFollowing(landingAt:)`, which is
  handed the last drawn point from `MapFollowMemory` — a plain class, written
  from inside the draw on the `MapHitGeometry` rule. A followed flight that
  lands releases the camera where it landed.
- **The tracker card.** `MapFlightCard` states seats aboard, the arrival its
  schedule implies (on the game clock and as a countdown), the leg length,
  and the weather over either end when the departure slipped. Follow is
  offered for rivals' aircraft too.
- **Two new formatters**, in the one place formats live: `Format.duration`
  and `Vocab.delayContext`.
- **Tests.** Four new/updated Core tests in `MapPresentationTests`
  (turnaround position, per-flight facts, the delay context under an
  engineered storm, and the corrected parked-phase assertion) — 29 map tests
  green, full Core suite re-run. One new UI-test journey,
  `testFollowingAFlightRidesTheCamera`, which reads the follow state back out
  of the canvas's accessibility value and skips honestly with a frame
  attached where the synthetic tap cannot select a moving aircraft.
  `openRouteBySearch` moved into `UITestSupport` rather than copied.

### Not verified
The camera itself. This environment has no simulator: whether the aircraft
holds still while the world slides under it, whether the ease into the follow
zoom is pleasant, and whether following at 16× is a blur are all device
questions. The UI test proves the mode engages and that a drag releases it;
it cannot prove any of that.

**Status.** AUTHORED 2026-09-06 — Core half verified by tests, app half
awaiting a device.

---

## AE-045 — Free-to-play, and the paywall (2026-09-06)

### Done
- **D-016 accepted.** Free to start, one Pro entitlement, three products.
  Full design in `docs/MONETIZATION.md`.
- Core `Monetization/`: `ProEntitlement`, `ContentAccess`, `PaywallContent`,
  `PaywallPolicy`. 30 tests, all Linux — the entitlement clock, the four
  gates, the twenty-nearest radius for all 94 homes, the presentation policy,
  and every disclosure clause App Review looks for.
- App `Monetization/`: `Entitlements` (the only file importing StoreKit),
  `PaywallView`, `PaywallComponents`, `ProLock`. StoreKit test configuration
  wired into the Debug run action.
- Gates wired: new-game scenarios, the save-slot limit, the destination list,
  Settings, and the era ceiling — which stops the clock rather than the
  simulation, so there is no save-format change.
- Listing rewritten: it promised "no in-app purchases" in two locales, and
  the review notes told Apple the same.

### Next — none of it doable on Linux
- **AE-045.1** Run the paywall on a simulator with the StoreKit configuration.
  Buy each tier. Confirm the era bar lifts mid-campaign without a reload.
- **AE-045.2** Photograph the paywall at `AccessibilityL`. It is a dense
  screen with a two-column grid; run 60 found the chip rows there.
- **AE-045.3** A UI journey for the free tier (`-AEUITestFree`): found an
  airline, hit a locked scenario, hit a locked destination, reach the era bar.
- **AE-045.4** Create the three products in App Store Connect
  (`MONETIZATION.md` §8). The introductory offer is **Pay As You Go, 1 week** —
  pay-up-front is not available at that duration.
- **AE-045.5** Decide the Lifetime price against real storefront data. $49.99
  is anchored to a year of weekly billing, not measured.
- **AE-045.6** Teach `scripts/check-app-symbols.mjs` a third question: is a
  type Core declares being used bare in an app file that also imports a
  framework declaring the same name? `StoreKit.Transaction` against the
  ledger's `Transaction` cost a macOS build on this branch, `swiftc -parse`
  cannot see it, and the script exists for exactly this class of defect.

---

## AE-044 — The demand the aircraft actually sells (2026-09-04)

### Done
- **TD-033 RESOLVED and shipped.** `DemandSystem.serviceDemand` and
  `CompetitorAISystem.airframeDayEstimate`: the estimator derives the
  passengers this airframe's own service would win, from the demand engine's
  own allocation, at the same rotation count it prices capacity and costs at.
  Player Next Moves and the rival AI both go through it.
- Measured before/after over 77 flown route-and-airframe months: demand bias
  on 162–184-seat airframes −8.3% → −0.0%, airframe ordering agreement with
  the ledger 4/13 → 8/13, dangerous first recommendations on the aircraft
  market's default sort 9 → 7 across the 93 homes.
- Rival regression, 50 two-year campaigns: Munich day 61 in 10 of 10 seeds,
  Singapore in 10 of 10, opening soundness 97.2% → 97.8%, 0 collapses,
  0 administrations, player alive in 50 of 50. AE-041's revenue / 16 stands
  and is now pinned by a test.
- Twelve new Core tests (`ServiceDemandTests`), one existing test rewired to
  the new derivation, none weakened. New `ae-demand` executable for the
  controlled batteries. Suite: **469 tests, 1 failure** — the archetype
  spread guard below.
- Five documents: `AE044_DEMAND_ESTIMATOR_AUDIT`, `AE044_AIRFRAME_VALUE_AUDIT`,
  `AE044_ROOT_CAUSE`, `AE044_ESTIMATOR_DECISION`, `AE044_FINAL_REPORT`.

### Next, in order
1. **TD-036 — what service the estimate is pricing.** The estimate prices the
   airframe's *maximum* rotations; every caller opens routes at *two*. Priced
   at the frequency the game actually flies, airframe ordering agrees with the
   ledger at 11 of 12 markets; priced as production prices it, at 4 of 12.
   This re-blocks BUG-056 and makes the recommendation's monthly figure
   describe a month the player will not have.
2. **TD-038 — two archetypes do not work.** lowCost ends the balance battery
   dead and expansionist ends four years poorer than its $120M start, before
   and after AE-044. The spread guard could never say so: a median of zero is
   filtered out, so a dying archetype made the ratio *easier* to pass. AE-044
   closed that hole and moved the threshold to 7.0 with the measurement
   recorded; the balance question underneath it is untouched and is the real
   work.
3. **TD-035 — unflown rotations.** 4–23% of scheduled rotations never fly,
   driven by schedule slack rather than aircraft size. Worth 15 percentage
   points of small-airframe bias and all five remaining ordering errors.
   Second order until (1).
4. **BUG-056's flyability half.** Four homes (BGO, BLL, NCE, VCE) where the
   aircraft market's first buyable row cannot fly the recommended route.
   `routeEligibility` is arithmetic; this needs no estimator and can be fixed
   at any time.
5. **TD-037 — the UI journeys cannot certify a change.** Two of the three
   macOS journey jobs flip pass/fail on byte-identical application code, so
   the project's parse → push → CI → simulator → screenshot → LOOK loop
   currently returns noise. Start with the log: the workflow's `What failed`
   step greps a file that holds only the measurement pass, so the failing
   assertion never reaches the output. A prerequisite for (4) and for
   anything else that touches a screen.
6. **Runtime-validate the changed Next Moves airframe line.** It now names a
   different airframe and a different monthly figure at several homes; no
   test pins its text and no one has seen it. Blocked on (5).

---

## AE-043
**Title:** The right aircraft — BUG-056
**Purpose:** Make the aircraft-selection experience consistent with the route
economics Next Moves and the simulation actually evaluate.
**Dependencies:** AE-042 (which recorded BUG-056).
**Implementation notes:**
- 2026-09-04: read the pipeline first (docs/AE043_AIRCRAFT_SELECTION_BASELINE.md).
  `AircraftShopSheet()` takes no arguments — no route reaches the market. Sorts
  by seats descending, `hidesLocked` off, so seven unbuyable rows sit above the
  first buyable one. The checklist buys an aircraft *before* it opens a route.
- Reproduced with a new `ae-advice market` mode that models the shipped sheet's
  own ordering: **11 of 93** homes exposed (not 9 — AE-042's model filtered to
  flyable types, which the real sheet cannot do), and at **four** the first
  buyable row cannot fly the recommended route. No static sort is correct: on
  thin routes every airframe carries the whole pool, on thick ones capacity
  binds.
- Built Option C — a pinned "Recommended for X–Y" row above an untouched
  fourteen-row market, one Core derivation reusing `airframeResult` on era
  specs, ten passing tests. Against the estimator: dangerous first
  recommendations 9 → 0.
- **Withheld it.** Six months of real flying per row showed the pinned airframe
  is worse in the ledger at **6 of the 7** homes where both can fly (Hamburg
  +$158k vs −$93k; Dublin +$151k vs −$75k). Stop condition 3. All product code
  reverted; `AircraftAdvice.swift` and its tests deleted rather than left
  dormant.
- Root cause of *that*: `airframeDayValue` takes `passengersPerDay` as one
  figure per market that does not vary with the aircraft, while the simulation's
  captured demand rises with capacity offered — forecast error −2% to −9% on
  small airframes, **+13% to +99%** on large ones. Re-measured and re-scoped
  onto TD-033, which now blocks BUG-056.
- On ledger evidence BUG-056 is **6 of 93**, not 11: four flyability, two
  economic, five were the estimator's false positives.
**Acceptance criteria:** BUG-056 reproduced or disproven; root cause
documented; at least three designs measured; a fix only if justified; AE-042's
battery re-run; New York safe; nothing weakened. All met — with the fix
withheld rather than forced.
**Tests:** ten written and passing, then removed with the fix; AE-042's 457
unchanged and re-run; 30-seed New York scan; 18 ledger combinations.
**Status:** see tasks/CURRENT_PHASE.md. BUG-056 OPEN, blocked on TD-033.

---

## AE-042
**Title:** Trust the advice — BUG-055
**Purpose:** Answer whether a new player can safely follow Next Moves, and fix
the recommendation only where evidence demands it.
**Dependencies:** AE-041 (which found and root-caused BUG-055).
**Implementation notes:**
- 2026-09-03: measured before changing anything with a new `ae-advice`
  executable (audit / follow / sweep / cost). 21 of the 93 pickable homes
  were given a first recommendation that loses money after its airframe or
  cannot be flown; the estimator was validated against six months of real
  ledger on seven pairs first. Root cause CASE B (weak eligibility gate) with
  CASE A and CASE E; documented in docs/AE042_BUG055_ROOT_CAUSE.md.
- Shipped the gate, not a new ranking: markets that pay for the airframe they
  need come first, the passenger order is untouched among them, and the
  recommendation names the airframe it was judged on. 21 of 93 → 9 of 93
  dangerous; AE-041's New York campaign 28 of 30 collapses → 0 of 30; the
  curated starts unchanged.
- Recorded BUG-056 (the aircraft market sorts by seats whatever the route is
  for), which the gate deliberately does not fix.
**Acceptance criteria:** every recommendation at the curated starts and New
York pays for its aircraft; no curated start regresses; full Core suite green
with nothing weakened; the corrected advice photographed in CI.
**Tests:** `NextMovesTests` (6); full Core suite; `EconomyJourneyUITests.testNewYorkAdviceIsWorthFollowing`.
**Status:** see tasks/CURRENT_PHASE.md.

---

## AE-041
**Title:** Profit versus revenue — the rival strategy test
**Purpose:** Answer with evidence whether rivals should rank markets by
airframe-day profit with a horizon of 24 instead of the shipped
airframe-day revenue at sixteen (AE-040's recommendation, TD-030).
**Dependencies:** AE-040 (the corrected fee scale and estimator).
**Implementation notes:**
- 2026-09-03: four configurations × 150 campaigns (seeds 2030–2059,
  five curated starts, two years), followed through the rivals' own
  ledgers with the extended `ae-rival-scan` (`--player`, `--follow`,
  `--openings`, the opening classifier). Profit / 24 reaches Stockholm
  (day 187, every seed) and loses Munich and Singapore for five years;
  it also fails the archetype battery's margin line (three runs at 65%).
  Revenue / 16 stays. Decision and numbers:
  docs/AE041_PROFIT_VS_REVENUE_REPORT.md, docs/AE041_STRATEGY_BASELINE.md,
  docs/AE041_CURATED_START_AUDIT.md, docs/AE041_ECONOMIC_CREDIBILITY.md.
- Found and fixed BUG-054 (a rival bought an airframe on a six-month
  runway and retrenched a week later, closing the full route it had just
  opened; 143 of 150 campaigns) in the AI decision loop, with
  `RivalCredibilityTests` as its twin. Found and recorded BUG-055 (the
  Next Moves ranking sends the New York player to two fee-bound pairs
  and the scripted campaign collapses on day 430; 28 of 30 seeds) and
  TD-032 (a rival's entry can roll off the 512-event feed in a day).
**Acceptance criteria:** the question answered with a table, every
battery green on what ships, no test weakened, the Munich arrival
unchanged on screen.
**Tests:** Core suite green (count in the report); UI 19 journeys (CI).
**Status:** see tasks/CURRENT_PHASE.md.

---

## AE-023
**Title:** macOS queue — compile, validate, and polish the authored app
**Purpose:** Take the app target from AUTHORED to PRODUCTION READY: generate
the Xcode project, compile, run in the simulator, validate every screen
against the live Core, then execute phases 16, 17, 19b, 20b, 21, the final
22 pass, and 23 in order (owner's Mac/Xcode/polish/QA/release prompt,
2026-08-26).
**Dependencies:** A macOS session with Xcode + xcodegen (blocker B-002).
Everything Linux-executable is done — Core is complete (212 tests green,
save v10 — the baseline **as of 2026-08-26**; see AE-025 below for the
current one) and the static integration audit below has already cleared the
known compile blockers.
**Implementation notes:**
- `cd AirlineEmpireApp && xcodegen generate`, open the project, build.
- Work the owner's phase ladder A→R in order; statuses move
  AUTHORED → COMPILED → TESTED → RUNTIME VALIDATED → PRODUCTION READY,
  never by assertion.
- Priorities P0 (crash/corruption) → P3 (polish); never polish while a
  P0/P1 is open.
- 2026-08-26 static integration audit (Linux session): all 12 app source
  files parse; every Core API the app touches was verified against the
  package by inspection (command initializers, read-model fields, enum
  case arities, catalog accessors, hardcoded content codes). Findings
  fixed: BUG-001 (Core visibility compile blocker), deprecated alert API,
  force-unwraps in RouteDetailView, per-render content/disk IO in
  NewGameView.
- 2026-08-26 continuation: BUG-002 fixed (no aircraft-assignment UI
  existed — core loop was uncloseable); TD-002 fixed (event-stream task
  cancellation); onboarding beat built to the Linux limit — Core
  `OnboardingModel` + 4 tests, Dashboard card + prefilled route sheet
  authored (PRODUCT_REVIEW Critical #2 now pending only runtime
  validation). Phase L's remaining scope: validate the beat live and
  add the evening-digest surface.
**Acceptance criteria:**
- App compiles with zero new warnings; runs in the iPhone and iPad
  simulators; new game → first route → fast-forward → save → relaunch →
  load walkthrough passes.
- Map renders the live network and flights; save/load UX honest about
  backup recovery; large-world (hundreds of aircraft/routes) stays
  responsive.
- Onboarding beat (guided first route, PLAYER_JOURNEY §1), UX polish,
  art direction, accessibility audit, UI-surface adversarial QA,
  Instruments profiling, release checklist — per the phase ladder.
**Tests:** Core suite stays green (never weakened); UI validation is
manual walkthrough + Instruments evidence recorded in docs/.
- 2026-08-26 V3 Linux-first pass: player-journey gap hunt found and fixed
  three more P1 defects (BUG-003 game-over dead end, BUG-004 rivals'
  private business in the player feed + missing administration warning,
  BUG-005 silent rejection of commands queued while running). Core gained
  an event-audience classifier and a rejection stream (decision D-011,
  additive and pure — save format still v10). New suites:
  `PlayerJourneyTests`, `EventFeedTests`, `ScreenContractTests`,
  `ContentQualityTests`. `docs/APPLE_VALIDATION.md` written as the Xcode
  handoff. Content audited (no dead SKUs; F-004 runway-ladder finding
  documented, not unilaterally changed). Offline-first re-verified.
- 2026-08-29 UI/UX forensic audit + remediation: `docs/UIUX_FORENSIC_AUDIT.md`
  is the new baseline. It found the screen set complete and the *product* thin
  — five P0s, nine P1s, 22 P2/P3s — and the list has been worked. Three more
  defects surfaced while fixing (BUG-009 tab overflow, BUG-010 a Start button
  that could only refuse, BUG-011 a chart whose zero line moved per bar), and
  five more that only a real compiler could see. Core gained `EraGate`,
  `MissionMath`, `AdvisoryModels`, month-to-date route economics and
  `Airline.livery` (save v11, D-015). 285 tests.
**Status:** LINUX SCOPE COMPLETE, AND THE COMPILE QUESTION IS ANSWERED.
`xcodebuild` runs on every dispatch (D-014) and run 33244671402 is green on
`macos-26`. What remains is genuinely device-only — rendering, gestures, size
classes, `@Observable` behaviour, scene-phase autosave, accessibility,
Instruments and signing. `docs/APPLE_VALIDATION.md` §4 and §4b are the script;
§4b lists the nine things this UI pass added to it, starting with the one that
matters most: that five tabs render as five, with no *More* item.

---

## AE-024
**Title:** Release pipeline and App Store listing (authored; Apple steps pending)
**Purpose:** Give the project a way to get a build onto a phone and a listing
onto the App Store that does not depend on anyone remembering a sequence of
manual steps — and, in the same move, answer the question this repository has
never been able to answer: does the SwiftUI app compile?
**Dependencies:** An Apple Developer account, an App Store Connect app record
and a signing certificate — none of which exist (`docs/APP_STORE_CONNECT.md`).
Everything not requiring them is done.
**Implementation notes:**
- `.github/workflows/ci.yml` — Swift 6.0.3 core build + test on Linux, the
  release tooling's own tests, listing validation, and an **`xcodebuild`
  compile of the app on macOS**, scoped by a `git diff` so a docs commit does
  not spend 10x-billed minutes. This closes B-002 for the *compile* question
  without anyone owning a Mac; it does not close rendering, gestures,
  Instruments or accessibility, which still need a device.
- `.github/workflows/ios-testflight.yml` — preflight (ubuntu) → archive,
  export, upload (macOS) → wait for processing (ubuntu). The split is a cost
  decision with a measured origin; see the file header.
- `.github/workflows/app-store-metadata.yml` — validates the listing on every
  PR that touches it; deploys it on an explicit dispatch with a typed
  confirmation. `.github/workflows/pages.yml` publishes the support and
  privacy pages Apple requires a link to.
- `scripts/asc/` — dependency-free Node: App Store Connect JWT client, build
  number resolver, preflight, listing validator, metadata push, screenshot
  upload, processing watcher, and 30 tests over the parts that can be tested
  from Linux.
- `store/` — the listing as files (en-US, en-GB, review notes), with the
  reasoning in `docs/ASO.md`.
- App-side: `PrivacyInfo.xcprivacy` (nothing collected, nothing tracked, no
  required-reason APIs — each derived from the code), an asset catalogue with
  an empty `AppIcon` slot, and a pinned bundle id, marketing version, build
  number and export-compliance declaration in `project.yml`.
**Acceptance criteria:**
- [x] Core tests, tooling tests and listing validation run in CI on Linux
- [x] Listing validated: no over-long field, no wasted keyword character, no
      third-party mark, no unresolvable URL
- [x] Every path that can be exercised without an Apple account is exercised
- [x] The macOS `app` job has produced a green compile — CI run 33213797384,
      2026-08-28, `** BUILD SUCCEEDED **` with no source changes
- [x] A build has been archived, signed and exported — run 33216345773,
      2026-08-28. The upload itself is still unproven: Apple refused that
      bundle at validation (error 90474, iPad orientations), which is fixed
- [ ] The listing has been pushed to App Store Connect — **never run**
**Blocking a submission (none of it fixable from Linux):**
1. ~~App icon~~ — **placed 2026-08-28**, 1024×1024 with no alpha, cropped out
   of a pre-rounded 1254 render (`AirlineEmpireApp/Resources/README.md`).
   Open question: whether a photographic scene reads at 60 pt (`docs/ASO.md` §6)
2. Screenshots — need a simulator and a real mid-game world (`docs/ASO.md` §5)
3. `REPLACE_ME` in `store/config.json` and `site/support.html` — the App
   Review contact, the copyright entity and the support email
4. An in-app rating prompt: deliberately not implemented, policy written in
   `docs/ASO.md` §9
**Owner's runbook:** `docs/GO_LIVE.md` — the twelve stages from here to a
released app, in dependency order, marked by who does each one.
**Status:** LINUX SCOPE COMPLETE.

---

## AE-025
**Title:** Map runtime validation
**Purpose:** The world map (MASTER PROMPT 2, `docs/MAP_ARCHITECTURE.md`) is
authored and — once CI is green — compiled. Nothing about how it *renders*
is known. This task is the list of questions only a screen can answer.
**Dependencies:** macOS + Xcode + a device or simulator (blocker B-002).
**Implementation notes:** none — this is validation, not construction. If it
finds defects they become their own tasks.
**Acceptance criteria:**
- The world reads as a world at each zoom level (world / regional / local),
  and the label layout genuinely avoids collisions on a 393pt-wide screen.
- Pan and pinch behave as one gesture; a tap selects the thing under the
  finger, aircraft before airports before routes; selection cards do not
  cover what was selected.
- A route crossing the antimeridian draws as two segments leaving and
  re-entering the edges, and its aircraft crosses without a jump (BUG-012
  is fixed and unit-tested; this is the visual confirmation).
- 60fps held at 16x on a late-game save with hundreds of live flights,
  measured in Instruments — not inferred from `ae-map-bench`, which times the
  model on Linux and says nothing about drawing (TD-003).
- Paused really stops the timeline (no CPU, no battery). Reduce Motion stops
  interpolation without stopping updates.
- VoiceOver over the canvas reads a useful summary and the current selection.
- Route health is distinguishable in greyscale and with a colour-blindness
  simulation, per the dash/weight encoding.
**Tests:** manual walkthrough + Instruments evidence recorded in `docs/`.
**Status:** BLOCKED on B-002.

---

## AE-026
**Title:** Audio and haptics listening pass
**Purpose:** The audio system (MASTER PROMPT 3, `docs/AUDIO_ARCHITECTURE.md`)
is tested as policy and compiled as code. Nobody has heard a single sound.
This is the list of questions only ears and a device can answer.
**Dependencies:** macOS + Xcode + a physical device (blocker B-002). A
simulator answers most of the audio questions but **not** the haptic ones.
**Implementation notes:** none — this is validation. Defects it finds become
their own tasks. `docs/AUDIO_ASSET_MANIFEST.md` §4 is the brief for anything that
needs re-voicing rather than fixing.
**Acceptance criteria:**
- Every one of the 52 non-ambience cues triggered at least once, audibly
  (`AudioCue` has 54 cases; the other two are the looping ambience beds, which
  are not triggered but held), with the palette
  judged as a set rather than one sound at a time: does it sound like one
  product, and does it sound expensive?
- The loudness hierarchy holds by ear, not only by peak measurement — a tap
  must disappear next to an era change.
- A tap's sound arrives with the tap. Latency on a pooled `AVAudioPlayerNode`
  is the first thing that would make this feel cheap.
- 16x on a large save: the flurries carry a busy minute and nothing spams.
- BUG-013 confirmed on device: save a flying airline, quit, load — silence,
  not four first-time sounds.
- Background and foreground: audio stops, the route is released, nothing is
  left sounding, and it comes back.
- Playing next to a podcast: the game mixes and never interrupts. Silent
  switch silences it.
- Haptics read as weight rather than noise across an hour, and turning them
  off genuinely stops all of them (the regression BUG-014 fixed).
- Ambience on for an hour without becoming irritating — the test TD-007
  expects it to fail.
- Instruments: no player-node churn, no growth in audio memory over a long
  session, no CPU cost while muted.

**Added by AE-AUDIO-01** — the continuous layer, none of which has been heard:
- Every music transition heard at least once: menu → planning → operating →
  crisis and back. The crossfade must sound like a crossfade, not a cut and
  not a dip (BUG-018 was fixed blind; this is where it is confirmed).
- The four beds judged for an hour each. TD-009 expects them to be the first
  thing a composer replaces.
- The ambience response curves tuned against a real speaker (TD-010): the
  three zoom levels, saturation at 24 airborne, the pause thinning and the
  solvency recession are all plausible-on-paper numbers.
- Growth actually reads as *richer and not louder* — the property the whole
  design rests on, and the one only ears can confirm.
- Mute everything, then unmute: the mix the player built comes back.
**Tests:** manual listening + Instruments evidence recorded in `docs/`.
**Status:** BLOCKED on B-002.

---

## AE-027
**Title:** Density and hierarchy pass on the management screens
**Purpose:** The moment-to-moment audit (`docs/UIUX_FORENSIC_AUDIT.md` §18)
found ten issues that are redesign rather than defect — empty states that are
structurally present and semantically blank, rows that read as spreadsheet
lines, a hub that is four cards and space. They are listed there as D-01
through D-10.
**Dependencies:** Best done where the result can be seen (blocker B-002), and
after AE-025/AE-026 have put eyes on the map and ears on the audio.
**Implementation notes:** §18 of MASTER PROMPT AE-AUDIO-01 is explicit that
these must not be redesigned blindly, which is why they were recorded rather
than done. Two of the ten (D-06, D-08) are closer to defects than to taste and
could go first.
**Acceptance criteria:**
- Finance reads as a screen with nothing *yet* rather than a screen that is
  broken, in all four of its empty cards.
- A statement is scannable: revenue and cost are visually distinct, and the
  largest lines are findable without reading all seventeen.
- A brand-new route does not present as three warnings.
- The ops feed inserts rows rather than re-binding all of them.
- The World hub shows something live, not only links to it.
**Tests:** Core read-model tests where a finding turns out to need one;
otherwise a walkthrough on a device.
**Status:** OPEN.

---

## Backlog (do not start before AE-023 clears)

- **AE-015** — Revenue-management fare buckets (docs/EXPANSION_ROADMAP.md).
- **Hub connections** — first content update (decision D-010).
- **AI market-entry lever** — post-playtest (BALANCING F-001).
- Everything else: `docs/EXPANSION_ROADMAP.md`, `tasks/POST_LAUNCH.md`.

---

## AE-028 — UI/UX polish, density, design system (MASTER PROMPT 4)
**Status:** IN PROGRESS 2026-08-30. Foundation complete; screen-by-screen
rework continuing.

**Done:**

*Design system*
- `AEType` — twelve type roles, replacing "pick a system size and hope"
  (`docs/DESIGN_SYSTEM.md` §2).
- `AEPanel` / `AEMetric` / `AECompactMetric` / `AEMetricStrip` — containers
  below a card, so a screen is not 40 equal rounded rectangles (§3).
- `AEButtonRole` — primary / secondary / tertiary / destructive (§4), adopted
  on the three genuine primary actions.
- `Rejections` — refusals answer what happened, why, and what to do next (§8).

*Core read models*
- `NetworkSummary` + `FleetSummary`, with tests holding each against the
  per-row models it summarises (§5). 17 new tests this phase, 381 total.
- `RouteVerdict` + `Vocab.routeVerdict` — Route Detail says *why* a route earns
  or loses, attributed to the dominant term in its own recorded month, and
  stays silent when nothing stands out (§13).

*Screens*
- **§6 Home** leads with the pulse — in the air, load factor, aircraft used,
  month to date — above yesterday's digest and next week's calendar, and shows
  the live-flight number Core was already computing and no screen rendered.
- **§9/§12** Fleet and Routes boards gained summary headers fed by those models.
- **§10/§11** aircraft silhouettes in the market and detail header; new / used /
  lease as one price comparison.
- **§13 Route Detail** reordered to the decision hierarchy; operations gained
  frequency and distance.
- **§14 Route Creation** shows competition (`incumbents`), which Core computed
  and the sheet discarded.
- **§15 Finance** gained month-to-date revenue / costs / operating profit and a
  best-and-weakest-route panel.
- **§16 World** events show severity as a band.
- **§22** card fatigue: Home 6→2, Route Detail 8→4, Progression / Reputation /
  Economy 9→3.

*Bugs*
- BUG-027 live flights counted every aeroplane in the world.
- BUG-028 a save warning followed the player into the next game.
- BUG-029 / BUG-030 dead navigation links on three entry paths.
- BUG-031 derived caches keyed on the tick, so a paused player's own command
  changed nothing on screen. Found by review; older than this phase.

**Still not done:**
- The type scale reaches shared components and reworked screens only; several
  hundred call sites still name system sizes (TD-011).
- `MapModel.health`'s `.grounded` and `NetworkSummary.idleRoutes` describe one
  population through two Core functions. A test now fails if they disagree, but
  the duplication remains (TD-012).
- Nothing checks that a value-based navigation link can resolve (TD-013) —
  three instances found by hand is the argument for the script.
- §14's estimated economics: projecting revenue before an aircraft is assigned
  would be fabrication, so the inputs are shown instead.
- iPad screens are phone layouts in a wider column (§31); §18's era-scaled
  visual storytelling is untouched.
- **Nothing has been visually validated.** There is no simulator and no device
  in this environment, so every claim above is "compiles, and is tested where
  testable" — never "looks right" (TD-003, TD-006).

---

## AE-029 — Fleet and aircraft experience (MASTER PROMPT 5)

### Done

**Assignment (§23, §24)** — `AssignmentEligibility` in Core, mirroring
`AssignAircraftToRouteCommand.validate` beside the validator, used by both
pickers. Ineligible pairings shown with their reason. Fit notes derived from
real data or omitted. BUG-032.

**Refusals (§24)** — three dead mappings fixed, `progression.lockedCategory`
and four fleet codes added, `RejectionCodeContractTests` pins each string
against a real command. BUG-033.

**Market and detail (§10, §11, §21)** — `AircraftRole` and
`SeatEfficiencyBand`; the raw burn-per-seat figure replaced by a band against
the catalog's best, on both the market card and the detail header.

**Fleet at scale (§17, §37)** — `FleetFilter` in Core, tested for partitioning
the fleet; bar appears past eight aircraft; empty results offer the way back.

**Content audit (§38, §39)** — measured, documented, pinned, not rebalanced.
`docs/AIRCRAFT.md` corrected.

**Docs (§49)** — `docs/AIRCRAFT_UX.md`, `docs/AIRCRAFT_ASSET_BIBLE.md`.

### Still not done

- **§31 "Show on map"** — the map exposes no focus API at all. There is no
  camera to ask; adding one is real work, not wiring, and it is the single
  most valuable remaining item because it closes the last navigation loop.
- **§14 acquisition moment** — no confirmation using the artwork. The sheet
  dismisses and the feed announces it.
- **§26 aircraft-level profitability** — Core attributes economics to routes,
  not airframes. Splitting a route's P&L across the aeroplanes that flew it
  would be an invented allocation, so route economics are shown instead.
- **§18 grouping** — filtering shipped; grouping did not. Filters answered the
  scale problem and grouping would have been a second control competing with
  them for the same row.
- **§22 registrations** — Core has no player-facing aircraft identifier and
  §22 says not to add a persisted one for decoration. Not added.
- **TD-014/TD-015** — artwork does not distinguish within a class, and the
  fleet row still uses an SF Symbol rather than the silhouette. Both need a
  device to judge.

---

## AE-031 — The app runs (MASTER PROMPT: premium game feel)

### Done
- `AirlineEmpireUITests`: first target that runs the app. Launch, found an
  airline, all five tabs, market reachable. 3 tests.
- CI boots a real simulator (resolved at runtime, not hardcoded), keeps the
  result bundle, and prints downscaled screenshots into the job log.
- BUG-035 found by screenshot, root-caused, fixed, re-confirmed by screenshot.
- `docs/UI_FULL_AUDIT.md` — first audit here written against screens, with
  every finding marked observed / asserted / read.

### Next, in order
1. **Dark appearance.** The app has been seen only in light. One line in the
   UI test. Highest-value next observation, because the design system is
   written about an appearance nobody has verified exists.
2. **Frame assertions** (TD-019) so BUG-035's class fails CI rather than
   waiting for someone to look.
3. **Extend the journey**: buy an aircraft, open a route, assign it. That is
   where BUG-032 lived and it is still undriven.
4. Home, Map, Finance, World — observe, then audit.

## AE-034 — Map performance (2026-08-31)

### Done
- Baseline measured (run 84), P0 fixes landed, after measured (run 85):
  drag avg −32/−48 %, churn −66 %, hops −77 %, worst frame now the one-time
  map-open build. `docs/MAP_P0_PERFORMANCE_REPORT.md` is the evidence.
- Runtime audits written: `docs/PLAYER_JOURNEY_RUNTIME_AUDIT.md`,
  `docs/GAME_EXPERIENCE_PRIORITY.md` (ranked EXP backlog).

### Next, in order
1. Verify on next CI run: MAP-CACHE counters (regex fixed) and the lease
   aim correction (BUG-041).
2. Counter assertions from that run's evidence (TD-024).
3. EXP-01/EXP-02 (post-checklist direction on Home; summary strips) — the
   two P2s a player meets in their first session.
4. Game-feel moments (first revenue, route draw-in, assignment) — designs
   in `docs/GAME_EXPERIENCE_PRIORITY.md`, each on the settle/celebration
   machinery, never per-frame.
