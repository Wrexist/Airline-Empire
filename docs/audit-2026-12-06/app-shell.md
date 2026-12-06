# Audit: app-shell (App/, Audio/, RootView, project.yml/entitlements)

## Summary
The shell is in good shape: earlier fixes are all still in place (BUG-040 initial scene phase, the Game Center cancel status, the AirPods restart while in a game, the save-mark skip, and the off-main import). Nothing found is a crash or a data loss.
The real defects are state that one path forgets to reset: `hubRequest` survives `quitToMenu`, derived caches survive an `eraCeiling` change, and the menu music never comes back after a system audio restart. The rest is lifecycle and perf hardening.
11 findings: 0 P0, 0 P1, 4 P2, 7 P3.

## Findings

### SHELL-01 — P2 — A stale `hubRequest` survives quitToMenu, so the next airline opens straight into the old airport's 3D hub
- **Where:** `AirlineEmpireApp/Sources/App/GameController.swift:892-940` (`quitToMenu` clears `mapRouteRequest` at :893 but never `hubRequest`). Presented from `AirlineEmpireApp/Sources/Screens/RootView.swift:269`.
- **What:** `hubRequest` is per-game presentation state, the same as `mapRouteRequest`. Suppose the airline collapses while the hub cover is open (the pump keeps running under the hub). `RootView.state` becomes `.gameOver` and `GameShell` is torn down with the cover. A presenter that is removed does not reliably write `nil` back through the `fullScreenCover(item:)` binding. The player taps "Start a new airline", which calls `quitToMenu()`, and `hubRequest` is still set. When the new `GameShell` mounts, the cover presents at once for the previous airline's airport. While `hubRequest != nil`, `awayReportPresented` (RootView.swift:358) also holds back the away sheet.
- **Repro:** iPhone, iOS 18+. Open the hub. Let the airline collapse (or force game over in a fixture). Tap Start a new airline, then found an airline. The hub cover opens with no input.
- **Fix:** Add `hubRequest = nil` next to `mapRouteRequest = nil` in `quitToMenu()`. Also clear it in `begin(...)` / `startNewGame` for the load path.
- **Test:** XCTest in `AirlineEmpireApp/Tests`: set `controller.openHub("XXX")`, call `quitToMenu()`, and assert `controller.hubRequest == nil`. A UI test in `HubViewUITests` can cover game over with the hub open, then a new airline, and assert no `HubScreen`.
- **Confidence:** High that the reset is missing. Medium on SwiftUI leaving the binding set when the presenter is removed.

### SHELL-02 — P2 — Changing `eraCeiling` (Pro bought, restored or lapsed) does not invalidate derived caches, so map advice and the aircraft market stay on the old tier while paused
- **Where:** `AirlineEmpireApp/Sources/App/GameController.swift:464-473` (didSet). The caches that depend on the ceiling are `mapModel` :382-389 and `homeNextMove` :371-380, which use `recommendationAirports` :397-406, plus `aircraftMarketComparison` :334-342, which uses `min(era, eraCeiling)`.
- **What:** The didSet forwards to the session and calls `checkEraCeiling`. It never calls `invalidateCaches()` and never bumps `mapRevision`. `refresh()` only invalidates when the tick or the event count moves (`changed`, :1388-1407). A paused game, which is how every game starts and how loads arrive, therefore keeps serving caches built for the old ceiling. The effects:
  - The free-region dashed "open a route" arcs and the first-route recommendation keep filtering a new Pro player.
  - The aircraft-market comparison stays limited to the free era.
  - Map views keyed on `mapRevision` do not redraw.

  At launch, `entitlements.access` resolves after `.onChange(... initial: true)` has already set `.regional`, so a Pro player who taps Continue quickly also hits this.
