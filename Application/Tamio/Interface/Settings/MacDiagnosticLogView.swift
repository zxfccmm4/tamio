//
//  MacDiagnosticLogView.swift
//  Tamio (macOS)
//
//  Native macOS diagnostic log inspector matching Tamio's frosted-glass design
//  system and the clean high-density inspection list layout:
//  - Header with live status badge, inline search, pause/sort/refresh, and actions
//  - Composable `+ Add Filter` capsule menu with removable active filter chips
//    and Current / Previous / System Log (OSLog) session switcher
//  - Edge-to-edge plain stream rows (framed icon, colored status dot + inline
//    module/context metadata, full unwrapped headline, bottom tag + `#seq HH:mm:ss`)
//  - Split-pane trailing Detail Inspector with selectable raw payload, metadata
//    rows, copy actions, and Reveal in Finder / Save export.
//

import AppKit
import SwiftUI
import TamioDesign
import TamioModule
import UniformTypeIdentifiers

struct MacDiagnosticLogView: View {
    /// False while Settings is kept mounted in the background.
    var active = true

    @StateObject private var model = DiagnosticLogStore()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedEntryID: Int?
    @State private var copiedAll = false

    private var selectedEntry: DiagnosticLogEntry? {
        guard let selectedEntryID else { return nil }
        return model.filteredEntries.first(where: { $0.id == selectedEntryID })
            ?? model.entries.first(where: { $0.id == selectedEntryID })
    }

    private var availableSources: [DiagnosticLogSource] {
        DiagnosticLogSource.allCases.filter { src in
            src != .previous || model.hasPreviousLog || model.source == .previous
        }
    }

    var body: some View {
        let shown = model.filteredEntries

        VStack(alignment: .leading, spacing: RX.Space.s3) {
            headerBar(shownCount: shown.count)
            filterAndSessionBar

            // Main Master-Detail Card
            HStack(spacing: 0) {
                logListPane(shown: shown)

                if let entry = selectedEntry {
                    Rectangle()
                        .fill(Color.rxHairline)
                        .frame(width: 1)

                    MacDiagnosticLogInspector(
                        entry: entry,
                        source: model.source,
                        onClose: {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                                selectedEntryID = nil
                            }
                        },
                        onFilterLevel: { level in
                            model.filter.levels = [level]
                        },
                        onFilterSubsystem: { subsystem in
                            model.filter.subsystems = [subsystem]
                        },
                        onRevealFile: revealActiveLogFile
                    )
                    .frame(width: 332)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .rxCardChrome(radius: RX.Radius.card)
        }
        .padding(.horizontal, RX.Space.s6)
        .padding(.top, RX.Space.s3)
        .padding(.bottom, RX.Space.s5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if active { model.start() }
        }
        .onDisappear {
            model.stop()
        }
        .onChange(of: active) { _, isActive in
            if isActive {
                model.start()
            } else {
                model.stop()
            }
        }
        .task(id: copiedAll) {
            guard copiedAll else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copiedAll = false
        }
    }

    // MARK: - Header Bar

    private func headerBar(shownCount: Int) -> some View {
        HStack(alignment: .center, spacing: RX.Space.s3) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: RX.Space.s2) {
                    PageTitle("Diagnostic Logs")

                    statusBadge(shownCount: shownCount)

                    if model.errorCount > 0 {
                        quickCountPill(
                            count: model.errorCount,
                            label: String(localized: "Errors"),
                            tint: .rxDanger,
                            active: model.filter.levels.contains(.error)
                        ) {
                            model.filter.toggle(.error)
                        }
                    }

                    if model.warningCount > 0 {
                        quickCountPill(
                            count: model.warningCount,
                            label: String(localized: "Warnings"),
                            tint: .rxWarning,
                            active: model.filter.levels.contains(.warning)
                        ) {
                            model.filter.toggle(.warning)
                        }
                    }
                }
            }

            Spacer(minLength: RX.Space.s2)

