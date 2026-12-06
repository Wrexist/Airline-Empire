# Audit — app-map (AirlineEmpireApp/Sources/Map + Core MapMath/SolarGeometry)

## Summary
The map is in good shape after the BUG-012/057/058/062 work. Fixed items from GAME_AUDIT_2026-10-18 (rival route card "Route closed", card Reduce Motion, AX3 route/flight cards, coastline parse hitch) are verified as fixed and are not repeated here.
The worst live problem is in the Home "next move" row (HomeNextMove.swift). An aircraft that is still on order is reported as idle, so the row shows "0 aircraft are idle" with a pulsing icon. The row's "Nothing is flying" branch is also unreachable.
Rendering and gesture bugs: aircraft noses do not follow their own route lines at high latitude, the camera cannot pan across the dateline, a pinch that starts during a drag counts the pan twice, the follow camera teleports, and the night layer and city lights fall out of step. There are also several P3 accessibility, layout and per-frame cost items.

Counts: P0 0 · P1 1 · P2 6 · P3 13

---

### MAP-01 · P1 · An aircraft on order is reported as "idle", and the row can say "0 aircraft are idle"
- **Where:** `AirlineEmpireApp/Sources/Map/HomeNextMove.swift:115-124`
- **What:** Step 3 picks `snapshot.fleet(of:).first(where: { $0.assignedRoute == nil })`, which ignores status. An aircraft that is `.ordered` (not delivered) or `.inMaintenance` and has no route matches. The title uses `fleetSummary.idle`, and that count only includes `.active` aircraft (`AirlineEmpireCore/.../Session/ReadModels.swift:422-428`). Result: the row shows **"0 aircraft are idle — Parked costs the same as flying. Give it a route."** with `attention: true`, so the icon pulses. It links to an aircraft that Core refuses to assign (`AssignmentEligibility.swift:152`, `.notDelivered`). The same match also hides steps 4 and 5 (growth advice, "watch your flight") until delivery.
- **Repro:** Get past onboarding with every delivered aircraft assigned, then buy a new aircraft with a delivery delay. Home shows "0 aircraft are idle" until it arrives.
- **Fix:** Use `fleet(of:).first { $0.assignedRoute == nil && $0.status.isActive }`. This is the same rule as `FleetSummary.idle` and the `.idle` filter at `AssignmentEligibility.swift:301-306`. Use `count = fleetSummary?.idle ?? 1` only after that match succeeds.
- **Test:** XCTest `HomeNextMoveTests.orderedAircraftIsNotIdle`. Build a GameState past onboarding with all active aircraft assigned plus one `.ordered` aircraft, and assert `resolve(...)?.move` is not `.aircraft(orderedID)` and that the title does not contain "0 aircraft".
- **Confidence:** High

### MAP-02 · P2 · The "Nothing is flying" next move can never appear while rivals fly
- **Where:** `AirlineEmpireApp/Sources/Map/HomeNextMove.swift:156`
- **What:** `snapshot.flights.isEmpty` checks the whole world. `flights` holds every airline's flights (line 212 has to filter by `routes[$0.route]?.airline == player.id` for this reason), so with any active rival the branch is dead. This also kills the paused-game rewrite in `MapHomeBriefing.currentMove` (`MapHomeBriefing.swift:195-203`, "Paused - resume flights"). A paused player whose routes are all crewed gets no move row.
- **Fix:** `!snapshot.flights.values.contains { snapshot.routes[$0.route]?.airline == player.id }`, or use `NetworkSummary.liveFlights == 0`.
- **Test:** XCTest: a state with player routes with aircraft, zero player flights and one rival flight should give `move == .startClock`.
- **Confidence:** High

