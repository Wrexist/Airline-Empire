# Rival estimator balance phase (2026-12, RIV-06 = TD-035 + TD-036)

Everything here is **MEASURED** with the probes in `AirlineEmpireCore/Sources/AE*`,
before and after the change, on the same seeds. Baseline binaries were built
from `main` after PR #57.

## 1. What changed

- **TD-035.** `CompetitorAISystem.airframeDayValue` priced `rotations × 2`
  flights a day. It now prices the flights that will fly
  (`ScheduleRealisation`, new, `Systems/ScheduleRealisation.swift`): a walk of
  one airframe's day through the scheduler's and flight system's own rules,
  using only existing constants, times the share of days the airframe is not in
  a check. Every caller of the estimate gets it: the rival ranking, Next
  Moves (`airframeResult`), the aircraft comparison and the configuration quote.
- **TD-036.** `candidateMarkets` priced a candidate at the airframe's maximum
  rotations. It now prices the frequency the airframe would **settle at**
  under `manageRoutes`' own load rule (`CompetitorAISystem.settledRotations`):
  open at `initialRoundTrips`, add a trip while the expected load stays above
  `expandLoadFactor`, stop at the airframe's maximum. On a thin market that is
  the opening frequency; on a big one it is still the maximum.

No tuning constant changed. The estimate stays pure and deterministic (no RNG,
every floating-point sum in a fixed order); the day walk is memoised, which is
transparent because it is a pure function of its key.

## 2. Why flights go unflown (the model, validated)

Three mechanisms, all already in the engine:

1. **Disruption.** `1 − currentReliability` per departure; a fifth cancel, the
   rest are delayed 45–240 min and rolled again. A cancelled leg strands the
   airframe at the wrong end, so its return leg expires too.
2. **Tick drift.** Rotations are planned back to back to the minute, but a leg
   boards on the tick its airframe is free and departs a tick later, and
   arrivals and turnarounds round up to whole 15-minute ticks. Each leg of a
   packed day is later than the last until one is 240 min late and expires,
   with its return. With disruption switched off, Frankfurt–London on a KT95 at
   five rotations flies 8 of 10 legs. This, not "slack", is why five-rotation
   days complete about 80%. (The scheduler itself is not changed here; it is
   recorded in TD-035.)
3. **Checks.** An airframe stands `maintenanceCheckDays` (one more if its last
   leg is still turning round at midnight) every
   `(1 − threshold) / conditionPerDay(blockHours)` flying days: 4–8% of days.
   AE-044's one-month windows mostly missed this (no check falls in a new
   airframe's first months), which is why Gothenburg–London read 81% in
   February and 88% over a year.

`ae-demand completion` (new mode), 13 markets × 7 airframes, 12 months:

| Flown at | Rows | Ledger completion | Model | Mean abs error |
| --- | ---: | ---: | ---: | ---: |
| each airframe's maximum | 77 | 87.7% | 88.2% | 0.55 pt |
| two round trips | 77 | 93.8% | 94.2% | 0.50 pt |

## 3. Mispricing: the estimator against the ledger

`ae-demand capacity` on the AE-044 markets (FRA, HAM, DUB, EDI, GOT, PMI, KEF,
BLL, NCE, BGO, VCE, MAN to LHR/CDG and JFK–ORD) × NA70, KT72, AV90, KT95,
NA160, MR180, PA184, seed 2030, estimate taken on day 0, ledger over the next
12 months. "Agree" is the AE-044 ordering test (best airframe by a month less
lease and payroll, estimate vs ledger).

| Configuration | Revenue bias | Mean abs revenue error | Profit error (share of revenue) | Small / mid airframe revenue bias | Agree |
| --- | ---: | ---: | ---: | --- | :---: |
| **Before**, production: flown at 2, priced at maximum | +66.5% | 70.8% | +9.0% (abs 18.4%) | +71.8% / +56.8% | 5/13 |
| Before: flown at 2, priced at 2 | +3.5% | 8.2% | −0.5% (abs 4.1%) | +6.0% / −1.3% | 10/13 |
| **After**: flown at 2, priced at 2 with realised flights | −2.2% | **3.3%** | −1.9% (abs 2.6%) | −0.3% / −5.8% | **11/13** |
| Before: flown at maximum, priced at maximum | +4.7% | 13.9% | −3.0% (abs 7.4%) | +9.8% / −4.9% | 6/13 |
| **After**: flown at maximum, priced at maximum | −5.6% | **6.7%** | −4.4% (abs 5.1%) | −2.1% / −12.2% | **9/13** |

The pro-small bias TD-035 described is gone (small airframes +9.8% → −2.1% at
maximum rotations). What remains at maximum rotations is a mid-cabin
under-estimate of demand at high frequency (−12%): a demand-term residual, not
a schedule one, left for a later phase.

## 4. The rival world