            HStack(spacing: RX.Space.s2) {
                RXSearchField("Filter logs, module, or #line", text: $model.searchText, width: 210)

                RXIconButton(
                    model.liveFollow ? "Pause Live Updates" : "Resume Live Updates",
                    systemImage: model.liveFollow ? "pause.fill" : "play.fill"
                ) {
                    model.liveFollow.toggle()
                }

                RXIconButton(
                    model.newestFirst ? "Oldest First" : "Newest First",
                    systemImage: "arrow.up.arrow.down"
                ) {
                    model.newestFirst.toggle()
                }

                RXIconButton("Refresh", systemImage: "arrow.clockwise") {
                    model.reload(force: true)
                }

                actionsMenu(hasEntries: !model.filteredEntries.isEmpty)
            }
        }
    }

    private func statusBadge(shownCount: Int) -> some View {
        let sizeText = ByteCountFormatter.string(fromByteCount: model.fileSizeBytes, countStyle: .file)
        let countText = shownCount == model.entries.count
            ? "\(model.entries.count)"
            : "\(shownCount)/\(model.entries.count)"

        return HStack(spacing: 5) {
            Circle()
                .fill(model.liveFollow ? Color.rxSuccess : Color.rxWarning)
                .frame(width: 6.5, height: 6.5)
            Text(model.liveFollow ? String(localized: "Live") : String(localized: "Paused"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(model.liveFollow ? Color.rxSuccess : Color.rxWarning)
            Text(verbatim: "·")
                .foregroundStyle(.rxInkTertiary)
            Text(verbatim: "\(countText) · \(sizeText)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.rxInkSecondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.rxSurfaceSunken.opacity(0.85), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.rxHairline, lineWidth: 0.6))
    }

    private func quickCountPill(
        count: Int,
        label: String,
        tint: Color,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                Text(verbatim: "\(count) \(label)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(tint)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                tint.opacity(active ? (colorScheme == .dark ? 0.28 : 0.18) : (colorScheme == .dark ? 0.14 : 0.09)),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(active ? tint.opacity(0.55) : Color.clear, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func actionsMenu(hasEntries: Bool) -> some View {
        Menu {
            Button {
                let text = model.rawTextForExport()
                guard !text.isEmpty else { return }
                Dialogs.sendPasteboard(str: text)
                copiedAll = true
            } label: {
                Label(
                    copiedAll ? String(localized: "Copied") : String(localized: "Copy Visible Logs"),
                    rx: copiedAll ? "checkmark" : "doc.on.doc"
                )
            }
            .disabled(!hasEntries)

            Button {
                exportVisibleLogs()
            } label: {
                Label("Export Log File…", rx: "square.and.arrow.down")
            }
            .disabled(!hasEntries)

            if let url = model.activeFileURL, FileManager.default.fileExists(atPath: url.path) {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label("Reveal in Finder", rx: "folder")
                }
            }

            if model.source == .current, !model.entries.isEmpty {
                Divider()
                Button(role: .destructive) {
                    confirmClearCurrentLog()
                } label: {
                    Label("Clear Current Log…", rx: "trash")
                }
            }
        } label: {
            Image(rx: "ellipsis")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(.rxInk)
                .frame(width: RX.controlHeight, height: RX.controlHeight)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(Text("Actions"))
        .accessibilityLabel(Text("Actions"))
    }

    // MARK: - Filter Strip & Session Switcher

    private var filterAndSessionBar: some View {
        HStack(spacing: RX.Space.s3) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    addFilterMenu

                    ForEach(model.filter.activeChips) { chip in
                        switch chip {
                        case let .level(level):
                            activeFilterChip(
                                title: level.localizedTitle,
                                tint: level.macTint,
                                dotColor: level.macTint,
                                systemImage: nil
                            ) {
                                model.filter.remove(chip)
                            }
                        case let .subsystem(subsystem):
                            activeFilterChip(
                                title: subsystem.localizedTitle,
                                tint: .rxAccent,
                                dotColor: nil,
                                systemImage: subsystem.systemImage
                            ) {
                                model.filter.remove(chip)
                            }
                        case .stderrOnly:
                            activeFilterChip(
                                title: "stderr",
                                tint: .rxWarning,
                                dotColor: nil,
                                systemImage: "exclamationmark.triangle"
                            ) {
                                model.filter.remove(chip)
                            }
                        }
                    }

                    if model.filter.isActive {
                        Button {
                            model.filter.reset()
                        } label: {
                            Text("Reset")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.rxInkSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 1)
            }

            RXSegmented(
                selection: $model.source,
                options: availableSources.map { src in
                    .init(src, src.localizedTitle)
                },
                caps: false
            )
            .fixedSize()
        }
    }

    private var addFilterMenu: some View {
        Menu {
            Section(String(localized: "Level")) {
                ForEach(DiagnosticLogEntry.Level.allCases) { level in
                    let selected = model.filter.levels.contains(level)
                    let count = countForLevel(level)
                    Button {
                        model.filter.toggle(level)
                    } label: {
                        let label = count > 0 ? "\(level.localizedTitle) (\(count))" : level.localizedTitle
                        if selected {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            }

            Section(String(localized: "Module")) {
                let counts = model.subsystemCounts
                ForEach(DiagnosticLogEntry.Subsystem.allCases) { subsystem in
                    let selected = model.filter.subsystems.contains(subsystem)
                    let count = counts[subsystem] ?? 0
                    if count > 0 || selected {
                        Button {
                            model.filter.toggle(subsystem)
                        } label: {
                            let label = count > 0 ? "\(subsystem.localizedTitle) (\(count))" : subsystem.localizedTitle
                            if selected {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Label(label, rx: subsystem.systemImage)
                            }
                        }
                    }
                }
            }

            Section(String(localized: "Stream")) {
                Button {
                    model.filter.stderrOnly.toggle()
                } label: {
                    if model.filter.stderrOnly {
                        Label("stderr", systemImage: "checkmark")
                    } else {
                        Text("stderr")
                    }
                }
            }

            if model.filter.isActive {
                Divider()
                Button(role: .destructive) {
                    model.filter.reset()
                } label: {
                    Label("Reset Filters", rx: "xmark")
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(rx: "plus")
                    .font(.system(size: 11.5, weight: .bold))
                Text("Add Filter")
                    .font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(.rxAccent)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(
                Color.rxAccent.opacity(colorScheme == .dark ? 0.22 : 0.13),
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    private func activeFilterChip(
        title: String,
        tint: Color,
        dotColor: Color?,
        systemImage: String?,
        onRemove: @escaping () -> Void
    ) -> some View {
        Button(action: onRemove) {
            HStack(spacing: 5) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6.5, height: 6.5)
                } else if let systemImage {
                    Image(rx: systemImage)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Image(rx: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .opacity(0.7)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(
                tint.opacity(colorScheme == .dark ? 0.22 : 0.13),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - List Pane

    @ViewBuilder
    private func logListPane(shown: [DiagnosticLogEntry]) -> some View {
        if shown.isEmpty {
            let canReset = !model.entries.isEmpty && (model.filter.isActive || !model.searchText.isEmpty)
            EmptyStateView(
                model.entries.isEmpty
                    ? LocalizedStringKey("No Diagnostic Logs")
                    : LocalizedStringKey("No Matching Entries"),
                systemImage: model.entries.isEmpty ? "doc.text" : "magnifyingglass",
                message: model.entries.isEmpty
                    ? LocalizedStringKey("Runtime events, SSH diagnostics, and sync logs will appear here.")
                    : LocalizedStringKey("Try clearing the active filter or search query."),
                actionTitle: canReset ? LocalizedStringKey("Reset Filters") : nil,
                action: canReset ? { model.resetFilters() } : nil
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown) { entry in
                        let isSelected = selectedEntryID == entry.id
                        MacDiagnosticLogRow(
                            entry: entry,
                            isSelected: isSelected,
                            onSelect: {
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                                    selectedEntryID = isSelected ? nil : entry.id
                                }
                            }
                        )
                        .contextMenu {
                            rowContextMenu(for: entry)
                        }

                        Divider()
                            .padding(.leading, 14)
                            .opacity(colorScheme == .dark ? 0.45 : 0.65)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func rowContextMenu(for entry: DiagnosticLogEntry) -> some View {
        Button {
            Dialogs.sendPasteboard(str: entry.headline)
        } label: {
            Label("Copy Message", rx: "doc.on.doc")
        }

        Button {
            Dialogs.sendPasteboard(str: entry.rawLine)
        } label: {
            Label("Copy Raw Line", rx: "doc.text")
        }

        Divider()

        Button {
            model.filter.subsystems = [entry.subsystem]
        } label: {
            Label(
                String(localized: "Filter by \(entry.subsystem.localizedTitle)"),
                rx: entry.subsystem.systemImage
            )
        }

        Button {
            model.filter.levels = [entry.level]
        } label: {
            Label(
                String(localized: "Filter by \(entry.level.localizedTitle)"),
                rx: "slider.horizontal.3"
            )
        }

        if model.activeFileURL != nil {
            Divider()
            Button {
                revealActiveLogFile()
            } label: {
                Label("Reveal in Finder", rx: "folder")
            }
        }
    }

    // MARK: - Actions

    private func countForLevel(_ level: DiagnosticLogEntry.Level) -> Int {
        switch level {
        case .error: model.snapshot.errorCount
        case .warning: model.snapshot.warningCount
        case .info: model.snapshot.infoCount
        case .debug: model.snapshot.debugCount
        }
    }

    private func revealActiveLogFile() {
        guard let url = model.activeFileURL, FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private static let exportDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    private func exportVisibleLogs() {
        let text = model.rawTextForExport()
        guard !text.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Tamio-Diagnostics-\(Self.exportDateFormatter.string(from: Date())).log"
        panel.allowedContentTypes = [.plainText, .log]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            Dialogs.presentError(with: error.localizedDescription)
        }
    }

    private func confirmClearCurrentLog() {
        Dialogs.requiresConfirmation(
            message: String(localized: "Clear Current Log?"),
            informative: String(localized: "This empties the current session log file. Previous session logs are kept."),
            confirmTitle: String(localized: "Clear"),
            destructive: true
        ) { confirmed in
            guard confirmed else { return }
            MainActor.assumeIsolated {
                selectedEntryID = nil
                model.clearCurrentLog()
            }
        }
    }
}

// MARK: - macOS Clean High-Density Row

private struct MacDiagnosticLogRow: View {
    let entry: DiagnosticLogEntry
    let isSelected: Bool
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 11) {
                subsystemIcon

                VStack(alignment: .leading, spacing: 3) {
                    topMetaLine

                    Text(verbatim: entry.headline)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(.rxInk)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    bottomTagLine
                }

                Image(rx: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.rxAccent : Color.rxInkTertiary)
                    .opacity(isSelected || isHovered ? 0.9 : 0.45)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(rowBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }

    private var rowBackground: Color {
        if isSelected {
            return Color.rxRowSelected.opacity(colorScheme == .dark ? 0.75 : 0.85)
        }
        if isHovered {
            return Color.rxRowHover.opacity(0.75)
        }
        return .clear
    }

    private var subsystemIcon: some View {
        let iconTint: Color = switch entry.level {
        case .error: .rxDanger
        case .warning: .rxWarning
        case .info, .debug: .rxInkSecondary
        }

        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(colorScheme == .dark ? Color.rxSurfaceSunken : Color.rxSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.11),
                            lineWidth: 0.75
                        )
                )

            Image(rx: entry.subsystem.systemImage)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(iconTint)
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }

    private var topMetaLine: some View {
        MacDiagnosticFlowLayout(horizontalSpacing: 6, verticalSpacing: 2) {
            HStack(spacing: 4) {
                Circle()
                    .fill(entry.level.macTint)
                    .frame(width: 7, height: 7)
                Text(entry.level.localizedTitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(entry.level.macTint)
            }

            Text(verbatim: entry.formattedByteCount)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.rxInkTertiary)

            HStack(spacing: 4) {
                Text(verbatim: entry.subsystem.badgeLetter)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.rxInkSecondary)
                    .frame(width: 13, height: 13)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.08),
                        in: RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    )

                Text(verbatim: metadataContextText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.rxInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var metadataContextText: String {
        if let context = entry.contextLabel, !context.isEmpty {
            return "\(entry.subsystem.localizedTitle) · \(context)"
        }
        if entry.stream == .stderr {
            return "\(entry.subsystem.localizedTitle) · stderr"
        }
        return entry.subsystem.localizedTitle
    }

    private var bottomTagLine: some View {
        HStack(spacing: 6) {
            Text(verbatim: entry.sourceTag)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tagForeground)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 1.5)
                .background(
                    tagBackground,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )

            Text(verbatim: entry.sequenceAndTimeText)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.rxInkTertiary)
        }
        .padding(.top, 1)
    }

    private var tagForeground: Color {
        switch entry.level {
        case .error: .rxDanger
        case .warning: .rxWarning
        case .info, .debug: .rxInkSecondary
        }
    }

    private var tagBackground: Color {
        switch entry.level {
        case .error: Color.rxDanger.opacity(colorScheme == .dark ? 0.2 : 0.11)
        case .warning: Color.rxWarning.opacity(colorScheme == .dark ? 0.2 : 0.12)
        case .info, .debug: Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.07)
        }
    }
}

// MARK: - Detail Inspector Pane

private struct MacDiagnosticLogInspector: View {
    let entry: DiagnosticLogEntry
    let source: DiagnosticLogSource
    let onClose: () -> Void
    let onFilterLevel: (DiagnosticLogEntry.Level) -> Void
    let onFilterSubsystem: (DiagnosticLogEntry.Subsystem) -> Void
    let onRevealFile: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedKind: CopiedKind?

    private enum CopiedKind: Equatable {
        case message
        case raw
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: RX.Space.s2) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(entry.level.macTint.opacity(colorScheme == .dark ? 0.2 : 0.12))
                    Image(rx: entry.subsystem.systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(entry.level.macTint)
                }
                .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(entry.level.macTint)
                            .frame(width: 6.5, height: 6.5)
                        Text(entry.level.localizedTitle)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(entry.level.macTint)
                        Text(verbatim: "#\(entry.sequence)")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.rxInkTertiary)
                    }
                    if let ts = entry.fullTimestampString {
                        Text(verbatim: ts)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.rxInkSecondary)
                    }
                }

                Spacer(minLength: 4)

                RXIconButton("Close", systemImage: "xmark", kind: .plain, size: .small, action: onClose)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Hairline()

            ScrollView {
                VStack(alignment: .leading, spacing: RX.Space.s4) {
                    // Message Block
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            CapsLabel("Message")
                            Spacer()
                            Button {
                                Dialogs.sendPasteboard(str: entry.headline)
                                copiedKind = .message
                            } label: {
                                Label(
                                    copiedKind == .message ? String(localized: "Copied") : String(localized: "Copy"),
                                    rx: copiedKind == .message ? "checkmark" : "doc.on.doc"
                                )
                            }
                            .buttonStyle(.rx(.plain, size: .small))
                        }

                        Text(verbatim: entry.headline)
                            .font(.rxBody)
                            .foregroundStyle(.rxInk)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(
                                Color.rxSurface.opacity(colorScheme == .dark ? 0.65 : 0.9),
                                in: RoundedRectangle(cornerRadius: RX.Radius.lg, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: RX.Radius.lg, style: .continuous)
                                    .strokeBorder(Color.rxHairline, lineWidth: 0.6)
                            )
                    }

                    // Metadata Block
                    VStack(alignment: .leading, spacing: 6) {
                        CapsLabel("Metadata")
                        VStack(spacing: 0) {
                            metadataRow("Line", value: "#\(entry.sequence)")
                            Hairline()
                            metadataRow("Module", value: entry.subsystem.localizedTitle)
                            Hairline()
                            metadataRow("Tag", value: entry.sourceTag)
                            Hairline()
                            metadataRow("Stream", value: entry.stream.localizedTitle)
                            if let context = entry.contextLabel, !context.isEmpty {
                                Hairline()
                                metadataRow("Context", value: context)
                            }
                            Hairline()
                            metadataRow("Size", value: entry.formattedByteCount)
                            Hairline()
                            metadataRow("Session", value: source.localizedFullTitle)
                        }
                        .padding(.horizontal, 10)
                        .background(
                            Color.rxSurface.opacity(colorScheme == .dark ? 0.65 : 0.9),
                            in: RoundedRectangle(cornerRadius: RX.Radius.lg, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: RX.Radius.lg, style: .continuous)
                                .strokeBorder(Color.rxHairline, lineWidth: 0.6)
                        )
                    }

                    // Raw Entry Block
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            CapsLabel("Raw Entry")
                            Spacer()
                            Button {
                                Dialogs.sendPasteboard(str: entry.rawLine)
                                copiedKind = .raw
                            } label: {
                                Label(
                                    copiedKind == .raw ? String(localized: "Copied") : String(localized: "Copy Raw Line"),
                                    rx: copiedKind == .raw ? "checkmark" : "doc.on.doc"
                                )
                            }
                            .buttonStyle(.rx(.plain, size: .small))
                        }

                        Text(verbatim: entry.rawLine)
                            .font(.rxCode)
                            .foregroundStyle(.rxInkSecondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(
                                Color.rxSurface.opacity(colorScheme == .dark ? 0.65 : 0.9),
                                in: RoundedRectangle(cornerRadius: RX.Radius.lg, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: RX.Radius.lg, style: .continuous)
                                    .strokeBorder(Color.rxHairline, lineWidth: 0.6)
                            )
                    }

                    // Quick Filter Actions
                    VStack(alignment: .leading, spacing: 6) {
                        CapsLabel("Quick Filters")
                        MacDiagnosticFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                            Button {
                                onFilterSubsystem(entry.subsystem)
                            } label: {
                                Label(
                                    String(localized: "Filter by \(entry.subsystem.localizedTitle)"),
                                    rx: entry.subsystem.systemImage
                                )
                            }
                            .buttonStyle(.rx(size: .small))

                            Button {
                                onFilterLevel(entry.level)
                            } label: {
                                Label(
                                    String(localized: "Filter by \(entry.level.localizedTitle)"),
                                    rx: "slider.horizontal.3"
                                )
                            }
                            .buttonStyle(.rx(size: .small))

                            if source != .osLog {
                                Button(action: onRevealFile) {
                                    Label("Reveal in Finder", rx: "folder")
                                }
                                .buttonStyle(.rx(size: .small))
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
        .background(Color.rxSurfaceSunken.opacity(colorScheme == .dark ? 0.42 : 0.55))
        .task(id: copiedKind) {
            guard copiedKind != nil else { return }
            try? await Task.sleep(for: .seconds(1.4))
            copiedKind = nil
        }
    }

    private func metadataRow(_ title: LocalizedStringKey, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(.rxInkSecondary)
            Spacer(minLength: 6)
            Text(verbatim: value)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.rxInk)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Wrapping Flow Layout (Zero Truncation)

private struct MacDiagnosticFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
        return CGSize(width: min(usedWidth, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let maxWidth = bounds.width
        var rows: [[(subview: LayoutSubview, size: CGSize)]] = []
        var currentRow: [(subview: LayoutSubview, size: CGSize)] = []
        var currentX: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if !currentRow.isEmpty, currentX + size.width > maxWidth {
                rows.append(currentRow)
                currentRow = []
                currentX = 0
            }
            currentRow.append((subview, size))
            currentX += size.width + horizontalSpacing
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }

        var y = bounds.minY
        for row in rows {
            let rowHeight = row.map(\.size.height).max() ?? 0
            var x = bounds.minX
            for item in row {
                let offsetY = (rowHeight - item.size.height) / 2
                item.subview.place(
                    at: CGPoint(x: x, y: y + offsetY),
                    proposal: ProposedViewSize(width: min(item.size.width, maxWidth), height: item.size.height)
                )
                x += item.size.width + horizontalSpacing
            }
            y += rowHeight + verticalSpacing
        }
    }
}

// MARK: - macOS Level Colors

private extension DiagnosticLogEntry.Level {
    var macTint: Color {
        switch self {
        case .error: .rxDanger
        case .warning: .rxWarning
        case .info: .rxSuccess
        case .debug: .rxInkTertiary
        }
    }
}
