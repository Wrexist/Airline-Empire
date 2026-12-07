# Airline Empire — Technical Debt Register

Known debt, tracked honestly. Nothing here is "acceptable"; each item carries
a resolution path.

---

## TD-001 — Agent environment cannot build or test Swift
**Severity:** ~~Critical~~ RESOLVED 2026-08-25 — Swift 6.0.3 installed via GitHub mirror (D-009); `swift test` verified. Residual: iOS app target still needs macOS (B-002, structural).
**Introduced:** Pre-existing environment condition, recorded Phase 0
(2026-08-25).
**Description:** The remote Linux agent environment has no Swift toolchain and
the network policy denies `download.swift.org`, so one cannot be installed
in-session. `xcodebuild` is impossible on Linux regardless.
**Resolution path:** Owner allowlists swift.org and adds a toolchain setup
script, or implementation phases run on macOS. Tracked as task AE-001 and
blocker B-001 in `/docs/PROJECT_AUDIT.md` §4.

---

## TD-002 — Event-stream subscription task lingers across game restarts
**Severity:** P3 (bounded leak, rare path).
**Introduced:** Phase 14 (GameController.subscribe), recorded during the
AE-023 static integration audit (2026-08-26).
**Description:** Starting a second game within one app run replaces the
`GameSession` but never terminates the previous session's event
`AsyncStream` consumer task; it idles until the old stream terminates.
One idle task per restart, no unbounded growth per session.
**Resolution path:** Hold the subscription `Task` in GameController and
cancel it before creating a new session.
**RESOLVED 2026-08-26:** GameController now stores `eventTask`, cancels
it on re-subscribe, and clears `recentEvents` so a new game never shows
the previous game's feed. Static fix (parse-checked); exercised for real
in the macOS pass like the rest of the app target.

---

*(New entries are added the moment debt is knowingly incurred, not
discovered later.)*

---

## TD-003 — The map's rendering claims are compile-deep only
**Severity:** P1 for confidence, P0 for nothing — the code may be perfect; the
point is that nobody knows.
**Introduced:** map overhaul (MASTER PROMPT 2), 2026-08-29.
**Description:** `AirlineEmpireApp/Sources/Map/` (6 files, ~2,000 lines) is a
`Canvas` renderer, a camera, a hit-tester and a chrome layer. Everything about
it that matters is a runtime property: does the projection look right at each
zoom, do labels actually avoid each other on a 393pt-wide screen, does a
`SimultaneousGesture` of drag and magnify behave, does the 30fps timeline hold
403 flights on real silicon, does `DispatchQueue.main.async` from inside the
draw closure land before the next tap. A green macOS `xcodebuild` job proves
only that it compiles. Measured performance in this repo comes from
`ae-map-bench`, which times the **model**, on Linux, on a server CPU — it says
nothing about drawing.
**Resolution path:** `docs/APPLE_VALIDATION.md` gains a map section: simulator
at each zoom level, Instruments on a large save at 16x, VoiceOver over the
canvas, Reduce Motion, and a pass on the smallest supported screen. Until
then, no claim about how the map *looks* or *performs on device* is supported.

---

## TD-004 — Hit geometry is written from inside the draw closure
**Severity:** P2 (correct in practice, unusual by construction).
**Introduced:** map overhaul, 2026-08-29.
**Description:** `MapFrame` records the points it drew and `MapScreen` writes
them into `MapHitGeometry` from inside the `Canvas` renderer, so a tap
resolves against the frame the player actually saw rather than against a
recomputed layout. This is a side effect in a draw, which is not how SwiftUI
views usually behave. It is safe for one specific reason: `MapHitGeometry` is
a plain class and deliberately *not* `@Observable`, so writing it cannot
invalidate the view that produced it — observing it would be a redraw loop at
30 frames a second. The first version routed the write through
`DispatchQueue.main.async`. That compiled (CI run 33247689097) but bought
nothing: it cost a frame of staleness and leaned on the hop landing before the
next tap, to protect against a re-entrancy that cannot happen here.
**Resolution path:** if it ever misbehaves, compute the layout once per
snapshot outside the draw and have both the renderer and the hit-tester read
that, at the cost of doing projection work the frame will redo. Not done now
because it trades a real simplification for a hypothetical bug.

---

## TD-005 — Coastlines are hand-authored, at one level of detail
**Severity:** P3 (aesthetic ceiling, not a defect).
**Introduced:** map overhaul, 2026-08-29.
**Description:** `WorldGeometry.swift` carries 631 coordinate pairs across 24
landmasses, typed by hand. It reads well at world and regional zoom and gets
visibly coarse at local zoom, where a coastline is a few long straight lines.
Adding real Natural Earth data would fix the fidelity and cost a data pipeline,
a licence note, and a dependency the project has so far refused.
**Resolution path:** if local zoom becomes a place players spend time, import
Natural Earth 110m/50m as a generated Swift source at build time (no runtime
dependency, no network), keeping the hand-authored set as the low-detail LOD.

---

## TD-006 — Nothing in the audio system has been heard
**Severity:** P1 for confidence, P0 for nothing. The policy is tested and the
code compiles; whether the game *sounds* good is entirely unknown.
**Introduced:** audio architecture, 2026-08-29.
**Description:** `AirlineEmpireApp/Sources/Audio/` is an `AVAudioEngine`
graph, a voice pool, a haptic vocabulary and a settings bridge. Everything
about it that matters to a player is a runtime property: latency on a tap,
whether eight voices are enough, whether the category trims balance, whether
ambience is tolerable for an hour, whether the haptics read as weight or as
noise, whether `.ambient` behaves as expected against a podcast, and whether
any of the 52 synthesised assets are pleasant. This environment has no speaker
and cannot run a simulator. Core's policy is covered by 22 tests and the
assets are verified by measurement — format, peak, edges, ceilings — but
measurement is not listening.
**Resolution path:** task AE-026. `docs/APPLE_VALIDATION.md` gains an audio
section: every cue triggered once on device with the palette audible, a
16x fast-forward for spam, a save/load for BUG-013, a background/foreground
cycle, and an hour with ambience on. Until then no claim about how this sounds
is supported.

---

## TD-007 — The ambience beds are the weakest assets and the likeliest to be wrong
**Severity:** P3 (a setting that is off by default).
**Introduced:** audio architecture, 2026-08-29.
**Description:** `ambience_operations` and `ambience_world` are filtered noise
with a slow amplitude swell, crossfaded to loop seamlessly. A convincing
operations-room bed is a field-recording problem rather than a synthesis one,
and eight seconds of shaped noise is very likely to read as hiss rather than
as a place. They are off by default partly for the reason given in
`docs/AUDIO_ARCHITECTURE.md` §7 and partly because of this.
**Resolution path:** replace with recorded or professionally designed beds to
the brief in `docs/AUDIO_ASSET_MANIFEST.md` §4, or cut the feature. Cutting is a
legitimate outcome: the game is designed to be complete with ambience
disabled, and a bad bed is worse than none.

---

## TD-008 — There is no music, and the state machine for it is unbuilt
**Severity:** P3.
**Introduced:** audio architecture, 2026-08-29.
**Status: RESOLVED** by AE-AUDIO-01, later the same day. The selector this
entry called unwritten is `MusicDirector` in Core — five states derived from
speed, `SolvencyModel.stage` and whether a milestone is celebrating — driven
by `Feedback.applyMusic` with equal-power crossfades, and the `Music` toggle
and volume are in Settings.

Only the first half of the original complaint survives, and it has its own
entry: the four beds that exist are generated drones rather than a composed
score (TD-009). This entry is kept rather than deleted because the reasoning
it recorded — that a mediocre loop is worse than silence — is the reason the
milestone state deliberately has no track of its own.

