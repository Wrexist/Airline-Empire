import SwiftUI
import AirlineEmpireCore

/// "Your progress is not being saved", said while it still matters (CORE-01).
///
/// A failing autosave used to set a string nobody read. The player played on
/// — at 16x, a game day every 22 seconds — and the next launch opened the last
/// good save, which could be hours old. The Settings caption alone is not seen
/// in time, so this docks at the top of the game: non-modal, nothing paused,
/// and only once the failure is a pattern (two in a row) or one no retry can
/// fix (`SaveHealth.needsAttention`).
///
/// Calm on purpose. It says what happened, that the saves already on disk are
/// untouched, and the one or two things that can help: trying again, and
/// keeping a copy outside the app. It offers neither when retrying cannot
/// work — an integrity refusal is the same refusal every time, and export
/// would refuse it too.
struct SaveHealthBanner: View {
    @Environment(GameController.self) private var controller
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var exportDocument: CampaignDocument?
    @State private var showingExport = false
    @State private var exportInProgress = false
    @State private var exportFailure: String?

    var body: some View {
        Group {
            if let failure = controller.saveHealthWarning {
                banner(failure)
            }
        }
        .fileExporter(isPresented: $showingExport, document: exportDocument,
                      contentType: .data, defaultFilename: "AirlineEmpire-Backup.aesave") { result in
            if case .failure(let error) = result { exportFailure = error.localizedDescription }
        }
        .alert("Could not export backup", isPresented: Binding(
            get: { exportFailure != nil }, set: { if !$0 { exportFailure = nil } })) {
            Button("OK", role: .cancel) { exportFailure = nil }
        } message: { Text(exportFailure ?? "") }
    }

    private func banner(_ failure: SaveFailure) -> some View {
        VStack(alignment: .leading, spacing: AETheme.spacingS) {
            HStack(spacing: AETheme.spacingS) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(AETheme.caution)
                    .accessibilityHidden(true)
                Text("Your progress is not being saved")
                    .font(AEType.sectionTitle)
                Spacer(minLength: 0)
            }
            Text("\(failure.message) \(failure.advice)")
                .font(AEType.secondary)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: AETheme.spacingS))
                : AnyLayout(HStackLayout(spacing: AETheme.spacingS))
            layout {
                if failure.retryCanHelp {
                    Button("Try again") { controller.saveNow() }
                        .buttonStyle(.aeSecondary)
                        .accessibilityIdentifier("ae-save-health-retry")
                    Button("Export backup") { export() }
                        .buttonStyle(.aeTertiary)
                        .disabled(exportInProgress)
                        .accessibilityIdentifier("ae-save-health-export")
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Button("Hide") { controller.dismissSaveHealthWarning() }
                    .buttonStyle(.aeTertiary)
                    .accessibilityHint("The warning returns if saving keeps failing")
                    .accessibilityIdentifier("ae-save-health-hide")
            }
        }
        .padding(AETheme.spacingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) {
            Rectangle().fill(AETheme.caution.opacity(0.5)).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ae-save-health-banner")
    }

    private func export() {
        exportInProgress = true
        Task {
            defer { exportInProgress = false }
            do {
                exportDocument = try await controller.exportCampaign()
                showingExport = true
            } catch {
                exportFailure = error.localizedDescription
            }
        }
    }
}
