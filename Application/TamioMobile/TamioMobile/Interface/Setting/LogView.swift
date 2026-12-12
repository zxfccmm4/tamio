//
//  LogView.swift
//  TamioMobile
//
//  Diagnostic log stream inspired by clean high-density iOS inspection lists:
//  - Large title with circular Actions (`...`) and Search toolbar buttons
//  - Composable `+ Add Filter` pill strip with removable active filter chips
//  - Edge-to-edge plain rows: framed subsystem icon, colored status dot + inline
//    module/context metadata, full unwrapped headline, bottom tag + `#seq HH:mm:ss`,
//    and disclosure chevron pushing a structured Detail Inspector view.
//

import SwiftUI
import TamioDesign
import TamioModule
import UIKit

// MARK: - Main Diagnostic Logs Screen

struct LogView: View {
    @StateObject private var model = DiagnosticLogStore()
    @Environment(\.colorScheme) private var colorScheme
    @State private var isSearching = false
    @State private var copiedAll = false
    @State private var confirmingClear = false

    private var hasActiveToolbarState: Bool {
        model.filter.isActive || model.source != .current || !model.liveFollow
    }

    var body: some View {
        let shown = model.filteredEntries

        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    filterBar
                        .padding(.top, 2)
                        .padding(.bottom, 12)

                    Divider()
                        .opacity(colorScheme == .dark ? 0.55 : 0.75)

                    ZStack(alignment: .top) {
                        Color(uiColor: .systemBackground)

                        if shown.isEmpty {
                            emptyState
                                .padding(.horizontal, 24)
                                .padding(.top, 64)
                                .padding(.bottom, 48)
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(shown) { entry in
                                    NavigationLink {
                                        DiagnosticLogDetailView(
                                            entry: entry,
                                            source: model.source,
                                            onFilterLevel: { level in
                                                HapticsPreference.impact()
                                                model.filter.levels = [level]
                                            },
                                            onFilterSubsystem: { subsystem in
                                                HapticsPreference.impact()
                                                model.filter.subsystems = [subsystem]
                                            }
                                        )
                                    } label: {
                                        DiagnosticLogRow(entry: entry)
                                    }
                                    .buttonStyle(DiagnosticRowPressStyle())
                                    .contextMenu {
                                        rowContextMenu(for: entry)
                                    }

                                    Divider()
                                        .padding(.leading, 16)
                                        .opacity(colorScheme == .dark ? 0.45 : 0.6)
                                }
                            }
                        }
                    }
                    .frame(minHeight: max(360, proxy.size.height - 64), alignment: .top)
                }
            }
            .refreshable {
                model.reload(force: true)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Diagnostic Logs")
        .navigationBarTitleDisplayMode(.large)
        .searchable(
            text: $model.searchText,
            isPresented: $isSearching,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: Text("Search logs, module, or #line")
        )
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Section {
                        Text(summaryLine)
                    }

                    Button {
                        HapticsPreference.impact()
                        model.liveFollow.toggle()
                    } label: {
                        Label(
                            model.liveFollow
                                ? String(localized: "Pause Live Updates")
                                : String(localized: "Resume Live Updates"),
                            systemImage: model.liveFollow ? "pause.circle" : "play.circle"
                        )
                    }

                    Menu {
                        sessionMenuButtons
                    } label: {
                        Label(String(localized: "Session"), systemImage: model.source.systemImage)
                    }

                    Button {
                        HapticsPreference.impact()
                        model.newestFirst.toggle()
                    } label: {
                        Label(
                            model.newestFirst
                                ? String(localized: "Oldest First")
                                : String(localized: "Newest First"),
                            systemImage: "arrow.up.arrow.down"
                        )
                    }

                    Divider()

                    Button {
                        let text = model.rawTextForExport()
                        guard !text.isEmpty else { return }
                        UIBridge.sendPasteboard(str: text)
                        HapticsPreference.impact()
                        copiedAll = true
                    } label: {
                        Label(
                            copiedAll ? String(localized: "Copied") : String(localized: "Copy Visible Logs"),
                            systemImage: copiedAll ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .disabled(shown.isEmpty)

                    if let url = model.activeFileURL, FileManager.default.fileExists(atPath: url.path) {
                        ShareLink(item: url) {
                            Label(String(localized: "Share Log File"), systemImage: "square.and.arrow.up")
                        }
                    } else if !shown.isEmpty {
                        ShareLink(item: model.rawTextForExport()) {
                            Label(String(localized: "Share Visible Logs"), systemImage: "square.and.arrow.up")
                        }
                    }

                    if model.source == .current, !model.entries.isEmpty {
                        Divider()
                        Button(role: .destructive) {
                            confirmingClear = true
                        } label: {
                            Label(String(localized: "Clear Current Log"), systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .accessibilityLabel(String(localized: "Actions"))
                }

                Button {
                    HapticsPreference.impact()
                    isSearching = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .accessibilityLabel(String(localized: "Search"))
                }
            }
        }
        .confirmationDialog(
            String(localized: "Clear Current Log?"),
            isPresented: $confirmingClear,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Clear Current Log"), role: .destructive) {
                HapticsPreference.impact()
                model.clearCurrentLog()
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text("This empties the current session log file. Previous session logs are kept.")
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .task(id: copiedAll) {
            guard copiedAll else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copiedAll = false
        }
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Section(String(localized: "Level")) {
                        ForEach(DiagnosticLogEntry.Level.allCases) { level in
                            let selected = model.filter.levels.contains(level)
                            let count = countForLevel(level)
                            Button {
                                HapticsPreference.impact()
                                model.filter.toggle(level)
                            } label: {
                                let label = count > 0
                                    ? "\(level.localizedTitle) (\(count))"
                                    : level.localizedTitle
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
                                    HapticsPreference.impact()
                                    model.filter.toggle(subsystem)
                                } label: {
                                    let label = count > 0
                                        ? "\(subsystem.localizedTitle) (\(count))"
                                        : subsystem.localizedTitle
                                    if selected {
                                        Label(label, systemImage: "checkmark")
                                    } else {
                                        Label(label, systemImage: subsystem.systemImage)
                                    }
                                }
                            }
                        }
                    }

                    Section(String(localized: "Session")) {
                        sessionMenuButtons
                    }

                    Section(String(localized: "Stream")) {
                        Button {
                            HapticsPreference.impact()
                            model.filter.stderrOnly.toggle()
                        } label: {
                            if model.filter.stderrOnly {
                                Label("stderr", systemImage: "checkmark")
                            } else {
                                Text("stderr")
                            }
                        }
                    }

                    if model.filter.isActive || model.source != .current {
                        Divider()
                        Button(role: .destructive) {
                            HapticsPreference.impact()
                            model.filter.reset()
                            model.source = .current
                        } label: {
                            Label(String(localized: "Reset Filters"), systemImage: "xmark.circle")
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Add Filter")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(
                        Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14),
                        in: Capsule()
                    )
                }

                if model.source != .current {
                    activePill(
                        title: model.source.localizedTitle,
                        tint: .indigo,
                        dotColor: nil,
                        systemImage: model.source.systemImage
                    ) {
                        HapticsPreference.impact()
                        model.source = .current
                    }
                }

                if !model.liveFollow {
                    activePill(
                        title: String(localized: "Paused"),
                        tint: .orange,
                        dotColor: nil,
                        systemImage: "pause.fill"
                    ) {
                        HapticsPreference.impact()
                        model.liveFollow = true
                    }
                }

                ForEach(model.filter.activeChips) { chip in
                    switch chip {
                    case let .level(level):
                        activePill(
                            title: level.localizedTitle,
                            tint: level.iosTint,
                            dotColor: level.iosTint,
                            systemImage: nil
                        ) {
                            HapticsPreference.impact()
                            model.filter.remove(chip)
                        }
                    case let .subsystem(subsystem):
                        activePill(
                            title: subsystem.localizedTitle,
                            tint: Color.accentColor,
                            dotColor: nil,
                            systemImage: subsystem.systemImage
                        ) {
                            HapticsPreference.impact()
                            model.filter.remove(chip)
                        }
                    case .stderrOnly:
                        activePill(
                            title: "stderr",
                            tint: .orange,
                            dotColor: nil,
                            systemImage: "exclamationmark.bubble"
                        ) {
                            HapticsPreference.impact()
                            model.filter.remove(chip)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var sessionMenuButtons: some View {
        ForEach(DiagnosticLogSource.allCases) { src in
            if src != .previous || model.hasPreviousLog || model.source == .previous {
                Button {
                    HapticsPreference.impact()
                    model.source = src
                } label: {
                    if model.source == src {
                        Label(src.localizedFullTitle, systemImage: "checkmark")
                    } else {
                        Label(src.localizedFullTitle, systemImage: src.systemImage)
                    }
                }
            }
        }
    }

    private func activePill(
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
                        .frame(width: 7, height: 7)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .opacity(0.7)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                tint.opacity(colorScheme == .dark ? 0.22 : 0.13),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Context Menu & Empty State

    @ViewBuilder
    private func rowContextMenu(for entry: DiagnosticLogEntry) -> some View {
        Button {
            UIPasteboard.general.string = entry.headline
            HapticsPreference.impact()
        } label: {
            Label(String(localized: "Copy Message"), systemImage: "doc.on.doc")
        }

        Button {
            UIPasteboard.general.string = entry.rawLine
            HapticsPreference.impact()
        } label: {
            Label(String(localized: "Copy Raw Line"), systemImage: "curlybraces")
        }

        Divider()

        Button {
            HapticsPreference.impact()
            model.filter.subsystems = [entry.subsystem]
        } label: {
            Label(
                String(localized: "Filter by \(entry.subsystem.localizedTitle)"),
                systemImage: entry.subsystem.systemImage
            )
        }

        Button {
            HapticsPreference.impact()
            model.filter.levels = [entry.level]
        } label: {
            Label(
                String(localized: "Filter by \(entry.level.localizedTitle)"),
                systemImage: "line.3.horizontal.decrease.circle"
            )
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(
                model.entries.isEmpty
                    ? String(localized: "No Diagnostic Logs")
                    : String(localized: "No Matching Entries"),
                systemImage: model.entries.isEmpty
                    ? "doc.text.magnifyingglass"
                    : "line.3.horizontal.decrease.circle"
            )
        } description: {
            Text(
                model.entries.isEmpty
                    ? String(localized: "Runtime events, SSH diagnostics, and sync logs will appear here.")
                    : String(localized: "Try clearing the active filter or search query.")
            )
        } actions: {
            if !model.entries.isEmpty, hasActiveToolbarState || !model.searchText.isEmpty {
                Button(String(localized: "Reset Filters")) {
                    HapticsPreference.impact()
                    model.resetFilters()
                }
                .appleProminentButton()
            }
        }
    }

    // MARK: - Helpers

    private var summaryLine: String {
        let size = ByteCountFormatter.string(fromByteCount: model.fileSizeBytes, countStyle: .file)
        if model.errorCount > 0 {
            return "\(model.entries.count) · \(model.errorCount) \(String(localized: "Errors")) · \(size)"
        }
        return "\(model.entries.count) · \(size)"
    }

    private func countForLevel(_ level: DiagnosticLogEntry.Level) -> Int {
        switch level {
        case .error: model.snapshot.errorCount
        case .warning: model.snapshot.warningCount
        case .info: model.snapshot.infoCount
        case .debug: model.snapshot.debugCount
        }
    }
}

// MARK: - Clean High-Density Row

private struct DiagnosticLogRow: View {
    let entry: DiagnosticLogEntry
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            subsystemIcon

            VStack(alignment: .leading, spacing: 3.5) {
                topMetaLine

                Text(verbatim: entry.headline)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                bottomTagLine
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(uiColor: .tertiaryLabel))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private var subsystemIcon: some View {
        let iconTint: Color = switch entry.level {
        case .error: .red
        case .warning: .orange
        case .info, .debug: Color(uiColor: .secondaryLabel)
        }

        return ZStack {
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .fill(colorScheme == .dark ? Color(uiColor: .secondarySystemBackground) : Color(uiColor: .systemBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .strokeBorder(
                            Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14),
                            lineWidth: 0.75
                        )
                )

            Image(systemName: entry.subsystem.systemImage)
                .font(.system(size: 16, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(iconTint)
        }
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }

    private var topMetaLine: some View {
        DiagnosticInlineFlowLayout(horizontalSpacing: 6, verticalSpacing: 3) {
            HStack(spacing: 4) {
                Circle()
                    .fill(entry.level.iosTint)
                    .frame(width: 7.5, height: 7.5)
                Text(entry.level.localizedTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(entry.level.iosTint)
            }

            Text(verbatim: entry.formattedByteCount)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Color(uiColor: .secondaryLabel))

            HStack(spacing: 4) {
                Text(verbatim: entry.subsystem.badgeLetter)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                    .frame(width: 14, height: 14)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08),
                        in: RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    )

                Text(verbatim: metadataContextText)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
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
        HStack(spacing: 7) {
            Text(verbatim: entry.sourceTag)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tagForeground)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    tagBackground,
                    in: RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                )

            Text(verbatim: entry.sequenceAndTimeText)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Color(uiColor: .tertiaryLabel))
        }
        .padding(.top, 1)
    }

    private var tagForeground: Color {
        switch entry.level {
        case .error: .red
        case .warning: .orange
        case .info, .debug: Color(uiColor: .secondaryLabel)
        }
    }

    private var tagBackground: Color {
        switch entry.level {
        case .error: Color.red.opacity(colorScheme == .dark ? 0.2 : 0.12)
        case .warning: Color.orange.opacity(colorScheme == .dark ? 0.2 : 0.13)
        case .info, .debug: Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.08)
        }
    }
}

private struct DiagnosticRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                configuration.isPressed
                    ? Color.primary.opacity(0.06)
                    : Color.clear
            )
    }
}