- **Repro:** Load a free game (paused) and open the aircraft market for a route. Buy Pro from the paywall. Newer-era aircraft and the non-free recommendations do not appear until you unpause or issue a command.
- **Fix:** In the `eraCeiling` didSet, after the guard, add `invalidateCaches(); cachedRecommendationAirports = nil; mapRevision &+= 1; airportInvestmentRevision &+= 1; passengerExperienceRevision &+= 1`.
- **Test:** XCTest: build a controller with a loaded free fixture, read `aircraftMarketComparison(for:)` and `mapModel`, set `eraCeiling = .empire`, and assert the results are recomputed (different eligible set, `mapRevision` incremented).
- **Confidence:** High.

### SHELL-03 — P2 — On the menu, music never resumes after a route change or interruption (AirPods, call, Siri) until the scene leaves and comes back
- **Where:** `AirlineEmpireApp/Sources/Audio/Feedback.swift:51` and `:77-82` (`onSystemRestart` only resets the facade). `AirlineEmpireApp/Sources/Audio/AudioEngine.swift:273-281`. `AirlineEmpireApp/Sources/App/GameController.swift:945-947` (`playMenuSoundscape` is only called from `quitToMenu` and the `.task(id: scenePhase)` at `AirlineEmpireApp.swift:120`).
- **What:** The audit fix for 2026-10-18 #1 relies on the next snapshot re-deriving the soundscape. In a game, `refresh()` runs at 4 Hz, so that works. On the menu there is no session, no pump and no refresh, so after `restartAfterSystemStop` resets the facade nobody calls `updateSoundscape` again. The `.inactive → .active` path is covered by the scene task; an AirPods connect or disconnect (an `AVAudioEngineConfigurationChange` without a phase change) is not.
- **Repro:** Launch to the menu with music on. Connect or disconnect AirPods. The menu music stays silent.
- **Fix:** Have `Feedback` remember the last `updateSoundscape` inputs (state, speed, stage) and replay them from the `onSystemRestart` closure after `forgetContinuousLayers()`. A smaller alternative: in `onSystemRestart`, when `director == nil`, call `updateSoundscape(state: nil, speed: .paused, stage: .healthy)`.
- **Test:** XCTest with an injectable `AudioEngine` seam (protocol): simulate the restart callback with `director == nil` and assert `setMusic("music_menu", …)` is called again.
- **Confidence:** High.

### SHELL-04 — P2 — Opening a save decodes the whole file on the main actor (the import path was fixed, the slot load was not)
- **Where:** `AirlineEmpireApp/Sources/App/GameController.swift:549-570` (`ContentCatalog.loadBundled()` and `manager.load(slot:)` run synchronously in a `@MainActor` method; `SaveStore.swift:183-199` reads and JSON-decodes each generation, falling back to the backups). The same applies to `startNewGame` :499-501 and the DEBUG `loadGame(fileURL:)` :626-653.
- **What:** `importCampaign` was moved off-main because a late-game save froze the menu (:678-686). Tapping Continue on a slot does the same read and decode on the main thread with no progress UI. A corrupt latest generation decodes more than once, because it falls back to backups.
- **Repro:** Open a multi-year save on an older device. The menu freezes for the length of the decode.
- **Fix:** Make `loadGame(slot:)` async. Do the catalog load, the `manager.load` and the `meta` lookup inside `Task.detached(priority: .userInitiated)`, as `importCampaign` does, set `isImporting` (or an `isLoading`) for the menu, then call `begin(...)` on the main actor with a `session == nil` re-check.
- **Test:** XCTest: load a large fixture via `loadGame(slot:)` and assert the main actor stays responsive. Simpler: assert the function is `async` and `isLoading` toggles. `PerformanceBaselineUITests` can add a continue-from-save metric.
- **Confidence:** High.

