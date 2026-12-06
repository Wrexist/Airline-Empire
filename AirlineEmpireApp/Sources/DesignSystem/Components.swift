import SwiftUI
import Charts
import AirlineEmpireCore

/// Reusable component library (Phase 14). Touch-first: every interactive
/// element ≥ 44pt; color never carries meaning alone.

/// A raised clay content surface. Interactive controls use the separate glass layer.
struct AECard<Content: View>: View {
    var tint: Color? = nil
    @ViewBuilder var content: Content

    private var shape: RoundedRectangle {
        AETheme.cardShape
    }

    var body: some View {
        content
            .padding(AETheme.spacingM)
            .frame(maxWidth: .infinity, alignment: .leading)
            .aeClay(in: shape, tint: tint)
    }
}

/// The ground the game screens stand on.
///
/// Glass needs something behind it or it renders as flat grey. This is a very
/// quiet vertical gradient in semantic colours, so it is correct in both
/// appearances and never competes with the numbers — the dusk sky belongs to
/// the onboarding, which is presentation; a dashboard is for reading.
struct AEGameBackdrop: View {
    var body: some View {
        LinearGradient(
            colors: [AETheme.sky, AETheme.canvas, AETheme.canvas],
            startPoint: .top,
            endPoint: .bottom)
        .ignoresSafeArea()
    }
}

extension View {
    /// Common gutters and vertical rhythm for scrolling dashboard/detail pages.
    func aePageInsets() -> some View {
        self
            .padding(.horizontal, AETheme.spacingM)
            .padding(.top, AETheme.spacingS)
            .padding(.bottom, AETheme.spacingL)
    }

    /// The standard game-screen surface: the quiet gradient behind, and the
    /// system's own opaque scroll background out of the way so it shows.
    ///
    /// One modifier rather than three lines repeated on six screens — and the
    /// place to change if the backdrop ever becomes something richer.
    func aeScreenBackground() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(AEGameBackdrop())
    }

    /// A list row that reads as a floating glass card rather than a table cell.
    ///
    /// `List` gives keyboard handling, swipe actions and cell recycling that a
    /// hand-rolled `ScrollView` of cards does not; this keeps all of that and
    /// changes only how the row looks. The separator goes because the card
    /// edge already separates, and the inset is tightened because a card needs
    /// less breathing room than a rule does.
    func aeListRow() -> some View {
        self
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 14, leading: AETheme.spacingL,
                                      bottom: 14, trailing: AETheme.spacingL))
            .listRowBackground(
                Color.clear
                    .aeClay(in: AETheme.cardShape)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
            )
    }
}

/// A quiet, tracked section heading. Repeated across screens so that "what am
/// I looking at" is answered the same way everywhere.
struct AESectionHeader: View {
    let text: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: AETheme.spacingXS) {
            if let systemImage {
                Image(systemName: systemImage).font(.subheadline).foregroundStyle(AETheme.accent)
                    // Decoration beside the title. VoiceOver should hear the
                    // section, and an unhidden symbol exposes its own name
                    // ("chart.bar"), which the accessibility audit rejects as
                    // not human-readable — the Finance screen was the one that
                    // shipped without a text label beside it.
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(AEType.sectionTitle)
        }
        .foregroundStyle(AETheme.mutedText)
        .accessibilityAddTraits(.isHeader)
    }
}

struct StatTile: View {
    let label: String
    let value: String
    var trend: Trend = .neutral
    @Environment(\.dynamicTypeSize) private var typeSize

    enum Trend { case up, down, neutral }

    var body: some View {
        VStack(alignment: .leading, spacing: AETheme.spacingXS) {
            Text(label)
                .font(AEType.metricLabel)
                .foregroundStyle(AETheme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: AETheme.spacingXS) {
                Text(value)
                    .font(AEType.metric)
                    // One line at standard sizes; at accessibility sizes a
                    // long figure ("−$1.25M") wraps rather than ending in
                    // "…" — the single column has the height to spare.
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.8)
                    .contentTransition(.numericText())
                switch trend {
                case .up:
                    Image(systemName: "arrow.up.right")
                        .foregroundStyle(AETheme.positive)
                        .font(.caption)
                case .down:
                    Image(systemName: "arrow.down.right")
                        .foregroundStyle(AETheme.negative)
                        .font(.caption)
                case .neutral:
                    EmptyView()
                }
            }
        }
        .padding(AETheme.spacingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .aeClay(in: AETheme.cardShape)
        // The simulation changes these while you watch. Rolling the digits
        // instead of swapping them is the difference between a dashboard that
        // is alive and one that flickers — and at 16× speed it is the only
        // way the numbers stay readable at all.
        .contentTransition(.numericText())
        .aeAnimation(AEMotion.content, value: value)
        .accessibilityElement(children: .combine)
    }
}

