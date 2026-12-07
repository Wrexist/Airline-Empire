import Foundation
import SwiftUI
import UIKit
import AirlineEmpireCore

/// Design tokens (docs/UI_ARCHITECTURE.md §2): the single source of visual
/// truth. Screens compose these; no ad-hoc styling in feature views.
enum AETheme {
    // Spacing grid (pt).
    static let spacingXS: CGFloat = 4
    static let spacingS: CGFloat = 8
    static let spacingM: CGFloat = 16
    static let spacingL: CGFloat = 24

    /// The card radius, as the number cards actually use.
    ///
    /// Nine call sites wrote `AETheme.cornerRadius + 4`, which meant the token
    /// said 14 and the app drew 18 — a token that is not the source of truth
    /// is worse than no token (UIUX_FORENSIC_AUDIT UI-028).
    static let cornerRadius: CGFloat = 20
    /// The tighter radius, for capsule-adjacent controls and small chips.
    static let cornerRadiusSmall: CGFloat = 12

    /// The standard card shape, so nobody writes the radius out again.
    static var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    // Semantic colors (asset-catalog free v1; Phase 17 refines).
    //
    // The accent used to be the system blue — the accent of a utility, on a
    // game whose own identity is a dusk sky and an ember horizon
    // (UIUX_FORENSIC_AUDIT §9). This is that palette's blue: deep enough to
    // sit under white text, bright enough to read on the dusk backdrop, and
    // distinct from the cyan the map already spends on the player's routes.
    static let accent = adaptive(0x1268BE, 0x80B9FF)
    // The light values of the three status colours were darkened in the
    // design-system audit (DS-04, DS-05): they read 4.6:1 on a bare card but
    // fell to about 3.7:1 as text on their own 16% tint (`AEInstrument`, the
    // next-step badge) and 4.2:1 on a destructive button's 8% fill — under
    // the 4.5:1 body text needs. These clear 4.5:1 on their own 16% tint
    // over both the card and the sky. Dark values are unchanged.
    static let positive = adaptive(0x12664A, 0x6BD6A5)
    static let negative = adaptive(0xA52836, 0xFF8791)
    static let caution = adaptive(0x7F4F0F, 0xF4BF72)
    static let mutedText = adaptive(0x596B7D, 0xACBDD1)