### SHELL-05 — P3 — The pump loop runs one more pump after cancellation and does not cap elapsed time; `setPumping(true)` ignores the scene phase
- **Where:** `AirlineEmpireApp/Sources/App/GameController.swift:1143-1156` (loop), plus the unconditional `setPumping(true)` at :545, :604 and :648.
- **What:**
  - `try? await Task.sleep` swallows the `CancellationError`, so a cancelled task still runs one `session.pump` and one `refresh` before `while !Task.isCancelled` stops it. That happens on every `.inactive`, after `saveAndQuit`'s pause, and on each restart of the pump.
  - The async tails of `startNewGame`, `begin` and `loadGame(fileURL:)` call `setPumping(true)` whatever the scene phase. If the player backgrounds during a long load catch-up ("Catching up…") and changes speed first, the pump restarts in the background.
  - `ContinuousClock` counts suspension, and `GameSession.pump` (Core `GameSession.swift:188`) has no cap. The first wake after resuming can therefore feed hours of elapsed time at the chosen speed, around the catch-up cap, if it runs before the scene-phase handler cancels it.
- **Fix:**
  - After the sleep, add `guard !Task.isCancelled else { return }`.
  - Clamp elapsed time: `let seconds = min(…, 1.0)`.
  - Store `isSceneActive` (set in the scene-phase handler) and replace the three tail calls with `setPumping(isSceneActive)`.
- **Test:** XCTest: `setPumping(true)` then `setPumping(false)`; assert the session's tick count does not move after cancellation (fake session or a short sleep). Also: with the scene marked inactive, `begin(...)` must not leave `pumpTask` non-nil.
- **Confidence:** High on the extra iteration and the missing cap. Medium on the background runaway, which needs a narrow sequence.

### SHELL-06 — P3 — Skipping the unchanged-state save leaves `savedAt` stale, so a cold relaunch credits foreground time as time away
- **Where:** `AirlineEmpireApp/Sources/App/GameController.swift:773-785` (the mark skip) together with `:560-562` (cold-load absence = `now - meta.savedAt`).
- **What:**
  1. A game is paused and saved on a background at T0.
  2. The player returns briefly, too short for a catch-up, so the state is unchanged.
  3. They sit in the paused game for two hours, then background. The save is skipped because the mark matches, so `savedAt` stays at T0.
  4. The OS kills the app. On the next launch the catch-up credits T0 to now, including the two hours the player was in the app.
- **Fix:** When skipping, still record the leave time. Either persist `backgroundedAt` as wall-clock time per slot in UserDefaults and use `max(savedAt, thatStamp)` in `loadGame`, or add a Core `SaveStore.touchMeta(slot:at:)` and call it in the skip branch.
- **Test:** Core (Swift Testing): `touchMeta` updates `savedAt` without rotating backups. App XCTest: two `saveOnBackground` calls with an unchanged mark both advance the recorded leave time.
- **Confidence:** Medium.

### SHELL-07 — P3 — iPad Split View resizing still swaps NavigationSplitView and TabView, rebuilding the Airline, Finance and World tabs
- **Where:** `AirlineEmpireApp/Sources/Screens/RootView.swift:242-263`.
- **What:** This is 2026-10-18 audit item #4, partly mitigated: `mapMemory` keeps the map's place. Crossing the size-class line still discards the navigation paths, open sheets and scroll positions of the other three tabs, because the container type changes.
- **Fix:** On iOS 18+, use a single `TabView` with `.tabViewStyle(.sidebarAdaptable)`, which adapts sidebar and tab bar without changing identity. Keep the current branch only for iOS 17 (the deployment target is 17.0, `project.yml:11`).
- **Test:** UI test on an iPad simulator: push a screen in the Finance tab, resize to compact (`XCUIDevice` orientation plus Split View is not scriptable, so use a `FoldableLayoutReviewTests`-style size-class override) and assert the pushed screen survives.
- **Confidence:** High that the swap remains.