`ae-rival-scan 730 2030-2039 ARN,BCN,MUC,LHR,JFK,SIN,GRU --rivals`: 70
two-year campaigns. Two variants of TD-036 were measured; **settled** shipped.

| | Before | After (settled, shipped) | Alternative: price `initialRoundTrips` |
| --- | ---: | ---: | ---: |
| World-initiated entries (rival opens a player pair) | 10 (all Munich) | 10 (all Munich) | **0** |
| Rival openings at the player's airports | 285 | 306 | 276 |
| Rival openings | 1,175 | 1,125 | 1,128 |
| … loss-making, still flown | 30 | 42 | 0 |
| Routes closed / collapses | 0 / 0 | 0 / 0 | 0 / 0 |
| Player cash, mean at day 730 | $30.2M | $36.2M | $36.3M |
| Rival cash per campaign, mean of totals | $620M | $618M | $598M |
| Regional archetype margin | 9% | 8% | 17% |

Player cash by home (mean of 10 seeds): ARN $34.0M → $34.1M, BCN $20.2M →
$52.5M, MUC $24.1M → $33.6M, LHR $21.7M → $21.5M, JFK $19.3M → $19.1M, SIN
$40.9M → $41.3M, GRU $51.1M → $51.4M. The scripted player follows Next Moves,
which now prices realised flights too, so a home's cash moves with the
player's own choices as well as the rivals'; Barcelona's rise is the scripted
player opening different markets, not weaker rivals (rival entries there are
zero before and after).

Per archetype (mean routes, margin, cash), before → after: conservative
3.0, 37%, $65.9M → 2.0, 42%, $72.6M; expansionist 6.1, 27%, $362M → 6.1,
27%, $363M; low-cost 2.6, 43%, $64.7M → 2.6, 43%, $65.3M; premium 2.0, 41%,
$54.9M → 2.0, 43%, $48.9M; regional 3.0, 9%, $72.8M → 3.3, 8%, $67.9M. All
350 rival airlines are active at the end in every variant.

**Why settled and not the opening frequency.** Pricing two round trips is the
best description of an airframe's first month, but it re-ranks every market at
once toward longer pairs (TD-036 predicted this): from Istanbul the low-cost
rival goes to Lyon, Hamburg and Frankfurt instead of Berlin, Milan and Munich,
and the only world-initiated entries the game has (Istanbul–Munich) disappear.
An airframe the AI places stays on its route for years while `manageRoutes`
raises the frequency, so the settled frequency is the faithful one, and it is
the conservative one: the world moves least. Its cost is the regional
archetype's turboprop keeping its loss-making Paris–Zürich (12 more of those
in 70 campaigns), which is TD-031's fee economy on a revenue ranking, not the
estimator. Switching to the alternative is one line in `candidateMarkets`.

`ae-rival-economy 11` and `12` (five archetypes on MR180s, four years): the
shipped variant ends within $4M of the baseline for every archetype; the
alternative moved the regional archetype +$23–33M and the premium one −$11–12M.

`ae-rival-probe 2039 730 ARN`: the shipped world opens the same first markets
as before except TerraLink (Jakarta–Bangkok before Jakarta–Denpasar), SwiftJet
(Paris–Nice before Paris–Zürich) and Aurora Atlantic (London–Copenhagen before
London–Berlin).

## 5. European starts (the 18 Oct audit)

Rivals still never enter a Stockholm or Barcelona pair, before or after,
in either variant. The estimator is not the reason: `ae-rival-scan --horizon`
from Barcelona shows every rival that could reach it has Barcelona outside its
sixteen-airport horizon (London: rank 20; Istanbul: rank 26) and, had it been
inside, it would still lose to that base's best market (by 5% from Istanbul, 11% from London). That is
TD-026's horizon and geography question, unchanged. Munich is the European
start the world does come to, on day 33, in all ten seeds, before and after.

## 6. Player-facing effect

`ae-advice sweep --seed 2030` (93 homes, the AE-042 verdict classes on the
first recommendation's own estimate): SAFE 11 → 8, VIABLE 53 → 53,
MARGINAL 28 → 31, DANGEROUS 0 → 0, UNFLYABLE 1 → 1. Next Moves already priced
two round trips; the estimate it shows is now about 6% lower (two-rotation days
complete 94% in the table of §2), because it now counts the legs and the check
days that do not fly.

## Reproduce

```
swift run -c release ae-demand completion --pairs … --types … --months 12 [--rotations 2]
swift run -c release ae-demand capacity  --pairs … --types … --months 12 --rotations 2 [--estimate-rotations 2] --csv
swift run -c release ae-demand airframe  --pairs … --types … --rotations 2 --estimate-rotations 2
swift run -c release ae-rival-scan 730 2030-2039 ARN,BCN,MUC,LHR,JFK,SIN,GRU --rivals
swift run -c release ae-rival-economy 11
swift run -c release ae-rival-probe 2039 730 ARN
swift run -c release ae-advice sweep --seed 2030
```
