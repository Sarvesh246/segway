import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct SettingsBackupCard: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    var onRestored: () -> Void = {}

    @Environment(\.modelContext) private var context
    @State private var pendingArchive: E3BackupArchive?
    @State private var working = false
    @State private var importMode: BackupImportMode = .merge
    @State private var exportDocument: BackupJSONDocument?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var statusMessage: String?
    @State private var isError = false

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Label("Backup & Restore", systemImage: "externaldrive.badge.timemachine")
                .font(F.reading)
            Text("Export learned baselines, battery history, rides, and custom racks before re-signing.")
                .drawerNote()
            Picker("Import mode", selection: $importMode) {
                ForEach(BackupImportMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: S.sm) {
                Button {
                    do {
                        let data = try SwiftDataBackupService.exportJSON(from: context)
                        exportDocument = BackupJSONDocument(data: data)
                        showExporter = true
                        statusMessage = nil
                        isError = false
                    } catch {
                        statusMessage = "Export failed: \(error.localizedDescription)"
                        isError = true
                    }
                } label: {
                    Label("Export JSON", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                        .gloveTapTarget()
                        .foregroundStyle(P.canvas)
                        .background(P.powerDraw, in: M.capsule)
                }
                Button {
                    showImporter = true
                } label: {
                    Label("Import JSON", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                        .gloveTapTarget()
                        .foregroundStyle(P.textPrimary)
                        .background(P.surface2, in: M.capsule)
                }
                .disabled(working)
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(F.pill)
                    .foregroundStyle(isError ? P.caution : P.regen)
            }
        }
        .cockpitCard()
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument ?? BackupJSONDocument(),
            contentType: .json,
            defaultFilename: "SegwayPlus-Backup"
        ) { result in
            switch result {
            case .success:
                statusMessage = "Backup exported."
                isError = false
            case .failure(let error):
                statusMessage = "Export failed: \(error.localizedDescription)"
                isError = true
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                load(url)
            case .failure(let error):
                statusMessage = "Import cancelled: \(error.localizedDescription)"
                isError = true
            }
        }
        .confirmationDialog(
            "Replace everything on this iPhone?",
            isPresented: Binding(get: { pendingArchive != nil }, set: { if !$0 { pendingArchive = nil } }),
            titleVisibility: .visible,
            presenting: pendingArchive
        ) { archive in
            Button("Replace my data", role: .destructive) { restore(archive) }
            Button("Cancel", role: .cancel) {}
        } message: { archive in
            Text("Current rides, racks and learning not in this backup are deleted. The backup has \(archive.tripRecords.count) rides and \(archive.parkingSpots.count) racks.")
        }
    }

    /// Reads and validates off the main thread; photos can make backups large.
    private func load(_ url: URL) {
        working = true
        statusMessage = "Reading backup…"
        isError = false
        Task {
            defer { working = false }
            do {
                let archive = try await Task.detached {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size <= SwiftDataBackupService.maximumArchiveBytes else { throw BackupError.fileTooLarge }
                    return try SwiftDataBackupService.decodeArchive(try Data(contentsOf: url))
                }.value
                statusMessage = nil
                if importMode == .replace { pendingArchive = archive } else { restore(archive) }
            } catch {
                statusMessage = "Import failed: \(error.localizedDescription)"
                isError = true
            }
        }
    }

    private func restore(_ archive: E3BackupArchive) {
        do {
            let summary = try SwiftDataBackupService.restore(archive, into: context.container, mode: importMode)
            statusMessage = "Restored \(summary.tripRecords) rides, \(summary.parkingSpots) racks, "
                + "\(summary.profiles) profiles, \(summary.segmentStats) segments, "
                + "\(summary.tripTemplates) trips and \(summary.venueBindings) venues."
            isError = false
            onRestored()
        } catch {
            statusMessage = "Import failed: \(error.localizedDescription). Nothing was changed."
            isError = true
        }
    }
}