    // Badge hues. Five call sites reached past the tokens for `.purple`,
    // `.indigo` and `.teal`, which is exactly the drift a token set exists to
    // prevent (UIUX_FORENSIC_AUDIT UI-029).
    /// Fares and pricing.
    static let fare = adaptive(0x613994, 0xCDB8FF)
    /// Assets the airline owns outright.
    static let owned = adaptive(0x3D4690, 0xB5BEFF)
    /// Assets the airline rents.
    static let leased = adaptive(0x17656B, 0x84D9D4)
    /// Informative small badge text uses its own ink, not its decorative tint.
    /// A 16% colored fill preserves category identity in both appearances.
    static let badgeForeground = adaptive(0x17212B, 0xF1F5FA)
    static let cardBackground = adaptive(0xEDF2F8, 0x171D25)
    static let surfaceHighlight = adaptive(0xFFFFFF, 0x1C242E)
    static let surfaceRim = adaptive(0xFFFFFF, 0x434D5B)
    static let canvas = adaptive(0xF3F6FA, 0x0C1118)
    static let sky = adaptive(0xDDEDFB, 0x101C29)
    static let surfaceShadow = Color(red: 0.15, green: 0.26, blue: 0.40)
    /// White labels always sit on this deeper blue, including in dark mode.
    static let actionBlue = Color(red: 0.07, green: 0.36, blue: 0.67)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
    // The map's own palette (docs/MAP_ARCHITECTURE.md §2). Near-black ocean,
    // land a few points above it, coast a few points above that — the whole
    // geography sits inside a narrow value range so it can never compete with
    // the network drawn over it.
    //
    // Land and coast were lifted once, in AE-032, after the Natural Earth
    // coastlines landed. The risk written down beforehand was that 14x the
    // detail would crowd the routes; the screenshot showed the opposite —
    // Scandinavia was there and barely legible, so the band was so narrow it
    // was hiding geography the app had just paid 555 KB to carry. The lift is
    // deliberately small: the delta between ocean and land roughly doubles,
    // and coast and land both stay far below the route cyan, the opportunity
    // green and the label white, so the rule the band exists to enforce still
    // holds.
    static let mapBackground = Color(red: 0.043, green: 0.063, blue: 0.106)
    /// Deep water, for the vertical gradient that gives the plane depth.
    static let mapDeep = Color(red: 0.024, green: 0.039, blue: 0.075)
    static let mapLand = Color(red: 0.130, green: 0.169, blue: 0.235)
    /// The coastline itself, a shade up from the land so the silhouette reads.
    static let mapCoast = Color(red: 0.255, green: 0.325, blue: 0.420)
    /// Political borders. Their own value rather than a tint of the coast:
    /// a border and a coastline mean different things, and drawing one as a
    /// faded version of the other is how the map ended up unable to answer
    /// "which country is that". Still below the coast, because a coastline is
    /// the stronger fact.
    static let mapBorder = Color(red: 0.290, green: 0.355, blue: 0.450)
    /// Country names. Deliberately dim — well under the 0.72 white an airport
    /// code gets, because the airport is the subject and the country is the
    /// context it sits in.
    static let mapCountryLabel = Color(red: 0.62, green: 0.69, blue: 0.80).opacity(0.55)
    /// Meridians and parallels: present, never read as data.
    static let mapGraticule = Color(red: 0.35, green: 0.45, blue: 0.60).opacity(0.10)
    /// Cities on the night side (AE-047). Warm, and deliberately dim: at full
    /// strength it sits between the land and the coastline, so a lit city
    /// never competes with an airport marker or a route drawn over it. The
    /// warmth is the whole signal — everything else on this map is cold, so a
    /// warm point reads as *inhabited* without needing to be bright.
    static let cityLight = Color(red: 1.0, green: 0.84, blue: 0.58)
    static let playerRoute = Color.cyan
    static let rivalRoute = Color.gray.opacity(0.55)

    // MARK: - Dusk palette
    //
    // The onboarding and other "presentation" surfaces sit on a dusk sky
    // rather than the system background: it is the app icon's own palette
    // (docs/ASO.md §6), and it is what makes the first screen read as a
    // product rather than a settings pane. Gameplay screens keep the system
    // background — a dashboard is for reading numbers, not for atmosphere.
    static let duskTop = Color(red: 0.04, green: 0.07, blue: 0.14)
    static let duskBottom = Color(red: 0.10, green: 0.13, blue: 0.22)
    /// The warm horizon in the icon, used as a low, wide glow.
    static let ember = Color(red: 0.95, green: 0.66, blue: 0.23)
    /// Ember as ink — a glyph that is the only sign of a control, on a light
    /// surface. Ember itself is a dusk colour and reads 1.8:1 on the light
    /// card, so the sunrise button in the light Briefing toolbar was nearly
    /// invisible (DS-02). The light value is the same hue, deep enough for
    /// 5.4:1; dark mode keeps ember.
    static let emberInk = adaptive(0x8F5509, 0xF2A83B)
    /// Hairline for glass edges where the OS does not draw its own.
    static let glassEdge = Color.white.opacity(0.12)
}

