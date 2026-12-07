# Whole-game audit and fixes — 6 December 2026

**State before.** `main` @ `81c2bdb` (PR #55), 1.2.1 live. The last `Launch safety` run on
`main` was red (a StoreKit test-certificate flake, CI-01).

**What ran.** Ten read-only audits, one per area, every finding checked against the current
code (items already fixed by PRs #53–#56 were confirmed and left out). Then one fix agent per
area, each in its own git worktree with its own files, merged into
`claude/full-audit-fixes` (PR #57). The full reports, with file:line evidence, the fix and
the test for each finding, are in [`docs/audit-2026-12-06/`](audit-2026-12-06/).

| Area | Report | Findings (P1 / P2 / P3) | Result |
|---|---|---|---|
| Simulation and economy | `core-sim.md` | 1 / 3 / 9 | all fixed |
| Rival airlines | `core-rivals.md` | 1 / 5 / 9 | fixed; RIV-06 (TD-035/036) left for its own balance phase |
| Saves and session | `core-persistence.md` | 1 / 3 / 12 | fixed; CORE-06, CORE-16 partial |
| App shell, audio, Game Center | `app-shell.md` | 0 / 4 / 7 | fixed; SHELL-07 left out on purpose |
| Map | `app-map.md` | 1 / 6 / 13 | fixed; MAP-17 partial |
| Route, fleet, aircraft screens | `app-screens-ops.md` | 1 / 9 / 20 | fixed |
| Briefing, finance, airport screens | `app-screens-mgmt.md` | 1 / 5 / 22 | fixed |
| 3D hub | `app-hub.md` | 1 / 3 / 11 | fixed; HUB-05, HUB-12 partial |
| Purchases and compliance | `app-monetization.md` | 4 / 5 / 9 | fixed; MON-13 partial |
| CI, tests, design system | `ci-tests-design.md` | 3 / 9 / 16 | fixed; CI-12 partial |

No P0 (crash or certain data loss) was found anywhere.

## The ones that mattered most

- **MON-01** a purchase could lose its "purchased" outcome to an overlapping entitlement
  refresh. Refreshes are now coalesced and success comes from the verified transaction.
- **MON-04** Lifetime plus a family-shared renewing subscription said "Nothing renews" and
  hid Manage subscription.
- **CORE-01** failed autosaves were never shown. A calm banner now appears with Try again
  and Export backup.
- **CORE-03** recovering from a backup could rotate the broken file over a good backup.
  Broken generations are now quarantined, and a daily restore point exists.
- **CORESIM-01** an aircraft could be assigned to a route it can never reach: billed, never
  flying, demand still booked.
- **CORESIM-02** fares changed after midnight's bookings were paid at the new fare.
- **RIV-01** a rival's fare cut was permanent, so one aircraft for one week could break a
  rival route for good.
- **MGMT-01** Finance told an overdrawn, loss-making airline in green that last month made
  money.
- **HUB-01** closing the hub leaked the whole 3D scene through a closure cycle.
- **CI-01/02/03** the red `Launch safety` (StoreKit flake), UI helpers that could let tests
  pass without testing, and merges to `main` cancelling each other's checks.

## Found in this branch's own screenshots and fixed

- Fleet health rows drew two chevrons (the APP-OPS-19 fix added one the List already drew).
- Route detail listed every aircraft busy elsewhere as its own "Already on a route" row; now
  one summary line, and only actionable reasons are listed.

## Behaviour changes the owner should know about

- **Balance.** Route profit now includes passenger service (~$9 a passenger), the boom-rush
  reward is capped at $1M, a new route's first day books ~6% less, a mid-month lease pays a
  pro-rata first month, administration closes the routes it empties. Rivals recover fares
  after the player leaves, shed long-idle leases and close routes they no longer fly.
- **Purchases.** The subscribe button always names the billed amount ("$0.99 first week,
  then $8.99/week"). Subscribers see a "Switch to Lifetime" row in Settings (MON-10, owner
  to confirm). A just-expired, still-renewing subscription stays Pro for up to 3 days
  offline (MON-06).
- **Look.** Light-mode positive, negative and caution colours are darker to pass 4.5:1;
  the sunrise glyph uses a darker ember. Screenshots in light mode differ slightly.
- **Hub.** 4 GB phones (XS, 11, 12 mini, 13 mini) get the reduced tier. Background traffic
  jets at each airport look different once (seeds now per stand), then stay stable.
- **CI.** Xcode pinned to 26.6 everywhere (the version releases archive with), the two
  long Core tests moved to the ten-year job, runs on `main` are never cancelled.

## Left open on purpose

- **SHELL-07** iPad Split View resizes still rebuild the non-map tabs. The fix switches the
  iPad shell to the iOS 18 adaptable tab view, which changes how the iPad looks: an owner
  decision, not a bug fix.
- **HUB-05** staged (yielding) hub scene build; **HUB-12** per-frame label equality while a
  pop-up moves; **MAP-17** two small per-frame dictionaries; **MON-13** pausing the paywall
  sky off screen; **CORE-06** `savedAt` in the envelope; **CORE-16** a real v10 save fixture
  (none exists).
- An unreachable aircraft shows in the picker as "N km beyond its range" (distance to the
  nearer end) rather than a dedicated "parked too far away" reason; a new `Blocker` case
  would be cleaner.

## Needs a device

Purchases across a renewal in airplane mode (MON-06), hub memory after five open/close
cycles in Xcode's Memory Graph (HUB-01), hub frame time on an iPhone XS/11, AirPods
connect/disconnect on the menu (SHELL-03), VoiceOver on the map (MAP-11), landscape iPhone
SE map chrome (MAP-07), the save-health banner's look with the tab bar.