struct AEBadge: View {
    let text: String
    var color: Color = AETheme.accent
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon).font(.caption2)
            }
            Text(text).font(AEType.badge)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, AETheme.spacingS)
        .padding(.vertical, 3)
        .background(color.opacity(0.16))
        .foregroundStyle(AETheme.badgeForeground)
        .clipShape(Capsule())
    }
}

/// Money with semantic color + sign (never hue alone: sign carries meaning).
struct MoneyText: View {
    let money: Money

    var body: some View {
        Text(Format.money(money))
            .accessibilityLabel(Format.moneyAccessibility(money))
            .monospacedDigit()
            .contentTransition(.numericText())
            .aeAnimation(AEMotion.content, value: money.cents)
            .foregroundStyle(money.isNegative ? AETheme.negative
                             : money == .zero ? .primary : AETheme.positive)
    }
}

/// Monthly net profit.
///
/// This was hand-rolled, and it was wrong: every column was a centred `VStack`
/// of `Spacer / bar / rule / bar / Spacer`, so the column's content height
/// varied with the bar and **the zero line sat at a different y for every
/// month**. A chart on the finance screen that misplaces its own baseline is
/// worse than no chart. It also carried no axis, no month labels and no
/// values, so a reader could not tell which bar was which month.
///
/// Swift Charts, which `docs/UI_ARCHITECTURE.md` §2 specified from the start:
/// one baseline by construction, real axes, and accessible values for free.
struct MonthlyBars: View {
    let points: [FinanceModel.MonthPoint]

    private struct Point: Identifiable {
        let id: Int
        let label: String
        let shortLabel: String
        let dollars: Double
        let money: Money
    }

    private var series: [Point] {
        points.enumerated().map { index, point in
            Point(id: index,
                  label: String(format: "%04d-%02d", point.year, point.month),
                  shortLabel: Format.monthAbbreviation(point.month),
                  dollars: Double(point.netProfit.cents) / 100,
                  money: point.netProfit)
        }
    }

    /// About six evenly spaced months, chosen rather than requested.
    private var axisLabels: [String] {
        let all = series
        guard !all.isEmpty else { return [] }
        let stride = max(1, (all.count + 5) / 6)
        return all.enumerated()
            .filter { $0.offset % stride == 0 }
            .map(\.element.label)
    }

    private var shortLabels: [String: String] {
        Dictionary(series.map { ($0.label, $0.shortLabel) },
                   uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        Chart(series) { point in
            BarMark(
                x: .value("Month", point.label),
                y: .value("Net profit", point.dollars)
            )
            .foregroundStyle(point.dollars < 0 ? AETheme.negative : AETheme.positive)
            .accessibilityLabel(point.label)
            .accessibilityValue(Format.money(point.money))
        }
        // A zero rule that is actually at zero, once, for the whole chart.
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let dollars = value.as(Double.self) {
                        Text(Format.money(Money(cents: Int64(dollars * 100))))
                            .font(.caption2)
                    }
                }
            }
        }
        .chartXAxis {
            // Twenty-four labels do not fit on a phone, so about six are
            // chosen here. `.automatic(desiredCount:)` is a hint the
            // categorical axis is free to ignore, and it was — while the
            // label itself rendered the last two characters of "2031-04",
            // which is the month *number*. `shortLabel` was computed for this
            // and never reached the chart.
            AxisMarks(values: axisLabels) { value in
                AxisValueLabel {
                    if let label = value.as(String.self) {
                        Text(shortLabels[label] ?? label)
                            .font(.caption2)
                    }
                }
            }
        }
        .accessibilityLabel("Monthly net profit chart")
    }
}

/// A loading state that says what it is loading. Five screens used to show a
/// bare, unlabelled `ProgressView` (UIUX_FORENSIC_AUDIT UI-022).
struct LoadingState: View {
    let message: String