/// Motion tokens (docs/UI_ARCHITECTURE.md §2). Screens name a feeling, not a
/// duration — so the whole app can be retimed in one place, and so nobody
/// invents a 0.37-second spring at 2am.
///
/// Three curves, because three is what a simulation needs:
///
/// - `selection` — a tap changed something. Fast enough to feel like the
///   finger did it (~0.2s), never bouncy: this fires dozens of times a session.
/// - `content` — data arrived or a card appeared. Slightly softer, so a
///   dashboard refreshing at 16× speed reads as movement rather than flicker.
/// - `screen` — a whole view swapped. The only one slow enough to notice, and
///   the only one that should be.
///
/// None of them respects Reduce Motion by itself. SwiftUI does not consult
/// the setting for `withAnimation` or `.animation(_:value:)` — this comment
/// used to claim it did, and the map's card slides, the digest's disclosure
/// and the aircraft market's scroll ran at full motion for players who had
/// asked for less. So the setting is read at every call site: declaratively
/// through `aeAnimation(_:value:)`, which drops the curve, and imperatively as
/// `withAnimation(reduceMotion ? nil : AEMotion.content)`, with
/// `accessibilityReduceMotion` read from the environment. A slide that should
/// still say "something arrived" swaps its `.move` transition for `.opacity`.
enum AEMotion {
    static let selection: Animation = .snappy(duration: 0.22)
    static let content: Animation = .smooth(duration: 0.32)
    static let screen: Animation = .smooth(duration: 0.42)
}

/// A press state for the app's own tappable surfaces.
///
/// SwiftUI's `.plain` button style on iOS gives no press feedback whatsoever:
/// the label simply sits there while the finger is down, and the first
/// evidence that a tap registered is whatever happens after it. Twenty-two
/// call sites across this app used it — every card, row and pill the player
/// touches — which is most of why the interface felt weightless to press
/// (MASTER PROMPT 3 §24).
///
/// This keeps `.plain`'s complete absence of chrome, which is why it was
/// chosen, and adds the one thing it was missing: the surface acknowledges the
/// finger. The scale is small on purpose — a game about running an airline
/// should not bounce.
///
/// Reduce Motion drops the scale and keeps the dim, because a fade is not
/// motion and removing the acknowledgement entirely would make the setting
/// cost the player their feedback.
struct AEPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration)
    }

    /// `isEnabled` is read here rather than on the style itself.
    ///
    /// A `ButtonStyle` is not a `View`; its environment is captured when the
    /// style is created and does not track later changes, so a button that
    /// became disabled kept full opacity. A nested `View` re-reads it.
    private struct Surface: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.972)
                .opacity(opacity)
                .animation(reduceMotion ? .easeOut(duration: 0.12) : AEMotion.selection,
                           value: configuration.isPressed)
        }

        private var opacity: Double {
            if !isEnabled { return 0.45 }
            return configuration.isPressed ? 0.78 : 1
        }
    }
}

extension ButtonStyle where Self == AEPressStyle {
    /// The app's tappable-surface style. Use instead of `.plain` anywhere the
    /// player is meant to feel that they hit something.
    static var aePress: AEPressStyle { AEPressStyle() }
}

// MARK: - Typography

/// The type scale, by role (docs/DESIGN_SYSTEM.md §2).
///
/// The app had 291 `.font(...)` call sites and no type tokens at all. Every
/// one named a *system size* — `.caption`, `.subheadline` — which says how big
/// the text is and nothing about what it is for. So `.caption` was
/// simultaneously the metric label, the supporting sentence, the badge and the
/// timestamp, and there was no way to restyle "every metric label" or even to
/// find them. That is the actual cause of the weak hierarchy this phase was
/// asked to fix: not that the sizes were wrong, but that nothing recorded
/// which of them meant what.
///
/// These are roles. Pick by what the text *is*; the size follows.
///
/// The ladder, loosely: `screenTitle` > `sectionTitle` > `metric` > `body` >
/// `secondary` > `caption`. Weight carries hierarchy far more cheaply than
/// size on a phone, so the sizes stay close together and the weights do the
/// work — which is also what keeps Dynamic Type from tearing layouts apart.
enum AEType {
    /// The one number a screen exists to show. Rare, by design.
    static let hero = Font.system(.largeTitle, design: .rounded, weight: .semibold)
        .monospacedDigit()

    /// A screen's own title, where the navigation bar is not carrying it.
    static let screenTitle = Font.title3.weight(.semibold)

    /// The heading over a group of related rows, where the heading is a
    /// sentence rather than a label.
    static let sectionTitle = Font.subheadline.weight(.semibold)

    /// The small uppercase, letter-spaced heading `AESectionHeader` draws.
    ///
    /// Kept at caption size deliberately: uppercase with tracking already
    /// reads as a heading, so size would be a second signal doing the same
    /// job, and at subheadline it starts competing with the content beneath
    /// it. This is the size iOS itself uses for grouped-list headers.
    static let eyebrow = Font.caption.weight(.semibold)