---

## TD-009 — The music beds are drones, not a score
**Severity:** P3 (a deliberate ceiling, recorded so it is not mistaken for an
attempt that fell short).
**Introduced:** AE-AUDIO-01, 2026-08-29.
**Description:** four sustained pads ship — menu, planning, operating, crisis.
Each is two or three voices from the game's pitch set slowly detuning against
each other over a low noise floor. There is no melody, no rhythm, no chord
change and no development. That was chosen rather than attempted: a pad can be
made tolerable for an hour by construction, and a tune either develops (and
competes with the strategy) or repeats (and an hour of route planning becomes
an hour of the same eight bars). What ships is therefore the *floor* of what
music can be here, not an approximation of a score.
**Resolution path:** commission four tracks against `docs/AUDIO_ASSET_MANIFEST.md`
§5, which also lists two optional additions the state machine can already
carry. The states, crossfades, ducking and settings are built — adding a track
is dropping in a file with the right name.

---

## TD-010 — The soundscape's response curves are guesses
**Severity:** P2 (correct in structure, unvalidated in value).
**Introduced:** AE-AUDIO-01, 2026-08-29.
**Description:** `AmbienceDirector` is tested for its *properties* — that
growth moves movement and not level, that pause thins activity, that 16x is
not busier than 4x, that no combination exceeds full. Those hold. What is not
established is whether the specific numbers are right: 0.22/0.45/0.62 for the
three zoom levels, saturation at 24 airborne aircraft, ×0.15 for pause, ×0.75
for solvency danger. They were chosen to satisfy the properties and to sound
plausible on paper. Nobody has heard any of them, and the honest expectation is
that several will be wrong by a factor that only becomes obvious with a
speaker.
**Resolution path:** task AE-026. The numbers are all constants in one function
and are meant to be tuned there; the tests assert relationships rather than
values precisely so that tuning does not break them.

---

## TD-011 — The type scale exists; most call sites have not adopted it
**Severity:** P3 (a half-migrated token set is still better than none, but it
is not yet the single source of truth it claims to be).
**Introduced:** AE-028, 2026-08-30.
**Description:** `AEType` names eleven roles and the shared components
(`StatTile`, `AESectionHeader`, `AEBadge`, `AECompactMetric`, the button
styles) use it. Several hundred `.font(...)` call sites in feature screens
still name system sizes directly, so "restyle every metric label" remains only
partly a change one can make.
**Why it was not finished in one pass:** a mechanical sweep would have to guess
which `.caption` is a metric label, which is supporting prose and which is a
timestamp — they are indistinguishable at the call site, which is the whole
reason the tokens exist. Guessing wrong changes the proportions of every
screen, and there is no simulator here to look at the result. Converting a
screen at a time, while reworking it, is slower and correct.
**Resolution path:** convert with each screen's rework. The count of raw
`.font(` calls in `AirlineEmpireApp/Sources` is the progress metric; it was 291
when the scale was introduced.

---

## TD-012 — The summary read models are not wired into every screen that wants them
**Severity:** P3.
**Introduced:** AE-028, 2026-08-30.
**Description:** `NetworkSummary` and `FleetSummary` back Home's pulse, the
Fleet board header, the Routes board header and Finance's operating strip. What
remains is subtler than "the view does its own maths": the map's overlay hints
count `MapModel`'s *per-route health classification*, which is Core-computed, so
those views are counting Core's answers rather than inventing their own. That is
architecturally fine, and an earlier draft of this entry overstated it.

The real risk is narrower and was worth pinning down. `MapModel.health(of:)`
returns `.grounded` for `assignedAircraft.isEmpty`, and
`NetworkSummary.idleRoutes` counts exactly that population. Two Core functions,
one meaning, nothing connecting them — so the map's "N of your routes have no
aircraft" and the Routes board's "no aircraft: N" were two independent answers
to one question, free to drift the moment either definition was edited, with a
player having no way to tell which was wrong.

**Partly resolved 2026-08-30.** `SummaryModelTests.groundedAgreesWithIdle`
grounds a route and asserts the two agree; sabotaging either definition fails it
on both assertions. That is deliberately the cheap half — a test rather than a
refactor of view code nobody can see rendered. The duplication still exists; it
can no longer drift silently.
**Resolution path:** when the map chrome is next touched with a device
available, have the hints read the summary directly.

---

## TD-013 — Nothing checks that a value-based navigation link can resolve
**Severity:** P2 (three occurrences already: BUG-029, BUG-030 twice).
**Introduced:** pre-existing; named 2026-08-30.
**Description:** SwiftUI resolves `NavigationLink(value:)` against the
`navigationDestination`s declared by its host stack. A link whose type nothing
declares is silently inert — no warning, no crash, nothing visible in the file
that contains the link, and nothing a compile or a parse can catch. A shared
content view that gains a link therefore breaks every host that has not been
updated, and the breakage is invisible until somebody taps it.

Three have been found by hand so far. The audit that finds them is mechanical:
collect every `NavigationLink(value:)` and the type of its value, collect every
`navigationDestination(for:)`, and confirm each link type is declared by every
stack that can host that view.
**Resolution path:** a script in `scripts/` doing exactly that, wired into the
"App symbols resolve" CI job that already parses these files for AE types. The
hard part is the host graph — which stacks can push which views — so a first
version could simply require that any file containing a value link also
declares that type, or is documented as always hosted.


---

## TD-014 — Five aircraft types share one silhouette at one scale
**Severity:** P3.
**Introduced:** pre-existing; named 2026-08-30 while writing
`docs/AIRCRAFT_ASSET_BIBLE.md`.
**Description:** `AircraftCategory` has six cases; `AircraftSilhouette` draws
four planforms. `narrowbody` and `largeNarrowbody` share a shape *and* a scale,
as do `widebody` and `largeWidebody`. On the map that is correct — the
difference is 40 seats, which has no silhouette. In the market and on the
detail hero there is room to tell them apart and nothing does, so a player
comparing an MR180 against an MR220 sees the identical drawing at the identical
size beside two different seat counts. Five types share the narrowbody shape
and five the widebody; within those groups the artwork carries no information
at all.
**Resolution path:** a scale factor keyed on `AircraftCategory` rather than
`Planform`, applied only off-map. Not a fifth and sixth path — the shapes are
genuinely the same, only the size should differ. Needs a device to judge how
much difference reads without looking arbitrary.

---

## TD-015 — The fleet row uses an SF Symbol, not the silhouette
**Severity:** P3.
**Introduced:** pre-existing; named 2026-08-30.
**Description:** the market card and the detail header draw
`AircraftShape(category:)`; the fleet row draws `Vocab.categoryIcon`, a system
glyph that looks near-identical for a turboprop and a widebody. That is the
screen a player scans most often, and it is the one place the aircraft language
is not used.
**Resolution path:** swap the glyph for the silhouette. Deliberately not done
in AE-029: the row's spacing is already tight, and changing its leading element
without being able to look at the result is how a legible row becomes a
cramped one.

---

## TD-016 — The App target has no test that runs anywhere we build
**Status:** RESOLVED (2026-10-18 audit) — `AirlineEmpireTests` (unit) and
`AirlineEmpireUITests` targets exist (`AirlineEmpireApp/project.yml`) and run
in CI on every dispatched suite. Kept for the history below.
**Severity:** P2 (it is the reason three separate defect classes stayed
invisible: BUG-029, BUG-030, BUG-033).
**Introduced:** pre-existing; named 2026-08-30.
**Description:** `AirlineEmpireCore` has 408 tests that run on Linux in CI.
`AirlineEmpireApp` has none that run anywhere. The macOS job compiles it,
which catches type errors and nothing else. So every app-layer contract —
that a rejection code maps to copy, that a navigation link resolves, that a
picker offers what the command accepts — is guarded only by review.

