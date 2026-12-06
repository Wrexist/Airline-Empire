import Foundation
import Testing
@testable import AirlineEmpireCore

/// The gates, the entitlement clock and the paywall's compliance strings.
///
/// This suite exists because monetization is the one system in this project
/// whose defects cost money in both directions — a gate that leaks gives the
/// game away, a gate that over-locks takes it from someone who paid — and
/// because App Review reads the paywall's strings. All of it is pure, so all
/// of it runs on Linux (docs/APPLE_VALIDATION.md: what is proven here versus
/// assumed on the device).
@Suite("Monetization")
struct MonetizationTests {

    // MARK: - Entitlement

    @Test func freeEntitlementIsNotPro() {
        #expect(ProEntitlement.free.isPro() == false)
        #expect(ProEntitlement.free.access() == .free)
    }

    @Test func lifetimeNeverExpires() {
        let far = Date(timeIntervalSince1970: 4_000_000_000)
        #expect(ProEntitlement.lifetime.isPro(asOf: far))
    }

    @Test func subscriptionLapsesAtExpiry() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let entitlement = ProEntitlement(grantedBy: .weekly,
                                         expiresAt: now.addingTimeInterval(60))
        #expect(entitlement.isPro(asOf: now))
        #expect(entitlement.isPro(asOf: now.addingTimeInterval(120)) == false)
    }

    /// Only a verified billing grace period extends a paid subscription.
    @Test func billingRetryAloneDoesNotExtendAccess() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let retrying = ProEntitlement(grantedBy: .weekly,
                                      expiresAt: now.addingTimeInterval(-1),
                                      isInBillingRetry: true)
        #expect(!retrying.isPro(asOf: now))
    }

    /// Cancelled-but-not-yet-expired still plays. The player paid for the
    /// period; turning it off early would be theft with extra steps.
    @Test func cancelledSubscriptionRunsToTheEndOfItsPeriod() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cancelled = ProEntitlement(grantedBy: .yearly,
                                       expiresAt: now.addingTimeInterval(3600),
                                       willRenew: false)
        #expect(cancelled.isPro(asOf: now))
        #expect(cancelled.isPro(asOf: now.addingTimeInterval(7200)) == false)
    }

    // MARK: - A renewal the device cannot see yet

    /// A renewing weekly plan whose date passes offline keeps the game
    /// unlocked for a bounded time, and only that long.
    @Test func anUnseenRenewalIsTrustedForABoundedTime() throws {
        let expiry = Date(timeIntervalSince1970: 1_800_000_000)
        let cached = ProEntitlement(grantedBy: .weekly, expiresAt: expiry)
        let tolerance = ProEntitlement.unconfirmedRenewalTolerance

        let assumed = try #require(ProEntitlement.assumingRenewal(
            of: cached, asOf: expiry.addingTimeInterval(3600)))
        #expect(assumed.isPro(asOf: expiry.addingTimeInterval(3600)))
        #expect(assumed.expiresAt == expiry, "the verified expiry is kept for the UI")
        #expect(assumed.isPro(asOf: expiry.addingTimeInterval(tolerance)) == false)
        #expect(ProEntitlement.assumingRenewal(
            of: cached, asOf: expiry.addingTimeInterval(tolerance + 1)) == nil)

        // Re-applying the rule to its own result cannot extend the bound.
        let again = ProEntitlement.assumingRenewal(of: assumed,
                                                   asOf: expiry.addingTimeInterval(7200))
        #expect(again?.unconfirmedRenewalUntil == assumed.unconfirmedRenewalUntil)
    }

    /// Cancelled, already failing to bill, lifetime, free, or still in date
    /// (and so removed rather than lapsed): none of these is a renewal.
    @Test func onlyARenewingLapsedSubscriptionIsAssumedRenewed() {
        let expiry = Date(timeIntervalSince1970: 1_800_000_000)
        let now = expiry.addingTimeInterval(60)
        let refused: [ProEntitlement?] = [
            nil, .free, .lifetime,
            ProEntitlement(grantedBy: .weekly, expiresAt: expiry, willRenew: false),
            ProEntitlement(grantedBy: .weekly, expiresAt: expiry, isInBillingRetry: true),
            ProEntitlement(grantedBy: .yearly, expiresAt: now.addingTimeInterval(60)),
            ProEntitlement(grantedBy: .yearly, expiresAt: nil),
        ]
        for cached in refused {
            #expect(ProEntitlement.assumingRenewal(of: cached, asOf: now) == nil,
                    "\(String(describing: cached))")
        }
    }

    /// An entitlement persisted by an older build has no unconfirmed field.
    @Test func entitlementsDecodeWithoutTheNewerField() throws {
        let old = #"{"grantedBy":"com.airlineempire.game.pro.weekly","isInBillingRetry":false,"willRenew":true}"#
        let decoded = try JSONDecoder().decode(ProEntitlement.self, from: Data(old.utf8))
        #expect(decoded.grantedBy == .weekly)
        #expect(decoded.unconfirmedRenewalUntil == nil)
    }

    // MARK: - Products

    /// Product identifiers are immutable in App Store Connect once created.
    /// This test is a tripwire: changing one of these strings after a release
    /// silently orphans every existing purchase.
    @Test func productIdentifiersAreStable() {
        #expect(ProProduct.weekly.rawValue == "com.airlineempire.game.pro.weekly")
        #expect(ProProduct.yearly.rawValue == "com.airlineempire.game.pro.yearly")
        #expect(ProProduct.lifetime.rawValue == "com.airlineempire.game.pro.lifetime")
    }

    @Test func lifetimeIsNotASubscription() {
        #expect(ProProduct.lifetime.isSubscription == false)
        #expect(ProProduct.weekly.isSubscription)
        #expect(ProProduct.yearly.isSubscription)
    }

    @Test func weeklyLeadsAndIsTheDefault() {
        let order = ProProduct.allCases.sorted { $0.displayOrder < $1.displayOrder }
        #expect(order.first == .weekly)
        #expect(ProProduct.default == .weekly)
    }

    // MARK: - Gates

    @Test func freeCeilingIsTheRegionalEra() {
        #expect(ContentAccess.free.eraCeiling == .regional)
        #expect(ContentAccess.free.allowsEra(.startup))
        #expect(ContentAccess.free.allowsEra(.regional))
        #expect(ContentAccess.free.allowsEra(.national) == false)
        #expect(ContentAccess.free.nextLockedEra == .national)
    }

    @Test func proHasNoCeiling() {
        for era in Era.allCases { #expect(ContentAccess.pro.allowsEra(era)) }
        #expect(ContentAccess.pro.nextLockedEra == nil)
    }

    @Test func onlyFounderIsFree() {
        #expect(ContentAccess.free.allowsScenario("founder"))
        #expect(ContentAccess.free.allowsScenario("entrepreneur") == false)
        #expect(ContentAccess.free.allowsScenario("magnate") == false)
        #expect(ContentAccess.pro.allowsScenario("magnate"))
    }

    /// The free scenario must be one the catalogue actually ships, or the
    /// free tier has no playable start at all.
    @Test func freeScenarioExistsInTheCatalogue() throws {
        let catalog = try ContentCatalog.loadBundled()
        #expect(catalog.scenarios[ContentAccess.freeScenario] != nil)
    }

    @Test func freeTierKeepsOneSave() {
        #expect(ContentAccess.free.allowsNewSave(existingSaves: 0))
        #expect(ContentAccess.free.allowsNewSave(existingSaves: 1) == false)
        #expect(ContentAccess.pro.allowsNewSave(existingSaves: 12))
    }

    /// The paywall locks no aircraft of its own — the era does, for paying
    /// and free players alike. A free player at the Regional ceiling reaches
    /// large narrowbodies and no further; a Pro player reaches those too
    /// until their airline earns the next era.
    @Test func aircraftAreGatedByEraNotByPurchase() {
        #expect(ContentAccess.free.allowsAircraftCategory(.largeNarrowbody,
                                                          in: .regional))
        #expect(ContentAccess.free.allowsAircraftCategory(.widebody,
                                                          in: .regional) == false)
        // Pro is not a bypass: the same era denies the same aircraft.
        #expect(ContentAccess.pro.allowsAircraftCategory(.widebody,
                                                         in: .regional) == false)
        #expect(ContentAccess.pro.allowsAircraftCategory(.widebody,
                                                         in: .national))
        #expect(ContentAccess.free.reachableCategories.contains(.widebody) == false)
        #expect(ContentAccess.pro.reachableCategories.contains(.largeWidebody))
    }

    // MARK: - The airport radius

    /// The point of nearest-N over home-region: the free game is the same
    /// size wherever it starts. Europe ships 36 airports and the Middle East
    /// ships 4, so a region rule would have made a first-minute choice worth
    /// nine times as much game to one player as to another.
    @Test func theFreeMapIsTheSameSizeFromEveryHome() throws {
        let catalog = try ContentCatalog.loadBundled()
        let expected = ContentAccess.freeAirportRadius + 1  // the home too
        for home in catalog.orderedAirportCodes {
            let servable = ContentAccess.free.servableAirports(home: home,
                                                              catalog: catalog)
            #expect(servable.count == expected,
                    "\(home.raw) sees \(servable.count) airports")
            #expect(servable.contains(home))
        }
    }

    @Test func proServesTheWholeMap() throws {
        let catalog = try ContentCatalog.loadBundled()
        let all = catalog.orderedAirportCodes.count
        let servable = ContentAccess.pro.servableAirports(home: "ARN",
                                                          catalog: catalog)
        #expect(servable.count == all)
        #expect(ContentAccess.pro.lockedAirportCount(home: "ARN",
                                                     catalog: catalog) == 0)
    }

    @Test func lockedAirportCountIsTheRestOfTheMap() throws {
        let catalog = try ContentCatalog.loadBundled()
        let locked = ContentAccess.free.lockedAirportCount(home: "ARN",
                                                           catalog: catalog)
        #expect(locked == catalog.orderedAirportCodes.count
                - ContentAccess.freeAirportRadius - 1)
    }

    // MARK: - Presentation policy

    @Test func proPlayersAreNeverShownAPaywall() {
        for gate in ProGate.allCases {
            #expect(PaywallPolicy.allowsPresentation(
                gate: gate, access: .pro, history: .init()) == false)
        }
        #expect(PaywallPolicy.shouldOfferOnFirstRun(access: .pro,
                                                    history: .init()) == false)
        #expect(PaywallPolicy.shouldNudge(access: .pro, history: .init()) == false)
    }

    /// A player who reached for a locked thing gets an answer every time,
    /// throttle or no throttle. The alternative is a control that silently
    /// does nothing.
    @Test func gatesAlwaysAnswer() {
        let worn = PaywallPolicy.History(hasShownFirstRun: true,
                                         lastPresented: Date(),
                                         declineCount: 99)
        for gate in ProGate.allCases {
            #expect(PaywallPolicy.allowsPresentation(gate: gate, access: .free,
                                                     history: worn))
        }
    }

    @Test func firstRunOfferIsMadeExactlyOnce() {
        var history = PaywallPolicy.History()
        #expect(PaywallPolicy.shouldOfferOnFirstRun(access: .free,
                                                    history: history))
        history = PaywallPolicy.record(history, wasPurchase: false)
        #expect(PaywallPolicy.shouldOfferOnFirstRun(access: .free,
                                                    history: history) == false)
    }

    @Test func theNudgeWaitsAFullBillingPeriod() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let history = PaywallPolicy.History(hasShownFirstRun: true,
                                            lastPresented: now,
                                            declineCount: 1)
        #expect(PaywallPolicy.shouldNudge(access: .free, history: history,
                                          now: now.addingTimeInterval(86_400)) == false)
        #expect(PaywallPolicy.shouldNudge(
            access: .free, history: history,
            now: now.addingTimeInterval(PaywallPolicy.nudgeInterval + 1)))
    }

    /// Four refusals is an answer. After that the app stops asking and Pro
    /// lives in Settings, which is the difference between a game with a
    /// paywall and a game that is a paywall.
    @Test func theNudgeGivesUp() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var history = PaywallPolicy.History(hasShownFirstRun: true)
        for _ in 0..<PaywallPolicy.maxUnpromptedPresentations {
            history = PaywallPolicy.record(history,
                                           at: Date(timeIntervalSince1970: 0),
                                           wasPurchase: false)
        }
        #expect(history.declineCount == PaywallPolicy.maxUnpromptedPresentations)
        #expect(PaywallPolicy.shouldNudge(access: .free, history: history,
                                          now: now) == false)
        // …but the player can still open it themselves, forever.
        #expect(PaywallPolicy.allowsPresentation(gate: .direct, access: .free,
                                                 history: history))
    }

    @Test func aPurchaseIsNotADecline() {
        let history = PaywallPolicy.record(.init(), wasPurchase: true)
        #expect(history.declineCount == 0)
        #expect(history.hasShownFirstRun)
    }

    /// Closing a paywall the player opened (a lock, Settings) is looking, not
    /// refusing: it must neither cancel the first-flight offer nor spend the
    /// nudge budget. It does delay the next nudge by a full interval.
    @Test func aPaywallThePlayerOpenedSpendsNeitherOfferNorBudget() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var history = PaywallPolicy.History()
        for _ in 0..<(PaywallPolicy.maxUnpromptedPresentations + 2) {
            history = PaywallPolicy.record(history, at: now, wasPurchase: false,
                                           wasUnprompted: false)
        }
        #expect(history.declineCount == 0)
        #expect(history.hasShownFirstRun == false)
        #expect(history.lastPresented == now)
        #expect(PaywallPolicy.shouldOfferOnFirstRun(access: .free, history: history))

        // Once the first-run offer has been made and declined, the nudge
        // still waits a full interval after the player's own last look.
        history = PaywallPolicy.record(history, at: now, wasPurchase: false)
        let lookedAgain = now.addingTimeInterval(3 * 86_400)
        history = PaywallPolicy.record(history, at: lookedAgain, wasPurchase: false,
                                       wasUnprompted: false)
        #expect(history.declineCount == 1)
        #expect(PaywallPolicy.shouldNudge(access: .free, history: history,
                                          now: now.addingTimeInterval(PaywallPolicy.nudgeInterval + 1)) == false)
        #expect(PaywallPolicy.shouldNudge(access: .free, history: history,
                                          now: lookedAgain.addingTimeInterval(PaywallPolicy.nudgeInterval + 1)))
    }

    // MARK: - Paywall copy and compliance

    @Test func statsComeFromTheCatalogue() throws {
        let catalog = try ContentCatalog.loadBundled()
        let stats = PaywallContent.stats(catalog: catalog)
        #expect(stats.count == 4)
        #expect(stats[0].value == "\(Era.allCases.count)")
        #expect(stats[1].value == "\(catalog.orderedAirportCodes.count)")
        #expect(stats[2].value == "\(catalog.orderedAircraftTypeCodes.count)")
        #expect(stats[3].value == "\(WorldRegion.allCases.count)")
    }

    /// Guideline 3.1.2's renewal disclosure, clause by clause. Each of these
    /// is something App Review looks for by name.
    @Test func subscriptionTermsCarryEveryRequiredClause() {
        let terms = PaywallContent.subscriptionTerms
        for clause in ["renew automatically", "24 hours", "Manage or cancel",
                       "Subscriptions", "confirmation of purchase"] {
            #expect(terms.contains(clause), "missing: \(clause)")
        }
    }

    /// The free-trial forfeiture clause appears exactly when a free trial is
    /// on offer, and the shared clauses are never lost around it.
    @Test func freeTrialTermsAddTheForfeitureClause() {
        let trial = PaywallContent.subscriptionTerms(introductory: Self.freeWeek)
        #expect(trial.contains("forfeit"))
        #expect(trial.hasPrefix(PaywallContent.subscriptionTerms))
        for offer in [nil, Self.launchOffer, Self.upFront] {
            #expect(PaywallContent.subscriptionTerms(introductory: offer)
                == PaywallContent.subscriptionTerms)
        }
    }

    /// A plan longer than one unit is named whole: a quarterly charge is
    /// "every 3 months", never "per month".
    @Test func billingPeriodsAreNamedWhole() {
        #expect(PaywallContent.periodName(value: 1, unit: .week) == "week")
        #expect(PaywallContent.periodName(value: 7, unit: .day) == "week")
        #expect(PaywallContent.periodName(value: 12, unit: .month) == "year")
        #expect(PaywallContent.periodName(value: 3, unit: .month) == "3 months")
        #expect(PaywallContent.periodName(value: 6, unit: .month) == "6 months")
        #expect(PaywallContent.periodName(value: 3, unit: .day) == "3 days")
        #expect(PaywallContent.commitment(introductory: nil, standard: "$24.99",
                                          period: "3 months")
            == "$24.99 every 3 months. Renews automatically until you cancel.")
        #expect(PaywallContent.callToAction(introductory: nil, standard: "$24.99",
                                            period: "3 months", isSubscription: true)
            == "Subscribe — $24.99 every 3 months")
    }

    /// The airport, region and radius figures in the benefit copy are typed
    /// prose; this keeps them true to the catalogue and the free rules.
    @Test func benefitCopyMatchesTheCatalogue() throws {
        let catalog = try ContentCatalog.loadBundled()
        let world = try #require(PaywallContent.benefits.first { $0.id == "world" })
        let words = [9: "nine", 20: "twenty"]
        #expect(world.detail.contains("All \(catalog.orderedAirportCodes.count) airports"))
        let regions = try #require(words[WorldRegion.allCases.count],
                                   "add the region count's word to this test")
        #expect(world.detail.contains("\(regions) regions"))
        let radius = try #require(words[ContentAccess.freeAirportRadius],
                                  "add the radius's word to this test")
        #expect(world.detail.contains("the \(radius) nearest"))
    }

    /// The rejection this paywall's visual design invites, closed by a test:
    /// "Your auto-renewable subscription promotes the free trial or
    /// introductory period more clearly and conspicuously than the billed
    /// amount." The commitment line must name the renewal price whether or
    /// not there is an introductory one, and the introductory price may
    /// never appear without it.
    @Test func theCommitmentLineAlwaysNamesTheBilledAmount() {
        for offer in [Self.launchOffer, Self.monthlyInstalments, Self.upFront, Self.freeWeek] {
            let withIntro = PaywallContent.commitment(introductory: offer,
                                                      standard: "$8.99",
                                                      period: "week")
            #expect(withIntro.contains("then $8.99 per week"), "\(offer)")
            #expect(withIntro.contains("Renews automatically"), "\(offer)")
        }

        let without = PaywallContent.commitment(introductory: nil,
                                                standard: "$8.99",
                                                period: "week")
        #expect(without.contains("$8.99"))
        #expect(without.contains("$0.99") == false)
    }

    // MARK: - Introductory offers, by shape

    /// The offer 1.0 launched with: one week, paid as you go.
    static let launchOffer = PaywallContent.IntroductoryOffer(
        price: "$0.99", paymentMode: .payAsYouGo,
        periodValue: 1, periodUnit: .week, periodCount: 1)
    static let monthlyInstalments = PaywallContent.IntroductoryOffer(
        price: "$0.99", paymentMode: .payAsYouGo,
        periodValue: 1, periodUnit: .month, periodCount: 3)
    static let upFront = PaywallContent.IntroductoryOffer(
        price: "$2.99", paymentMode: .payUpFront,
        periodValue: 3, periodUnit: .month, periodCount: 1)
    static let freeWeek = PaywallContent.IntroductoryOffer(
        price: "$0.00", paymentMode: .freeTrial,
        periodValue: 1, periodUnit: .week, periodCount: 1)

    /// Guideline 3.1.2: the sentence above the button must describe the
    /// charge Apple will make. It used to take the offer's price and borrow
    /// the renewal period for its length, so any offer but the launch one —
    /// changed in App Store Connect, with no build — would have been stated
    /// wrongly. Each payment mode, period and count is phrased from the
    /// offer itself.
    @Test func theIntroductorySentenceFollowsTheOffersShape() {
        // The launch offer reads exactly as it always has.
        #expect(PaywallContent.commitment(introductory: Self.launchOffer,
                                          standard: "$8.99", period: "week")
            == "$0.99 for your first week, then $8.99 per week. "
            + "Renews automatically until you cancel.")
        #expect(PaywallContent.introductoryTerms(Self.monthlyInstalments)
            == "$0.99 per month for your first 3 months")
        #expect(PaywallContent.introductoryTerms(Self.upFront)
            == "$2.99 for your first 3 months")
        // A free trial never states its zero price as a charge.
        #expect(PaywallContent.introductoryTerms(Self.freeWeek)
            == "Free for your first week")

        // StoreKit's other spellings of the same lengths.
        let sevenDays = PaywallContent.IntroductoryOffer(
            price: "$0.99", paymentMode: .payAsYouGo,
            periodValue: 7, periodUnit: .day, periodCount: 1)
        #expect(PaywallContent.introductoryTerms(sevenDays) == "$0.99 for your first week")
        let twelveMonths = PaywallContent.IntroductoryOffer(
            price: "$19.99", paymentMode: .payUpFront,
            periodValue: 12, periodUnit: .month, periodCount: 1)
        #expect(PaywallContent.introductoryTerms(twelveMonths) == "$19.99 for your first year")
        let fortnightly = PaywallContent.IntroductoryOffer(
            price: "$1.49", paymentMode: .payAsYouGo,
            periodValue: 2, periodUnit: .week, periodCount: 2)
        #expect(PaywallContent.introductoryTerms(fortnightly)
            == "$1.49 every 2 weeks for your first 4 weeks")
        let threeDaysFree = PaywallContent.IntroductoryOffer(
            price: "$0.00", paymentMode: .freeTrial,
            periodValue: 3, periodUnit: .day, periodCount: 1)
        #expect(PaywallContent.introductoryTerms(threeDaysFree) == "Free for your first 3 days")
    }

    /// Guideline 3.1.2(c), on the most conspicuous element: the buy button
    /// always names the billed amount, and an introductory price never
    /// appears in it alone. A free trial says "free", never "$0.00".
    @Test func theCallToActionAlwaysNamesTheBilledAmount() {
        for offer in [Self.launchOffer, Self.monthlyInstalments, Self.upFront, Self.freeWeek] {
            let title = PaywallContent.callToAction(introductory: offer, standard: "$8.99",
                                                    period: "week", isSubscription: true)
            #expect(title.contains("then $8.99/week"), "\(title)")
            #expect(title.contains("$0.00") == false, "\(title)")
        }
        #expect(PaywallContent.callToAction(introductory: Self.launchOffer, standard: "$8.99",
                                            period: "week", isSubscription: true)
            == "$0.99 first week, then $8.99/week")
        #expect(PaywallContent.callToAction(introductory: Self.monthlyInstalments,
                                            standard: "$8.99", period: "week",
                                            isSubscription: true)
            == "$0.99/month for 3 months, then $8.99/week")
        #expect(PaywallContent.callToAction(introductory: Self.upFront, standard: "$8.99",
                                            period: "week", isSubscription: true)
            == "$2.99 for 3 months, then $8.99/week")
        #expect(PaywallContent.callToAction(introductory: Self.freeWeek, standard: "$8.99",
                                            period: "week", isSubscription: true)
            == "Free first week, then $8.99/week")
        #expect(PaywallContent.callToAction(introductory: nil, standard: "$8.99",
                                            period: "week", isSubscription: true)
            == "Subscribe — $8.99/week")
        #expect(PaywallContent.callToAction(introductory: nil, standard: "$49.99",
                                            period: "", isSubscription: false)
            .contains("$49.99"))
    }

    @Test func lifetimeIsDescribedAsNotRenewing() {
        let line = PaywallContent.lifetimeCommitment(price: "$49.99")
        #expect(line.contains("$49.99"))
        #expect(line.lowercased().contains("no subscription"))
    }

    /// Every gate has copy of its own, so no player is ever told the game is
    /// locked without being told which door they walked into.
    @Test func everyGateHasItsOwnCopy() {
        var headlines = Set<String>()
        for gate in ProGate.allCases {
            #expect(!gate.headline.isEmpty)
            #expect(!gate.subhead.isEmpty)
            headlines.insert(gate.headline)
        }
        #expect(headlines.count == ProGate.allCases.count)
    }

    @Test func benefitsLeadWithWhatThePlayerReachedFor() {
        #expect(PaywallContent.benefits(leadingWith: .airport).first?.id == "world")
        #expect(PaywallContent.benefits(leadingWith: .scenario).first?.id == "scenarios")
        #expect(PaywallContent.benefits(leadingWith: .saveSlot).first?.id == "saves")
        #expect(PaywallContent.benefits(leadingWith: .direct) == PaywallContent.benefits)
        for gate in ProGate.allCases {
            let reordered = PaywallContent.benefits(leadingWith: gate)
            #expect(reordered.count == PaywallContent.benefits.count)
            #expect(Set(reordered.map(\.id)) == Set(PaywallContent.benefits.map(\.id)))
        }
    }

    @Test func benefitsAreDistinctAndDescribed() {
        let ids = Set(PaywallContent.benefits.map(\.id))
        #expect(ids.count == PaywallContent.benefits.count)
        for benefit in PaywallContent.benefits {
            #expect(!benefit.title.isEmpty)
            #expect(!benefit.detail.isEmpty)
            #expect(!benefit.symbol.isEmpty)
        }
    }
}
