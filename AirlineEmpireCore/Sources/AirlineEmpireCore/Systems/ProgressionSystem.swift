/// Daily player progression (docs/PROGRESSION.md): capability completion,
/// era gates, milestones, achievements, mission lifecycle, game over.
/// Pipeline slot #10 — after operations and economics have written the day.
public struct ProgressionSystem: SimulationSystem {
    public let id = "progression"
    public let cadence = Cadence.daily

    public init() {}

    public func update(state: inout GameState, context: SimContext) {
        guard let player = state.playerAirline else { return }
        let tuning = context.catalog.tuning.progression

        // Game over is terminal.
        if player.status == .collapsed {
            if !state.progression.gameOver {
                state.progression.gameOver = true
                context.emit(.gameOver)
            }
            return
        }

        completePrograms(&state, context: context)
        advanceEra(player: player, state: &state, context: context, tuning: tuning)
        checkMilestones(player: player, state: &state, context: context)
        checkAchievements(player: player, state: &state, context: context, tuning: tuning)
        runMissions(player: player, state: &state, context: context, tuning: tuning)
        // The four-week history a contract's target is set from.
        state.progression.markActivity()
    }

    // MARK: Capabilities

    private func completePrograms(_ state: inout GameState, context: SimContext) {
        var stillActive: [CapabilityProgram] = []
        for program in state.progression.activePrograms {
            if program.completesAt <= context.current {
                state.progression.completedPrograms.append(program.code.rawValue)
                state.progression.note(.capability(program.code), at: context.current)
                context.emit(.capabilityCompleted(code: program.code))
            } else {
                stillActive.append(program)
            }
        }
        state.progression.activePrograms = stillActive
    }

    // MARK: Eras

    private func advanceEra(player: Airline, state: inout GameState,
                            context: SimContext, tuning: ProgressionTuning) {
        guard let next = EraGate.next(after: state.progression.era),
              next <= context.progressionCeiling,
              EraGate.isPassed(next, player: player, state: state,
                               catalog: context.catalog, tuning: tuning)
        else { return }
        state.progression.era = next
        state.progression.note(.eraAdvanced(next), at: context.current)
        context.emit(.eraAdvanced(era: next))
    }

    // The era gate owns both of these now (EraGate.swift); milestones and
    // achievements below still ask the same questions, so they forward rather
    // than keep a second copy that could drift from the gate's.
    private func destinations(_ routes: [Route]) -> Set<AirportCode> {
        EraGate.destinations(routes)
    }

    private func trailingNetProfit(_ airline: AirlineID, state: GameState,
                                   months: Int) -> Money {
        EraGate.trailingNetProfit(airline, state: state, months: months)
    }

    // MARK: Milestones

    private func checkMilestones(player: Airline, state: inout GameState,
                                 context: SimContext) {
        // As for the era gates: destinations and an intercontinental route
        // are milestones of the network that flies, not of the routes opened.
        let routes = state.operatingRoutes(of: player.id)
        // Delivered aircraft only, as for the era gates: an order is not yet
        // an aircraft owned, nor one of ten.
        let fleet = state.fleet(of: player.id).filter { !$0.status.isOnOrder }
        let counters = state.progression.counters

        reach("firstFlight", when: counters.flightsCompleted >= 1,
              state: &state, context: context)
        reach("firstOwnedAircraft",
              when: fleet.contains { if case .owned = $0.ownership { true } else { false } },
              state: &state, context: context)
        if let latest = state.finance.byAirline[player.id]?.latest {
            reach("firstProfitableMonth", when: latest.netProfit > .zero,
                  state: &state, context: context)
            reach("firstMillionMonth",
                  when: latest.netProfit >= Money.dollars(1_000_000),
                  state: &state, context: context)
        }
        reach("passengers100k", when: counters.passengersCarried >= 100_000,
              state: &state, context: context)
        reach("passengers1m", when: counters.passengersCarried >= 1_000_000,
              state: &state, context: context)
        reach("destinations10", when: destinations(routes).count >= 10,
              state: &state, context: context)
        reach("fleet10", when: fleet.count >= 10, state: &state, context: context)
        let intercontinental = routes.contains { route in
            guard let origin = context.catalog.airport(route.origin),
                  let destination = context.catalog.airport(route.destination)
            else { return false }
            return origin.region != destination.region
        }
        reach("firstIntercontinental", when: intercontinental,
              state: &state, context: context)
    }

    private func reach(_ code: String, when condition: Bool,
                       state: inout GameState, context: SimContext) {
        guard condition, !state.progression.hasMilestone(code) else { return }
        state.progression.milestones.append(code)
        state.progression.note(.milestone(code), at: context.current)
        context.emit(.milestoneReached(code: code))
    }

    // MARK: Achievements