### MAP-03 · P2 · Aircraft are rotated by true course, not by the on-screen direction of their route (equirectangular distortion)
- **Where:** `AirlineEmpireApp/Sources/Map/MapPresentation.swift:172-181` (heading), `MapFrame.swift:851` → `AircraftSilhouette.swift:236-240`. Same issue in Core: `MapMath.heading` feeds `MapFlight.heading` (`AirlineEmpireCore/.../Session/MapModel.swift:316-346`).
- **What:** `MapMath.heading` returns the great-circle course in degrees from north, and the silhouette is rotated by it directly. On an equirectangular map one degree of longitude is drawn as wide as one degree of latitude, so the drawn direction is `atan2(sinθ / cosφ, cosθ)`. At 60°N a 45° course is drawn at 63°, and ARN→JFK (about 300°) is drawn at about 286°. Aircraft on North Atlantic, Nordic and North Pacific routes visibly cut across the line they fly along, by 15-20°.
- **Fix:** Work out the *screen* heading in the app from map-space points the renderer already has: `atan2(Δx_unwrapped, -Δy * 0.5) * 180/π`, using `MapPoint`s of `position` and of the ahead/behind sample (worldHeight = worldWidth/2, so Δy needs the 0.5 factor). Unwrap Δx across the seam. Keep Core's true course for anything that is not drawing (copy, tests).
- **Test:** XCTest on `InterpolatedFlight.advance`: ARN→JFK at fraction 0.3. Assert the heading matches the angle of the projected segment `project(p(0.29))→project(p(0.31))` within 1°.
- **Confidence:** High (math); the visual size has not been checked on a device.

### MAP-04 · P2 · The camera cannot pan across the dateline; Pacific networks frame as the whole world
- **Where:** `AirlineEmpireApp/Sources/Map/MapView.swift:1009` (`centre`: `min(1, max(0, target.x))`), `MapView.swift:1289-1291` (`clamp`), `MapViewport.swift:35-48` (`fit`)
- **What:** `centre.x` is hard-clamped to [0, 1]. The code comment says x "wraps conceptually", but it does not. At zoom 6 (one sixth of the world per screen) a player looking at Tokyo can pan only about half a screen past 180°, and then the finger is eaten. LAX can only be reached by panning back west across the whole world. `fit` uses the plain min/max longitude, so a NRT/HNL/LAX network gets a near-world-width box and frames at about minimum zoom. The comment on `frameNetwork` admits this.
- **Fix:** Let `centre`, `clamp` and `commitPan` wrap x with `x - floor(x)` instead of clamping. `visibleWorldOffsets`, the caches (offset key) and `reveal` (nearest-copy loop) already handle any centre. In `fit`, if `maxX - minX > 0.5`, shift points with x < 0.5 by +1, fit, then wrap the centre. Expect one cache rebuild ("offsets") when the centre wraps.
- **Test:** XCTest `MapCameraTests`: `commitPan` from centre (0.98, 0.4) with a translation of -0.1 world widths lands at x≈0.08 (not 1.0). `fit` of NRT/LAX points gives zoom > 1.5.
- **Confidence:** High

### MAP-05 · P2 · A pinch that starts while a drag is active counts the pan twice, then drops it (map jumps)
- **Where:** `AirlineEmpireApp/Sources/Map/MapView.swift:1030-1038` (`beginPinch`), `992-1011` (`centre`), `1100-1157` (`commitPan`/`commitZoom`); gestures are combined at `MapView.swift:383-384`
- **What:** `beginPinch` stores `pinchWorld` from a projector built with `liveCenter(size:)`, which already subtracts `panOffset`. `centre()` then solves the anchor from `pinchWorld` *and* subtracts `pan` again, so the map jumps by the current pan amount on the first pinch frame. If the drag ends before the pinch, `commitPan` zeroes `panOffset`, but the anchor solution still includes the old pan, so the map jumps back. `commitZoom` then rebuilds `center` from the anchor, which throws away `commitPan`'s glide target.
- **Repro:** Put one finger down and drag more than 10pt, add a second finger and pinch, then lift the first finger before the second.
- **Fix:** In `beginPinch`, store the anchor relative to the pan: `pinchWorld = unproject(anchor)` computed at `center` with **zero** pan (`centre(at: liveZoom, base: center, size:, pan: .zero)`), so `centre()` applies the pan once. In `commitPan`, if a pinch is active, fold the pan into `pinchWorld` (`pinchWorld.x -= pan.width / worldWidth`, same for y) rather than into `center`.
- **Test:** XCTest: `camera.panOffset = (50, 0)`, `beginPinch(at:)`, `pinch = 1`. `liveCenter(size:)` must equal the centre before `beginPinch`. Then `commitPan(translation: (50,0))`; `liveCenter` must not change.
- **Confidence:** Medium. Depends on DragGesture still being active when the MagnifyGesture begins, which is normal for a staggered two-finger touch.

