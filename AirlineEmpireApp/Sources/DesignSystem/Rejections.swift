import Foundation
import AirlineEmpireCore

/// Turning a refusal into something a player can act on (MASTER PROMPT 4 §24).
///
/// Core refuses commands with a typed `CommandRejection` — a stable `code` and
/// a message written for whoever is reading the simulation. Those two audiences
/// are not the same person. The app was showing the Core message verbatim, so a
/// player who assigned the wrong aeroplane to a long route was told:
///
///     MR180 range 2750 km < route 4100 km
///
/// which is an inequality, not an explanation. Others — "Unknown airline",
/// "No such route" — are internal invariants that a player can neither cause
/// nor fix, and seeing one is a bug report, not information.
///
/// This maps the `code` (the contract) rather than the message (the prose), so
/// Core stays free to reword itself without breaking the player-facing copy,
/// and an unmapped code still falls back to something rather than nothing.
///
/// Each mapping answers §24's three questions: what happened, why, and what
/// the player can do about it. The third is the one that was missing.
struct RejectionPresentation: Equatable {
    /// A short phrase naming what was refused. Never "Error".
    let title: String
    /// Why, in the game's own terms.
    let explanation: String
    /// The next thing to try. Nil when there genuinely is nothing to suggest.
    let suggestion: String?

    /// The full body an alert shows.
    var body: String {
        guard let suggestion else { return explanation }
        return "\(explanation)\n\n\(suggestion)"
    }

    /// The explanation and the suggestion as one short paragraph, for a
    /// caption beside the control the refusal disabled. The title is left
    /// out: under a greyed-out "Sell aircraft", "Not right now" says less
    /// than the sentence after it.
    var inline: String {
        guard let suggestion else { return Self.sentence(explanation) }
        return "\(Self.sentence(explanation)) \(suggestion)"
    }

    /// Title and all, as one paragraph — for a panel that shows the refusal
    /// in place, where an alert would have had a title bar.
    var summary: String {
        "\(title). \(inline)"
    }

    /// "Title. Why." — for a control where the generic next step would be
    /// the wrong advice. Built here rather than by the caller so it gets the
    /// same closing full stop as `inline`: the caption used to join the two
    /// by hand and end mid-sentence ("Not possible. Ticket price must be
    /// positive").
    var reason: String {
        "\(title). \(Self.sentence(explanation))"
    }

    /// "Title. What to try." — under a small control, where the "why" only
    /// repeats the title. Falls back to the reason when there is no advice.
    var advice: String {
        guard let suggestion else { return reason }
        return "\(title). \(Self.sentence(suggestion))"
    }

    /// Core writes its messages without a closing full stop ("Need $45.0M
    /// for this aircraft"); run into a suggestion, they need one.
    private static func sentence(_ text: String) -> String {
        guard let last = text.last, !".!?".contains(last) else { return text }
        return text + "."
    }
}

enum Rejections {
    /// What a screen shows when a command it submitted was never settled —
    /// neither the change it waits for nor a refusal arrived. `submit`
    /// returns nil both for "sent" and for a session that went away, and a
    /// refusal identical to one never cleared fires no `onChange`; a sheet
    /// waiting on either used to stay disabled, with Cancel disabled too,
    /// until the app was force-quit (APP-OPS-06). Not a Core code: the app
    /// raises it after a short timeout so the player can try again.
    static let notConfirmed = CommandRejection(
        code: "app.notConfirmed",
        message: "That did not go through.")

    /// How long a screen waits for a submitted command to show up before it
    /// gives up and says so. Core applies a command at once, paused or
    /// running, so a healthy round trip is far shorter than this.
    static let confirmationTimeout: Duration = .seconds(5)

