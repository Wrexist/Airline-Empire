# Audit: app-hub (3D Hub View): RealityKit performance and correctness

## Summary
Most of the 18 Oct §4/§6 hub items are fixed in current code: USDZ loading is async and cached, the turntable stops after 65 s, bloom and crowds are gated on <3.5 GB devices, a hub switch drops the old ARView at once, route pulses are capped at 16 routes, labels pass pan/pinch, the spinner has a close button, and per-frame scratch is reused.
Still open: a probable retain cycle that leaks the whole scene on every close (P1, needs a Memory Graph check); background traffic that reshuffles the whole apron whenever an aircraft lands or leaves (P2); the pushback tug left behind (P2); and the "low memory" gate missing the 4 GB A12/A13 iPhones (P2).
The rest is P3 performance and polish: main-thread scene assembly, the interior crowd built eagerly, cache residency, Reduce Motion, iOS 17 gate, per-frame label work.

## Status of GAME_AUDIT_2026-10-18 hub items (verified against current code)

| Item | Status | Evidence |
|---|---|---|
| §4.1 46 USDZ on main thread, no cache | **Fixed** | `HubAssetLibrary.swift:52-67` `preload()` uses async `Entity(contentsOf:)` into an app-wide `HubModelCache`; `HubScreen.swift:93`. Residual: scene *assembly* is still synchronous (HUB-05) |
| §4.2 300 people re-posed every frame | **Fixed** | `HubCrowd.swift:308-321`: every 2nd frame at most, 3rd when far, hidden crowds skip; low-memory devices animate the focused stand only (`HubDynamics.swift:691`) and 40 hall walkers (`:1172`) |
| §4.3 No jet LOD | **Partly fixed** | `HubDynamics.swift:456-499,1233-1243`: authored to procedural swap beyond 850/950 m. Interior crowd can still exceed budget (HUB-06) |
| §4.4 Idle turntable never stops | **Fixed** | `HubScene.swift:654-657` (`quiet < 65`, rests when hot or in Low Power Mode); `publishProjections` early-out `:786-789`. Reduce Motion is not honoured (HUB-09) |
| §4.5 Bloom on every device | **Partly fixed** | `HubScene.swift:267-272` skips it when `HubDevice.isLowMemory`, but that test misses 4 GB A12/A13 iPhones (HUB-04) |
| §4.5 Two 3D views on hub switch | **Fixed** | `HubScreen.swift:55-57` removal `.identity`; `switchTo` pauses and nils the model `:132-138` |
| Route pulses uncapped | **Fixed** | `HubDynamics.swift:921-926,950`: 16 routes × ≤4 lights |
| Labels block pan/pinch | **Fixed** | `HubScene.swift:958-986` gestures hosted on the presentation's view with `acceptsCameraTouch` |
| Stuck spinner, no close | **Fixed** | `HubScreen.swift:173-195` `HubLoadingView` close button |
| §6 Labels overlap chrome | **Mostly fixed** | Free-area placement `HubScene.swift:799-870`; a residual second clamp rule remains (HUB-11) |
| §6 Per-frame allocations | **Mostly fixed** | Scratch buffers reused `HubScene.swift:771-776`, crowd writes in place. Residual while pop-ups show (HUB-12) |

## Findings (ordered by severity)

### HUB-01: P1: each hub visit probably leaks the whole 3D scene (retain cycle through `switchHub`)
- **Where:** `AirlineEmpireApp/Sources/Hub/HubScreen.swift:111` (`made.switchHub = { next in switchTo(next) }`), `:28` (`@State private var model`)
- **What:** `switchTo` is an instance method, so the closure captures `self`, a copy of the `HubScreen` struct. That copy holds the `@State` storage boxes, including the one holding `model`. The model in turn holds the closure, so there is a cycle: State storage → `HubScreenModel` → `switchHub` closure → `HubScreen` copy → State storage. When the full-screen cover closes, SwiftUI drops its own reference, but the cycle keeps `HubScreenModel` alive, and with it `HubSceneController`, the `ARView` (with its Metal resources), every entity, the crowd `LowLevelMesh`es and the textures. On a 3 GB device a few open/close cycles could push the app into a jetsam kill. A hub switch breaks the cycle (`model = nil`); closing the hub does not. The other closures do not capture `self` (`requestUpgrade` captures `game` and `hub`; `onCue` captures `[feedback]`).
- **Trigger:** Open the hub from the map, close it, repeat 5×. In the Xcode Memory Graph, look for more than one `HubSceneController` or `ARView` alive.
- **Fix:** Do not capture the view. Either (a) replace the closure with an observed request, `private(set) var requestedHub: AirportCode?` on `HubScreenModel` that the hubs panel sets, plus `.onChange(of: model?.requestedHub) { if let n = $1 { switchTo(n) } }` in `HubScreen`; or (b) route it through `controller.openHub(next)`-style state that lives outside the model. Clear `switchHub`/`requestUpgrade`/`onCue` in `onDisappear` as a belt-and-braces measure.
- **Test:** App XCTest: host `HubScreen` in a `UIHostingController` in a window, wait for the model, dismiss, drain the run loop, and assert a `weak var` to the scene controller is nil (expose a debug-only `HubSceneController.liveCount`). UITest `HubViewUITests`: open/close 5× with `XCTMemoryMetric` and a baseline.
- **Confidence:** Medium. The capture is certain (High). That SwiftUI keeps the State storage alive through it is the documented `@State`/`@StateObject` closure-capture pattern, but confirm with Memory Graph before fixing.