### SHELL-08 — P3 — Every inactive→active return (Notification Center, Control Center, a banner) re-activates the audio session on main and can raise the unprompted paywall
- **Where:** `AirlineEmpireApp/Sources/App/AirlineEmpireApp.swift:103-105` and `:115-131`. `AirlineEmpireApp/Sources/Audio/Feedback.swift:69-72`. `AirlineEmpireApp/Sources/Audio/AudioEngine.swift:210-219` and `:283-306`.
- **What:**
  - `.active` runs `applicationWillEnterForeground()`, which calls `resume()`, which calls `setCategory` and `setActive(true)` (blocking IPC, which Apple advises against on main), then `engine.start()` and `play()` on every voice. That happens even though the engine was never suspended, since `.inactive` does not suspend it.
  - The comment at :95-100 says only a real background should touch the route.
  - The same `.task(id: scenePhase)` calls `entitlements.nudgeIfDue()`, whose doc says it fires "when the app returns to the foreground". A Control Center pull mid-decision can therefore pop the paywall when the policy window is due.
- **Fix:**
  - In `Feedback.applicationWillEnterForeground`, resume only if the engine was suspended (`audio.isRunning == false`).
  - In the app, track `wasBackgrounded`, set on `.background`. Run `applicationWillEnterForeground` and `nudgeIfDue` only on a `.background → .active` transition, and clear the flag afterwards.
- **Test:** XCTest with a fake `AudioEngine`: `.inactive → .active` does not call `resume`, and `.background → .active` does. Entitlements test: `nudgeIfDue` is not called on an inactive round-trip.
- **Confidence:** High.

### SHELL-09 — P3 — The audio facade records a music or ambience state as applied even when the engine dropped the call
- **Where:** `AirlineEmpireApp/Sources/Audio/Feedback.swift:284-299` and `:243-254`. `AirlineEmpireApp/Sources/Audio/AudioEngine.swift:422` and `:381` (`guard canStartNodes … else { return }`).
- **What:** `applyMusic` and `applyAmbience` store `musicState`, `lastMusicGain` and `lastMix` before calling the engine. While the engine is down, `setMusic` and `startAmbience` return early. The cases are: an interruption has begun but its `.ended` notification has not arrived (Apple does not guarantee it), `configureSession` failed, or `prepare` found no output. Afterwards the facade believes the bed is playing and never asks again. Only a system-restart callback or a scene-phase round-trip recovers it. The same root cause made the old BUG-025 and the 10-18 #1 bug.
- **Fix:** Have `setMusic` and `startAmbience` return `Bool` (applied or not). Commit the facade state only on `true`, or guard both apply functions with `audio.isRunning` and leave the state untouched.
- **Test:** XCTest with a fake engine whose `canStartNodes` is false: call `updateSoundscape`, then flip it to true and call `updateSoundscape` with the same inputs. Assert `setMusic` is called the second time.
- **Confidence:** High.

### SHELL-10 — P3 — Audio `prepare()` decodes and trims about 9.4 MB of WAV (61 files) on the main actor at the first `.active`, along with the session activation
- **Where:** `AirlineEmpireApp/Sources/Audio/AudioEngine.swift:116-195` (`loadBuffer` and `applyCategoryTrim` loop over every sample), called from `AirlineEmpireApp/Sources/App/AirlineEmpireApp.swift:117`.
- **What:** The work runs on the first interactive frames after launch. The file comment calls it "milliseconds", but about 9.4 MB of PCM plus a per-sample multiply is a visible hitch on older devices, and `setActive(true)` blocks. Haptic `prepare()` (`Haptics.swift:25-33`) is also called only at activation, and `UIFeedbackGenerator.prepare` only lasts a few seconds, so it buys nothing for later cues.
- **Fix:** Decode the buffers in a `Task.detached`. `AVAudioPCMBuffer` is not Sendable, so decode into `[Float]` arrays, or use a nonisolated helper returning `sending` buffers, then build the graph on main. Move the session configuration off main. For haptics, call `prepare()` right before a likely cue (for example in `emit` for the next one) or drop it.
- **Test:** `PerformanceBaselineUITests`: add a launch-to-first-interactive metric with `-AEUITestProbes`, and assert audio "engine running" arrives without a hitch over budget.
- **Confidence:** Medium on the size of the hitch; the work is certainly on main.