### MAP-06 · P2 · Airport card facts stay in one row at accessibility sizes
- **Where:** `AirlineEmpireApp/Sources/Map/MapSelectionCards.swift:144-159`
- **What:** The route and flight cards use `MapFactRow` (stacks at AX sizes), but the airport card's four facts (size / slots used / your routes / rivals) are a bare `HStack`. At AX3+ on a 375pt-wide iPhone SE each column is about 80pt, so values and captions wrap letter by letter or get cut off. The card also does not set `scrollsAtAccessibilitySizes`. When expanded with no player routes, the actions (`hub 3D`, create, locked note, market line) are not height-capped (lines 186-193), so the card can grow past the top chrome.
- **Fix:** Replace the `HStack` with `MapFactRow { … }`. Pass `scrollsAtAccessibilitySizes: true` to `MapCardShell`, or apply the 220pt ScrollView cap at AX sizes whenever `expanded`, not only when `!playerRoutes.isEmpty`.
- **Test:** UITest at `UIContentSizeCategoryAccessibilityExtraExtraExtraLarge` on iPhone SE. Tap the home airport, expand it, and assert `ae-airport-create-route` and "Clear selection" are both hittable.
- **Confidence:** High

### MAP-07 · P2 · iPhone landscape (compact height): the chrome covers nearly the whole map
- **Where:** `AirlineEmpireApp/Sources/Map/MapView.swift:441-491` (left column: layer picker, "Follow a flight" and "3D hub" stacked vertically at 44pt each), plus `MapHomeBriefing` at the bottom
- **What:** iPhone landscape is supported (`project.yml:86`). On a 375pt-tall SE in landscape the top chrome is about 50 (clock/speed) + 3×44 + spacing ≈ 210pt and the briefing is about 130pt, which leaves no clear map. `MapViewport` falls back to its 80pt minimum strip (`MapViewport.swift:14-15`), so `frameNetwork` fits the network into a sliver behind the chrome. Only `MapCardShell` reacts to `verticalSizeClass`.
- **Fix:** When `verticalSizeClass == .compact`, lay the left column out as an `HStack` (picker, follow, hub in one row), show the follow and 3D-hub buttons icon-only with accessibility labels, and hide `FirstFlightProgress`/suggestions in the briefing.
- **Test:** UITest in landscape on iPhone SE: read the `usable` rect from the probe (`-AEUITestProbes`, `camera … usable`) and assert height ≥ 120pt.
- **Confidence:** Medium (estimated from the code; check on a simulator)

### MAP-08 · P3 · "Follow" teleports the camera to the flight and only then eases the zoom
- **Where:** `AirlineEmpireApp/Sources/Map/MapView.swift:974-979` (`liveCenter` with `focus`), `1048-1058` (`beginFollow`)
- **What:** `beginFollow` animates only the zoom (`fromCenter: center`). `liveCenter` replaces the centre with `viewport.center(placing: focus)` from the first frame, ignoring `move.fromCenter`. Following a flight an ocean away therefore jumps there in one frame and then zooms. This goes against the doc comment ("Eases in…") and BUG-057's rule that camera intents travel.
- **Fix:** While a move is in flight, blend: `base = lerp(move.fromCenter, viewport.center(placing: focus, zoom:), move.eased(at: date))`. When there is no move, use the focus.
- **Test:** XCTest: `beginFollow` at zoom 2, then `liveCenter(size:at: start+0.01s, focus: far)` should be close to the old centre, not equal to the focus centre.
- **Confidence:** High

### MAP-09 · P3 · The night polygon and the city lights use different clocks
- **Where:** `AirlineEmpireApp/Sources/Map/MapRenderCache.swift:172-197` (night rebuilt only when the game *hour* changes, using the date at that frame) vs `MapFrame.swift:625-651` (`SolarGeometry.darkness` per frame on `snapshot.currentDate`, minute-resolved through `subsolarLongitude`, `MapModel.swift:263-266`)
- **What:** The terminator is built at the first tick of each hour and held for up to 45 game minutes (11°). The lights move every 15-minute tick, so a city can light up while still drawn on the day side, or stay dark inside the shade.
- **Fix:** Key the night layer on the tick (`hour*4 + minute/15`). It is only two 97-point polygons. The alternative is to pass the hour-truncated date to `drawCityLights`.
- **Test:** XCTest: for a date at hh:45, the terminator latitude at a lit city's longitude must put that city on the night side.
- **Confidence:** High

### MAP-10 · P3 · Profit hint counts grounded and disrupted routes as "losing money", and praises an empty network
- **Where:** `AirlineEmpireApp/Sources/Map/MapChrome.swift:360-366`
- **What:** `health <= .weak` includes `.grounded` (no aircraft) and `.disrupted`, but the text says "losing money or flying half-empty". With 1 such route it reads "1 of your routes are…". With zero routes it says "Every route is carrying its weight."
- **Fix:** Count `health == .weak` only (grounded routes are already covered by the Network hint). Return nil when `mine.isEmpty`. Use singular/plural: "1 of your routes is…".
- **Test:** XCTest on the hint text, or move the hint text into a pure function and test that.
- **Confidence:** High

