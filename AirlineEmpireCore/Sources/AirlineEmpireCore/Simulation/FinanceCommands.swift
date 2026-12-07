/// Finance commands (Phase 8).

public struct TakeLoanCommand: Command, Equatable {
    public static let name = "takeLoan"

    public let airline: AirlineID
    public let amount: Money
    public let termMonths: Int

    public init(airline: AirlineID, amount: Money, termMonths: Int) {
        self.airline = airline
        self.amount = amount
        self.termMonths = termMonths
    }

    public func validate(state: GameState, catalog: ContentCatalog) -> CommandRejection? {
        guard let borrower = state.airlines[airline], borrower.status == .active else {
            return CommandRejection(code: "finance.unknownAirline", message: "Unknown airline")
        }
        let tuning = catalog.tuning.finance
        if amount < Money(cents: tuning.minLoanCents) {
            return CommandRejection(code: "finance.loanTooSmall",
                                    message: "Minimum loan is \(tuning.minLoanCents / 100)")
        }
        if !(6...tuning.maxLoanTermMonths).contains(termMonths) {
            return CommandRejection(code: "finance.badTerm",
                                    message: "Loan terms run 6–\(tuning.maxLoanTermMonths) months")
        }
        if borrower.loans.count >= tuning.maxConcurrentLoans {
            return CommandRejection(code: "finance.tooManyLoans",
                                    message: "At most \(tuning.maxConcurrentLoans) loans at once")
        }
        let ratio = CreditMath.debtRatio(of: borrower, state: state, additional: amount)
        if ratio > tuning.maxDebtRatio {
            return CommandRejection(code: "finance.overLeveraged",
                                    message: "Lenders refuse: debt would reach \(Int(ratio * 100))% of assets")
        }
        return nil
    }

    public func apply(state: inout GameState, context: SimContext) {
        var borrower = state.airlines[airline]!
        let tuning = context.catalog.tuning.finance
        let ratio = CreditMath.debtRatio(of: borrower, state: state, additional: amount)
        let rate = CreditMath.offeredRateBasisPoints(debtRatio: ratio, tuning: tuning)
        let monthlyRate = Double(rate) / 10_000 / 12
        let payment = CreditMath.annuityPayment(principal: amount,
                                                monthlyRate: monthlyRate,
                                                months: termMonths)
        borrower.loans.append(Loan(principalRemaining: amount,
                                   annualRateBasisPoints: rate,
                                   monthlyPayment: payment,
                                   monthsRemaining: termMonths,
                                   takenAt: context.current))
        state.airlines[airline] = borrower
        state.ledger.post(airline: airline, category: .loanProceeds, amount: amount,
                          at: context.current, memo: "Loan drawdown")
        if state.isPlayer(airline) {
            state.progression.counters.loansTaken += 1
        }
        context.emit(.loanTaken(airline: airline, amount: amount, rateBasisPoints: rate))
    }
}

/// Early full payoff of one loan.
///
/// `loanIndex` alone addresses the loan by its position in the airline's
/// list, and positions shift under it: loan service drops paid-off loans and
/// a rescue appends one, so an index drawn from an older snapshot could pay
/// off a different — possibly larger — loan. `loanTakenAt`, when given, pins
/// the loan the player chose by its drawdown time: the index is used only
/// while it still points at that loan, and the command is refused with
/// `finance.noSuchLoan` once it is gone. The index-only form still decodes
/// and applies as before, for logged commands and older callers.
public struct RepayLoanCommand: Command, Equatable {
    public static let name = "repayLoan"

    public let airline: AirlineID
    public let loanIndex: Int
    public let loanTakenAt: SimTime?

    public init(airline: AirlineID, loanIndex: Int, loanTakenAt: SimTime? = nil) {
        self.airline = airline
        self.loanIndex = loanIndex
        self.loanTakenAt = loanTakenAt
    }

    /// Addresses `loan` by its drawdown time, at its current position in
    /// `loans`. `loan` may be a stale copy (a monthly payment changed it
    /// while a confirmation stayed open), so when it is no longer in `loans`
    /// as given, the one loan drawn at its time is used — and when two were
    /// drawn in the same tick there is no telling which, so the index is left
    /// invalid and the command refuses rather than repaying the other one.
    public init(airline: AirlineID, loan: Loan, in loans: [Loan]) {
        let sameTime = loans.indices.filter { loans[$0].takenAt == loan.takenAt }
        let index = loans.firstIndex(of: loan)
            ?? (sameTime.count == 1 ? sameTime[0] : -1)
        self.init(airline: airline, loanIndex: index, loanTakenAt: loan.takenAt)
    }

    /// The position of the loan this command means in `loans`, or nil.
    ///
    /// Loans drawn in the same tick share `takenAt`, so the time alone names
    /// one only when it is unique; otherwise the index must still point at a
    /// loan of that time, or the command is refused.
    func resolvedIndex(in loans: [Loan]) -> Int? {
        guard let takenAt = loanTakenAt else {
            return loans.indices.contains(loanIndex) ? loanIndex : nil
        }
        if loans.indices.contains(loanIndex), loans[loanIndex].takenAt == takenAt {
            return loanIndex
        }
        let sameTime = loans.indices.filter { loans[$0].takenAt == takenAt }
        return sameTime.count == 1 ? sameTime[0] : nil
    }

    public func validate(state: GameState, catalog: ContentCatalog) -> CommandRejection? {
        guard let borrower = state.airlines[airline], borrower.status == .active else {
            return CommandRejection(code: "finance.unknownAirline", message: "Unknown airline")
        }
        guard let index = resolvedIndex(in: borrower.loans) else {
            return CommandRejection(code: "finance.noSuchLoan", message: "No such loan")
        }
        let loan = borrower.loans[index]
        let owed = loan.principalRemaining
            + loan.accruedInterest(at: state.clock.now, startYear: state.meta.startYear)
        if state.ledger.balance(of: airline) < owed {
            return CommandRejection(code: "finance.insufficientFunds",
                                    message: "Full payoff needs \(owed.compact)")
        }
        return nil
    }

    public func apply(state: inout GameState, context: SimContext) {
        var borrower = state.airlines[airline]!
        let loan = borrower.loans.remove(at: resolvedIndex(in: borrower.loans)!)
        state.airlines[airline] = borrower
        // The days since the last month boundary are owed at payoff: loan
        // service only charges interest at a boundary, so a loan drawn and
        // repaid inside one month used to be free money.
        let interest = loan.accruedInterest(at: context.current,
                                            startYear: state.meta.startYear)
        if interest > .zero {
            state.ledger.post(airline: airline, category: .loanInterest,
                              amount: -interest, at: context.current,
                              memo: "Interest to payoff")
        }
        state.ledger.post(airline: airline, category: .loanPrincipal,
                          amount: -loan.principalRemaining, at: context.current,
                          memo: "Early payoff")
        context.emit(.loanRepaidEarly(airline: airline, amount: loan.principalRemaining))
    }
}
