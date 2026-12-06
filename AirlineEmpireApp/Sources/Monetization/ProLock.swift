import SwiftUI
import StoreKit
import AirlineEmpireCore

/// Offers further expansion while the current airline keeps operating.
struct EraCeilingBar: View {
    @Environment(GameController.self) private var controller
    @Environment(Entitlements.self) private var entitlements
    @Environment(\.dynamicTypeSize) private var typeSize

    private var reachedEra: Era? { controller.snapshot?.progression.era }

    var body: some View {
        VStack(alignment: .leading, spacing: AETheme.spacingS) {
            HStack(spacing: AETheme.spacingS) {
                Image(systemName: "crown.fill")
                    .foregroundStyle(AETheme.ember)
                Text(title)
                    .font(AEType.sectionTitle)
                Spacer(minLength: 0)
            }
            Text(detail)
                .font(AEType.secondary)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                entitlements.present(.eraCeiling)
            } label: {
                Text(buttonTitle)
                    .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil)
            }
            .buttonStyle(.aePrimary)
            .accessibilityIdentifier("ae-era-wall-cta")
        }
        .padding(AETheme.spacingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(AETheme.ember.opacity(0.5)).frame(height: 1)
        }
        .accessibilityIdentifier("ae-era-wall")
    }

    private var title: String {
        if let earned = controller.earnedLockedEra {
            return "\(EraNames.title(earned)) era earned"
        }
        guard let reachedEra else { return "The next era needs Pro" }
        return "\(EraNames.title(reachedEra)) era reached"
    }

    private var detail: String {
        if let earned = controller.earnedLockedEra {
            return "Your airline meets every \(EraNames.title(earned)) requirement. "
                + "Keep flying for free, or open National, International and Empire with Pro."
        }
        return "Keep flying your airline for free. Pro unlocks further "
            + "expansion, new aircraft classes and the whole world."
    }

    private var buttonTitle: String {
        guard entitlements.displayPrice(.weekly) != nil else { return "See Pro" }
        if let earned = controller.earnedLockedEra {
            return "Enter \(EraNames.title(earned)) with Pro"
        }
        return "Expand with Pro"
    }
}

/// Era names for the interface. `Era` is a Core enum with no display strings
/// — Core has no opinion about English — so the app supplies them once here
/// rather than in each screen that needs one.
enum EraNames {
    static func title(_ era: Era) -> String {
        switch era {
        case .startup: "Startup"
        case .regional: "Regional"
        case .national: "National"
        case .international: "International"
        case .empire: "Empire"
        }
    }
}

// MARK: - Lock affordances

/// The badge that marks a control as Pro.
///
/// Deliberately small and gold rather than a padlock over a greyed-out row.
/// A greyed row reads as broken; a badged row reads as *more game*, which is
/// what it is — and the row stays tappable, because a control that does
/// nothing when tapped is the exact defect this codebase has three bug
/// numbers for (BUG-029, BUG-030, BUG-032).
struct ProBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "crown.fill").font(.system(size: 8))
            Text("PRO")
        }
        .font(AEType.badge)
        .foregroundStyle(.black)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(AETheme.ember, in: Capsule())
        .accessibilityLabel("Requires Pro")
    }
}

// MARK: - Settings

/// The Pro section of Settings.
///
/// Apple requires a Restore Purchases control and functional Terms and
/// Privacy links to be reachable from inside the app, not only from the
/// paywall — a player who has dismissed the paywall must still be able to
/// restore. It doubles as the permanent, un-nagging way in: once the nudge
/// gives up after four refusals (`PaywallPolicy`), this row is the only place
/// the app ever mentions Pro again.
struct ProSection: View {
    @Environment(Entitlements.self) private var entitlements
    @Environment(\.openURL) private var openURL
    @State private var showingManageSubscriptions = false