### MAP-11 · P3 · Under VoiceOver, activating the canvas taps the centre of the map
- **Where:** `AirlineEmpireApp/Sources/Map/MapView.swift:390-399`
- **What:** The canvas is one `accessibilityElement()` with an `.onTapGesture`. A VoiceOver double-tap sends the tap to the element's activation point (its centre), which selects whatever is under the screen centre, or clears the selection. Airports, routes and flights are not individually reachable. The hint sends users to other tabs, and that is the only path.
- **Fix:** Add `.accessibilityAction { }` (no-op default action) or `.accessibilityRespondsToUserInteraction(false)` on the canvas element. For reachability, add `.accessibilityActions` or a custom rotor listing the player's airports and airborne flights that set `selection`, like the existing follow menu.
- **Test:** UITest with an accessibility activate on `ae-map-canvas`: the selection must not change.
- **Confidence:** Medium

### MAP-12 · P3 · Bottom cards and the briefing stretch the full width on iPad
- **Where:** `AirlineEmpireApp/Sources/Map/MapView.swift:506-540`
- **What:** The bottom VStack only has horizontal padding. On a 13" iPad in landscape, the briefing's four facts spread across about 1,300pt and a selection card is a screen-wide strip.
- **Fix:** Add `.frame(maxWidth: 560)` on the bottom VStack, centred or leading.
- **Test:** UITest on iPad: the frame width of `ae-home-briefing` is ≤ 600.
- **Confidence:** High

### MAP-13 · P3 · Demand arcs draw on one world copy only
- **Where:** `AirlineEmpireApp/Sources/Map/MapFrame.swift:252-279`
- **What:** Routes, trails, airports and lights loop over `worldOffsets`/`copies`, but opportunities project only offset 0. Zoomed out, or parked on the dateline, the second coastline copy has its airports but no dashed proposals, so a first-session player's arcs can look missing.
- **Fix:** Loop `for offset in MapGeodesy.copies(of: unwrapped, visible: worldOffsets)` as `drawRoute` does.
- **Test:** None practical beyond the UI probe; cover `copies` in Core `MapPresentationTests`.
- **Confidence:** High

### MAP-14 · P3 · "Follow a flight" menu cannot tell flights apart and is unbounded
- **Where:** `AirlineEmpireApp/Sources/Map/MapView.swift:445-462`
- **What:** Every airborne player flight is listed as "ARN to LHR". Several aircraft on one route are identical rows, and late game the menu has hundreds of entries. It is also rebuilt (`model.flights.filter`) on every body pass, including each pinch frame.
- **Fix:** Label with progress or registration ("ARN to LHR · 40%"), sort by destination, and cap the list (for example the 20 nearest the camera).
- **Confidence:** High

### MAP-15 · P3 · VoiceOver map summary grammar
- **Where:** `AirlineEmpireApp/Sources/Map/MapView.swift:702-712`
- **What:** It says "1 routes across 1 airports" and "1 world events active".
- **Fix:** Pluralise, for example with the inflection `^[\(n) route](inflect: true)` or a helper.
- **Confidence:** High

### MAP-16 · P3 · Flight card reads progress twice to VoiceOver
- **Where:** `AirlineEmpireApp/Sources/Map/MapSelectionCards.swift:464-476`
- **What:** `MapFact("progress", …)` is followed by a bare `ProgressView(value:)`, which VoiceOver announces as another percentage.
- **Fix:** Add `.accessibilityHidden(true)` to the `ProgressView`.
- **Confidence:** High

### MAP-17 · P3 · Per-frame allocations and gradient work in the draw
- **Where:** `MapFrame.swift:295` (`geometry.routes = replay.hits.map{…}`, O(routes) array per frame), `MapFrame.swift:452-468` (`labelAnchors` dictionary per frame), `664-680` (`airportMovements` dictionary per frame), `184-236` (per-event `points` array per frame), `500-537` (two `Gradient` + radial fills per visible airport per frame under Network/other layers), `625-651` (≈90 `SolarGeometry.darkness` trig calls per frame although the date only changes per tick)
- **What:** None of these is large on its own, but they all run 30 times a second on the main thread while idle.
- **Fix:** Store `replay.hits` directly (make `Geometry.routes` the `[CachedRouteHit]` type). Cache darkness per airport per revision in `MapRenderCache`. Make the airport heat `Gradient`s static, keyed by colour.
- **Test:** Existing probe `worstMs`/`totalMs` in `PerformanceBaselineUITests`.
- **Confidence:** High (code); impact not measured