    /// A figure the player reads as a number: cash, load factor, a count.
    /// Monospaced digits, so a value that ticks does not jitter its neighbours.
    static let metric = Font.title3.weight(.semibold).monospacedDigit()

    /// A figure in a dense row or tile, where `metric` would dominate.
    static let metricCompact = Font.subheadline.weight(.semibold).monospacedDigit()

    /// The label naming a metric. Deliberately quiet: the number is the point.
    static let metricLabel = Font.caption

    /// Ordinary prose and list rows.
    static let body = Font.subheadline

    /// The same weight of content, one step back — a row's supporting detail.
    static let secondary = Font.caption

    /// Timestamps, footnotes, units. The smallest thing the app should ask
    /// anyone to read.
    static let caption = Font.caption2

    /// Text inside a badge or pill.
    static let badge = Font.caption2.weight(.semibold)

    /// An airport or aircraft code, where the fixed width is the meaning.
    static let code = Font.subheadline.weight(.semibold).monospaced()
}

/// Reduce Motion, honoured on purpose rather than by luck.
///
/// The audit found the app relying entirely on SwiftUI's own defaults, which
/// soften some animations and leave others alone. A simulation whose screens
/// slide, roll digits and crossfade should ask the system directly and mean it.
struct AEMotionModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation
    let value: AnyHashable

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

extension View {
    /// Animate with one of the motion tokens, unless the player has asked the
    /// system for less movement.
    func aeAnimation(_ animation: Animation, value: some Hashable) -> some View {
        modifier(AEMotionModifier(animation: animation, value: AnyHashable(value)))
    }
}

/// Centralized formatting (docs/UI_ARCHITECTURE.md §2): views never invent
/// number formats.
///
/// Everything numeric goes through `FormatStyle`, which reads the reader's
/// locale. That is not a localization nicety — `String(format: "%.1f")` prints
/// `3.5` to a player in Paris who writes `3,5`, and it did so on every screen
/// in this app. Two things stay deliberately fixed:
///
/// - **`$`**, as a money mark rather than as a currency.
///
///   This was `¤` (U+00A4, the generic currency sign), on the reasoning that
///   the world is fictional and naming a real currency would be a lie. Sound
///   intent, failed execution: `¤` is drawn as a hollow box with legs in most
///   system faces, so on a screen it reads as a font-fallback error rather
///   than as money — "is this build broken?", not "this is a neutral unit".
///   That was invisible until AE-032 put actual screenshots in front of a
///   human, who pointed at it immediately.
///
///   `$` is read in a management game as "money", not as US dollars — the
///   genre has used it that way for thirty years. It renders in every font at
///   every size, which the symbol it replaces does not. The fiction is carried
///   by the world, not by the glyph.
/// - **The ISO game date.** `2031-03-14` is unambiguous everywhere, which a
///   date in a game about global schedules should be.
enum Format {
    static func money(_ money: Money) -> String {
        let dollars = Double(money.cents) / 100
        // The branch is chosen on the whole-dollar figure the default branch
        // prints: chosen on the raw value, $9,999.50 printed "$10,000" one
        // cent below "$10k". And the sign follows the printed figure: a
        // 40-cent loss read "−$0" (DS-07).
        let magnitude = abs(dollars.rounded())
        let sign = dollars < 0 && magnitude > 0 ? "−" : ""
        // Thresholds sit where the *rounded* figure reaches the next unit:
        // $999,700 is "$1.0M", not "$1,000k", and $999.96M is "$1.00B".
        switch magnitude {
        case 999_950_000...:
            return "\(sign)$\(decimal(magnitude / 1_000_000_000, places: 2))B"
        case 999_500...:
            return "\(sign)$\(decimal(magnitude / 1_000_000, places: 1))M"
        case 10_000...:
            return "\(sign)$\(decimal(magnitude / 1_000, places: 0))k"
        default:
            // Grouped, so $9999 does not read as a serial number
            // (UIUX_FORENSIC_AUDIT UI-031).
            return "\(sign)$\(grouped(Int64(magnitude)))"
        }
    }

