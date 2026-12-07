import Foundation

/// What the player has bought, and what it is worth to them right now
/// (docs/MONETIZATION.md §2).
///
/// This type lives in Core, not the app, for the same reason `AudioSettings`
/// does: the *rules* — which product grants what, when a lapsed subscription
/// stops granting it, what a player keeps after cancelling — are the part
/// that can be wrong in a way a player notices and a refund follows, and
/// Linux is where this project can actually test things. StoreKit stays in
/// the app layer and hands this type across the seam
/// (docs/ARCHITECTURE.md — Core is platform-agnostic).
///
/// There is exactly one entitlement in the product: Pro. Three products grant
/// it (`ProProduct`), and nothing in the game asks *which* one — a weekly
/// subscriber and a lifetime owner see an identical game. That is a design
/// commitment, not an implementation detail: the moment a tier buys more
/// aircraft than another tier, the game has a pay-to-win axis and
/// `docs/GAME_DESIGN.md` §2's "no paying to skip" pillar is gone.
public struct ProEntitlement: Equatable, Sendable, Codable {
    /// The product currently granting Pro, or `nil` for a free player.
    public let grantedBy: ProProduct?

    /// When the grant lapses. `nil` means it does not — either the player is
    /// free (nothing to lapse) or they own Lifetime.
    public let expiresAt: Date?

    /// A renewal needs payment attention. Informational only: the verified
    /// grace deadline controls any extension of access.
    public let isInBillingRetry: Bool
    /// Only a verified Apple grace period extends access beyond expiry.
    public let gracePeriodExpiresAt: Date?

    /// The subscription is set not to renew. Access continues to `expiresAt`;
    /// this is only so the UI can say so plainly rather than letting the
    /// player discover it when the game re-locks.
    public let willRenew: Bool

    /// Set only on a subscription that was renewing when last verified, whose
    /// period has ended without the device being able to see the renewal yet
    /// (`assumingRenewal(of:asOf:)`). Access continues to this date, never
    /// further; `expiresAt` keeps the last verified expiry.
    public let unconfirmedRenewalUntil: Date?

    public init(grantedBy: ProProduct?, expiresAt: Date? = nil,
                isInBillingRetry: Bool = false, willRenew: Bool = true,
                gracePeriodExpiresAt: Date? = nil,
                unconfirmedRenewalUntil: Date? = nil) {
        self.grantedBy = grantedBy
        self.expiresAt = expiresAt
        self.isInBillingRetry = isInBillingRetry
        self.willRenew = willRenew
        self.gracePeriodExpiresAt = gracePeriodExpiresAt
        self.unconfirmedRenewalUntil = unconfirmedRenewalUntil
    }

    /// No purchase. The starting state, and the state a save is played in
    /// until StoreKit says otherwise.
    public static let free = ProEntitlement(grantedBy: nil)

    /// A permanent grant. Also what a StoreKit test configuration produces,
    /// and what the UI-test fixture uses.
    public static let lifetime = ProEntitlement(grantedBy: .lifetime)

    /// Whether the game should be unlocked, as of `now`.
    ///
    /// Takes the clock as a parameter rather than reading `Date()` so this is
    /// a pure function — expiry is exactly the behaviour worth testing, and a
    /// test cannot wait a week.
    public func isPro(asOf now: Date = Date()) -> Bool {
        guard grantedBy != nil else { return false }
        if grantedBy == .lifetime { return true }
        return expiresAt.map { now < $0 } == true
            || gracePeriodExpiresAt.map { now < $0 } == true
            || unconfirmedRenewalUntil.map { now < $0 } == true
    }

    /// How long a renewing subscription is trusted past its verified expiry
    /// when the renewal cannot be seen. Three days covers a long-haul trip in
    /// airplane mode; it is not a free week for anyone who simply stays
    /// offline.
    public static let unconfirmedRenewalTolerance: TimeInterval = 3 * 86_400