### MAP-18 · P3 · Night layer ends at ±1 world during an over-pinch below minimum zoom
- **Where:** `AirlineEmpireApp/Sources/Map/MapRenderCache.swift:300-301` (lon −540…540 → x −1…2) vs `MapPresentation.swift:78-86` (offsets up to ±2), `MapView.swift:961-965` (resisted zoom can reach about 0.3)
- **What:** While over-pinching, visible x reaches about −1.6…2.6. The geography draws there but the night does not, so a hard vertical edge of shade appears for the rest of the gesture.
- **Fix:** Generate the terminator per `visibleWorldOffsets` (one 0…1 polygon translated per offset) instead of a fixed three-world span.
- **Confidence:** High (transient)

### MAP-19 · P3 · Copy: hyphen and "x" in the paused prompt
- **Where:** `AirlineEmpireApp/Sources/Map/MapHomeBriefing.swift:197-198`
- **What:** It reads "Paused - resume flights" and "Run at 1x". Elsewhere the copy uses an em dash and "1×" (`HomeNextMove.swift:208`).
- **Fix:** "Paused — resume flights", "Run at 1×."
- **Confidence:** High

### MAP-20 · P3 · Dead and garbled comments, unused parameter
- **Where:** `MapView.swift:196-199` (a duplicate of the comment at 161-164, with a mojibake "?" in place of the dash), `MapFrame.swift:1049` (orphan doc comment "The viewport as a rectangle in normalised map space."), `MapPresentation.swift:395-403` (the `place` doc comment is attached to `labelZoomThreshold`), and `MapSelectionCards.swift:448` (`MapFlightCard.model` is never read)
- **Fix:** Delete or move them, and drop the `model` parameter (with its call site at `MapChrome.swift:256`).
- **Confidence:** High

---

### Verified fixed (not reported)
GAME_AUDIT #2 (rival route card opening "Route closed") is now guarded by `route.isPlayer` at `MapSelectionCards.swift:356`. Card Reduce Motion is handled in `MapCardShell` (line 80). AX3+ route and flight cards: `scrollsAtAccessibilitySizes`. The coastline parse hitch is handled by `WorldGeometry.warm()` from `AirlineEmpireApp.swift:34`. iPad map state now survives a resize (`MapScreenMemory`). BUG-012 dateline arcs (`MapMath.unwrap` + `copies`): correct. The terminator formula and pole selection (`MapRenderCache.swift:299-311`) were checked as correct: night goes to the south pole when declination ≥ 0. `greatCirclePoint` handles d≈0. The arrival heading snap is fixed.

### Files touched by proposed fixes
- `AirlineEmpireApp/Sources/Map/HomeNextMove.swift` (MAP-01, MAP-02)
- `AirlineEmpireApp/Sources/Map/MapHomeBriefing.swift` (MAP-07 compact, MAP-19)
- `AirlineEmpireApp/Sources/Map/MapPresentation.swift` (MAP-03, MAP-20)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/MapModel.swift` (MAP-03 optional screen-heading helper)
- `AirlineEmpireApp/Sources/Map/MapView.swift` (MAP-04, MAP-05, MAP-07, MAP-08, MAP-11, MAP-12, MAP-14, MAP-15, MAP-20)
- `AirlineEmpireApp/Sources/Map/MapViewport.swift` (MAP-04 fit)
- `AirlineEmpireApp/Sources/Map/MapSelectionCards.swift` (MAP-06, MAP-16, MAP-20)
- `AirlineEmpireApp/Sources/Map/MapChrome.swift` (MAP-10, MAP-20 call site)
- `AirlineEmpireApp/Sources/Map/MapRenderCache.swift` (MAP-09, MAP-17, MAP-18)
- `AirlineEmpireApp/Sources/Map/MapFrame.swift` (MAP-03 call, MAP-13, MAP-17, MAP-20)
- Tests: `AirlineEmpireApp/Tests/MapCameraTests.swift`, new `AirlineEmpireApp/Tests/HomeNextMoveTests.swift`, `AirlineEmpireCore/Tests/AirlineEmpireCoreTests/MapPresentationTests.swift`