    var body: some View {
        VStack(spacing: AETheme.spacingS) {
            ProgressView()
            Text(message)
                .font(.subheadline)
                .foregroundStyle(AETheme.mutedText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(message)
    }
}

/// An empty state is a screen the player reached on purpose, so it gets the
/// same surface as a full one — never a bare label floating on the background.
/// The screen has nothing to show yet — and, where there is something the
/// player could do about that, the button to do it.
///
/// The action is the point. Both of the app's largest empty states told the
/// player to open a route or buy an aircraft and offered no way to do either:
/// the only entry point was an icon-only `+` in the navigation bar, which is
/// the least discoverable control on the screen. An empty state that issues an
/// instruction it cannot help you follow is worse than one that says nothing.
struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: AETheme.spacingS) {
            AEClayIcon(systemName: icon, size: 64)
                .padding(.bottom, AETheme.spacingS)
            Text(title).font(.headline)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(AETheme.mutedText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, AETheme.spacingL)
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(.aePress)
                .aeGlass(in: Capsule(style: .continuous),
                         tint: AETheme.accent.opacity(0.28))
                .padding(.top, AETheme.spacingXS)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AETheme.spacingL)
        .padding(.horizontal, AETheme.spacingM)
        .aeClay(in: AETheme.cardShape)
        // Combined only when there is nothing to press; a button inside a
        // combined element is unreachable to VoiceOver.
        .accessibilityElement(children: action == nil ? .combine : .contain)
    }
}

/// Speed control shown on every primary screen — the most-tapped control in
/// the game, and the one that tells you whether time is moving.
///
/// A single glass capsule with a selection that *slides* between the speeds
/// (`matchedGeometryEffect`) rather than four separate bordered buttons that
/// blink. It is one control, so it should look like one object; and because
/// the eye follows the moving pill, the current speed is readable at a glance
/// without reading any label.
struct SpeedControl: View {
    @Environment(GameController.self) private var controller
    @Namespace private var indicator

    /// `-AEUITestSunriseWeek` on the command line: the UI journeys ask for
    /// the week control (see the sunrise button).
    private static let sunriseWeekRequested =
        ProcessInfo.processInfo.arguments.contains("-AEUITestSunriseWeek")

    private static let speeds: [SimSpeed] = [.paused, .x1, .x4, .x16]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.speeds, id: \.self) { speed in
                let isSelected = controller.speed == speed
                Button {
                    controller.setSpeed(speed)
                } label: {
                    Text(label(for: speed))
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.white : AETheme.mutedText)
                        .frame(minWidth: 44, minHeight: 44)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(AETheme.actionBlue)
                                    .matchedGeometryEffect(id: "speed", in: indicator)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.aePress)
                .accessibilityLabel(voiceOverLabel(for: speed))
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }

            Divider().frame(height: 18)

            Button {
                controller.advanceToNextMorning()
            } label: {
                Image(systemName: "sunrise")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AETheme.emberInk)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.aePress)
            // Core lands on 06:00 of the next day (BUG-061), so the label
            // can say what the icon has always shown.
            .accessibilityLabel("Advance to next morning")

            // For the UI journeys only (`-AEUITestSunriseWeek`): seven
            // mornings in one tap — the same engine calls, one refresh —
            // so a journey that needs to cross two months does not spend
            // ten minutes of simulator settling doing it. Never shown to
            // a player.
            if Self.sunriseWeekRequested {
                Button {
                    controller.advanceMornings(7)
                } label: {
                    Image(systemName: "forward.end")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AETheme.emberInk)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.aePress)
                .accessibilityLabel("Advance seven mornings")
            }
        }
        .padding(3)
        .aeGlass(in: Capsule(style: .continuous))
        .aeAnimation(AEMotion.selection, value: controller.speed)
        .aeFeedback(.uiSelect, on: controller.speed)
        // Capped at the first accessibility size. Five or six 44-pt buttons
        // in one row cannot grow with the text: on the map the capsule is
        // `.fixedSize(horizontal: true)`, so at AX3–AX5 on a 375-pt phone it
        // ran past the screen edge, and the Briefing's principal slot is
        // about 236 pt. The glyphs stay legible at AX1, and every button
        // keeps its VoiceOver label and Large Content Viewer.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func label(for speed: SimSpeed) -> String {
        switch speed {
        case .paused: "❙❙"
        case .x1: "1×"
        case .x4: "4×"
        case .x16: "16×"
        }
    }

    private func voiceOverLabel(for speed: SimSpeed) -> String {
        switch speed {
        case .paused: "Pause"
        case .x1: "Normal speed"
        case .x4: "Four times speed"
        case .x16: "Sixteen times speed"
        }
    }
}