    private func checkAchievements(player: Airline, state: inout GameState,
                                   context: SimContext, tuning: ProgressionTuning) {
        // Value Legend: sustained top value perception.
        if player.reputation.valuePerception >= tuning.valueLegendThreshold {
            state.progression.valueStreakDays += 1
        } else {
            state.progression.valueStreakDays = 0
        }
        unlock("valueLegend",
               when: state.progression.valueStreakDays >= tuning.valueLegendDays,
               state: &state, context: context)

        // Purist: reach international with a single manufacturer fleet.
        let fleet = state.fleet(of: player.id).filter { !$0.status.isOnOrder }
        if state.progression.era >= .international, fleet.count >= 5 {
            let manufacturers = Set(fleet.compactMap {
                context.catalog.aircraftType($0.typeCode)?.manufacturer
            })
            unlock("purist", when: manufacturers.count == 1,
                   state: &state, context: context)
        }

        // Debt-free: reached national without ever borrowing.
        unlock("debtFree",
               when: state.progression.era >= .national
                   && state.progression.counters.loansTaken == 0,
               state: &state, context: context)

        // Weather-proof: big completed volume at near-perfect completion,
        // over the airline's whole life. It was judged on the routes still
        // open, so closing the ones that cancelled bought it; closed routes'
        // cancellations are banked now (`bankClosingRoute`), and the
        // completed side is the lifetime counter.
        let counters = state.progression.counters
        if counters.flightsCompleted >= tuning.weatherProofFlights {
            let cancelled = MissionMath.lifetimeCancellations(player: player, state: state)
            let total = counters.flightsCompleted + cancelled
            unlock("weatherProof",
                   when: Double(counters.flightsCompleted) / Double(total)
                       >= tuning.weatherProofCompletionRate,
                   state: &state, context: context)
        }
    }

    private func unlock(_ code: String, when condition: Bool,
                        state: inout GameState, context: SimContext) {
        guard condition, !state.progression.achievements.contains(code) else { return }
        state.progression.achievements.append(code)
        state.progression.note(.achievement(code), at: context.current)
        context.emit(.achievementUnlocked(code: code))
    }

    // MARK: Missions

    private func runMissions(player: Airline, state: inout GameState,
                             context: SimContext, tuning: ProgressionTuning) {
        // Resolve running missions.
        var open: [Mission] = []
        for mission in state.progression.missions {
            let progress = missionProgress(mission, player: player, state: state,
                                           catalog: context.catalog)
            let target = MissionMath.target(of: mission)
            if progress >= target && context.current <= mission.deadline {
                state.ledger.post(airline: player.id, category: .missionReward,
                                  amount: mission.reward, at: context.current,
                                  memo: "Mission reward")
                state.progression.note(.mission(mission.kind, reward: mission.reward),
                                       at: context.current)
                context.emit(.missionCompleted(id: mission.id, reward: mission.reward))
            } else if mission.deadline <= context.current {
                context.emit(.missionExpired(id: mission.id))
            } else {
                open.append(mission)
            }
        }
        state.progression.missions = open

        // Offer new missions from active tourism booms (one per event).
        for event in state.world.activeEvents where event.hasStarted {
            guard case .tourismBoom(let region) = event.kind,
                  !state.progression.missions.contains(where: {
                      $0.sourceEventID == event.id
                  }),
                  !completedOrExpired(event.id, state: state)
            else { continue }
            let baseline = regionPassengers(region, player: player, state: state,
                                            catalog: context.catalog)
            // Target scales with what the player could plausibly add: the
            // seats its routes touching the region actually put on sale a
            // day, not 150 a trip at whatever frequency was asked for.
            let routesInRegion = state.routes(of: player.id).filter { route in
                touchesRegion(route, region, catalog: context.catalog)
            }
            let dailySeats = routesInRegion.reduce(0) { partial, route in
                partial + MissionMath.dailySeatsOffered(route, state: state,
                                                        catalog: context.catalog)
            }
            let days = max(1, (event.endsAt - context.current).minutes
                / GameCalendar.minutesPerDay)
            let target = max(500, Int64(Double(dailySeats) * Double(days)
                * tuning.boomRushTargetFactor))
            let scaled = tuning.boomRushRewardPerPax * target
            // Between the floor and the cap: the per-pax figure grows with
            // the network, and unchecked a large one was paid most of a
            // month's revenue for flying as it already did.
            let reward = min(tuning.boomRushRewardCap,
                             scaled > tuning.boomRushRewardFloor
                                 ? scaled : tuning.boomRushRewardFloor)
            let mission = Mission(id: state.progression.nextMissionID,
                                  sourceEventID: event.id,
                                  kind: .boomRush(region: region,
                                                  targetPassengers: target),
                                  deadline: event.endsAt, reward: reward,
                                  baseline: baseline)
            state.progression.nextMissionID += 1
            state.progression.missions.append(mission)
            // One offer per source event, ever.
            state.world.eventCooldowns["mission.\(event.id)"] = context.current.dayIndex
            context.emit(.missionOffered(id: mission.id, kind: mission.kind,
                                         deadline: mission.deadline,
                                         reward: reward))
        }
    }

    /// Missions are one-shot per source event; a mission absent from the
    /// active list with a lower id than the counter was completed/expired.
    private func completedOrExpired(_ eventID: Int64, state: GameState) -> Bool {
        // Cheap dedup: remember offered events in cooldowns ledger.
        state.world.eventCooldowns["mission.\(eventID)"] != nil
    }

    // The measurement lives in MissionMath so the progression screen's bar and
    // this resolution can never disagree about how a mission is going.
    private func missionProgress(_ mission: Mission, player: Airline,
                                 state: GameState, catalog: ContentCatalog) -> Int64 {
        MissionMath.progress(of: mission, player: player, state: state,
                             catalog: catalog)
    }

    private func regionPassengers(_ region: WorldRegion, player: Airline,
                                  state: GameState, catalog: ContentCatalog) -> Int64 {
        MissionMath.regionPassengers(region, player: player, state: state,
                                     catalog: catalog)
    }

    private func touchesRegion(_ route: Route, _ region: WorldRegion,
                               catalog: ContentCatalog) -> Bool {
        MissionMath.touchesRegion(route, region, catalog: catalog)
    }
}