The pattern in this phase's bugs is consistent and worth stating: each was a
*string or type agreement* between the app and Core that no compiler checks.
Core-side tests can pin Core's half (`RejectionCodeContractTests`,
`AssignmentEligibilityTests` both do), which is genuinely useful and is not the
same as testing the app.
**Resolution path:** an `AirlineEmpireAppTests` target running under
`xcodebuild test` in the existing macOS job. The first three tests to write are
already known: every code in `Rejections.present` is one Core emits; every
`NavigationLink(value:)` type is declared by its host stack (TD-013); and
`Vocab` is total over each Core enum it words. None needs a simulator.

---

## TD-019 — Layout has no regression cover, on the one screen now known to break
**Severity:** P2.
**Introduced:** named 2026-08-30 (AE-031) alongside BUG-035.
**Description:** BUG-035 put a third of the Network tab into dead space and
floated its primary control mid-screen. It compiled, it parsed, 412 Core tests
passed, and the UI smoke test passed — because every one of those checks asks
whether an element *exists*, and none asks *where it is*.

XCUITest can answer that: `element.frame` is available, so "the section picker
sits in the top quarter of the screen" is directly expressible. It is not
written.

The general shape is worth stating, because it is the third distinct class of
defect this project has met that no compiler can see (after inert navigation
links and mismatched rejection codes): **a control that exists, is hittable,
and is in the wrong place.**
**Resolution path:** frame assertions on the handful of positions that carry
meaning — the section picker under the nav bar, the tab bar at the bottom, a
primary action inside the safe area. Not a general layout snapshot: those fail
on every deliberate change and get disabled within a month.

---

## TD-020 — The screenshot bridge is a log scrape
**Severity:** P3.
**Introduced:** 2026-08-30 (AE-031).
**Description:** CI base64s downscaled screenshots into the job log so the
agent doing the interface work can see them; artifacts need a credential it
does not have. It works — it found BUG-035 within minutes — but it is a
scrape: the log carries roughly 200 lines per screen, so only the last two or
three shots survive a practical `tail`, and adding screens quietly pushes the
earlier ones out of reach.
**Resolution path:** cap it deliberately rather than by accident — emit a
named subset (one per screen under review) at a smaller width, and let the
artifact remain the full-resolution record. Or, better, have the job fail the
build on a frame assertion (TD-019) so the screenshots become evidence for a
human rather than the primary check.
**Amended in AE-032:** the tail cap is defused, not fixed. A run's complete
logs are downloadable with **no credential** — the API's
`get_workflow_run_logs_url` returns a signed zip link — and
`scripts/decode-ci-screenshots.py` turns any job log into PNG files. Every
frame of runs 59 and 60 was recovered this way, including two that changed
the phase (the byte-identical zoom "levels", the Finance screen filed under
a map name). The scrape remains the delivery mechanism; it is no longer a
window that silently discards the early journey.

## TD-021 — One seed, one starting city, and no antimeridian route ever drawn
**Severity:** P3.
**Introduced:** named 2026-08-30 (AE-032).
**Description:** every UI journey founds the same airline in the same world:
Stockholm start, London as top suggestion. Nothing has ever rendered a route
crossing the international date line, so the classic world-spanning-line
defect class is unobserved — not absent, unobserved. The route sheet also
only offers markets near the start city that early aircraft can reach, so
the journey cannot organically produce one.
**Resolution path:** a UI-test launch argument that founds in a Pacific-rim
city (or loads a prepared save with a TKH-bound long-haul route), then the
map matrix's D case — photograph the date-line crossing at world and
regional zoom.

## TD-022 — The ambient map timeline stays at 30 Hz

The map's `TimelineView` ticks at 30 Hz when nothing is touching it — a
deliberate battery choice from the map overhaul. The AE-034 brief targets
60 FPS; after the render cache, gesture- and animation-driven invalidations
already redraw at event rate during interaction (where responsiveness is
felt), so the ambient cap now only limits idle flight motion. Raising it
doubles idle draw work for smoothness only a device can judge — so the
decision waits for hardware evidence (APPLE_VALIDATION §4, Instruments),
not a simulator number. Revisit with a measured device frame budget.

## TD-023 — Pan absorbs the finger at the world's edge

`MapCamera.clamp` hard-pins the centre during a drag, so dragging at the
map's y-limits eats finger motion silently and resuming reads as a jump
(MAP_RUNTIME_BASELINE §4). The zoom limits got resistance-and-spring
treatment (`pow(overshoot, 0.30)` + spring back); the pan limits should get
the same. Not done in AE-034: the P0s were measured problems, this one is a
READ-level polish item nobody has yet reproduced on a device. Do it with
eyes on a screen, not blind.

**AE-045:** the resistance itself (`softClampY`) and the release spring landed
after AE-034, but the spring was a `withAnimation` around a `Canvas`, which
does not animate — so the camera still *jumped* home from the edge, exactly
the symptom this item describes. BUG-057 replaced it with a camera-owned,
date-evaluated ease-out. Remaining: confirm the feel on a device, which is
what this item asked for in the first place.

## TD-024 — Cache counter assertions await their first counted run

The render cache counts every rebuild by cause and the probe publishes
them, but run 85's log carries no counters (the test's forwarding regex
predated the `placements` token — fixed the same day). The structural
targets in `docs/MAP_PERFORMANCE_TARGETS.md` (D1: no rebuilds mid-drag;
L1–L3: placements ≈ settle events) should become CI assertions, with
bounds taken from the first run that actually prints MAP-CACHE lines —
pinning bounds before seeing one counted run would be inventing the
tolerance. One run of evidence, then assert.

**Resolved.** Run 87 delivered the counted run: 24 rebuilds / 312
replays / 14 placement runs across both drag sequences (168 frames),
placements matching settle events exactly in all three sequences. The
baseline test now asserts rebuilds ≤ 60, replays ≥ frames, and
placements ≤ 40 across the drags — 2–3x the measured deltas, tight
enough that per-event rebuilding cannot pass.


## TD-025 — The UI suite ran serially because it was one class

**Symptom.** A full UI run took **26 minutes** of wall clock (1,513 s of
test time in run 103) on a machine with cores to spare.

**Root cause.** XCUITest distributes work by test *class*. All eighteen
tests lived in `PlayerJourneyUITests`, so no xcodebuild flag could have
parallelised anything — there was only ever one unit of work.

**Fix.** The suite is four classes, balanced by measured duration:
`CampaignUITests` (456 s), `EconomyJourneyUITests` (474 s),
`ShellAndMapUITests` (485 s) and `PerformanceBaselineUITests` (113 s). CI
runs the measurement class **first and alone** with parallelism off, then
the other three on cloned simulators, three at a time.

**Why the measurements are separated.** Map rebuild/replay counts and cold
launch are the only figures this project treats as evidence. Measured
against three competing simulators they would not be comparable with
`docs/MAP_P0_PERFORMANCE_REPORT.md`, and a benchmark that is not
comparable is not a benchmark.

**The second cost, found by measuring the first attempt.** The
measurement pass spent **9 m 55 s running 113 s of tests** (run on
c77d651). `Build for the simulator` was a plain `build`, which does not
produce the test bundles, so every `xcodebuild test` compiled them again
— and splitting the suite into two passes paid that compile twice. The
build step is now `build-for-testing` and both passes are
`test-without-building`.

**Expected.** one build + ~113 s serial + ~485 s parallel. NOT VALIDATED
until a run reports it; the class durations above are MEASURED from run
103 and the 9 m 55 s overhead is MEASURED from the first attempt.