/// The compact time control, for every screen that is not Home or the Map.
///
/// Time control lived on two of six screens, and no other screen showed the
/// date — so from Routes, Fleet, Finance or World a player could not pause,
/// could not change speed, and could not tell whether the world was even
/// running (UIUX_FORENSIC_AUDIT UI-010). The full `SpeedControl` capsule is
/// ~240pt wide and does not belong in a navigation bar beside a title, so
/// secondary screens get this: the date, the current speed, and a menu with
/// every speed and the jump to morning.
struct TimeMenuButton: View {
    @Environment(GameController.self) private var controller

    private static let speeds: [SimSpeed] = [.paused, .x1, .x4, .x16]

    var body: some View {
        Menu {
            Picker("Speed", selection: speedBinding) {
                ForEach(Self.speeds, id: \.self) { speed in
                    Label(Self.name(for: speed), systemImage: Self.icon(for: speed))
                        .tag(speed)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button {
                controller.advanceToNextMorning()
            } label: {
                Label("Advance to next morning", systemImage: "sunrise")
            }
        } label: {
            HStack(spacing: AETheme.spacingXS) {
                Image(systemName: Self.icon(for: controller.speed))
                    .font(.caption)
                    .foregroundStyle(controller.speed == .paused
                                     ? AETheme.caution : AETheme.accent)
                if let date = controller.snapshot?.currentDate {
                    Text(Format.shortDate(date))
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .aeAnimation(AEMotion.content, value: date.day)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Time controls")
        .accessibilityValue(accessibilityValue)
    }

    private var speedBinding: Binding<SimSpeed> {
        Binding(get: { controller.speed },
                set: { controller.setSpeed($0) })
    }

    private var accessibilityValue: String {
        guard let date = controller.snapshot?.currentDate else {
            return Self.name(for: controller.speed)
        }
        // The spelled date: VoiceOver reads the ISO "2031-03-14" as numbers
        // and dashes.
        return "\(Format.longDate(date)), \(Self.name(for: controller.speed))"
    }

    static func name(for speed: SimSpeed) -> String {
        switch speed {
        case .paused: "Paused"
        case .x1: "Normal speed"
        case .x4: "Four times speed"
        case .x16: "Sixteen times speed"
        }
    }

    static func icon(for speed: SimSpeed) -> String {
        switch speed {
        case .paused: "pause.fill"
        case .x1: "play.fill"
        case .x4: "forward.fill"
        case .x16: "forward.end.fill"
        }
    }
}

extension View {
    /// The toolbar every secondary game screen carries: time, always reachable.
    func aeTimeToolbar() -> some View {
        toolbar {
            ToolbarItem(placement: .topBarLeading) { TimeMenuButton() }
        }
    }
}

// MARK: - Liquid Glass

/// Liquid Glass where the OS has it, a material where it does not.
///
/// `glassEffect` arrived in iOS 26 and the deployment target is iOS 17
/// (project.yml), so every call is availability-gated. The fallback is not an
/// apology: `.ultraThinMaterial` with a hairline edge is what Liquid Glass
/// replaced, and on iOS 17–25 it is still the right answer.
///
/// One entry point rather than `if #available` scattered through the screens:
/// when the deployment target rises, this is the only file that changes.
extension View {
    @ViewBuilder
    func aeGlass<S: Shape>(in shape: S,
                           tint: Color? = nil,
                           interactive: Bool = false) -> some View {
        modifier(AEGlassSurface(shape: shape, tint: tint, interactive: interactive))
    }
}

/// The dusk sky the presentation screens sit on.
///
/// Two gradients rather than one: a vertical night, and a wide ember low on
/// the screen where the icon puts its horizon. The ember is deliberately
/// beneath the content and very dilute — it should be felt as depth, not seen
/// as a shape.
struct AEDuskBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [AETheme.duskTop, AETheme.duskBottom],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(
                colors: [AETheme.ember.opacity(0.22), .clear],
                center: UnitPoint(x: 0.5, y: 1.02),
                startRadius: 0,
                endRadius: 420)
        }
        .ignoresSafeArea()
    }
}

/// A small labelled fact: an icon, a value, and nothing else.
///
/// Used on the start cards to replace one line of prose with three readable
/// signals. Every value comes from the content pack — market size, business
/// lean, weather exposure are real numbers in `airports.json`, not flavour.
struct AEChip: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
                .imageScale(.small)
            Text(text)
                .font(.caption)
        }
        // The token, not `.secondary`: the system's secondary label is about
        // 3.3:1 on the light card, `mutedText` 4.88:1 (audit DS-06).
        .foregroundStyle(AETheme.mutedText)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

/// The container chips sit in.
///
/// Wrap chips at their natural width; use a column for accessibility sizes.
struct AEChipRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.layoutDirection) private var direction
    @ViewBuilder var content: Content

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: AETheme.spacingXS) { content }
        } else {
            AEFlowLayout(spacing: AETheme.spacingXS, direction: direction) { content }
        }
    }
}

