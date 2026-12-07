# Airline Empire — Decision Log

Architectural and project decisions. Every entry records context, decision,
status, and consequences. Decisions are only changed by a new entry that
supersedes the old one.

---

## D-001 — Adopt the phased master plan as the project constitution
**Date:** 2026-08-25 · **Status:** ACCEPTED · **Phase:** 0
**Context:** Greenfield repository; the owner supplied a complete 25-phase
agentic development plan.
**Decision:** The phase order, universal agent rules, task format, and
Definition of Done from the master plan are binding. Phases run sequentially;
`/tasks/CURRENT_PHASE.md` is the single source of truth for what is active.
**Consequences:** No implementation before architecture (Phase 1) and design
(Phase 2) exist. No phase is skipped or merged without an explicit decision
entry.

---

## D-002 — Core SwiftPM package + thin iOS app shell
**Date:** 2026-08-25 · **Status:** PROPOSED (ratify in Phase 1) · **Phase:** 0
**Context:** The agent environment is Linux (no Xcode ever; Swift installable
only after a network-policy change). The master plan mandates
simulation/UI separation and tests after every meaningful change.
**Decision (proposed):** All game logic (simulation, economy, world, fleet,
AI, events, progression, persistence) lives in a Foundation-only SwiftPM
package `AirlineEmpireCore`, testable via `swift test` on Linux and macOS.
The iOS app (`AirlineEmpire`) is a thin SwiftUI/SpriteKit shell consuming the
package, validated on macOS.
**Consequences:** Simulation/UI separation is compiler-enforced; phases 3–13
and 18 stay fully testable in agent sessions; UI phases (14–17, 20–21, 23)
need macOS validation.

---

## D-003 — No backend, offline-first (reaffirmed)
**Date:** 2026-08-25 · **Status:** ACCEPTED · **Phase:** 0
**Context:** Master plan requirement.
**Decision:** No server, no account, no runtime network dependency. Analytics,
saves, and content are all local. A backend is only considered if a future
requirement absolutely demands one, via a new decision entry.
**Consequences:** All content ships as local data assets; persistence is
on-device with versioning and migration (Phase 13).

---

## D-004 — Save-format versioning starts with the first serialized byte
**Date:** 2026-08-25 · **Status:** ACCEPTED · **Phase:** 0
**Context:** Phases 3–12 all touch serializable state before the full save
system lands in Phase 13; retrofitting versioning is a known failure mode.
**Decision:** Every serialized structure carries a format version from its
first implementation in Phase 3. Migration infrastructure arrives in
Phase 13, but no unversioned save data is ever written.
**Consequences:** Slight upfront cost per model; eliminates a whole class of
save-compatibility breakage across the implementation phases.

---

## D-002 (update) — RATIFIED in Phase 1
**Date:** 2026-08-25 · **Status:** ACCEPTED · **Phase:** 1
The Core-package/app-shell split is ratified as designed. See
`docs/ARCHITECTURE.md` §2.

---

## D-005 — Single value-type GameState; command/tick-only mutation
**Date:** 2026-08-25 · **Status:** ACCEPTED · **Phase:** 1
**Context:** Need determinism, cheap snapshots, trivial whole-world saves,
and a hard wall between UI and simulation.
**Decision:** All authoritative state is one `Codable` value type mutated
only by validated commands and the ordered tick pipeline. Events are outputs.
AI uses the same command set as the player.
**Consequences:** Replayability and save-safety by construction; systems are
stateless values; UI holds snapshots only. See ARCHITECTURE.md §3.

---

## D-006 — Integer time and money; deterministic rounding choke point
**Date:** 2026-08-25 · **Status:** ACCEPTED · **Phase:** 1
**Decision:** `SimTime` = Int64 game-minutes; `Money` = Int64 cents; one
documented rounding rule where Double math enters the ledger. Stable FNV-1a
hashing for anything persisted/deterministic (never `hashValue`).
**Consequences:** No float drift in balances; cross-device determinism.

---

## D-007 — Fixed 15-minute tick, cadenced systems, aggregate passengers
**Date:** 2026-08-25 · **Status:** ACCEPTED · **Phase:** 1
**Decision:** Base tick 15 game-minutes (96/day); systems run per-tick,
hourly, daily, weekly, or monthly per a fixed documented pipeline order;
passengers/staff/maintenance tasks are aggregates, not entities.
**Consequences:** Late-game scale fits mobile budgets; changing tick size or
pipeline order requires a decision entry + save migration.