    var body: some View {
        Section("Airline Empire Pro") {
            if entitlements.isPro {
                status
                switchToLifetime
            } else {
                Button {
                    entitlements.present(.direct)
                } label: {
                    Label("See what Pro unlocks", systemImage: "crown.fill")
                }
                .accessibilityIdentifier("ae-settings-pro")

                Text("Free keeps the whole simulation and the first two eras. "
                     + "Pro opens the rest of the world.")
                    .font(.caption)
                    .foregroundStyle(AETheme.mutedText)

                if let tier = entitlements.billingIssue {
                    // Lapsed by a failed payment, not by choice: the way back
                    // is the payment method, through the button below.
                    Text("Apple couldn't renew \(tier.displayName). Update your "
                         + "payment method in Manage subscription to restore access.")
                        .font(.caption)
                        .foregroundStyle(AETheme.mutedText)
                        .accessibilityIdentifier("ae-settings-billing-issue")
                }
            }

            Button {
                Task { await entitlements.restore() }
            } label: {
                Label("Restore purchases", systemImage: "arrow.clockwise")
            }
            .disabled(entitlements.isPurchasing)
            .accessibilityIdentifier("ae-settings-restore")

            // Whenever the player has a plan of their own that Apple bills —
            // including under Lifetime, and in billing retry once the game
            // has re-locked — not only when a subscription is what grants Pro.
            if entitlements.activeSubscription != nil || entitlements.billingIssue != nil {
                // Apple's own sheet, inside the game, rather than a paragraph
                // explaining where Settings keeps subscriptions. Apple asks
                // for the path to be obvious; this is the shortest one. It
                // used to be a link to apps.apple.com, which left the game
                // for a web page that could ask the player to sign in again.
                Button {
                    showingManageSubscriptions = true
                } label: {
                    Label("Manage subscription", systemImage: "creditcard")
                }
                .accessibilityIdentifier("ae-settings-manage-subscription")
            }

            PurchaseFeedback()

            Button("Terms of Use") { openURL(PaywallContent.termsURL) }
            Button("Privacy Policy") { openURL(PaywallContent.privacyURL) }
        }
        .manageSubscriptionsSheet(isPresented: $showingManageSubscriptions)
        // A change made in the sheet — cancelling, switching plan — need
        // not arrive as a new transaction, so the status line below would
        // keep saying "Renews" until the next launch. Re-read it on close.
        .onChange(of: showingManageSubscriptions) { _, shown in
            guard !shown else { return }
            Task { await entitlements.refreshEntitlement() }
        }
    }

    @ViewBuilder
    private var status: some View {
        let entitlement = entitlements.entitlement
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(entitlement.grantedBy?.displayName ?? "Pro")
                    .font(AEType.body.weight(.semibold))
                Text(statusDetail)
                    .font(.caption)
                    .foregroundStyle(AETheme.mutedText)
            }
        } icon: {
            Image(systemName: "crown.fill").foregroundStyle(AETheme.ember)
        }
        .accessibilityIdentifier("ae-settings-pro-active")
    }

    /// A subscriber's way to the escape hatch. The paywall never opens for
    /// a Pro player, and Apple's own sheet only crossgrades within the
    /// subscription group, so without this row a weekly subscriber had no
    /// way to buy Lifetime at all. The caption says plainly that the
    /// subscription keeps billing until cancelled: buying Lifetime does not
    /// stop it, and the status line then offers the way to.
    @ViewBuilder
    private var switchToLifetime: some View {
        if entitlements.entitlement.grantedBy?.isSubscription == true,
           let price = entitlements.displayPrice(.lifetime) {
            VStack(alignment: .leading, spacing: 2) {
                Button {
                    Task { await entitlements.purchase(.lifetime) }
                } label: {
                    Label("Switch to Lifetime — \(price)", systemImage: "infinity")
                }
                .disabled(entitlements.isPurchasing)
                .accessibilityIdentifier("ae-settings-switch-lifetime")
                Text("One payment, yours permanently. Your subscription keeps "
                     + "renewing until you cancel it in Manage subscription.")
                    .font(.caption)
                    .foregroundStyle(AETheme.mutedText)
            }
        }
    }

    /// What the player's own subscription is doing, stated rather than left
    /// to be discovered when the game re-locks.
    private var statusDetail: String {
        let entitlement = entitlements.entitlement
        if entitlement.grantedBy == .lifetime {
            // Lifetime and a renewing plan can coexist (bought on another
            // device, or Lifetime shared by Family Sharing). "Nothing
            // renews" was false for them, and the plan buys nothing more.
            if let plan = entitlements.activeSubscription, plan.willRenew,
               let tier = plan.grantedBy, let renews = plan.expiresAt {
                let date = renews.formatted(date: .abbreviated, time: .omitted)
                return "Yours permanently. You also have \(tier.displayName) "
                    + "renewing \(date) — you don't need it with Lifetime."
            }
            return "Yours permanently. Nothing renews."
        }
        if entitlement.unconfirmedRenewalUntil != nil {
            return "Renewal not confirmed yet. Pro stays unlocked while you're "
                + "offline; connect to the internet to confirm it."
        }
        if entitlement.isInBillingRetry {
            guard let grace = entitlement.gracePeriodExpiresAt else {
                return "A renewal payment did not go through. Your game is still "
                    + "unlocked until the billing grace period ends."
            }
            let date = grace.formatted(date: .abbreviated, time: .omitted)
            return "A renewal payment did not go through. Your game stays "
                + "unlocked until \(date). Update your payment method in Manage subscription."
        }
        guard let expires = entitlement.expiresAt else { return "Active." }
        let date = expires.formatted(date: .abbreviated, time: .omitted)
        return entitlement.willRenew ? "Renews \(date)." : "Ends \(date)."
    }
}
