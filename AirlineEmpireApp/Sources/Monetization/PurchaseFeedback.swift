import SwiftUI
import StoreKit
import AirlineEmpireCore

/// Inline feedback works inside the paywall and inside Settings sheets.
struct PurchaseFeedback: View {
    @Environment(Entitlements.self) private var entitlements
    @State private var showingManageSubscriptions = false

    var body: some View {
        if let outcome = entitlements.lastOutcome {
            VStack(alignment: .leading, spacing: 8) {
                Text(message(outcome))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ae-purchase-feedback")
                HStack(spacing: 16) {
                    if case .billingIssue = outcome {
                        // The fix is the payment method, so the message
                        // carries the way to it — on the paywall too, where
                        // Settings' own Manage subscription row is not.
                        Button("Manage subscription") { showingManageSubscriptions = true }
                            .accessibilityIdentifier("ae-purchase-feedback-manage")
                    }
                    Button("Dismiss") { entitlements.lastOutcome = nil }
                }
                // Two buttons in one Settings row: without a borderless
                // style a List makes the whole row one tap that fires both.
                .buttonStyle(.borderless)
                .font(.callout.weight(.semibold))
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .manageSubscriptionsSheet(isPresented: $showingManageSubscriptions)
            .onChange(of: showingManageSubscriptions) { _, shown in
                guard !shown else { return }
                Task {
                    await entitlements.refreshEntitlement()
                    // Fixed in the sheet: the message is no longer true.
                    if entitlements.billingIssue == nil,
                       case .billingIssue? = entitlements.lastOutcome {
                        entitlements.lastOutcome = nil
                    }
                }
            }
        }
    }

    private func message(_ outcome: Entitlements.Outcome) -> String {
        switch outcome {
        case .purchased: "Pro is unlocked. Thank you for supporting Airline Empire."
        case .restored: "Your Pro purchase has been restored."
        case .nothingToRestore:
            "No previous purchase was found for this Apple Account. Check the account used to buy Pro, then try Restore purchases again."
        case .ended(let tier, let date, let refunded):
            endedMessage(tier, on: date.formatted(date: .abbreviated, time: .omitted),
                         refunded: refunded)
        case .billingIssue(let tier):
            "Apple couldn't renew \(tier.displayName). Update your payment method to restore access."
        case .pending:
            "Your purchase is awaiting approval or payment confirmation. You can keep playing. Pro unlocks when Apple confirms it."
        case .failed(let reason): reason
        }
    }

    /// A purchase this account did make, said as what happened to it. The
    /// player's purchase is not missing, so the message must not send them
    /// looking for another Apple Account.
    private func endedMessage(_ tier: ProProduct, on date: String, refunded: Bool) -> String {
        if refunded {
            return "Your \(tier.displayName) purchase was refunded or revoked on \(date), "
                + "so there is nothing active to restore."
        }
        return "Your \(tier.displayName) subscription ended on \(date), so there is "
            + "nothing active to restore. You can subscribe again at any time."
    }
}