---

## D-008 — Single simulation actor; snapshot-based UI delivery
**Date:** 2026-08-25 · **Status:** ACCEPTED · **Phase:** 1
**Decision:** One actor owns the engine; `GameSession` is the only public
façade (snapshots + events out, commands in). No locks in game logic.
**Consequences:** No data races by construction under Swift 6 strict
concurrency; UI can never observe torn state.

---

## D-009 — Linux Swift toolchain via GitHub mirror (B-001 resolved)
**Date:** 2026-08-25 · **Status:** ACCEPTED · **Phase:** 1
**Context:** Network policy blocks download.swift.org; agent sessions need
`swift build`/`swift test` (blocker B-001).
**Decision:** Install Swift 6.0.3 from the SwiftWasm GitHub release mirror
(official 6.0.3 compiler + wasm cross target; native linux host toolchain is
standard). `scripts/setup-linux-toolchain.sh` automates it; verified working
end-to-end (build+link+Swift Testing) on Ubuntu 24.04 in-session.
**Consequences:** Phases 3+ are unblocked in the Linux agent environment.
iOS app targets still require macOS (B-002 stands, by nature). Owner may
still allowlist swift.org for the official tarball; the script would then be
pointed there — cosmetic change.

---

## D-010 — v1.0 scope trims recorded at product review
**Date:** 2026-08-25 · **Status:** ACCEPTED · **Phase:** 22
**Context:** Current-scope audit (docs/PRODUCT_REVIEW.md) found three
design-doc promises not implemented and judged against building them now.
**Decision:**
1. **Hub connections** (GAME_DESIGN §4.14 spill demand): descoped from
   v1.0 to the first content update. Rationale: the mid-game hub beat
   deserves validated UI to land on; the demand-engine seam (a spill term
   in the pool split) is reserved and the aggregates rule keeps it cheap.
2. **Command-replay tooling** (SIMULATION_ARCHITECTURE §2 command log):
   determinism is guaranteed and continuously verified by dual-run hashes
   and save/continue equality; a replay log is QA tooling, built when QA
   needs it. Doc amended by this entry.
3. **LocalAnalytics service** (ARCHITECTURE §8): superseded by statement
   series + route monthly economics, which already feed every planned
   chart. Doc amended by this entry.
**Consequences:** v1.0 ships point-to-point networks; PRODUCT_REVIEW.md
carries these as tracked items, not silent gaps. Scenario/difficulty
presets — the other High finding — were implemented in this phase instead
of deferred (content-driven Founder/Entrepreneur/Magnate).

---

## D-011 — Event audience and rejection delivery belong in Core
**Date:** 2026-08-26 · **Status:** ACCEPTED · **Phase:** AE-023 (Linux)
**Context:** Two P1 defects (BUG-004, BUG-005) both stem from information
that exists inside Core never reaching the player. Core is protected by
default, so each change is justified against the eight-point test:

1. **Problem reproduced.** BUG-004: `statementClosed` is emitted for every
   airline, so the player's feed carried rivals' books; and
   `airlineEnteredAdministration` rendered nothing. BUG-005: a command
   queued while running is rejected into `engine.lastCommandResults`,
   which the next `advance` chunk clears — the rejection is destroyed
   before any caller can see it.
2. **Why Core, not App.** Event payloads carry entity IDs, not owners
   (`aircraftDelivered(id:)`), so deciding whose business an event is
   requires resolving ownership against state — domain knowledge the view
   layer must not compute (ARCHITECTURE §3). And `GameSession` is the only
   façade across the actor boundary (D-008); the App cannot observe
   per-chunk engine results without reaching past it, which the
   architecture forbids. Both fixes are *outbound delivery* of facts Core
   already computes.
3. **Invariants affected: none.** Commands, systems, tick order, state
   mutation and event emission are untouched. The additions are one pure
   `GameState` extension (reads only) and two publish-time hooks.
4. **Tests.** `EventFeedTests` — 6 new tests covering ownership
   resolution, rival privacy, public-fate visibility, kernel-chatter
   suppression, live filtered subscription, and rejection delivery.
5. **Determinism.** No RNG, no state writes, no ordering change;
   `stateHash` is unaffected. Dual-run and save/continue tests still pass.
6. **Save compatibility.** No persisted state added; format stays **v10**.
   No migration.