/// Measures and places the same rows, without geometry state or duplicate controls.
private struct AEFlowLayout: Layout {
    var spacing: CGFloat
    var direction: LayoutDirection

    private func arrangement(width: CGFloat, subviews: Subviews)
        -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = subview.sizeThatFits(
                ProposedViewSize(width: min(ideal.width, width), height: nil))
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: usedWidth, height: y + rowHeight), frames)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                     cache: inout ()) -> CGSize {
        arrangement(width: max(0, proposal.width ?? .infinity), subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        let result = arrangement(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, result.frames) {
            let x = direction == .rightToLeft
                ? bounds.maxX - frame.maxX : bounds.minX + frame.minX
            subview.place(at: CGPoint(x: x, y: bounds.minY + frame.minY),
                          anchor: .topLeading,
                          proposal: ProposedViewSize(frame.size))
        }
    }
}

/// A shared, evenly spaced dashboard grid that lets large text breathe.
struct AEStatGrid<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder var content: Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(),
                    spacing: AETheme.spacingS, alignment: .topLeading),
                    count: typeSize.isAccessibilitySize ? 1 : 2),
                  spacing: AETheme.spacingS) { content }
    }
}

/// A selectable glass card: the shape the onboarding uses for every choice.
///
/// Selection is carried by three things at once — a tinted glass, an accent
/// ring, and a filled checkmark — because colour alone is not a signal, and
/// because a checkmark-only row is hard to read at a glance.
struct AEChoiceCard<Content: View>: View {
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder var content: Content

    private var shape: RoundedRectangle {
        AETheme.cardShape
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: AETheme.spacingM) {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AETheme.accent : Color.secondary.opacity(0.5))
                    .accessibilityHidden(true)
            }
            .padding(AETheme.spacingM)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(shape)
            .aeGlass(in: shape,
                     tint: isSelected ? AETheme.accent.opacity(0.30) : nil,
                     interactive: true)
            .overlay(shape.stroke(isSelected ? AETheme.accent.opacity(0.75) : .clear,
                                  lineWidth: 1))
        }
        .buttonStyle(.aePress)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Meters and next steps

/// A labelled bar: what it measures, how full it is, and the number.
///
/// Written twice before this existed, with different thresholds, in the same
/// card: the aircraft screen drew 84% condition in green and 94% reliability
/// in orange, one row under the other (tasks/BUGS.md BUG-059). A player reads
/// two bars side by side as one comparison, so the thresholds have to be a
/// property of the component, not of the call site — and where a measure
/// genuinely has a different healthy range, the call site says so *once*, by
/// name, instead of picking a colour by hand.
///
/// The bar is drawn rather than a `ProgressView` for two reasons: a fixed
/// 110pt `ProgressView` does not line up with anything else on the screen at
/// any Dynamic Type size, and the fill can be animated to its value, so a
/// meter that moves while you watch reads as a thing changing rather than as
/// a redraw.
struct AEMeter: View {
    let label: String
    /// 0…1. Values outside are clamped rather than drawn past the track.
    let value: Double
    /// At or above this the measure is healthy.
    var good: Double = 0.75
    /// Below this it is a problem, not a caution.
    var warn: Double = 0.45
    /// One quiet line under the bar, where the number needs a consequence.
    var caption: String? = nil