### HUB-02: P2: background traffic reshuffles the whole apron whenever any aircraft lands or leaves the hub
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/HubSnapshot.swift:304-323`; consumer `AirlineEmpireApp/Sources/Hub/HubDynamics.swift:504-515`
- **What:** The traffic jitter is seeded per airport (`HubJitter(code.raw + ".traffic")`), but the Fisher–Yates shuffle runs over `free`, whose length depends on how many player or rival aircraft are grounded. `target` also moves with `slotUse`. All later draws (`fitting[jitter.int…]`, livery, stage, progress) then shift. So every time a plane lands or departs, most traffic stands change category and livery. `HubDynamics.apply` then tears down and rebuilds those jets: authored clone + procedural, dressing batch, a new `HubCrowd` `LowLevelMesh`. The result is a visible pop across the apron and a main-thread hitch at each movement. A busy hub has many movements, and the effect is worse at high sim speed.
- **Trigger:** Overview at a hub with 2+ player aircraft. Watch the moment one of them lands: unrelated traffic stands swap aircraft type and livery.
- **Fix:** Make each traffic stand's choice stable and independent of the others. Rank stands by a per-stand hash (`HubJitter(code.raw + ".traffic.\(stand.index)")`), take the first `target` free stands in that order, and draw type, livery and stage from that stand's own jitter. Optionally quantise `busy` (e.g. to 0.05) so small slot changes do not add or remove jets.
- **Test:** Core Swift Testing (`HubViewTests`): build a snapshot, add one grounded player aircraft at the hub, rebuild, and assert every traffic occupant on a stand the player did not take keeps the same `category` and `livery`.
- **Confidence:** High (logic).

### HUB-03: P2: pushback leaves the tug (and the cones and belt loader) behind while the jet backs 24 m through them
- **Where:** `AirlineEmpireApp/Sources/Hub/HubDynamics.swift:534-541` (dressing signature), `:581-583` (jet moves back with `stageProgress`), `:622-664` (busy dressing incl. pushback), `:644-645` (tug at `nose + fwd*6 - fwd*progress*24`)
- **What:** The stand's dressing is rebuilt only when `"\(stage)-\(groundServices)-\(focused)"` changes, so it is built once at the start of pushback (progress ≈ 0). As the snapshot advances `stageProgress`, the jet glides back up to 24 m (`place` and `update`). The tug stays at the nose's original spot, now ~24 m ahead of the jet. `busy` is also true during pushback, so the belt loader, baggage train, cones (one at `nose - fwd*(length+2)`, right behind the tail) and pacing crew stay. The jet reverses through the tail cone, and the gate looks still mid-turnaround.
- **Trigger:** Gate shot on a player jet with 5 sim-minutes to departure. Watch it push back.
- **Fix:** During `.pushback`, parent the tug to the aircraft entity at `+fwd*6` in the jet's own frame, so it moves with the glide. Exclude the belt loader, baggage train, fuel/catering, cones and crew when `stage == .pushback` (treat pushback as not `busy` for dressing). The signature can stay as is.
- **Test:** App XCTest on `HubDynamics`: apply a snapshot at pushback progress 0 then 0.9, and assert the tug's world position is within 10 m of the jet's nose and no cone entity lies inside the jet's swept envelope. Or a UITest capture with `-AEUITestHubStage pushback`.
- **Confidence:** High.

### HUB-04: P2: "low memory" device class misses the 4 GB A12/A13 iPhones; the quality fallback never cuts CPU work
- **Where:** `AirlineEmpireApp/Sources/Hub/HubDevice.swift:7-13`; uses at `HubScene.swift:267`, `HubDynamics.swift:691,1161`; fallback `HubScene.swift:683-719`
- **What:** The comment says "A12 and A13 iPhones (XS, XR, 11, SE 2) have 3 GB". In fact the iPhone XS/XS Max (A12) and the iPhone 11/11 Pro/Pro Max (A13) have 4 GB; only the XR, SE 2 and some iPads have 3 GB. Those 4 GB A12/A13 phones get the full hub: bloom (a full-screen half-res bright pass, 4 blur passes and a composite), shadows, every stand's crew and queues animated, and a 300-person hall with 110 walkers. That runs on GPUs the handoff wanted gated at A15+ (`docs/HUB_HANDOFF.md:462`, "Gate it on device class (A15+)"). `adaptQuality` only drops bloom, shadows and resolution after 2.5 s warm-up plus 2.5 s of slow frames. It never reduces the main-thread crowd re-posing, which is CPU-bound on these chips.
- **Trigger:** iPhone XS or iPhone 11: open the hub, then the gate or terminal shot. The bloom is on, and so are all crowds.
- **Fix:** Add a chip tier beside memory, e.g. `static let isLowEnd = isLowMemory || !(MTLCreateSystemDefaultDevice()?.supportsFamily(.apple7) ?? false)` (apple7 = A14). Use it for bloom, the crowd caps and the starting quality. In `adaptQuality`, when quality reaches 1 or 2 also set a `dynamics.lowCPU` flag, so only the focused stand animates (the same path as `isLowMemory && !focused`), and cap hall walkers at 40. Fix the comment.
- **Test:** Make the classification a pure function, `HubDevice.tier(physicalMemory:supportsApple7:)`, with an XCTest table: (4 GB, false) → low-end; (3 GB, true) → low-end; (6 GB, true) → full.
- **Confidence:** High for the RAM facts and the code paths; Medium for frame-time impact (needs a device).

### HUB-05: P3: scene assembly still blocks the main thread for the whole build (first visit worst)
- **Where:** `AirlineEmpireApp/Sources/Hub/HubScreen.swift:96-98,101-130` → `HubScreenModel.init` (`HubScreenModel.swift:300-315`) → `HubSceneController.init` (`HubScene.swift:240-256`, `buildScene` `:291-321`) → first `refresh` → `HubDynamics.apply`/`populateInterior`
- **What:** Only the USDZ reads are async. On the main thread in one go: the procedural meshes, every stand's dressing and crowd, the 300-person interior batch, `MeshResource.generateText` for every gate sign and stand number (`HubSceneBuilder.swift:149,713,808,1306`, not cached across visits), and on the first visit the authored-triangle extraction (`HubAssetLibrary.raw`/`rawBatches` `:156-205`). The spinner keeps turning (Core Animation), but the close button cannot respond until the build ends. On an A12 this is likely well over a second.
- **Fix:** (1) Build the interior crowd lazily (HUB-06). (2) Cache gate and stand number text meshes in `HubModelCache` by string. (3) Split `buildScene` into stages with `await Task.yield()` between layers (the builder already returns per-layer entities), so the close tap is serviced. (4) Wrap the build in `os_signpost` so it can be measured.
- **Test:** `PerformanceBaselineUITests`: add `testHubOpenTime` with `XCTOSSignpostMetric` around the build signpost, run on device, baseline set.
- **Confidence:** Medium (main-thread placement certain; duration not measured).

### HUB-06: P3: interior crowd (up to 300 figures) built on every visit, kept while hidden, and rebuilt mid-visit on a 5 % load change
- **Where:** `AirlineEmpireApp/Sources/Hub/HubScene.swift:590-596`; `AirlineEmpireApp/Sources/Hub/HubDynamics.swift:1154-1216`
- **What:** `apply` runs `populateInterior` on the first snapshot and again whenever `terminalLoad` moves by more than 0.05, whatever the shot. Each run merges up to 190 static figures; authored figures are 920–1 136 triangles (`HUB_HANDOFF.md:239`), so about 200 k triangles. It also builds a 110-walker `LowLevelMesh` crowd. The terminal shot alone can then exceed the 250 k-triangle budget (`HUB_HANDOFF.md:548`). Players who never open the terminal shot still pay the build time and the memory, and a load change causes a hitch in the overview.
- **Fix:** In `HubSceneController.apply`, only mark `interiorDirty = true`. Build or rebuild in `show(.terminal)` (and on load change only while `showsInterior`). Cap the static count by triangles, e.g. `min(count, 150_000 / trianglesPerFigure)`.
- **Test:** App XCTest: after `HubSceneController(layout:)` plus `apply(snapshot)`, assert the interior entity has no children until `show(.terminal)` is called.
- **Confidence:** Medium.

### HUB-07: P3: hub model cache stays resident for the app's life after the hub closes
- **Where:** `AirlineEmpireApp/Sources/Hub/HubAssetLibrary.swift:14-35,85-96`
- **What:** All ~46 prototypes, the CPU vertex copies of authored and procedural geometry (`authoredRaw`, `proceduralRaw`) and the shared `MeshResource`s (`parts`) stay in memory after the hub is dismissed, alongside MapKit. They are freed only on a memory warning. That is reasonable on 6–8 GB devices; on 3 GB ones it is resident memory that invites jetsam while the map is in use.
- **Fix:** Add `HubModelCache.trim()`, which drops `authoredRaw`, `authoredRawFallback` and `proceduralRaw` (CPU arrays) and keeps `prototypes` and `parts`. Call it from `HubScreen.onDisappear`, and call `empty()` there when `HubDevice.isLowMemory`.
- **Test:** XCTest: populate the cache via `HubModels().rawPerson(0, crew: false)`, call `trim()`, and assert `proceduralRaw.isEmpty && authoredRaw.isEmpty`.
- **Confidence:** Medium (design trade-off; residency is certain).

### HUB-08: P3: `openHub` is not iOS 18-gated; on iOS 17 it would present an empty full-screen cover with no way out
- **Where:** `AirlineEmpireApp/Sources/App/GameController.swift:42-44`; `AirlineEmpireApp/Sources/Screens/RootView.swift:269-274`
- **What:** The cover's content is `if #available(iOS 18.0, *) { HubScreen… }` with no else branch, and the deployment target is 17.0 (`project.yml:11`). All four current callers check `#available(iOS 18)`, so this is latent. Any new caller (a notification, a deep link, `HubRequest` restored from state) traps an iOS 17 player behind a blank cover.
- **Fix:** Mark `openHub` `@available(iOS 18.0, *)`, or add `else { Color.clear.onAppear { controller.hubRequest = nil } }` in the cover.
- **Test:** Compile-time with the annotation; or an XCTest that calls `openHub` on an iOS 17 simulator lane and asserts `hubRequest` is cleared.
- **Confidence:** High (latent).