// MARK: - Detail View

private struct DiagnosticLogDetailView: View {
    let entry: DiagnosticLogEntry
    let source: DiagnosticLogSource
    let onFilterLevel: (DiagnosticLogEntry.Level) -> Void
    let onFilterSubsystem: (DiagnosticLogEntry.Subsystem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedKind: CopiedKind?

    private enum CopiedKind: Equatable {
        case message
        case raw
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(entry.level.iosTint.opacity(colorScheme == .dark ? 0.2 : 0.12))
                            Image(systemName: entry.subsystem.systemImage)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(entry.level.iosTint)
                        }
                        .frame(width: 38, height: 38)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(entry.level.iosTint)
                                    .frame(width: 7.5, height: 7.5)
                                Text(entry.level.localizedTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(entry.level.iosTint)
                                Text(verbatim: entry.sourceTag)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        Color.primary.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    )
                            }
                            Text(verbatim: entry.fullTimestampString ?? entry.sequenceAndTimeText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(verbatim: entry.headline)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }

            Section("Metadata") {
                metadataRow("Line", value: "#\(entry.sequence)")
                metadataRow("Level", value: entry.level.localizedTitle)
                metadataRow("Module", value: entry.subsystem.localizedTitle)
                metadataRow("Stream", value: entry.stream.localizedTitle)
                if let context = entry.contextLabel, !context.isEmpty {
                    metadataRow("Context", value: context)
                }
                if let ts = entry.fullTimestampString {
                    metadataRow("Timestamp", value: ts)
                }
                metadataRow("Size", value: entry.formattedByteCount)
                metadataRow("Session", value: source.localizedFullTitle)
            }