    /// Speak the amount without compact suffixes or a currency glyph alone.
    static func moneyAccessibility(_ money: Money) -> String {
        "\(decimal(Double(money.cents) / 100, places: 2)) dollars"
    }

    /// A fraction as a whole-number percentage, in the reader's locale.
    static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    /// A decimal with a fixed number of places, in the reader's locale.
    static func decimal(_ value: Double, places: Int) -> String {
        value.formatted(.number.precision(.fractionLength(places))
            .grouping(.automatic))
    }

    /// Exact to the cent, for small sums where `money`'s rounding would
    /// hide the figure — a per-passenger service charge, a refit quote.
    /// Same shape as `money`: the sign before the `$`, the digits in the
    /// reader's locale. Hand-built as `"$" + decimal(...)`, a negative read
    /// "$-12.00" (APP-OPS-27).
    static func moneyExact(_ money: Money) -> String {
        let dollars = Double(money.cents) / 100
        let sign = money.cents < 0 ? "−" : ""
        return "\(sign)$\(decimal(abs(dollars), places: 2))"
    }

    /// Thousands separators for the reader's locale.
    static func grouped(_ value: Int64) -> String {
        value.formatted(.number)
    }

    /// Deliberately ISO, and deliberately not localized — see the note above.
    static func date(_ date: GameDate) -> String {
        String(format: "%04d-%02d-%02d", date.year, date.month, date.day)
    }

    static func clock(_ date: GameDate) -> String {
        String(format: "%02d:%02d", date.hour, date.minute)
    }

    /// "14 Mar" — the form that fits in a navigation bar beside a control.
    static func shortDate(_ date: GameDate) -> String {
        "\(date.day) \(monthAbbreviation(date.month))"
    }

    /// "14 Mar 2031" — for dates inside a sentence: deadlines, milestones,
    /// "until" and "since". The ISO form stays on the clock headers, where it
    /// is the game's timestamp; inside prose, "Deadline: 2035-01-29 at 00:00"
    /// read like a database row. A spelled month is just as unambiguous.
    static func longDate(_ date: GameDate) -> String {
        "\(date.day) \(monthAbbreviation(date.month)) \(date.year)"
    }

    static func monthAbbreviation(_ month: Int) -> String {
        let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                     "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        guard (1...12).contains(month) else { return "—" }
        return names[month - 1]
    }

    /// Game minutes as a phrase a player reads at a glance: "40 min",
    /// "1h 20m", "2h". Used by anything counting down to an arrival, where
    /// "80 minutes" is a number and "1h 20m" is a feeling about a flight.
    static func duration(minutes: Int64) -> String {
        let total = max(0, minutes)
        let hours = total / 60
        let rest = total % 60
        if hours == 0 { return "\(rest) min" }
        if rest == 0 { return "\(hours)h" }
        return "\(hours)h \(rest)m"
    }

    /// A count of days as a phrase, because "1 days" is how a game loses a
    /// player's trust in everything else it says.
    static func days(_ count: Int) -> String {
        count == 1 ? "1 day" : "\(grouped(Int64(count))) days"
    }

    /// Whole numbers with thousands separators — `Format.money` compresses
    /// above $10k, but a passenger count should read exactly.
    static func count(_ value: Int64) -> String { grouped(value) }

    /// Round trips a day, a fraction on long haul: "3 round trips/day",
    /// "1 round trip/day", "0.5 round trips/day". A whole number reads whole;
    /// a fraction keeps up to two places, because half a round trip a day is
    /// a rotation every other day and rounding it to "1" or "0" would lie.
    static func roundTrips(perDay value: Double) -> String {
        let whole = value.rounded()
        if abs(value - whole) < 0.005 {
            return whole == 1 ? "1 round trip/day" : "\(grouped(Int64(whole))) round trips/day"
        }
        return "\(value.formatted(.number.precision(.fractionLength(0...2)))) round trips/day"
    }
}