    private var clamped: Double { min(1, max(0, value)) }

    private var tint: Color {
        if clamped >= good { return AETheme.positive }
        if clamped >= warn { return AETheme.caution }
        return AETheme.negative
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AETheme.spacingXS) {
            HStack {
                Text(label).font(AEType.body)
                Spacer()
                Text(Format.percent(clamped))
                    .font(AEType.metricCompact)
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
            }
            track
            if let caption {
                Text(caption)
                    .font(AEType.caption)
                    .foregroundStyle(AETheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .aeAnimation(AEMotion.content, value: clamped)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(Format.percent(clamped))
    }

    private var track: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                Capsule()
                    .fill(tint)
                    .frame(width: geometry.size.width * clamped)
            }
        }
        .frame(height: 7)
        .accessibilityHidden(true)
    }
}

/// The one thing worth doing next, as something you can press.
///
/// A label rather than a button: the caller owns the action, so the same row
/// can be a `NavigationLink` on a list, a `Button` opening a sheet, or a row
/// in a card, and none of them has to re-invent the layout. What it fixes is
/// screens that state a problem and stop — "Idle at ARN. It earns nothing
/// here" was the truth, printed in orange, next to nothing to press
/// (tasks/BUGS.md BUG-059). A problem the game can name is a problem the game
/// can offer to solve.
///
/// Three parts, always in this order: what it is about (the icon), what to do
/// (the title, an imperative), and why it matters (one line). The chevron is
/// the promise that pressing goes somewhere.
struct AENextStepLabel: View {
    let icon: String
    let title: String
    let detail: String
    var tint: Color = AETheme.accent
    /// Whether this is costing the player something while it waits. The icon
    /// breathes — the one animation on the row, and the only one it needs:
    /// a moving thing among still ones is found without being read.
    var attention: Bool = false
    /// Off inside a `List`, where the row's `NavigationLink` draws the
    /// system's own disclosure indicator and a second chevron beside it reads
    /// as two controls.
    var showsChevron: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: AETheme.spacingM) {
            Group {
                if attention && !reduceMotion {
                    badge.symbolEffect(.pulse)
                } else {
                    badge
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AEType.body.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(AEType.secondary)
                    .foregroundStyle(AETheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: AETheme.spacingS)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AETheme.mutedText)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(detail)")
    }

    private var badge: some View {
        Image(systemName: icon)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 34, height: 34)
            .background(tint.opacity(0.16), in: Circle())
    }
}

// MARK: - Containers below a card

/// A grouped surface for related rows, quieter than `AECard`.
///
/// The app reached for `AECard` 40 times, and a screen made entirely of cards
/// has no hierarchy: when every group is a raised rounded rectangle, being one
/// stops meaning anything, and the eye gets a list of equal boxes instead of a
/// shape to read (MASTER PROMPT 4 §22). A card should mark something that
/// deserves separating. Everything else that merely belongs together gets this
/// — a flat tinted ground, no glass, no shadow.
struct AEPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(AETheme.spacingM)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AETheme.cardBackground, in: AETheme.cardShape)
            .overlay(AETheme.cardShape.stroke(AETheme.surfaceRim.opacity(0.45), lineWidth: 0.5))
    }
}

/// One metric: a small number over its label.
///
/// `StatTile` gives each metric its own glass card, which is right for six
/// tappable headline figures and wrong for the eight supporting numbers a
/// summary header wants — as eight cards those cost most of a screen and read
/// as eight separate claims rather than one picture.
struct AEMetric: Identifiable, Equatable {
    /// The label is the identity: a strip never shows the same metric twice.
    var id: String { label }
    let label: String
    let value: String
    var tint: Color? = nil
    /// A metric the player should notice. Used sparingly, or it stops working.
    var emphasised = false

    init(_ label: String, _ value: String, tint: Color? = nil,
         emphasised: Bool = false) {
        self.label = label
        self.value = value
        self.tint = tint
        self.emphasised = emphasised
    }
}