### SHELL-11 — P3 — App-scene body observes `controller.snapshot`, Game Center start waits on the App Store, and leaderboard submission has no background time
- **Where:**
  - `AirlineEmpireApp/Sources/App/AirlineEmpireApp.swift:50-59`. The `onChange` value reads `controller.snapshot` in `App.body`, so the scene body re-evaluates on every published snapshot (each tick, up to several per second at 16x).
  - `:42-45`. `gameCenter.start()` runs only after `await entitlements.start()`, which awaits `refreshEntitlement` and the network `loadProducts`.
  - `AirlineEmpireApp/Sources/App/GameCenter.swift:178-189`. `submitScores()` starts an unprotected `Task` at `.background` and swallows errors. If the process is suspended first, scores are lost until the next background.
- **Fix:**
  - Move the Game Center `onChange` into `RootView`, or expose a `progressionFingerprint` stored property on `GameController`, updated in `refresh()` only when it changes, and observe that.
  - Call `gameCenter.start()` before `await entitlements.start()`; it does not block.
  - Wrap `submitScores` in `UIApplication.beginBackgroundTask`, ending it after the loop.
- **Test:** XCTest: `GameCenter.submitScores` with a stub reporter ends its background task. App test: Game Center start is not delayed by a stalled `Entitlements.start` (fake store that never returns).
- **Confidence:** High on the code paths; Medium on the perf impact.

## Also noted (not findings or already known)
- The app target Swift language mode is still not pinned to 6 (no `SWIFT_VERSION` or `SWIFT_STRICT_CONCURRENCY` in `AirlineEmpireApp/project.yml`). This is already listed in `docs/GAME_AUDIT_2026-09-25.md` follow-ups. I found no concrete Swift 6 isolation errors in this area: the `FeedbackKey` default, `AEAppDelegate` and the expiration handler use `assumeIsolated` on paths that are main-thread by contract.
- Checked and correct:
  - Game Center cancel and not-authenticated now map to `.signedOut`.
  - BUG-040 is fixed with `initial: true`.
  - `.inactive` does not suspend audio.
  - Interruption, route-change and media-reset observers all exist.
  - `quitToMenu` resets audio and caches.
  - All `openHub` callers gate on iOS 18 (the deployment target is 17).
  - Orientation lock and unlock are paired in `HubScreen.onAppear/onDisappear`.
  - The entitlements file carries only Game Center.
- Minor copy issue: `RootView.swift:471` shows the best month as a raw `"%04d-%02d"` (for example "2031-04") instead of a localized month and year.
- Minor perf: `GameOverView` recomputes `dashboardModel()` twice per body (`RootView.swift:398`, `:479`) instead of using `controller.dashboard`.

## Files touched by proposed fixes
- AirlineEmpireApp/Sources/App/GameController.swift (SHELL-01, 02, 04, 05, 06)
- AirlineEmpireApp/Sources/App/AirlineEmpireApp.swift (SHELL-08, 11)
- AirlineEmpireApp/Sources/App/GameCenter.swift (SHELL-11)
- AirlineEmpireApp/Sources/Audio/Feedback.swift (SHELL-03, 08, 09)
- AirlineEmpireApp/Sources/Audio/AudioEngine.swift (SHELL-09, 10)
- AirlineEmpireApp/Sources/Audio/Haptics.swift (SHELL-10)
- AirlineEmpireApp/Sources/Screens/RootView.swift (SHELL-07)
- AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveStore.swift (SHELL-06, optional touchMeta)
- Tests: AirlineEmpireApp/Tests (new GameControllerLifecycleTests.swift, FeedbackFacadeTests.swift), AirlineEmpireCore/Tests (SaveStore touchMeta)