7. **Performance.** Classification runs per delivered event only when a
   subscriber exists; rejection publishing iterates a per-chunk array that
   is empty in the normal case. Bench unchanged (3.05 s at 200×200).

**Decision:** Add `GameState.subjectAirline(of:)` / `isFeedEvent(_:for:)`
(`Session/EventFeed.swift`), `GameSession.events(playerFeedOnly:)`, and
`GameSession.rejections()`. `events()` keeps its existing semantics by
default so no caller or test changes meaning.
**Consequences:** The App can present an honest feed and report queued
failures without duplicating domain logic. Future event kinds must be
classified in `subjectAirline(of:)` — the switch is exhaustive, so the
compiler enforces it.

---

## D-012 — The store listing is versioned content, not a web form
**Date:** 2026-08-28 · **Status:** ACCEPTED · **Phase:** 23 (prepared early)
**Context:** An App Store listing — name, subtitle, keywords, description,
screenshots — is normally edited in App Store Connect's web UI, where it has
no history, no review and no way back. It is also the surface that decides
whether anyone ever installs the game.
**Decision:** `store/` is the source of truth: one text file per field, one
directory per locale, plus a `config.json` for the non-localised settings.
App Store Connect is a deployment target, written to by
`scripts/asc/push-metadata.mjs`. A validator enforces Apple's limits and this
project's rules offline, on every pull request.
**Consequences:** Listing changes are diffed and reviewed like code, and
reverting a commit restores the previous listing exactly. The cost is a second
place the listing exists: an edit made directly in App Store Connect will be
overwritten by the next push, and that is the intended direction of travel.
The layout matches fastlane `deliver`'s so the tooling can be replaced without
moving any copy.

---

## D-013 — Node for the release tooling, in a Swift repository
**Date:** 2026-08-28 · **Status:** ACCEPTED · **Phase:** 23 (prepared early)
**Context:** The release path needs an App Store Connect API client: an ES256
JWT and a dozen REST calls, running before and after the compile, on Linux and
macOS runners. Master plan rule 6 forbids unnecessary dependencies.
**Decision:** `scripts/asc/` is dependency-free Node — no packages, no
`package.json`, no lockfile — and ships in nothing. Swift was the natural
choice and is the wrong one: building a helper binary on every runner costs
more than the helper saves, and the tooling must run at points where the app
cannot be built at all. Ruby (fastlane) would add a toolchain and a Gemfile for
the same REST calls; bash would mean hand-converting OpenSSL's DER signature
into the raw r||s pair JWS requires.
**Consequences:** Node is now required to work on the release path, and it is
preinstalled on every GitHub runner. The crypto is covered by tests that verify
a real signature (`scripts/asc/selftest.mjs`), because the failure mode — a
DER-encoded signature — produces a well-formed token that Apple answers with a
bare 401.

---

## D-014 — CI compiles the iOS app on a macOS runner
**Date:** 2026-08-28 · **Status:** ACCEPTED · **Phase:** 23 (prepared early)
**Context:** Blocker B-002 has stood since Phase 14: `AirlineEmpireApp` is
authored, parsed and structurally validated, and has never been compiled,
because no session has had macOS. Every Apple-layer claim in the project is
qualified by that.
**Decision:** `.github/workflows/ci.yml` runs `xcodegen generate` and
`xcodebuild build` on a `macos-26` runner, scoped by a `git diff` to commits
that touch the app, the core or the workflow itself.
**Consequences:** The compile question is answerable by anyone who can push a
branch, and a regression in the app shell is caught by the machine rather than
by the first macOS session. It does **not** close B-002: rendering, gestures,
`@Observable` behaviour, scene-phase autosave, accessibility, Instruments and
signing still need a device and a person, and `docs/APPLE_VALIDATION.md`
remains the list. macOS minutes bill at ten times ubuntu ones, which is why
the job is scoped rather than unconditional.



---