    /// The last verified subscription, carried past its expiry while its
    /// renewal cannot be confirmed — or `nil` if it must not be.
    ///
    /// The game advertises full offline play. A weekly subscriber whose
    /// renewal date passes on a plane has, on the device, only the expired
    /// transaction: Apple renewed them, but nothing local can say so until
    /// the device is back online, and the era ceiling used to drop back to
    /// Regional mid-campaign. The app calls this only when nothing it read
    /// says the subscription actually lapsed (`.expired`, `.revoked`, billing
    /// retry), and only with an entitlement Apple's status verified.
    ///
    /// Only a subscription that was set to renew, was not already in billing
    /// trouble, and has *already* expired qualifies: a cached plan that is
    /// still in date while `currentEntitlements` holds nothing was removed
    /// (refund, revoked family sharing) and must not be resurrected. The
    /// bound runs from the verified expiry, so re-applying this to its own
    /// result can never extend it.
    public static func assumingRenewal(of cached: ProEntitlement?,
                                       asOf now: Date = Date()) -> ProEntitlement? {
        guard let cached, let tier = cached.grantedBy, tier.isSubscription,
              cached.willRenew, !cached.isInBillingRetry,
              let expiry = cached.expiresAt, expiry <= now else { return nil }
        let until = expiry.addingTimeInterval(unconfirmedRenewalTolerance)
        guard now < until else { return nil }
        return ProEntitlement(grantedBy: tier, expiresAt: expiry, willRenew: true,
                              unconfirmedRenewalUntil: until)
    }

    /// The access rules this entitlement resolves to.
    public func access(asOf now: Date = Date()) -> ContentAccess {
        isPro(asOf: now) ? .pro : .free
    }
}

/// The three things that can be bought (docs/MONETIZATION.md §3).
///
/// Raw values are the App Store Connect product identifiers, which is why
/// they are spelled out rather than derived from the bundle id: a product id
/// is immutable once created in App Store Connect, and a string built at
/// runtime from something refactorable is a product that silently stops
/// loading after a rename.
public enum ProProduct: String, CaseIterable, Sendable, Codable {
    /// The impulse tier, and the default selection on the paywall.
    ///
    /// Weekly is 82% of every subscription plan sold in games (RevenueCat,
    /// *State of Subscription Apps 2026*), against 13% annual — this is the
    /// shape the market converts on, and the reason it leads.
    case weekly = "com.airlineempire.game.pro.weekly"
    /// The anchor. Its job on the paywall is to make the weekly price
    /// legible as a yearly number, which is also what keeps the disclosure
    /// honest.
    case yearly = "com.airlineempire.game.pro.yearly"
    /// The escape hatch, and the reason it exists: games' median revenue per
    /// payer over a full year is $11.22 (RevenueCat, ibid.) — weekly churn
    /// is brutal, and a player who would have cancelled in three weeks is
    /// worth more, and complains less, as a one-time buyer.
    case lifetime = "com.airlineempire.game.pro.lifetime"

    /// The App Store Connect subscription group. One group, so the three
    /// plans upgrade and downgrade between each other instead of stacking —
    /// and so a player can only ever take one introductory offer, which is
    /// Apple's rule and worth designing around rather than discovering.
    public static let subscriptionGroup = "Airline Empire Pro"

    /// Non-consumables do not renew and are not part of the group.
    public var isSubscription: Bool { self != .lifetime }

    /// Top-to-bottom order on the paywall. Weekly first because it is the
    /// default and the default must be the one under the thumb.
    public var displayOrder: Int {
        switch self {
        case .weekly: 0
        case .yearly: 1
        case .lifetime: 2
        }
    }

    /// The plan the paywall pre-selects.
    public static let `default`: ProProduct = .weekly

    /// Player-facing name. Lives here rather than in the view so the paywall,
    /// the settings screen and the docs generator cannot disagree.
    public var displayName: String {
        switch self {
        case .weekly: "Pro Weekly"
        case .yearly: "Pro Yearly"
        case .lifetime: "Pro Lifetime"
        }
    }

    /// The line under the name. Deliberately states the renewal behaviour of
    /// every tier including the one that has none — "never renews" is the
    /// whole pitch of Lifetime, and Apple requires the other two to say so.
    public var renewalDescription: String {
        switch self {
        case .weekly: "1 week · renews weekly"
        case .yearly: "12 months · renews yearly"
        case .lifetime: "One-time · never renews"
        }
    }
}