    /// Player-facing copy for a refusal.
    ///
    /// The Core message is used as the explanation wherever it already reads as
    /// a sentence a player would understand — several of them do, and rewriting
    /// those here would only create a second thing to keep in sync. What is
    /// added is the suggestion, and a rewrite of the ones that leaked
    /// implementation.
    static func present(_ rejection: CommandRejection) -> RejectionPresentation {
        switch rejection.code {

        // MARK: Money

        case "fleet.insufficientFunds", "finance.insufficientFunds",
             "progression.insufficientFunds":
            return .init(title: "Not enough cash",
                         explanation: rejection.message,
                         suggestion: "Sell or return an aircraft you are not "
                            + "flying, or take a loan from Finance.")

        case "finance.overLeveraged":
            // Loans are only ever repaid whole — `RepayLoanCommand` takes a
            // loan, not an amount — so "repay part of one" named a control
            // that does not exist. The ratio counts the new loan as well, so
            // a smaller one can pass where this one did not.
            return .init(title: "Too much debt",
                         explanation: rejection.message,
                         suggestion: "Borrow less, or pay off a loan in "
                            + "Finance first.")

        // Paying off a loan that is no longer there: its last scheduled
        // payment went through between the row being drawn and the tap.
        // Not an invariant (as other `noSuch` codes are) — the repay command
        // pins the loan the player chose, and this is Core saying it is gone.
        case "finance.noSuchLoan":
            return .init(title: "Loan already settled",
                         explanation: "This loan has already been paid off.",
                         suggestion: nil)

        case "finance.tooManyLoans":
            return .init(title: "Too many loans",
                         explanation: rejection.message,
                         suggestion: "Clear one before opening another.")

        // Cash refusals from the refit and airport-investment commands.
        // They fell through to "Not possible" with no advice, unlike every
        // other "not enough money" — and the refit panel shows them inline,
        // right where the player is deciding what to spend.
        case "aircraft.refitFunds":
            return .init(title: "Not enough cash",
                         explanation: rejection.message,
                         suggestion: "Choose a smaller change, or wait for the "
                            + "cash to build up. Finance can arrange a loan.")

        case "airport.insufficientFunds":
            return .init(title: "Not enough cash",
                         explanation: rejection.message,
                         suggestion: "Wait for the cash to build up, or take a "
                            + "loan from Finance.")

        // MARK: Aircraft and range

        case "route.beyondRange", "fleet.beyondRange":
            // The Core message is the inequality. This is the same fact as a
            // decision: the aeroplane cannot reach, so pick a different one or
            // a nearer city.
            return .init(title: "Aircraft cannot reach",
                         explanation: "This aircraft does not have the range "
                            + "for that distance.",
                         suggestion: "Assign a longer-range aircraft, or open "
                            + "the route to a nearer airport.")

        // Core emits `route.runwayTooSmall`. This case used to read
        // `route.runway`/`route.runwayTooShort` — neither of which any
        // command has ever returned — so the copy below was unreachable and
        // every runway refusal fell through to the generic branch.
        case "route.runwayTooSmall":
            return .init(title: "Runway too short",
                         explanation: rejection.message,
                         suggestion: "Use a smaller aircraft, or choose an "
                            + "airport that can take this one.")

        // In range, but so slow that there and back would not fit even the
        // longest long-haul rotation the schedule plans, so the scheduler
        // would never give the aircraft a flight on it. Routes longer than
        // the operating day fly as rotations over days; only this is refused.
        case "route.tooLongForDay":
            return .init(title: "Too long a rotation",
                         explanation: "This aircraft could not fly there and "
                            + "back within the longest rotation the schedule "
                            + "plans, so it would never fly this route.",
                         suggestion: "Assign a faster aircraft, or open the "
                            + "route to a nearer airport.")

        // The route itself is within range, but the aircraft is parked
        // where neither end is: the scheduler could never ferry it there, so
        // it would sit billing for good (CORESIM-01). The Core message names
        // airport codes; the advice is the part the player can act on.
        case "route.unreachableFromLocation":
            return .init(title: "Aircraft too far away",
                         explanation: "This aircraft can't reach either end "
                            + "of the route from where it is parked.",
                         suggestion: "Pick an aircraft based nearer the route, "
                            + "or one with a longer range.")

        case "fleet.alreadyAssigned":
            return .init(title: "Aircraft already flying",
                         explanation: "This aircraft is assigned to another "
                            + "route.",
                         suggestion: "Unassign it there first, or use an idle "
                            + "aircraft.")

        // Sell and return refuse an aircraft that still has a route. They
        // shared the copy above, which told a player selling their own
        // aeroplane that it was flying "another route".
        case "fleet.assigned":
            return .init(title: "Still on a route",
                         explanation: "This aircraft is assigned to a route.",
                         suggestion: "Unassign it from the route first, then "
                            + "try again.")

        case "fleet.inFlight":
            // `activeFlight` runs from boarding to the end of the
            // turnaround, not just the time in the air — "wait for it to
            // land" was a third of the answer, and the aircraft screen now
            // shows this beside its Unassign button most of the day.
            return .init(title: "Aircraft is on a flight",
                         explanation: "This aircraft is working a flight: "
                            + "boarding, in the air or turning round.",
                         suggestion: "Try again once that flight is done.")

        case "fleet.notDelivered":
            return .init(title: "Not delivered yet",
                         explanation: "This aircraft is still on order.",
                         suggestion: "It can fly once it arrives — the "
                            + "delivery date is on its detail screen.")

        case "fleet.cannotSellLeased":
            return .init(title: "Leased aircraft",
                         explanation: "You do not own this aircraft, so it "
                            + "cannot be sold.",
                         suggestion: "Return it to the lessor instead.")

        case "fleet.notSellableNow", "fleet.notReturnableNow":
            // Core raises these for an aircraft that is not operational — in
            // a maintenance check, or still on order. "Unassign it" answered
            // a different refusal (`fleet.assigned`) and fixed neither.
            return .init(title: "Not right now",
                         explanation: rejection.message,
                         suggestion: "It is in a maintenance check or still "
                            + "on order. Try again once the check is done "
                            + "or it has been delivered.")

        // MARK: Slots and airports

        // The explanation is written here, not taken from Core: raising a
        // route's frequency gets "No free slots for the added frequency",
        // which under this title read "No free slots. No free slots for the
        // added frequency". The advice holds for a new route and an existing
        // one alike — "fly from a less congested airport" did not apply to a
        // route whose airports are already fixed. (Core emits only
        // `route.noSlots`; the per-end codes once mapped here never existed.)
        case "route.noSlots":
            return .init(title: "No free slots",
                         explanation: "One of the airports cannot fit more "
                            + "departures.",
                         suggestion: "Lower the frequency, or close another "
                            + "route that uses the same airport.")

        // MARK: The route itself

        case "route.duplicate":
            return .init(title: "Already flying this",
                         explanation: "You already serve this city pair.",
                         suggestion: "Raise the frequency on the existing "
                            + "route instead of opening a second one.")

        case "route.sameAirport":
            return .init(title: "Same airport",
                         explanation: "A route needs two different airports.",
                         suggestion: nil)

        case "route.tooShort":
            return .init(title: "Too short to fly",
                         explanation: rejection.message,
                         suggestion: "Pick a destination further away — nobody "
                            + "flies this one.")

        case "route.badPrice":
            return .init(title: "Fare not valid",
                         explanation: "A ticket price must be above zero.",
                         suggestion: nil)

        case "route.badFrequency":
            return .init(title: "Frequency not valid",
                         explanation: rejection.message,
                         suggestion: nil)

        // Likewise: Core emits `route.flightsAirborne`, not
        // `route.hasAirborneFlights`.
        case "route.flightsAirborne":
            return .init(title: "Flights still out",
                         explanation: "This route has aircraft in the air.",
                         suggestion: "Wait for them to land, then close it.")

        case "fleet.notLeased":
            return .init(title: "Not a leased aircraft",
                         explanation: "You own this aircraft outright, so "
                            + "there is no lessor to return it to.",
                         suggestion: "Sell it instead.")

        case "fleet.notAssigned":
            return .init(title: "Not on a route",
                         explanation: "This aircraft is not assigned to "
                            + "anything, so there is nothing to unassign.",
                         suggestion: nil)

        case "fleet.badUsedAge":
            return .init(title: "No aircraft at that age",
                         explanation: rejection.message,
                         suggestion: "Choose an age inside the range the used "
                            + "market offers.")

        case "fleet.badLeaseTerm":
            return .init(title: "Lease term not valid",
                         explanation: rejection.message,
                         suggestion: "Pick a term inside the range the lessor "
                            + "will write.")

        // MARK: Progression

        case "progression.lockedCategory":
            // The refusal a player meets most often in the aircraft market,
            // and it had no mapping at all — so the one purchase they cannot
            // yet make explained itself in the same voice as a broken
            // invariant. Not Core's sentence: it names the class by its raw
            // value ("largeNarrowbody aircraft unlock in a later era").
            return .init(title: "Not available in this era",
                         explanation: "Your airline's era does not include "
                            + "this class of aircraft yet.",
                         suggestion: "Grow the airline to reach the era that "
                            + "unlocks this class of aircraft.")

        // The three below are written here rather than taken from Core,
        // which spells it "programs"; the app says "programmes" throughout.
        case "progression.eraLocked":
            return .init(title: "Not available yet",
                         explanation: "Capability programmes open in the "
                            + "\(Vocab.era(CapabilityProgram.unlockEra)) era.",
                         suggestion: "Grow the airline to reach the next era.")

        case "progression.tooManyPrograms":
            return .init(title: "Too many programmes",
                         explanation: "You are already running as many "
                            + "programmes as the airline can manage at once.",
                         suggestion: "Wait for one to finish before starting "
                            + "another.")

        case "progression.alreadyRunning":
            return .init(title: "Already under way",
                         explanation: "This programme is already running.",
                         suggestion: nil)

        case "progression.alreadyCompleted":
            return .init(title: "Already built",
                         explanation: rejection.message,
                         suggestion: nil)

        // MARK: Pro

        case "access.proRequired":
            // `ExpansionAccess` refuses what lies past the free tier: an
            // airport beyond the nearest few to home, an aircraft class past
            // the free era, a new capability programme. Its message already
            // names which, and that nothing already running stops; what it
            // did not say is where the line is and what moves it.
            let freeEra = Vocab.era(ContentAccess.freeEraCeiling)
            let freeAirports = ContentAccess.freeAirportRadius
            return .init(title: "Part of Airline Empire Pro",
                         explanation: rejection.message,
                         suggestion: "The free game runs to the end of the \(freeEra) era, "
                            + "across the \(freeAirports) airports nearest your home. Pro opens the rest.")

        case "app.notConfirmed":
            return .init(title: "Did not go through",
                         explanation: "The game did not confirm that change.",
                         suggestion: "Check it and try again.")

        // MARK: Founding

        case "airline.nameTaken":
            return .init(title: "Name taken",
                         explanation: "Another airline already flies under "
                            + "that name.",
                         suggestion: "Choose a different one.")

        case "airline.badName":
            return .init(title: "Name not valid",
                         explanation: rejection.message,
                         suggestion: nil)

        default:
            // Two families end up here on purpose.
            //
            // Anything beginning `unknown`/`notYours`/`noSuch` is an internal
            // invariant: the player cannot cause it and cannot fix it, so
            // repeating "Unknown airline" at them is noise. Say that something
            // went wrong, plainly.
            if isInternal(rejection.code) {
                return .init(title: "Something went wrong",
                             explanation: "That action could not be completed.",
                             suggestion: "If it keeps happening, reloading your "
                                + "save usually clears it.")
            }
            // Everything else: Core's own sentence, which for most codes is
            // already written for a person.
            return .init(title: "Not possible",
                         explanation: rejection.message,
                         suggestion: nil)
        }
    }

    /// Codes describing a broken invariant rather than a player mistake.
    static func isInternal(_ code: String) -> Bool {
        let tail = code.split(separator: ".").last.map(String.init) ?? code
        return tail.hasPrefix("unknown")
            || tail.hasPrefix("noSuch")
            || tail == "notYours"
            || tail == "notYourAircraft"
            || tail == "playerOnly"
            // "Choose an aircraft in your fleet": the refit screen only ever
            // opens on the player's own aircraft, so this is an invariant.
            || tail == "notOwned"
    }
}