## D-015 — Save format v11 for airline livery
**Date:** 2026-08-29 · **Status:** ACCEPTED · **Phase:** UI/UX remediation
**Context:** `GAME_DESIGN` §4.1 lists livery colour among the first decisions
a player makes, and the client never had it (UIUX_FORENSIC_AUDIT UI-026). It
was deferred once on the grounds that it is airline *state*, not a UI
preference, and therefore costs a format bump. The alternative — storing the
colour app-side in `UserDefaults` — was rejected: a rival's livery has to be as
real as the player's for the map to use it, and a colour that does not travel
with the save is not identity, it is a setting.
**Decision:** `Airline.livery: Livery` (a closed, named palette rather than a
free colour, so the map can promise carriers stay distinguishable and so the
save encodes a name rather than a colour space). Format goes to **v11** with
`MigrationV10AddLivery` in the shipping chain.
**Consequences:** v10 is the format TestFlight 1.0.0 wrote to a real phone, so
this is the first migration here that runs on data the project did not create.
It is tested for what would actually cost a player their game rather than for
decodability: every airline, balance, route and aircraft intact; the player
keeps their colour; rivals are assigned over `airlines.keys.sorted()` so the
world does not repaint itself on each load; the step is idempotent; and a
120-day run is bit-identical whichever livery it was played in — the field is
identity, and a test says so rather than a comment. Nine tests
(`LiveryMigrationTests`). The map now draws each carrier in its own colours,
which is the first time a rival on that screen has been distinguishable from
any other rival.

## D-016 — Free-to-start with one Pro entitlement, sold three ways
**Date:** 2026-09-06 · **Status:** ACCEPTED · **Phase:** AE-045
**Context:** The game was designed, documented and listed as a paid app with
no in-app purchases (`GAME_DESIGN` §7, `ASO` §2). A paid game converts once,
at the store page, from six screenshots — and a deep management simulation is
the hardest possible thing to sell that way. RevenueCat's *State of
Subscription Apps 2026* (115,000 apps): games' median install-to-paid is 1.0%,
download-to-trial 4.4%, weekly is 82% of every subscription plan sold against
13% annual, and 81.5% of trials start on day zero. Lifetime is ~9.6% of plans
in games, four times the cross-category average — which is the market pricing
in the other number in that report, a median $11.22 of revenue per payer over
a full year.
**Decision:** Free to start. One entitlement, **Pro**, granted identically by
a weekly subscription ($8.99, $0.99 first week), a yearly ($39.99) or a
one-time Lifetime ($49.99). Weekly leads and is pre-selected; Lifetime exists
to catch the payer who would otherwise churn in three weeks and ask for a
refund. The free tier is the whole simulation through the Regional era, on
Founder, across the twenty airports nearest home, with one save.
**Alternatives rejected:** *Weekly only* — maximises revenue per payer and
maximises refunds, one-star reviews and 3.1.2 exposure, with no ceiling-buyer
capture. *Monthly/yearly/lifetime with a free trial* — safest with reviewers,
but the games data says weekly converts several times better and this product
needs the revenue more than it needs the comfort. *A one-era free tier* — walls
the player during the tutorial, before the game has made its case.
**Consequences:** The listing, the ASO doc and the design bible's non-goals
all asserted "no in-app purchases" and are rewritten. The era ceiling stops
the *clock*, not the simulation, so no save-format change and no new field in
a file 253 deterministic tests depend on. The no-pay-for-power rule is
preserved and now stated more strongly than before: which aircraft a player
may buy is decided by the era their airline earned, identically for free and
paying players. The accepted risk is guideline 3.1.2 "ongoing value" — an
offline single-player game selling a permanent unlock by subscription is the
textbook rejection shape; the Lifetime non-consumable and complete disclosure
are the mitigations, and `MONETIZATION.md` §5.2 records the fallback if App
Review pushes back. 30 Core tests; nothing about the *screen* is proven yet
(`APPLE_VALIDATION.md` §5).

## D-017 — Hub buildings take game days; hangar and crew base; prices from payback
**Date:** 2026-10-10 · **Status:** ACCEPTED · **Phase:** Hub 1.1, step 2 (`docs/HUB_PROGRESSION_PLAN.md`)
**Context:** The owner accepted the plan's recommendations: Phase A (the
progression frame), then the maintenance hangar and the crew base; every
building takes game days, the lounge and depot included; everything up to the
Regional era free; no paid speed-ups. The plan's prices were proposals "the
balance battery tunes before shipping", against its own bar of an 18–36 month
payback at a typical hub. Measured, the proposals miss that bar badly:
`AirportFacilitiesTests.economyScaleBaseline` shows a lounge plus depot at the
proposed ×5 upkeep losing $75k a month on its own forecast at an eight-route
hub, and an $8M hangar returns about $0.7M a year for ten aircraft — less than
its $1.4M upkeep, so it never pays back.
**Decision:**
- Ordering pays now and opens at the start of a later day: lounge and depot
  7 then 14 days a level, hangar 30 then 60, crew base 21. One build at a time
  per building; scaling back is immediate, never refunded, and waits while
  that building is under construction. Upkeep starts on opening.