            Section("Raw Entry") {
                Text(verbatim: entry.rawLine)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
            }

            Section("Actions") {
                Button {
                    UIPasteboard.general.string = entry.headline
                    HapticsPreference.impact()
                    copiedKind = .message
                } label: {
                    Label(
                        copiedKind == .message ? String(localized: "Copied") : String(localized: "Copy Message"),
                        systemImage: copiedKind == .message ? "checkmark.circle.fill" : "doc.on.doc"
                    )
                }

                Button {
                    UIPasteboard.general.string = entry.rawLine
                    HapticsPreference.impact()
                    copiedKind = .raw
                } label: {
                    Label(
                        copiedKind == .raw ? String(localized: "Copied") : String(localized: "Copy Raw Line"),
                        systemImage: copiedKind == .raw ? "checkmark.circle.fill" : "curlybraces"
                    )
                }

                ShareLink(item: entry.rawLine) {
                    Label(String(localized: "Share Entry"), systemImage: "square.and.arrow.up")
                }

                Button {
                    onFilterSubsystem(entry.subsystem)
                    dismiss()
                } label: {
                    Label(
                        String(localized: "Filter by \(entry.subsystem.localizedTitle)"),
                        systemImage: entry.subsystem.systemImage
                    )
                }

                Button {
                    onFilterLevel(entry.level)
                    dismiss()
                } label: {
                    Label(
                        String(localized: "Filter by \(entry.level.localizedTitle)"),
                        systemImage: "line.3.horizontal.decrease.circle"
                    )
                }
            }
        }
        .listStyle(.insetGrouped)
        .appleGroupedBackground()
        .navigationTitle("#\(entry.sequence)")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: copiedKind) {
            guard copiedKind != nil else { return }
            try? await Task.sleep(for: .seconds(1.4))
            copiedKind = nil
        }
    }

    private func metadataRow(_ title: LocalizedStringKey, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(verbatim: value)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Wrapping Inline Flow Layout (Zero Truncation)

private struct DiagnosticInlineFlowLayout: Layout {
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

// MARK: - Level Colors

private extension DiagnosticLogEntry.Level {
    var iosTint: Color {
        switch self {
        case .error: Color(uiColor: .systemRed)
        case .warning: Color(uiColor: .systemOrange)
        case .info: Color(uiColor: .systemGreen)
        case .debug: Color(uiColor: .secondaryLabel)
        }
    }
}