## TD-026 — Rivals do not enter a pair the player already flies

**Symptom.** MEASURED (AE-037, `ae-rival-probe`, five years from three
homes with the BUG-042/043 fixes in): no rival ever opened a route on a
pair the player was flying. Every player-rival contest in the game is the
player's doing.

**Root cause.** `CompetitorAISystem.bestMarket` scores candidates as
`demandPool / (incumbents + 1)`. Halving a market per incumbent means a
contested pair only wins against *every* open candidate among the sixteen
nearest airports — which, with 94 airports and five rivals of at most five
routes each, never happens except on the world's largest pairs
(London–Paris is contested rival-to-rival by day 4). The design accepts
contested markets at half value; it did not anticipate that there would
always be an open one.

**Why it is debt and not a bug here.** AE-037 was explicitly not to
rewrite the AI, and the demand engine's real split gives a second entrant
roughly two thirds of a monopolist's take, not a half — so the honest fix
is to score with `DemandSystem.expectedCapturedPassengers` against the
incumbents' actual offers, which is a scoring change with balance
consequences (`tenYearWorldRemainsStableAndContested`'s HHI bound, the
AI collapse rate). That is a phase's work, and it is the recommended next
one.

**Expected.** A rival entering the player's Stockholm–London when the
player is the only carrier on a large pair; the Home headline
`rivalEnteredYourMarket` firing in a plain campaign without the player
picking the fight. NOT VALIDATED.

**RIV-06 (2026-12): not the estimator either.** With TD-035 and TD-036
fixed, the rivals still never enter a Stockholm or Barcelona pair in 70
two-year campaigns (Munich still gets Istanbul–Munich on day 33 in every
seed). From Barcelona every rival base that could reach it has it outside
the sixteen-airport horizon, and inside it would still lose to that base's
best market by 5–11% (docs/RIVAL_ESTIMATOR_2026-12.md §5). Still open, still
the horizon-and-geography question below.

**AE-041 (2026-09-03): the economy half measured, and it is not the
economy.** Stockholm is reached only by the profit basis at a horizon
of 24, and that configuration loses Munich and Singapore for five
years, so it did not ship (TD-030 closed). Barcelona is two places
outside the only list in which it would win, on either basis. What
remains of TD-026 is therefore two curated starts the shipped world
does not come to within two years, by measured geography and ranking,
with no cheaper lever than a horizon tuned to one city
(docs/AE041_CURATED_START_AUDIT.md §1–2). New York's silence is not
this item at all: the scripted player following the game's Next Moves
card collapses on day 430 (BUG-055).

**AE-039 (2026-09-02): the horizon half measured and dismissed.** At 24,
48 and all 93 airports the rivals reached exactly the same player pairs
as at 16 (docs/HORIZON_AUDIT.md §3.1): the distance list was never the
binding constraint, the passenger ranking was. Ranking by airframe-day
revenue (shipped) brings the world to Munich on day 61 and to Singapore
in year two; Stockholm and Barcelona are still not reached within two
years — Stockholm is reached only on the profit basis at a horizon of
24, which this phase measured and withheld (TD-030). What remains of
TD-026 is now an economy question, not a horizon one.

