import SwiftUI

/// Non-modal import progress shown above the player. The library stays usable while
/// an import runs; tracks appear as each batch is saved.
struct ImportStatusView: View {
    @ObservedObject var manager: ImportManager
    @EnvironmentObject private var enricher: MetadataEnricher
    @Environment(\.playerTheme) private var theme
    @State private var showingReport = false

    var body: some View {
        // The outer stack stays in the hierarchy (zero-sized when idle) so the
        // free-space alert can be presented even when no import is shown.
        VStack(spacing: 0) {
            if let progress = manager.progress {
                panel(for: progress)
            } else if let message = manager.preparingMessage {
                preparingPanel(message)
            }
        }
        .alert(
            "Not Enough Space",
            isPresented: Binding(
                get: { manager.spaceShortage != nil },
                set: { if !$0 { manager.cancelShortage() } }
            ),
            presenting: manager.spaceShortage
        ) { _ in
            Button("Import What Fits") {
                manager.confirmImportWhatFits()
            }
            Button("Cancel", role: .cancel) {
                manager.cancelShortage()
            }
        } message: { shortage in
            Text(Self.shortageMessage(shortage))
        }
        // Separate host view: two alerts on one view are unreliable on older iOS.
        .background(
            Color.clear
                .alert(
                    "Add Music",
                    isPresented: Binding(
                        get: { manager.notice != nil },
                        set: { if !$0 { manager.dismissNotice() } }
                    )
                ) {
                    Button("OK", role: .cancel) {
                        manager.dismissNotice()
                    }
                } message: {
                    Text(manager.notice ?? "")
                }
        )
    }

    /// Between the picker closing and the import starting.
    private func preparingPanel(_ message: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(message)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .playerPanel()
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func panel(for progress: ImportManager.Progress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: iconName(for: progress))
                    .foregroundStyle(theme.palette.accent)
                Text(title(for: progress))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if progress.isFinished {
                    if !progress.skipped.isEmpty {
                        Button("Details") {
                            showingReport = true
                        }
                        .font(.subheadline)
                    }
                    Button {
                        manager.dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Dismiss")
                } else {
                    Button("Cancel", role: .cancel) {
                        manager.cancel()
                    }
                    .font(.subheadline)
                }
            }
            .buttonStyle(.plain)

            if !progress.isFinished {
                ProgressView(value: progress.fractionCompleted)
                    .tint(theme.palette.accent)
            }

            Text(summary(for: progress))
                .font(.caption)
                .foregroundStyle(theme.palette.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .playerPanel()
        .padding(.bottom, 8)
        .sheet(isPresented: $showingReport) {
            ImportReportView(manager: manager)
        }
    }

    private static func formatDuration(_ duration: TimeInterval) -> String {
        let seconds = Int(duration.rounded())
        return seconds < 60 ? "\(max(seconds, 1)) s" : "\(seconds / 60) min \(seconds % 60) s"
    }

    private static func shortageMessage(_ shortage: ImportManager.SpaceShortage) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let required = formatter.string(fromByteCount: shortage.requiredBytes)
        let available = formatter.string(fromByteCount: shortage.availableBytes)
        return "These \(shortage.fileCount) files need about \(required), but only \(available) can be used (1 GB is kept free for your iPhone). Import as many as fit?"
    }

    private func iconName(for progress: ImportManager.Progress) -> String {
        if !progress.isFinished {
            return progress.waitingForCloud > 0 ? "icloud.and.arrow.down" : "square.and.arrow.down"
        }
        if progress.stoppedForStorage {
            return "externaldrive.badge.exclamationmark"
        }
        if progress.wasCancelled || progress.wasInterrupted {
            return "pause.circle"
        }
        return progress.skipped.isEmpty ? "checkmark.circle" : "exclamationmark.circle"
    }

    private func title(for progress: ImportManager.Progress) -> String {
        if !progress.isFinished {
            return "Importing \(progress.processed) of \(progress.total)"
        }
        if progress.stoppedForStorage {
            return "Out of storage"
        }
        if progress.wasInterrupted {
            return "Import paused"
        }
        if progress.wasCancelled {
            return "Import cancelled"
        }
        return "Import finished"
    }

    private func summary(for progress: ImportManager.Progress) -> String {
        var parts: [String] = ["\(progress.imported) added"]
        if progress.duplicates > 0 {
            parts.append("\(progress.duplicates) already in library")
        }
        if progress.waitingForCloud > 0 {
            parts.append("\(progress.waitingForCloud) downloading from iCloud")
        }
        if !progress.skipped.isEmpty {
            parts.append("\(progress.skipped.count) skipped")
        }
        if let duration = progress.duration {
            if let preparation = progress.preparationDuration, preparation >= 0.5 {
                parts.append("prepared in \(Self.formatDuration(preparation))")
            }
            parts.append("imported in \(Self.formatDuration(duration))")
        }
        var text = parts.joined(separator: " · ")
        if progress.isFinished, enricher.waitingForCloudCount > 0 {
            text += "\nTitles and artwork for \(enricher.waitingForCloudCount) tracks will appear as they download from iCloud."
        }
        if progress.stoppedForStorage {
            text += "\nFree up space, then pick the same files again. Files already added are skipped."
        } else if progress.wasInterrupted || progress.wasCancelled {
            text += "\nPick the same files again to continue. Files already added are skipped."
        }
        return text
    }
}

/// Files that couldn't be imported, with reasons and a retry for temporary failures.
private struct ImportReportView: View {
    @ObservedObject var manager: ImportManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.playerTheme) private var theme

    private var skipped: [DocumentImportService.SkippedImport] {
        manager.progress?.skipped ?? []
    }

    var body: some View {
        AppNavigation {
            List {
                if manager.progress?.hasRetryableFailures == true {
                    Section {
                        Button {
                            manager.retryFailed()
                            dismiss()
                        } label: {
                            Label("Try Again", systemImage: "arrow.clockwise")
                        }
                    } footer: {
                        Text("Retries files that failed to download or couldn't be read. Unsupported files are not retried.")
                    }
                }

                Section("Skipped Files") {
                    ForEach(skipped) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.fileName)
                                .font(.subheadline)
                                .lineLimit(2)
                            Text(item.reason)
                                .font(.caption)
                                .foregroundStyle(theme.palette.mutedText)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .navigationTitle("Import Report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
}
