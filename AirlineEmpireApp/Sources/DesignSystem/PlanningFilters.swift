import SwiftUI

struct PlanningFilterOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    let symbol: String
    var id: Value { value }
}

/// A single glass surface keeps filters distinct from the scrolling results.
struct PlanningFilters<Value: Hashable>: View {
    let options: [PlanningFilterOption<Value>]
    @Binding var selection: Value

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: AETheme.spacingXS) {
                ForEach(options) { option in
                    let selected = selection == option.value
                    Button { selection = option.value } label: {
                        // Selection is carried by weight and a check as well
                        // as the fill: a 20% tint alone was colour carrying
                        // meaning on its own (DS-09). The ink stays primary,
                        // which reads on the tint where the accent would not.
                        Label(option.title, systemImage: selected ? "checkmark" : option.symbol)
                            .font(.subheadline.weight(selected ? .semibold : .medium))
                            .fixedSize()
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(selected
                                ? AETheme.accent.opacity(0.2) : .clear, in: Capsule())
                            // A button otherwise hits only its painted text
                            // when the unselected background is clear.
                            .contentShape(Rectangle())
                    }
                    // Press feedback, as every other tappable surface has.
                    .buttonStyle(.aePress)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(4)
        }
        .scrollIndicators(.hidden)
        .aeGlass(in: RoundedRectangle(cornerRadius: 28))
        .aeAnimation(AEMotion.selection, value: selection)
    }
}

/// How every search field in the planning screens matches what was typed.
///
/// Each screen used `uppercased()` + `contains`, untrimmed: iOS autocorrect
/// leaves "London " with a trailing space, which matched nothing, and "Sao"
/// did not find São Paulo nor "Zurich" Zürich (APP-OPS-09). One rule, so the
/// route board, the open-route sheet and the airport browser cannot answer
/// the same query differently.
enum SearchMatch {
    /// What was typed, without the whitespace around it. Empty means "no
    /// search": a field holding only a space should not hide everything.
    static func needle(_ search: String) -> String {
        search.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether any field contains the needle, ignoring case and diacritics
    /// the way Finder and Spotlight do. An empty needle matches everything.
    static func matches(_ needle: String, in fields: [String]) -> Bool {
        needle.isEmpty || fields.contains { $0.localizedStandardContains(needle) }
    }
}