/// A short operational overview. Its parent supplies the single card surface.
/// Supporting figures stay available without pushing the list off the screen.
struct AEManagementSummary: View {
    let title: String
    let metrics: [AEMetric]
    let details: [AEMetric]
    let identifier: String
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: AETheme.spacingS) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading),
                                     count: typeSize.isAccessibilitySize ? 1 : 3),
                      alignment: .leading, spacing: AETheme.spacingS) {
                ForEach(metrics) { metric in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(metric.value)
                            .font(.system(.title3, design: .rounded, weight: .semibold))
                            .foregroundStyle(metric.tint ?? .primary)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                        Text(metric.label)
                            .font(.caption).foregroundStyle(AETheme.mutedText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(metric.label): \(metric.value)")
                }
            }
            DisclosureGroup(isExpanded: $expanded) {
                VStack(spacing: AETheme.spacingS) {
                    ForEach(details) { metric in
                        LabeledContent(metric.label) {
                            Text(metric.value).monospacedDigit()
                                .foregroundStyle(metric.tint ?? .primary)
                        }
                    }
                }
                .font(.subheadline)
                .padding(.top, AETheme.spacingS)
            } label: {
                Text(title).font(.caption.weight(.medium))
                    .foregroundStyle(AETheme.mutedText)
                    .frame(minHeight: 44, alignment: .leading)
            }
            .accessibilityIdentifier(identifier)
        }
        .aeAnimation(AEMotion.content, value: expanded)
        .accessibilityElement(children: .contain)
    }
}

struct AECompactMetric: View {
    let metric: AEMetric
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(metric.value)
                .font(.system(.title3, design: .rounded))
                .fontWeight(metric.emphasised ? .bold : .semibold)
                // Wrap rather than truncate at accessibility sizes, as
                // `StatTile` does.
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(metric.tint ?? .primary)
                .contentTransition(.numericText())
                .aeAnimation(AEMotion.content, value: metric.value)
            Text(metric.label)
                .font(AEType.caption)
                .foregroundStyle(AETheme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(metric.label): \(metric.value)")
    }
}

/// Several metrics sharing one panel, wrapping onto as many lines as they need.
///
/// This takes data rather than a `@ViewBuilder` on purpose, and the first
/// version did not — which made it wrong. A builder hands over one opaque
/// child, so the only available fallback was `ViewThatFits` between an `HStack`
/// and a `Grid` holding a single `GridRow`. Those two lay out identically, so
/// the "fallback" was the same width as the thing it was meant to rescue and
/// nothing ever wrapped. A strip of nine fleet metrics would simply have run
/// off the edge of a phone.
///
/// With an array it can use a real adaptive grid. `minimum: 88` fits about
/// three columns on the narrowest iPhone and more as the width allows, so the
/// same strip serves three metrics or nine without a decision at the call site.
struct AEMetricStrip: View {
    let metrics: [AEMetric]
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ metrics: [AEMetric]) { self.metrics = metrics }

    /// The grid's columns, which is not quite a one-liner for one reason.
    ///
    /// Adaptive columns pack as many as fit, and four metrics at the 88pt
    /// floor fit three across on a phone — so Home's pulse strip put "in the
    /// air / load factor / aircraft used" on one row and dropped "month to
    /// date" alone onto a second, where it read as a stray rather than the
    /// fourth member of a set (AE-033 audit §6.4). The call site's own
    /// comment says these are "one picture of one moment"; an orphaned row
    /// contradicts it. Four metrics therefore go 2×2, which has no orphan at
    /// any width, and every other count keeps the adaptive behaviour that
    /// serves three metrics or nine without a decision at the call site.
    ///
    /// Accessibility sizes use one column, including four-metric strips,
    /// so prices and descriptive labels retain enough room to read.
    private var columns: [GridItem] {
        if typeSize.isAccessibilitySize {
            return [GridItem(.flexible(), alignment: .topLeading)]
        }
        if metrics.count == 4 {
            return Array(repeating: GridItem(.flexible(), spacing: AETheme.spacingM,
                                             alignment: .topLeading),
                         count: 2)
        }
        return [GridItem(.adaptive(minimum: 88),
                         spacing: AETheme.spacingM, alignment: .topLeading)]
    }

    var body: some View {
        AEPanel {
            LazyVGrid(columns: columns, alignment: .leading,
                      spacing: AETheme.spacingS) {
                ForEach(metrics) { AECompactMetric(metric: $0) }
            }
        }
    }
}