### HUB-09: P3: hub ignores Reduce Motion
- **Where:** `AirlineEmpireApp/Sources/Hub/HubScene.swift:645-657` (idle turntable), `:364-389` (spring flights), `AirlineEmpireApp/Sources/Hub/HubScreen.swift:569-585` (`HubAnchorAppear` scale-in); `HubFacilities.swift:248-288` (reveal)
- **What:** No `accessibilityReduceMotion` or `UIAccessibility.isReduceMotionEnabled` check anywhere in `Sources/Hub` (grep). The rest of the app honours it (`MapChrome.swift:114`, `FleetView.swift:1248`, …). With Reduce Motion on, the camera still orbits by itself after 5 s and swoops between shots.
- **Fix:** In `tick`, `let idle = idleDrift && !resting && !UIAccessibility.isReduceMotionEnabled && …`. In `show`, use `animated: false` (or a short cross-fade) when Reduce Motion is on. In `HubAnchorAppear`, skip the scale under `@Environment(\.accessibilityReduceMotion)`.
- **Test:** UITest launched with `-UIAccessibilityReduceMotionEnabled YES`: read `probe` yaw at t and t+10 s with no touches, and assert it is unchanged.
- **Confidence:** High.

### HUB-10: P3: first framing is never redone on 4:3 windows (framed for the 1376×1032 placeholder)
- **Where:** `AirlineEmpireApp/Sources/Hub/HubScene.swift:342-345,356-362,368-374`
- **What:** The first `show` runs from `HubScreenModel.refresh` before the `ARView` is laid out. `aspect` then returns the 1.33 placeholder and `framedSize` is `.zero`. On a 4:3 iPad (10.2"/10.9"/13" ≈ 1.333), `needsReframe` is false on both counts (aspect equal, `framedSize.width == 0` returns false), and `framedForRealBounds` stays false. The shot keeps its placeholder framing (here the fractions match, so the picture is close). Any later same-aspect size change (Stage Manager resize) is not caught until the player picks a shot.
- **Fix:** First line of `needsReframe`: `if !framedForRealBounds && arView.bounds.height > 0 { return true }`.
- **Test:** XCTest: `HubSceneController(layout:)`, `show(.overview, focus: nil, animated: false)` with zero bounds, set `arView.frame = 1080×810`, and assert `needsReframe` (make it `internal` for tests) is true.
- **Confidence:** High (logic); low visible impact today.

### HUB-11: P3: callout is clamped by two different rules (overlay vs projection)
- **Where:** `AirlineEmpireApp/Sources/Hub/HubScreen.swift:493-507` (`calloutCenter`: hard-coded chrome 214/104/250, 170/110/190, right 330/312/64, keyed on `model.showsInspector`) vs `AirlineEmpireApp/Sources/Hub/HubScene.swift:799-810,904-911` (`calloutBox` from `HubFraming.safeArea` and `inspectorShown`)
- **What:** The box reserved for the callout in `publishProjections` is not where `HubAnchorOverlay` draws it. In landscape with the inspector closed, the overlay lets it reach 64 pt from the right edge, while the reserved box stops at about 0.11 × width (≈93 pt on an 844-pt phone). Pop-ups are never reserved, so a departure pop-up can sit on the callout. The overlap is small today, but these are two sources of truth that will drift (§1.5 of the old audit lists the same three size rules).
- **Fix:** Have `publishProjections` publish the callout's clamped centre (from `calloutBox`) in `HubProjectedAnchor.point`, and delete `calloutCenter`. Reserve pop-up boxes too, or skip pop-ups that intersect the callout box.
- **Test:** XCTest on a pure helper extracted from `calloutBox`: for landscape/regular/portrait sizes, assert the box lies inside `free` and equals the drawn position.
- **Confidence:** Medium.

### HUB-12: P3: while departure pop-ups show, labels are rebuilt, re-sorted and diffed every frame
- **Where:** `AirlineEmpireApp/Sources/Hub/HubDynamics.swift:366-378` (`anchors` builds a new array plus strings per call), `AirlineEmpireApp/Sources/Hub/HubScene.swift:784-786,815-824,827,880`; `HubScreenModel.swift:62-65`
- **What:** `hasMovingAnchors` forces the projection path every frame. `orderedAnchors` is fully re-sorted (`dirty || moving`), a fresh `visible` array is allocated, and `HubAnchorStore.set` runs an Equatable diff over all labels. Every label view is then re-laid out, though only the pop-ups move. At a busy hub at high speed, pop-ups (3.4 s each) are almost always present.
- **Fix:** Sort `snapshotAnchors` only when `anchorsRevision` changes (drop `|| moving` from the sort condition), and project the pop-ups separately, appending them after placement. Keep the pop-up `HubAnchor` values cached and update only `position` and `age`.
- **Test:** App XCTest with a counter on the sort (debug-only), driving `tick` 60× with one pop-up alive: sort count ≤ 1.
- **Confidence:** Medium.

### HUB-13: P3: per-frame component churn in the blueprint and fallback rings
- **Where:** `AirlineEmpireApp/Sources/Hub/HubFacilities.swift:262-264` (ghost `OpacityComponent` set every frame while an upgrade card is open); `AirlineEmpireApp/Sources/Hub/HubDynamics.swift:1308-1310` (ring opacity set every frame until the additive program exists)
- **What:** New components every frame, unlike the route pulses, which already skip unchanged opacity (`:1272-1277`).
- **Fix:** Quantise to about 16 steps and set the component only when the step changes, as `ringSteps` does.
- **Test:** None needed beyond the existing captures. Optional XCTest asserting the component is unchanged across two `update(1/60)` calls at the same step.
- **Confidence:** High (impact small).

### HUB-14: P3: `hubSnapshot` is O(planes × flights) on the main thread every tick
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/HubSnapshot.swift:211,232-260,279-294`; called per tick from `AirlineEmpireApp/Sources/Hub/HubScreen.swift:73,147-157` → `HubScreenModel.swift:333-395`
- **What:** `stage(for:)` filters all `hubFlights` once per grounded aircraft. The refresh also re-reads `UserDefaults` (`HubSeenBuildings.remember`, `HubScreenModel.swift:381-382,468-473`) and joins a route-fan signature string over all links (`HubDynamics.swift:910-911`) on every tick. This is small for a normal save and grows with a late-game fleet at high speed.
- **Fix:** `let flightsByAircraft = Dictionary(grouping: hubFlights, by: \.aircraft)` once, used in `stage(for:)`. Call `HubSeenBuildings.remember` only when an upgrade level changed (compare with the previous snapshot). Build the route signature as a hash (`Hasher`) instead of a string.
- **Test:** Core Swift Testing: a performance-shaped test with 300 aircraft and 2 000 flights asserting `hubSnapshot` returns the same result as before (golden) and runs under a generous bound. Equality with the old implementation is the main check.
- **Confidence:** Medium.

### HUB-15: P3: a new arrival reusing a stand's entity glides in from the old pushback spot
- **Where:** `AirlineEmpireApp/Sources/Hub/HubDynamics.swift:504-515,520-532,586-587`
- **What:** The entity is reused when the stand's next occupant has the same category and livery (the aircraft ID is not compared), and `parkTargets[index]` is kept. So a different jet that takes the stand on the same snapshot as the previous one's pushback "glides" up to 24 m forward instead of being "placed outright" as the comment says. Its dressing and crowd also carry over if the stage signature matches.
- **Fix:** Add `wanted[index]!.aircraftID != current.occupant.aircraftID` to the replace condition, or at least clear `parkTargets[index]` when the ID changes.
- **Test:** XCTest on `HubDynamics`: apply stand 3 = aircraft A at pushback 0.9, then stand 3 = aircraft B (same category and livery, stage nil), and assert the entity's position equals the parked centre immediately.
- **Confidence:** Medium.

## Files touched by proposed fixes
- `AirlineEmpireApp/Sources/Hub/HubScreen.swift` (HUB-01, HUB-07 call site, HUB-09 appear, HUB-11 remove `calloutCenter`)
- `AirlineEmpireApp/Sources/Hub/HubScreenModel.swift` (HUB-01 `requestedHub`, HUB-14 `remember` guard)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/HubSnapshot.swift` (HUB-02, HUB-14)
- `AirlineEmpireCore/Tests/AirlineEmpireCoreTests/HubViewTests.swift` (HUB-02, HUB-14 tests)
- `AirlineEmpireApp/Sources/Hub/HubDynamics.swift` (HUB-03, HUB-04 crowd cap, HUB-06, HUB-12, HUB-13 rings, HUB-15)
- `AirlineEmpireApp/Sources/Hub/HubDevice.swift` (HUB-04)
- `AirlineEmpireApp/Sources/Hub/HubScene.swift` (HUB-04 adaptQuality, HUB-06 lazy interior, HUB-09, HUB-10, HUB-11, HUB-12)
- `AirlineEmpireApp/Sources/Hub/HubSceneBuilder.swift` (HUB-05 text cache, staged build)
- `AirlineEmpireApp/Sources/Hub/HubAssetLibrary.swift` (HUB-05 text-mesh cache, HUB-07 `trim()`)
- `AirlineEmpireApp/Sources/Hub/HubFacilities.swift` (HUB-13 ghost)
- `AirlineEmpireApp/Sources/App/GameController.swift`, `AirlineEmpireApp/Sources/Screens/RootView.swift` (HUB-08)
- Tests: `AirlineEmpireApp/Tests/` (new `HubSceneTests.swift`), `AirlineEmpireApp/UITests/HubViewUITests.swift`, `AirlineEmpireApp/UITests/PerformanceBaselineUITests.swift`

Suggested disjoint split: (A) Core `HubSnapshot` + tests [HUB-02, HUB-14 Core half]; (B) `HubScreen` + `HubScreenModel` + `GameController` + `RootView` [HUB-01, HUB-08, HUB-14 App half]; (C) `HubDynamics` + `HubFacilities` [HUB-03, HUB-06 dynamics half, HUB-12 anchors half, HUB-13, HUB-15]; (D) `HubScene` + `HubDevice` + `HubAssetLibrary` + `HubSceneBuilder` [HUB-04, HUB-05, HUB-07, HUB-09, HUB-10, HUB-11]. Coordinate C/D on the `lowCPU` flag and the lazy interior.

Note: app code was read only, not compiled (macOS-only). Core `swift test --filter HubView` on Linux: 34 tests passed (none cover HUB-02).