- **Maintenance hangar** (Regional era, levels 1–2): aircraft on routes
  through the airport check in 2 days, then 1 day, instead of 3, and pay 20 %
  then 35 % less for the check. **Crew base** (Regional era, one level):
  routes touching it fly 05:00–01:00 instead of 06:00–24:00 and pay 10 % less
  for crews.
- **Prices tuned to the payback bar:** lounge $750k a level, $15k a month;
  depot $500k, $10k a month; hangar $2.5M a level, $40k then $70k a month;
  crew base $2.5M, $60k a month. At ten aircraft the hangar pays back in about
  32 months; at five it does not, and its card says so in aircraft-days and
  check dollars. The crew base pays back on crew savings alone at about eight
  aircraft, sooner wherever the longer day fits a rotation.
- **Hub status** — Station, Base, Main base — is earned, recorded and never
  lost. Base: the home airport, or three aircraft flying here and one building.
  Main base: a hangar and a crew base open. Hub, Gateway and Flagship come with
  the National-era buildings.
- Fixed with it (plan §10): the scheduler plans with the turnaround flight
  operations uses, so *Efficient Turnarounds* adds rotations; an aircraft whose
  wear sends it for a check today gets no flights, and one whose check ends
  today flies — checks no longer cancel a day of legs.
- Save format v15: the new fields decode as absent from v14; the bump makes an
  older build refuse a save that may hold the new events and record entries.
**Alternatives rejected:** *Ship the plan's prices* — fails the plan's own
payback test and teaches players the buildings are traps. *Keep instant
building for the lounge and depot* — two feels of the same act.
**Consequences:** Faster-than-planned payback is the risk to watch; the
balance battery should run with buildings once AI investment exists. The
terminal-congestion pressure, the lounge feeding comfort reputation and Game
Center re-pointing stay undecided and unchanged.


## D-018 — Owner decisions delegated to a three-lens jury (7 Dec 2026)

**Context:** The owner handed every open decision to Claude ("du gör alla
besluten"). Three independent jurors voted on each one: player and game design,
business and App Store, engineering risk. Majority wins; ties go to the lower
risk.
**Decisions:**
- **Switch to Lifetime row (MON-10): keep.** 3–0. A weekly subscriber otherwise
  has no way to Lifetime; the caption says the subscription keeps renewing.
- **iPad adaptable tab view (SHELL-07): adopt, keeping the airline name in the
  sidebar header, in the same release as the Xcode 27.1 switch.** 2–1 (business
  wanted to wait). The iPad screenshots are re-shot in that round anyway.
- **Phase D + E (`claude/hub-phase-d-e`): merge next, rebased on the audit fixes,
  and shipped in a release of its own.** 3–0. Save v18 cannot be opened by older
  builds, so it never shares a release with other risk.
- **Terminal congestion (plan §9.5): no, not now.** 2–1. A penalty for everyone
  whose cure sits in Pro eras reads as a nerf to sell the fix.
- **Lounge feeds comfort reputation (§9.7): yes, after D + E.** 3–0. **Done**
  (branch `claude/lounge-comfort`): seat-weighted route lounge comfort lifts
  the comfort target by at most 5 points (`loungeComfortReputationCap`),
  quoted on the Passenger Experience and station cards.
- **Game Center hub achievements (§9.8): keep hub moments in-game.** 3–0. The 17
  live achievements already total 1,000 points.
- **Xcode 27.1: with the next release, never in the same release as D + E.** 3–0.
- **Plan §10 findings:** already fixed on main (D-017). **Done:** regression
  tests in `PlanFindingsRegressionTests`; §10 struck as resolved.
**Release order:** the 6 Dec audit fixes (Xcode 26.6) → Xcode 27.1 + SHELL-07 +
iPhone Duo screenshots → Phase D + E alone → lounge comfort. Uploads and App
Review submissions stay with the owner.

**Amendment, 7 Dec 2026:** releases 2 and 3 swap. On the `xcode-27` preview image
the iOS 27.1 runtime accepts only the iPhone Duo, the map double-tap test fails on
iOS 27.2, the Duo lane loses the app, and an older build cannot launch there
(PR #59). Phase D + E therefore ships first on Xcode 26.6; the 27.1 switch with
SHELL-07 waits for the image to leave preview, well before the April 2027 Duo
screenshot requirement.