// MARK: - Button hierarchy

/// The four weights a button can have (docs/DESIGN_SYSTEM.md §4).
///
/// Before this the app had `.aePress` (no chrome at all), `.bordered` and
/// `.borderedProminent` — three levels, none of them named for what they mean,
/// and a destructive action distinguished only by whoever remembered to add a
/// red tint. These say the intent at the call site, which is the only way the
/// weights stay consistent as screens get edited.
enum AEButtonRole {
    /// The one action a screen is for. At most one per screen.
    case primary
    /// A supporting action, offered without being urged.
    case secondary
    /// Available, deliberately quiet.
    case tertiary
    /// Irreversible, or expensive. Never the visually loudest thing on screen
    /// — a destructive action should be findable, not inviting.
    case destructive
}

/// Renders an `AEButtonRole` as chrome.
///
/// `makeBody` delegates to a nested `View` rather than building the button
/// inline, which looks like indirection and is not. A `ButtonStyle` is not a
/// `View`, so `@Environment` cannot be read inside `makeBody` — the property
/// wrapper needs a view's update cycle to observe. This style needs two
/// environment values (`isEnabled` to dim, `accessibilityReduceMotion` to
/// decide whether the press even animates), so the work has to happen one
/// level down in something that really is a `View`.
struct AEButtonStyle: ButtonStyle {
    let role: AEButtonRole
    var expandedLabel = false

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, role: role, expandedLabel: expandedLabel)
    }

    /// The actual chrome. A `View`, so it can read the environment.
    private struct Surface: View {
        let configuration: ButtonStyleConfiguration
        let role: AEButtonRole
        let expandedLabel: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                // A primary call to action carries more weight than a
                // supporting one. The three places that hand-rolled a primary
                // button before this style existed each independently reached
                // for `.headline`, which is decent evidence of the right size.
                .font(role == .primary
                      ? Font.headline
                      : AEType.body.weight(role == .tertiary ? .regular : .semibold))
                .foregroundStyle(foreground)
                .padding(.horizontal, AETheme.spacingM)
                .padding(.vertical, AETheme.spacingS + 2)
                .frame(minHeight: 44)
                .modifier(AEActionSurface(role: role, expandedLabel: expandedLabel))
                .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.45)
                .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.972)
                .animation(reduceMotion ? .easeOut(duration: 0.12) : AEMotion.selection,
                           value: configuration.isPressed)
        }

        private var foreground: Color {
            switch role {
            case .primary: .white
            case .secondary: AETheme.accent
            case .tertiary: AETheme.accent
            case .destructive: AETheme.negative
            }
        }


    }
}

extension ButtonStyle where Self == AEButtonStyle {
    /// The action a screen exists for.
    static var aePrimary: AEButtonStyle { AEButtonStyle(role: .primary) }
    /// A supporting action.
    static var aeSecondary: AEButtonStyle { AEButtonStyle(role: .secondary) }
    /// Available, quiet.
    static var aeTertiary: AEButtonStyle { AEButtonStyle(role: .tertiary) }
    /// Irreversible or expensive.
    static var aeDestructive: AEButtonStyle { AEButtonStyle(role: .destructive) }
}

extension View {
    /// Pin an empty state below the screen's chrome instead of letting it
    /// float in the middle.
    ///
    /// Found by looking at a screenshot — the first ones this project has
    /// ever produced (BUG-035). On the Network tab, roughly the top third of
    /// the screen was blank and the Routes/Fleet picker sat about 40% of the
    /// way down, under nothing.
    ///
    /// The cause is a SwiftUI default doing exactly what it promises.
    /// `EmptyStateView` is a compact card, and a view smaller than its parent
    /// is centred in it. It was the only child of a `Group` filling the whole
    /// screen, so it centred — and `safeAreaInset(edge: .top)` then placed the
    /// section picker against the *content's* top edge, which by then was
    /// halfway down. One default produced both gaps.
    ///
    /// A list-bearing screen never showed this, because a `List` fills its
    /// parent and has nowhere to float to. It appeared only in the empty
    /// state, which is the first thing a new player sees and the last thing
    /// anybody looks at.
    func aeEmptyStatePlacement() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