**AE-038 (2026-09-02): narrowed, not closed.** The scoring half is done:
`DemandSystem.poolAvailableToEntrant` replaces the halving, and across
240 scanned campaigns world-initiated entries rose from 30 (New York
only) to 95 (New York, São Paulo, Dubai) with every Core test green
(docs/RIVALS_THAT_COME_TO_YOU_AUDIT.md §2.1). What remains is the
**candidate horizon**: a rival scores only the sixteen airports nearest
to where its airframe sits, so it can only come to a pair whose far end
is one of its bases, and no rival base can see Stockholm at all. From
the curated European starts the world still does not move first within
two years. Fix shape: a demand-ranked horizon (the top N pairs by pool
from the base, within the airframe's range) beside or instead of the
nearest sixteen — a change to where every rival flies, to be measured
with `ae-rival-scan` and the ten-year world test before it is kept.

## TD-027 — The route record has no opening date
**Status:** RESOLVED (2026-10-19, `claude/feat-hub-moments`) — `Route` records when it opened; shown on the route header and at the top of its plan history. Save format 17 migrates older routes from the market-move record where it still has them.

**Symptom.** "Since you arrived, Aurora added sixteen daily rotations" is
a sentence the game cannot say: `Route` has no `openedAt`, and rival
frequency and fare changes are not recorded anywhere (the market-move
record deliberately keeps entries and exits only, so that a fortnight of
weekly frequency pushes cannot roll the record over).

**Cost.** The route screen shows rivals' *current* offers and the split;
the UI journey photographs the day of entry and a week later to show the
change, but the screen itself cannot narrate it.

**Fix shape.** `Route.openedAt` (save bump) plus a per-route "offer at
your entry" snapshot for contested pairs — small state, one migration.
Worth doing when TD-026 makes rival responses a routine sight.

## TD-028 — Two save fixtures ride the UI test bundle

**What.** `AirlineEmpireApp/UITests/Fixtures/rival-pressure-retreat.json`
(day 249 of the seed-2039 fight campaign) and
`rival-pressure-late-game.json` (day 1825), ~400 KB each, written by
`ae-rival-probe --save` and loaded under `-AEUITestLoadSave`. They are how
COMP-05 and COMP-07 are photographed: a rival's retreat lands on day 248
and the late game is ~1,800 sunrise taps away.

**Debt.** Save format v12 is baked into the files. A future format bump
still loads them (the migration chain runs on load), but any change to
the campaign script, the cast rule or the AI makes them a *different*
world from the one `RivalPressureCampaignTests` measures. Regenerate with
`swift run -c release ae-rival-probe 2039 249 ARN LHR-CDG:0.88 --save …`
and `… 1825 …` whenever the twin's numbers move.

## TD-029 — The regional archetype has no profitable market at hub fees

**RESOLVED 2026-09-02 (AE-040):** the cause was BUG-051, the movement fee
not scaling with the aircraft, not the archetype. After the fix the
turboprop has 374 profitable candidates of 542 worldwide (40 before), 11
from Paris (0), and the regional rival is alive in 150 of 150 campaigns
with earning routes (docs/REGIONAL_ARCHETYPE_AUDIT.md §5).

**Symptom.** MEASURED (AE-039, `ae-rival-scan --horizon --profit`): with
markets scored by what an airframe day keeps after the flight system's
own costs, SwiftJet — the regional archetype, 70-seat turboprops at the
reference fare — has zero viable candidates from Paris, Chicago or
anywhere else in the world it can reach. The ledger agrees: its
New York–Chicago lost $277k a month at 100% load, Chicago–Toronto $953k.
Under the shipped revenue ranking it still flies (and still loses), as it
did under the passenger ranking; AE-037 saw it grounded or collapsed in
the late game.

**Cause.** `AirportSpec.movementFee` at large airports against a 70-seat
cabin; the archetype's preferred categories are turboprop and regional
jet, its geography its home region, its fare factor 1.0.

**Fix shape.** An economy decision: lower fees at smaller airports (the
catalog has few), a higher regional fare factor, or a different starter
type. Any of them changes the player's economics on the same routes.
Out of scope for a horizon phase.

## TD-030 — The profit ranking, measured and withheld

**CLOSED 2026-09-03 (AE-041):** the decision was made on evidence
rather than deferred again. Four configurations — revenue and profit
bases at horizons 16 and 24 — were run across the same 150 campaigns
each (docs/AE041_STRATEGY_BASELINE.md). Profit / 24 reaches Stockholm
on day 187 of every seed and never reaches Munich or Singapore, in two
years or five; profit / 16 reaches Munich four months later than the
shipped basis and never Singapore; the shipped revenue / 16 reaches
Munich (day 61) and Singapore (year two). Every entry on every basis
earned by the rival's own ledger. The profit basis now passes the
balance battery (archetype parity and the ten-year world, both bases)
— the AE-039 reason for withholding is gone — but it covers one curated
start where the shipped basis covers two, and it loses the day-61 Munich
arrival the app photographs. Decision: keep revenue / 16
(docs/AE041_PROFIT_VS_REVENUE_REPORT.md §4). `rankingBasis` stays for
the scan and probe. What the profit basis was better at — never opening
a market it later closed — turned out to be BUG-054 and one thin
turboprop pair, and the bug is fixed on the shipped basis.

**Re-measured 2026-09-02 (AE-040):** on the corrected economy the
regional archetype functions on the profit basis (150 of 150 alive), but
at the shipped horizon the basis reaches fewer player markets than the
shipped one (31 world-initiated entries against 60 across 150 campaigns;
Singapore's arrival does not happen). Still withheld; recommended as a
phase of its own together with the horizon-24 measurement
(docs/AE040_FEE_ECONOMY_REPORT.md §9, §16).

`CompetitorAISystem.airframeDayValue(basis: .profit)` — the revenue
basis less the flight system's costs — reaches the curated first start:
with a horizon of 24, PacificBlue enters Stockholm–Istanbul on day 187 of
every scripted seed (docs/HORIZON_AUDIT.md §4). It is not shipped because
it freezes the regional archetype (TD-029) and puts three of fifteen
archetype runs over the balance battery's 60% margin line (64–65%), and a
test is not weakened to go green. The scan and probe carry `--profit` so
the measurement can be repeated once TD-029 is decided.

## TD-031 — The reference route P&L was never reconciled line by line

**Symptom.** MEASURED (AE-040, docs/FEE_ECONOMY_BASELINE.md §6.4):
docs/GAME_BALANCE.md §4 gives the per-flight P&L the economy was to be
tuned against (narrowbody, 1,100 km, 78% load: fuel $4.9k, crew $2.3k,
airport/handling $3.2k, maintenance $2.4k, ownership $3.1k, overhead
$1.3k on $18.1k of revenue, ~5% margin). The game's anchor fixture lands
near the total ($16.5k against $17.2k) with none of the lines in place:
fees 1.6× the anchor, ownership 2×, fuel ½, crew ½, maintenance ⅒
(the fleet system's checks book about $0.2k per flight against a
$2.4k reserve). The anchor test only requires a positive result.

**Cost.** Fees lead every cost line under 1,600 km for every aircraft and
short haul under 400 km is fee-bound for everyone (the arrival passenger
fee alone is 40–45% of a $60–69 fare at LHR, CDG or JFK); fuel, the cost
the design expects to lead and the one the world's fuel walk moves, is
4–12% of revenue on short routes, so fuel shocks under-bite. The
composition is what the batteries are calibrated on, so no single line
can be moved alone without moving the anchor's margin.

**Fix shape.** A reconciliation pass on the reference P&L as a whole —
fee level, fuel price or burn, crew rates, the maintenance check cadence,
lease rates — one anchor at a time against `BalanceTests`, with the
per-line test §4 promised (±10%). A whole-economy phase; AE-040 fixed the
fee *scale* (BUG-051) and left every level where it was.

**Also seen (MEASURED, AE-040):** no aircraft can fly a round trip longer
than about eight hours one way because the scheduler needs the whole
round trip inside the 18-hour operating day (LHR–SIN has zero rotations
for every type); a full schedule loses 6–25% of its rotations to delay
cascades and expiry; widebodies are era-locked for the player and not
for rivals.

## TD-032 — The feed is an event-count window, and a rival's entry can roll off it in a day

**Symptom.** MEASURED (AE-041, `MunichHorizonTests` run on the profit
basis, where the arrival lands on day 201 instead of 61): the Home
headline says PacificBlue entered Munich–Istanbul, and the feed does not
— `marketEntered` is no longer in `eventLog.recent` the next morning.
`BoundedEventLog.defaultCapacity` is 512 events; by day 201 a busier
world posts more than that in a day, so an entry that lands in the
morning is gone from the ring by the next. On the shipped basis the
entry is on day 61 and the twin's feed assertion passes; the same
window will close on later entries (Singapore's, in year two, is NOT
VALIDATED either way).

**Cost.** The one world-initiated event the player most needs to see
can be missing from the one surface that lists events, in exactly the
worlds busy enough to produce it. EXP-08 is the same shape (fourteen
events, not fourteen days).

**Fix shape.** A feed that ages by simulated days and keeps the
player-relevant kinds (`isFeedEvent`) regardless of flight-event volume
— a second small ring, or a per-kind reservation in the existing one —
with the Munich twin's feed assertion extended to a late entry. No save
change if the feed is derived; a small one if it is stored.

## TD-033 — The recommendation's estimate is soft on thin routes

**Symptom.** MEASURED (AE-042, docs/AE042_RECOMMENDATION_AUDIT.md §3): the
figure `marketOpportunities` gates on — a month of the route's own operating
result less its airframe's lease and payroll — agrees with the ledger in sign
on every pair sampled, but errs generous, and on the thinnest routes the gap
approaches the decision. Bergen–London on a 74-seat turboprop is estimated at
**+$264k a month** and lands at **−$11k** after everything over six months of
real flying. About $150k of that is airline overhead, which the estimate
deliberately does not charge to one route; the rest is the estimator assuming
every scheduled rotation flies (AE-040's limitation) and its demand forecast
under-reading a thin pair.

**Cost.** The gate reliably rejects routes that lose half a million a month
or more, which is what BUG-055 was about. It can pass one that lands near
break-even. On a first route, where the airline's whole overhead rests on one
market, that difference is the player's cash.

**Fix shape.** Either charge a first route a share of overhead (the honest
version needs a rule for what "first" means, and none is obvious), or narrow
the estimator's optimism at its source — the unflown-rotation assumption is
the larger term and is shared with the rival AI, so correcting it moves both
and needs its own before/after across the rival scans. Not attempted in
AE-042: the measurement that would justify a threshold does not exist yet,
and inventing one was explicitly out of bounds.

## TD-033, re-measured (AE-043, 2026-09-04) — larger, and not about thin routes

**The framing above is wrong in two ways**, both MEASURED over six months of
real flying on fifteen route-and-airframe combinations
(docs/AE043_AIRCRAFT_RECOMMENDATION_AUDIT.md §3).

**1. The error is a property of the aircraft, not of the market.** On the same
pairs, the demand forecast is accurate on a small airframe and far too low on
a large one:

| Airframe size | Forecast error against what actually flew |
| --- | --- |
| 74–95 seats | **−2% to −9%** |
| 162–184 seats | **+13% to +99%** |

Palma–London: 324 passengers a day forecast, **644** actually carried on a
184-seat narrowbody. Edinburgh–Paris: 588 forecast, **966** carried.

**2. The mechanism.** `CompetitorAISystem.airframeDayValue` takes
`passengersPerDay` as an input that does **not depend on the aircraft** — one
`expectedCapturedPassengers` per market, at `representativeStarterQuality`.
The simulation does not behave that way: a bigger, more frequent service wins
a larger share of the market, so captured demand rises with the capacity
offered. The estimator holds capture fixed while varying seats, and therefore
sees a larger cabin's extra cost and none of its extra revenue. It is biased
against large aircraft **by construction**, and the bias grows with the size
gap.

The arithmetic around it is sound. At Hamburg, fed its own forecast the
estimator prefers a 95-seat regional jet (16,361/day against 11,313); fed the
true passenger counts, the same formula prefers the 184-seat narrowbody by
three to one (31,628 against 10,487). **The formula is fine; the demand input
is wrong.**

**Cost, restated.** For AE-042's question — which *market* to fly — a
uniformly low forecast largely cancels across candidates, and that result
stands. For the question AE-043 asked — which *aircraft* for a market — it
does not cancel at all, because carrying capacity is exactly what an airframe
is being judged on. The estimator picked the wrong airframe at **six of the
seven** homes where both candidates could fly the route.

**Consequence.** No ranking of airframes can be built on `airframeDayValue`
until its demand term responds to the service offered. BUG-056 is blocked on
this: AE-043 built the fix, measured it against the ledger, and withheld it.

**Fix shape.** The demand term needs to take the offered capacity and
frequency as inputs, the way `DemandSystem` already does when it splits a
market between real services. `poolAvailableToEntrant` and the logit split are
the existing primitives. Correcting it moves the rival AI too, so it needs the
full rival scan before/after that AE-039 and AE-041 established, plus the
AE-042 recommendation battery, plus a re-run of this phase's ledger table.

## TD-033 — RESOLVED (AE-044, 2026-09-04)

**Root cause, exactly** (docs/AE044_ROOT_CAUSE.md): `airframeDayValue` took
`passengersPerDay` as a **caller-supplied constant** while computing capacity,
revenue and every cost from the **airframe**. With
`carried = min(passengersPerDay, flights × seats)` fixed across airframes,
every airframe past the seat cap earns *identical* revenue and pays *strictly
more* fuel, fees, crew, maintenance and service — so the estimator was
structurally certain a larger cabin is worse. Five divergences (constant offer
quality, demand priced at two rotations against costs at the maximum, one
direction's pool for a two-directional day, *available pool* used where
*captured share* was meant, and the player path ignoring incumbents entirely)
were all that one mistake.

**Fixed** (docs/AE044_ESTIMATOR_DECISION.md): `DemandSystem.serviceDemand`
answers "given this airframe at this frequency at this fare against these
incumbents, how many passengers?" using `allocate`'s own terms — one segment
share, one `offerQualityTerms`, both directions — and
`CompetitorAISystem.airframeDayEstimate` derives the passengers at the same
rotation count it costs. Both the player's Next Moves and the rivals' market
choice go through it; `SERVICEDEMAND-10` pins that they cannot drift apart.

**MEASURED before and after** (docs/AE044_AIRFRAME_VALUE_AUDIT.md, 77
route-and-airframe combinations flown for a month each):

| | before | after |
| --- | ---: | ---: |
| demand bias, 162–184 seats | −8.3% | **−0.0%** |
| demand bias, 68–95 seats | +13.7% | +15.5% |
| aircraft-size bias (spread) | 22.0 pts | **15.5 pts** |
| airframe ordering agreement with the ledger | 4/13 | **8/13** |
| agreement with `DemandSystem.allocate` itself | — | ±2 pax over 336 comparisons |

The residual is **not** a demand bias: it is TD-034 (unflown rotations),
which the demand fix neither caused nor cured, and it accounts for all five
remaining ordering errors — every one of which picks a smaller airframe than
the ledger.

**Cost, recorded rather than hidden:**
`BalanceTests.archetypeParityAndSanity` fails at a spread of 6.044 against
its `< 6.0` guard (baseline 5.772). The movement is one archetype — premium
+5.3%, every other within ±0.6%, survival identical — and the guard's own
headroom on unmodified code was 1.2% at nine seeds against 2.7% of sampling
noise. The threshold was **not** widened. See AE-044 final report §10 and
§18.

---

---

## TD-034 — One test is half the Core suite's CI time, and no guard fits it
**Status:** RESOLVED (2026-10-19, `claude/feat-hub-moments`) — the ten-year test runs in its own parallel `core-decade` job (~15.5 min), unconditional, so release validation still requires it; the main Core suite skips it.

**Residual, fixed 2026-12 (audit CI-04).** Moving one test was half the fix.
Main run 39184220556's Core step still took **1,513 s** of a 45-minute cap:
its tail was `LateGameTests.aDecadeIsDeterministic` (1,513 s, two ten-year
worlds, no time limit at all) and `BalanceTests.archetypeParityAndSanity`
(1,179 s against 30 minutes), while one-second tests finished at 741 s,
starved. Both now run in `core-decade` too, after the decade and beside each
other ("Long determinism and balance tests"), and the Core job skips them;
`aDecadeIsDeterministic` gained the decade's 40-minute limit; `core-decade`'s
timeout went from 55 to 75 minutes. Still unconditional, so still a release
gate. Check after the first runs: the Core step's "Test run with N tests
passed after" should sit well under ~600 s. Not changed: `launch-safety.yml`'s
`core` job still runs the whole suite in one batch (release configuration,
which is faster); a release reaches this split through `ci.yml`.

**Symptom.** MEASURED (AE-044, each test run alone on the session container,
sequentially, so contention could not distort the number):

| Test | Alone | Guard before | Headroom |
| --- | ---: | ---: | ---: |
| `tenYearWorldRemainsStableAndContested` | **868 s** | 900 s | **1.04×** |
| `archetypeParityAndSanity` | 447 s | 600 s | 1.3× |
| `regionalRivalKeepsMoneyInTheStandardCast` | 118 s | 300 s | 2.5× |
| the other six guarded tests | 1–65 s | 300–600 s | 9× – 600× |

The three tight ones have all been raised (AE-044). This entry is about the
one that a raised limit does not actually solve.

**The structural problem.** `tenYearWorldRemainsStableAndContested` takes 868
seconds alone — **52% of the whole Core suite's CI time** (1,681 s in run 137)
in a single test. Swift Testing counts a time limit as wall clock while all 457
tests run in parallel, and contention on this suite has been measured at **4×**
(docs/AE043_FINAL_REPORT.md §8.1: the same test running 78 s, 104 s and 459 s
across three runners on identical code). Four times 868 s is 58 minutes; the
Core job's own timeout is **45**. So there is no guard value that both survives
heavy contention and fits inside the job — 40 minutes is the most it can have,
not the most it wants.

**Cost.** A coin-flip red build. AE-041 measured this same test at **902.3 s**,
already over its old 900 s limit, and it has tripped locally and passed in CI
on byte-identical code. Every such failure costs a re-run and, worse, teaches
everyone to ignore a red suite.

**Fix shape.** Not a limit change — that is exhausted. Either make the test
cheaper (ten simulated years with five rivals; the assertions are integrity
checks per year, so a shorter horizon or fewer checkpoints may pin the same
property), or move it to its own CI job so its wall clock stops competing with
456 other tests and it gets the full job timeout to itself. The second is
smaller and does not weaken what is asserted. Needs its own before/after: the
point of the test is that a decade-long world stays sane, and a cheaper version
has to still show that.

**The 4x contention factor is measured too low (AE-044, CI run 152).** The
entry above, and the three limits raised with it, were sized on contention of
**4x** — the widest spread AE-043 had seen on one test across three runners.
Run 152 beat that badly: `aRivalDoesNotBuyAnAirframeAndRetrenchAWeekLater`
tripped a **300-second** guard on **9.5 seconds of work** while the suite's own
wall clock ran 1,460 s. That is **>30x**, and it is the mechanism this entry
describes seen from the other end — a *short* test starved by the two
twenty-minute balance tests sharing its runner. It passed on runs 147, 148,
149, 150 and 151 and failed on 152, so roughly one run in six.

Its limit is now fifteen minutes (AE-044), which is the fourth raise for this
one root cause. **That is the argument for fixing the cause rather than the
symptom:** while `tenYearWorldRemainsStableAndContested` and
`archetypeParityAndSanity` occupy a runner for 1,460 s and 1,207 s, *every*
time limit in the suite is a measurement of the machine, and each one will
trip in turn. Giving those two their own job fixes all of them at once.

**It now stops releases, not just CI (release run 7, 2026-09-06).** The
`ios-testflight` workflow runs the whole suite before it archives, on purpose —
so that the commit being shipped is the commit that passed — with its own
30-minute job timeout. That cap was set on 2026-08-28 when the suite was 253
tests and 8m02s. MEASURED `swift test` wall clock since:

| Run | Date | Cap | Wall clock | Outcome |
| --- | --- | ---: | ---: | --- |
| CI 153 · Core | 2026-09-04 | 45 min | 27m13s | passed |
| release 6 · core-tests | 2026-09-05 | 30 min | 20m01s | passed |
| release 7 · core-tests | 2026-09-06 | 30 min | **29m28s** | **cancelled** |

Run 7's log goes silent for its last twelve minutes, which is what the two
balance tests look like from outside: they print nothing until they finish, and
they finished at 1,434.7 s and 1,107.6 s in CI run 153. Nothing hung, and
nothing regressed — the suite simply outgrew a cap nobody had revisited, while
CI's identical job had 45 minutes all along.

The release cap is now 45 too, which is an alignment rather than a new number,
and it is the **fifth** ceiling raised for this one root cause. Each raise buys
time and none of them is the fix: a suite whose wall clock is dominated by two
tests will keep pushing every guard, in CI and now in the release path, until
those two stop sharing a runner with the other 467.

---

## TD-035 — The estimator assumes every scheduled rotation flies; 4–23% do not
**Status:** RESOLVED (2026-12, RIV-06, docs/RIVAL_ESTIMATOR_2026-12.md) —
`airframeDayValue` prices the flights that will fly: `ScheduleRealisation`
walks one airframe's day through the scheduler's and flight system's own
rules (disruption, cancellation stranding the return leg, 15-minute tick
drift, the 240-minute expiry) and scales by the days not spent in checks.
No new constants. Over 77 route-airframe combinations flown for a year it
lands within 0.5 point of the ledger's completion (87.7% ledger vs 88.2%
model at maximum rotations). Finding: the loss on packed days is tick drift,
not slack — with disruption off, FRA–LHR on a KT95 at five rotations still
flies 8 of 10 legs, because each back-to-back leg boards on the tick its
airframe frees and leaves a tick later. The scheduler is unchanged; the
estimate now prices what it does.


**Symptom.** MEASURED (AE-044, docs/AE044_AIRFRAME_VALUE_AUDIT.md §8; 70
route-and-airframe combinations flown for a month each through
`ae-demand capacity`). `CompetitorAISystem.airframeDayValue` prices
`rotations × 2` flights a day. The ledger flies fewer:

| Rotations scheduled | Median completion | Range |
| ---: | ---: | --- |
| 2 | 97% | 92–100% |
| 3 | 94% | 77–98% |
| 4 | 87% | 81–98% |
| 5 | 84% | 78–94% |

The driver is **schedule slack, not aircraft size**.
`roundTripsPerAircraftPerDay` packs rotations into the 1,080-minute
operating day; a 45–240 minute delay on a schedule with 24 minutes of slack
expires the next flight (`scheduledFlightExpiryMinutes` 240) and the
cascade eats the rest of the day. Gothenburg–London on a KT95 fits four
264-minute rotations into 1,080 minutes — 24 minutes of slack — and
completes **81%**; the same airframe on Hamburg–London has 208 minutes of
slack and completes **97%**.

**Cost.** Every flight-scaled line of the estimate — fuel, crew, movement
fees — reads about +4% on a healthy schedule and far more on a tight one,
and the capacity ceiling `min(pax, flights × seats)` is over-read by the
same amount. Because a larger cabin carries a longer turnaround, large
airframes get fewer rotations and *more* slack, so the residual reads as a
**pro-small bias**: after AE-044 removed the demand bias, this is what is
left, and it accounts for all four of the twelve controlled markets where
the estimator still picks a smaller airframe than the ledger pays best on.

**Why AE-044 did not fix it.** It is a schedule-realism model, not a demand
model. Predicting it means modelling disruption probability
(`aircraft.currentReliability`), the delay distribution and the expiry
cascade against the day's remaining slack — new constants, a new mechanism,
and its own balance regression. AE-044's brief lists "partial rotations"
and "random operational events" as legitimate approximations, and the
demand fix neither caused nor cured this.

**Fix shape.** An expected-completion factor derived from the existing
disruption terms and the schedule's own slack, applied to `flights` inside
`airframeDayValue` — so the estimate prices the rotations that will fly
rather than the ones that will be scheduled. Needs the AE-044 batteries
re-run (`ae-demand capacity`, `frequency`, `airframe`) plus the rival scan,
because it lowers every estimate and lowers tight schedules most.

## TD-036 — The estimate prices the airframe's maximum rotations; the game opens routes at two
**Status:** RESOLVED (2026-12, RIV-06, docs/RIVAL_ESTIMATOR_2026-12.md) —
the middle option. The rival prices a candidate at the frequency its airframe
would settle at under `manageRoutes`' load rule
(`CompetitorAISystem.settledRotations`: open at `initialRoundTrips`, add a
trip while expected load > `expandLoadFactor`, stop at the airframe's
maximum). Next Moves already priced two round trips (`airframeResult`).
Pricing `initialRoundTrips` outright was measured too and not shipped: it
re-ranked every market toward long pairs and removed the game's only
world-initiated entries (Istanbul–Munich, 10 of 70 campaigns → 0). On the
AE-044 markets over a year, the rival's opening operation is now priced
within 3.3% mean absolute revenue error (was 70.8% priced at maximum), and
ordering agreement is 11/13 (was 5/13).


**Symptom.** MEASURED (AE-044, docs/AE044_AIRFRAME_VALUE_AUDIT.md §6).
`airframeDayValue` defaults to `roundTripsPerAircraftPerDay` — 3 to 5 on the
short pairs the recommendation lives on. Every production caller then opens
the route at **two**: the rival at `AITuning.initialRoundTrips`, the player
at `RoutesView`'s stepper default.

Twelve controlled markets × seven era airframes, each flown for a month,
ranked the way the product ranks them (a month less the airframe's lease and
payroll):

| Configuration | Estimator agrees with the ledger |
| --- | :---: |
| flown at 2 round trips, priced at maximum rotations — **production today** | **4/12** |
| flown at 2, priced at 2 | **11/12** |
| flown at maximum, priced at maximum | 8/12 |

**Cost.** On the aircraft question the mismatch is larger than TD-033 was:
correcting the demand term alone moves production's own configuration 4/12
→ 4/12, because both halves of the estimate describe an operation the game
does not fly. It also makes `monthlyAfterAirframe` — the figure Next Moves
prints beside a recommendation — describe a busier month than the player's
first one (Hamburg–London on a PA184: $1.12M a month at four rotations,
$713k at two).

**Why AE-044 did not change it.** It is not TD-033, and it is not free.
Maximum rotations is the *documented* contract ("what one airframe **day** is
worth") and it is where the AI's own frequency loop converges — `manageRoutes`
raises frequency by one per weekly decision while load stays above 0.82.
Changing it re-ranks every rival market at once: at a fixed frequency
revenue scales with distance while rotations no longer fall with it, so long
routes gain against short ones. That needs its own phase and its own rival
scan, exactly as AE-041 gave the ranking basis.

**Fix shape.** Either price `initialRoundTrips` (and say so in the
recommendation's wording), or price the frequency a route would settle at
under `manageRoutes`' own load rule, or make the caller pass the frequency it
intends. The middle option is the most faithful and the most expensive.
Whichever is chosen, the decision needs the full AE-039/AE-041 rival scan
before/after, the AE-042 recommendation battery, and the AE-044 ledger
tables re-run.


---

## TD-037 — Two of the three macOS UI journey jobs flip on byte-identical code

**Symptom.** MEASURED (AE-044, CI runs 147–150,
docs/AE044_FINAL_REPORT.md §12):

| Run | Head | App code vs. previous row | economy | campaign | arrival + shell |
| --- | --- | --- | :---: | :---: | :---: |
| 147 (PR #15) | `181a20e` | — | pass | pass | **pass** |
| 148 (main) | `8c97e69` | **identical** — 148 merges 147's head | pass | pass | **fail** |
| 149 (PR #16) | `4faf267` | + AE-044's change | **pass** | pass | fail |
| 150 (PR #16) | `ee28f39` | **identical** — two `.md` files, zero code files | **fail** | pass | fail |

`arrival + shell` flipped between 147 and 148 twelve minutes apart on the same
tree; `economy` flipped between 149 and 150 on a diff containing no code at
all. `campaign` has passed throughout, which on this evidence is luck rather
than signal.

**Cost.** The project's stated way of validating a UI change is
parse → push → CI → simulator → screenshot → LOOK, and CI is the only
simulator it has. Right now that loop cannot certify anything: a pass may be
luck and a failure may be noise, so a real UI regression and a clean change
look the same. AE-044 shipped a change to a visible recommendation
(`NextMovesCard.airframeLine` names a different airframe and a different
monthly figure at several homes) and could not have it looked at. **The next
phase needs this working**: BUG-056's remaining half is an aircraft-market UI
problem, and no fix for it can be evidenced without a trustworthy journey.

**Not the same thing as the time limits.** AE-044's sibling entry TD-034 and
the limit changes that came with it are about the *Core* suite's wall clock on
ubuntu. This is the *macOS* journey jobs failing their own assertions
non-deterministically. AE-043 §8.1 measured the contention behind it — the
same shell test at 78 s, 104 s and 459 s across three runners on identical
code — and run 149's `testColdLaunchBaseline` took 195 s against 69 s on run
148, so timing is the likely mechanism; but a slow runner is the *cause* to
investigate, not the finding.

**Fix shape.** First make the failure legible: the workflow's `What failed`
step greps `ui-test-output.txt`, which on the `arrival + shell` job contains
only the measurement pass, so the actual assertion never reaches the log and
AE-044 could not read what failed. Fix that before anything else — it is a
few lines of workflow and it is the reason this entry cannot name the failing
assertion. Then decide between making the journeys robust to a slow runner
(explicit waits rather than timeouts) and giving the measurement pass its own
job so it stops competing with the journeys it shares a runner with. Needs a
before/after over several runs on one tree, which is the only way to measure a
flake.

---

## TD-038 — Two of the five AI archetypes do not work, and the guard that should say so cannot

**8 September update:** a measured ownership/spending correction and stronger
per-archetype guard are implemented in PR #22. All 45 runs in the nine-seed
candidate survived and all five medians exceeded starting capital. See
`docs/RIVAL_BALANCE_FIX.md` for baseline ledgers, results, reproducibility and
the remaining integration/device gates. The original finding follows.

**Symptom.** MEASURED (AE-044, `BalanceTests.archetypeParityAndSanity`, nine
seeds × four years, each archetype founded with $120M). Net worth at the end,
**before and after** AE-044's estimator fix — this is a pre-existing state, not
something that phase caused:

| Archetype | baseline | after AE-044 | vs. its $120M start |
| --- | ---: | ---: | ---: |
| premium | $441.3M | $464.7M | **3.9×** |
| conservative | $325.1M | $326.3M | 2.7× |
| regional | $217.6M | $216.5M | 1.8× |
| expansionist | $74.4M | $74.0M | **0.6× — it loses money** |
| lowCost | **$0** | **$0** | **dead** |

So one archetype is not viable at all, a second ends four years poorer than it
began, and the best ends nearly four times up. That is the dominant-strategy
question the battery exists to ask, and nothing in the suite currently asks it.

**Why the guard could not say so.** The spread check is
`max(positive medians) / min(positive medians) < N`, and it has three defects:

1. **An archetype dying makes it easier to pass.** A median of zero is filtered
   out of `positives`, so losing a strategy *raises* the denominator and
   *lowers* the ratio. The guard rewards exactly what it exists to catch.
   AE-044 closed this one with `positives.count >= 4`, which holds identically
   before and after and fails if a second archetype goes to zero.
2. **The denominator is a loss-making archetype.** Dividing by expansionist,
   which ends below its starting capital, makes the ratio hypersensitive: it
   measures how badly the worst survivor does at least as much as how well the
   best one does.
3. **A median of three seeds is noise at this resolution.** The same unmodified
   code reads **5.772** at three seeds and **5.931** at nine.

**Cost.** The suite reports "balance is fine" while lowCost has been dead for
as long as the battery has printed numbers, and it reported it while sitting
1.2% under its own threshold — so the next economic change of any size was
going to trip it, whatever that change was. AE-044's did.

**Fix shape.** Two separable pieces, and the second is the real one.
*The instrument*: replace the best/worst ratio with something that survives a
dead archetype and a small sample — a floor on each archetype's own outcome
against its starting capital would say more than a ratio between two of them,
and would not need a threshold plucked from the air. Needs enough seeds to be
stable, which collides with TD-034's CI budget.
*The balance*: find out why lowCost cannot survive and why expansionist
shrinks. `AIProfile` gives lowCost a 0.85 price factor and narrowbody/
largeNarrowbody preferences, and expansionist the widest category list and the
highest debt tolerance; either the archetypes or the economy they meet is
wrong. That is a phase, not a fix, and it should come with a ledger for each
archetype rather than a net-worth number at year four.

---

## TD-039 — AE-048's new debt: three things the map home moved rather than solved

**Phase:** AE-048, 2026-09-07. All three are consequences of Home becoming the
world map, recorded on the day they were created so they are not discovered
instead.

### The era and the reputation are not on the world

`MapHomeBriefing` shows four facts — cash, aircraft in the air, routes, fleet
— and the top bar shows the date and the clock. The **era** and the
**reputation** are on the briefing's header and stat grid, one tap away, and
were on the old Home at a glance. Four facts was a judgement about how much a
strip over the Atlantic may carry, not a limit anybody measured; the campaign
journey's era assertion had to move into the briefing because of it. If a
device says the strip has room, the era belongs on it — it is the one piece of
airline state that changes the game rather than describing it.

### Two journeys now open a sheet from inside a sheet

`CampaignUITests` and `HorizonArrivalUITests` take their ranked markets from
the briefing's Next Moves card, which means the guided route sheet is presented
over the briefing sheet. That works, and it is what a player following the same
advice does. It is still one more nesting level than either journey had, and if
sheet-over-sheet ever becomes flaky on a runner these are the two tests that
will say so first. The alternative — driving the map home's own row — was
rejected because that row correctly offers *one* move, and at that point in
both journeys the correct move is "put the aircraft you just bought to work",
not "open another route".

### Settings is two taps from the world

It was one from the old Home (tab, then the gear). It is now Home → briefing →
gear. Save, load and quit-to-menu live behind it. Nothing is unreachable and
the briefing is where a player looks for the airline's own controls, but this
is the one path the phase made longer, and it is the one worth watching on a
device.

This is also where the phase's one iPad defect landed (BUG-064, fixed): the
gear used to raise a sheet from inside the briefing sheet, which replaces
rather than stacks at regular width. It is a push now. The *depth* remains, and
remains the thing to watch.
