//
//  AssistantMacSidebar.swift
//  AssistantUI
//
//  Floating frosted-glass macOS conversation history rail with debounced
//  full-text search, All / Pinned filter chips, 2-line preview cards with
//  animated selection accent indicator, relative timestamps, live pulsing
//  running / approval badges, hover quick Pin & Delete actions, Metal
//  disintegration FX, and a hover-revealed resize handle with double-click reset.
//

import AssistantKit
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
    import AppKit

    public struct AssistantMacSidebar: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.assistantTheme) private var theme

        @Bindable var assistant: AssistantManager
        @Binding var selectedTab: AssistantSidebarTab
        let onNewChat: () -> Void
        let onOpenProviders: () -> Void
        let onOpenSkills: () -> Void
        let showsFooterBar: Bool
        var searchFocusTrigger: UUID?

        @State private var searchQuery = ""
        @State private var matchingIDs: Set<UUID>?
        @State private var pinnedOnly = false
        @State private var renameTarget: AssistantConversation?
        @State private var renameTitle = ""
        @State private var renameIcon = ""
        @State private var confirmEraseAll = false
        @State private var disintegration = AssistantDisintegrationController()
        @FocusState private var searchFieldFocused: Bool

        public enum AssistantSidebarTab: String, CaseIterable {
            case conversations
        }

        public init(
            assistant: AssistantManager,
            selectedTab: Binding<AssistantSidebarTab> = .constant(.conversations),
            showsFooterBar: Bool = true,
            searchFocusTrigger: UUID? = nil,
            onNewChat: @escaping () -> Void,
            onOpenProviders: @escaping () -> Void,
            onOpenSkills: @escaping () -> Void
        ) {
            self.assistant = assistant
            _selectedTab = selectedTab
            self.showsFooterBar = showsFooterBar
            self.searchFocusTrigger = searchFocusTrigger
            self.onNewChat = onNewChat
            self.onOpenProviders = onOpenProviders
            self.onOpenSkills = onOpenSkills
        }

        private var hasPinnedConversations: Bool {
            assistant.conversations.contains(where: \.isPinned)
        }

        private func computeVisibleSections() -> (hasPinned: Bool, sections: [AssistantHistorySection]) {
            let all = assistant.conversations
            var hasPinned = false
            let filterBySearch = !searchQuery.allSatisfy(\.isWhitespace) && matchingIDs != nil
            var visible: [AssistantConversation] = []
            visible.reserveCapacity(all.count)
            for conv in all {
                if conv.isPinned { hasPinned = true }
                if filterBySearch, let matchingIDs, !matchingIDs.contains(conv.id) { continue }
                if pinnedOnly, !conv.isPinned { continue }
                visible.append(conv)
            }
            return (hasPinned, AssistantHistoryGrouping.sections(for: visible))
        }

        public var body: some View {
            let state = computeVisibleSections()
            let hasPinned = state.hasPinned
            let currentSections = state.sections

            VStack(spacing: 0) {
                sidebarHeader
                searchBar(hasPinned: hasPinned)

                if hasPinned {
                    filterBar
                }

                AssistantHairline()

                if currentSections.isEmpty {
                    emptyListState
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(currentSections) { section in
                                VStack(alignment: .leading, spacing: 3) {
                                    AssistantCapsLabel(section.title, color: .secondary.opacity(0.75))
                                        .padding(.horizontal, 10)
                                        .padding(.top, 2)

                                    ForEach(section.items) { conv in
                                        AssistantMacConversationRow(
                                            conversation: conv,
                                            isSelected: conv.id == assistant.activeConversationID,
                                            isRunning: assistant.executingConversationIDs.contains(conv.id),
                                            needsApproval: assistant.hasPendingApproval(for: conv.id),
                                            onSelect: {
                                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                                                    assistant.selectConversation(conv.id)
                                                }
                                            },
                                            onTogglePin: {
                                                withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85)) {
                                                    assistant.togglePin(conv.id)
                                                }
                                            },
                                            onDelete: {
                                                deleteWithDisintegration(conv.id)
                                            }
                                        )
                                        .assistantDisintegrationTarget(id: conv.id, controller: disintegration)
                                        .contextMenu {
                                            contextMenuItems(for: conv)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 10)
                    }
                    .assistantDisintegrationHost(
                        disintegration,
                        toastAlignment: .bottom,
                        toastBottomPadding: 12
                    )
                }

                if showsFooterBar {
                    AssistantHairline()
                    footerBar
                }
            }
            .assistantCardChrome(radius: 18)
            .task(id: searchQuery) {
                let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    matchingIDs = nil
                    return
                }
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                let matches = await assistant.searchConversationIDs(query: trimmed)
                guard !Task.isCancelled else { return }
                matchingIDs = matches
            }
            .onChange(of: hasPinned) { _, nextPinned in
                if !nextPinned { pinnedOnly = false }
            }
            .sheet(item: $renameTarget) { conv in
                renameSheet(conv)
            }
            .confirmationDialog(
                String(localized: "Erase All Conversations?", bundle: .module),
                isPresented: $confirmEraseAll,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Erase All", bundle: .module), role: .destructive) {
                    let ids = currentSections.flatMap { $0.items.map(\.id) }
                    disintegration.disintegrateMultiple(
                        ids: ids,
                        reduceMotion: reduceMotion,
                        toast: String(localized: "All conversations erased", bundle: .module)
                    ) {
                        assistant.eraseAllConversations()
                    }
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: {
                Text(String(localized: "This permanently deletes all conversations and message history.", bundle: .module))
            }
        }

        private var sidebarHeader: some View {
            HStack(spacing: 8) {
                Text(String(localized: "Chats", bundle: .module))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)

                Text("\(assistant.conversations.count)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())

                Spacer()

                Button(action: onNewChat) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 24)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(String(localized: "New Conversation", bundle: .module))
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)
        }

        private func searchBar(hasPinned: Bool) -> some View {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                TextField(String(localized: "Search conversations…", bundle: .module), text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFieldFocused)
                    .onChange(of: searchFocusTrigger) { _, next in
                        if next != nil {
                            searchFieldFocused = true
                        }
                    }
                if !searchQuery.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            searchQuery = ""
                            matchingIDs = nil
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(theme.secondarySurfaceColor.opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(theme.borderColor, lineWidth: 0.5)
            )
            .padding(.horizontal, 10)
            .padding(.bottom, hasPinned ? 8 : 10)
        }

        private var filterBar: some View {
            HStack(spacing: 6) {
                filterChip(title: String(localized: "All", bundle: .module), active: !pinnedOnly) {
                    pinnedOnly = false
                }
                filterChip(title: String(localized: "Pinned", bundle: .module), icon: "pin.fill", active: pinnedOnly) {
                    pinnedOnly = true
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }

        private func filterChip(title: String, icon: String? = nil, active: Bool, action: @escaping () -> Void) -> some View {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) { action() }
            } label: {
                HStack(spacing: 4) {
                    if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 9, weight: .semibold))
                    }
                    Text(title)
                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                }
                .foregroundStyle(active ? theme.accentColor : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    active ? theme.accentFill : Color.primary.opacity(0.05),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
        }

        private var emptyListState: some View {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: searchQuery.isEmpty ? "pin.slash" : "magnifyingglass")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.tertiary)
                Text(searchQuery.isEmpty
                    ? String(localized: "No pinned chats", bundle: .module)
                    : String(localized: "No matching chats", bundle: .module))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                if !searchQuery.isEmpty || pinnedOnly {
                    Button(String(localized: "Reset Filters", bundle: .module)) {
                        searchQuery = ""
                        matchingIDs = nil
                        pinnedOnly = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(16)
        }

        private var footerBar: some View {
            HStack(spacing: 10) {
                Button(action: onOpenProviders) {
                    Label(String(localized: "Models", bundle: .module), systemImage: "cpu")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)

                Button(action: onOpenSkills) {
                    Label(String(localized: "Skills", bundle: .module), systemImage: "wand.and.stars")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)

                Spacer()

                Menu {
                    Button(role: .destructive) {
                        confirmEraseAll = true
                    } label: {
                        Label(String(localized: "Erase All History…", bundle: .module), systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }

        @ViewBuilder
        private func contextMenuItems(for conv: AssistantConversation) -> some View {
            Button {
                renameTitle = conv.title
                renameIcon = conv.icon
                renameTarget = conv
            } label: {
                Label(String(localized: "Rename…", bundle: .module), systemImage: "pencil")
            }

            Button {
                assistant.togglePin(conv.id)
            } label: {
                Label(
                    conv.isPinned
                        ? String(localized: "Unpin", bundle: .module)
                        : String(localized: "Pin", bundle: .module),
                    systemImage: conv.isPinned ? "pin.slash" : "pin"
                )
            }

            Button {
                _ = assistant.duplicateConversation(conv.id)
            } label: {
                Label(String(localized: "Duplicate", bundle: .module), systemImage: "plus.square.on.square")
            }

            Button {
                assistant.compressConversation(conv.id)
            } label: {
                Label(String(localized: "Compress into New Chat", bundle: .module), systemImage: "arrow.down.right.and.arrow.up.left")
            }

            Button {
                exportMarkdownFile(conv)
            } label: {
                Label(String(localized: "Export Markdown…", bundle: .module), systemImage: "square.and.arrow.up")
            }

            Button {
                let targetID = conv.id
                Task { @MainActor in
                    let md = await assistant.exportMarkdownAsync(for: targetID)
                    AssistantPasteboard.copy(md)
                }
            } label: {
                Label(String(localized: "Copy as Markdown", bundle: .module), systemImage: "doc.on.doc")
            }

            Divider()

            Button(role: .destructive) {
                deleteWithDisintegration(conv.id)
            } label: {
                Label(String(localized: "Delete", bundle: .module), systemImage: "trash")
            }
        }

        private func renameSheet(_ conv: AssistantConversation) -> some View {
            VStack(alignment: .leading, spacing: 14) {
                Text(String(localized: "Rename Conversation", bundle: .module))
                    .font(.headline)

                HStack(spacing: 10) {
                    TextField("💬", text: $renameIcon)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 56)
                    TextField(String(localized: "Conversation Title", bundle: .module), text: $renameTitle)
                        .textFieldStyle(.roundedBorder)
                }

                HStack {
                    Spacer()
                    Button(String(localized: "Cancel", bundle: .module)) {
                        renameTarget = nil
                    }
                    Button(String(localized: "Save", bundle: .module)) {
                        assistant.renameConversation(conv.id, title: renameTitle, icon: renameIcon.isEmpty ? nil : renameIcon)
                        renameTarget = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(renameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(18)
            .frame(width: 380)
        }

        private func exportMarkdownFile(_ conv: AssistantConversation) {
            let convID = conv.id
            let title = conv.title
            Task { @MainActor in
                let md = await assistant.exportMarkdownAsync(for: convID)
                let panel = NSSavePanel()
                let safeTitle = title
                    .replacingOccurrences(of: "/", with: "-")
                    .replacingOccurrences(of: ":", with: "-")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                panel.nameFieldStringValue = "\(safeTitle.isEmpty ? "Conversation" : safeTitle).md"
                panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
                panel.canCreateDirectories = true
                let finish: (NSApplication.ModalResponse) -> Void = { response in
                    guard response == .OK, let url = panel.url else { return }
                    Task.detached(priority: .utility) {
                        try? md.write(to: url, atomically: true, encoding: .utf8)
                    }
                }
                if let window = NSApp.keyWindow ?? NSApp.mainWindow {
                    panel.beginSheetModal(for: window, completionHandler: finish)
                } else {
                    panel.begin(completionHandler: finish)
                }
            }
        }

        private func deleteWithDisintegration(_ id: UUID) {
            disintegration.disintegrate(
                id: id,
                reduceMotion: reduceMotion,
                toast: AssistantDisintegrationController.conversationDeletedToast
            ) {
                assistant.deleteConversation(id)
            }
        }
    }

    // MARK: - Conversation Row

    private struct AssistantMacConversationRow: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.scenePhase) private var scenePhase
        @Environment(\.assistantTheme) private var theme

        let conversation: AssistantConversation
        let isSelected: Bool
        let isRunning: Bool
        let needsApproval: Bool
        let onSelect: () -> Void
        let onTogglePin: () -> Void
        let onDelete: () -> Void

        @State private var isHovered = false
        @State private var runningPulse = false

        private static let relativeFormatter: RelativeDateTimeFormatter = {
            let f = RelativeDateTimeFormatter()
            f.unitsStyle = .abbreviated
            return f
        }()

        private var customEmoji: String? {
            let trimmed = conversation.icon.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "💬" else { return nil }
            return trimmed
        }

        private var previewText: String {
            let raw = conversation.lastMessagePreview
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty { return raw }
            return String(localized: "Empty conversation", bundle: .module)
        }

        private var relativeTime: String {
            let interval = Date().timeIntervalSince(conversation.updatedAt)
            if interval < 60 { return String(localized: "Now", bundle: .module) }
            return Self.relativeFormatter.localizedString(for: conversation.updatedAt, relativeTo: Date())
        }

        var body: some View {
            HStack(alignment: .top, spacing: 7) {
                Capsule()
                    .fill(isSelected ? theme.accentColor : Color.clear)
                    .frame(width: 2.5, height: isSelected ? 26 : 8)
                    .padding(.top, 3)
                    .animation(.spring(response: 0.24, dampingFraction: 0.82), value: isSelected)

                Button(action: onSelect) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .center, spacing: 5) {
                            if conversation.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.orange)
                            }
                            if let emoji = customEmoji {
                                Text(emoji)
                                    .font(.system(size: 11.5))
                            }
                            Text(conversation.title)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.86))
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)

                            Spacer(minLength: 4)

                            if needsApproval {
                                Image(systemName: "checkmark.shield.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.orange)
                            } else if isRunning {
                                let shouldPulse = !reduceMotion && scenePhase == .active
                                Circle()
                                    .fill(theme.accentColor)
                                    .frame(width: 6.5, height: 6.5)
                                    .scaleEffect(shouldPulse && runningPulse ? 1.3 : 0.78)
                                    .opacity(shouldPulse && runningPulse ? 1 : 0.45)
                                    .onAppear { syncRunningPulse(active: shouldPulse) }
                                    .onDisappear { runningPulse = false }
                                    .onChange(of: shouldPulse) { _, active in syncRunningPulse(active: active) }
                            } else if !isHovered {
                                Text(relativeTime)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        HStack(spacing: 5) {
                            if needsApproval {
                                Text(String(localized: "Approval needed", bundle: .module))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.orange)
                            } else if isRunning {
                                Text(String(localized: "Running…", bundle: .module))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(theme.accentColor)
                            } else {
                                Text(previewText)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isHovered, !isRunning {
                    HStack(spacing: 2) {
                        rowActionButton(
                            conversation.isPinned ? "pin.slash" : "pin",
                            help: conversation.isPinned
                                ? String(localized: "Unpin", bundle: .module)
                                : String(localized: "Pin", bundle: .module),
                            action: onTogglePin
                        )
                        rowActionButton(
                            "trash",
                            help: String(localized: "Delete", bundle: .module),
                            action: onDelete
                        )
                    }
                    .padding(.top, 1)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(
                isSelected
                    ? theme.accentFill
                    : (isHovered ? Color.primary.opacity(0.05) : Color.clear),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? theme.accentColor.opacity(0.22) : Color.clear, lineWidth: 0.5)
            )
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.14)) { isHovered = hovering }
            }
        }

        private func rowActionButton(_ systemImage: String, help: String, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Image(systemName: systemImage)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(help)
        }

        private func syncRunningPulse(active: Bool) {
            if active {
                guard !runningPulse else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    runningPulse = true
                }
            } else if runningPulse {
                withAnimation(.default) {
                    runningPulse = false
                }
            }
        }
    }

    // MARK: - Subtle Hover Resize Handle

    private struct SidebarResizeCursorOverlay: NSViewRepresentable {
        final class CursorView: NSView {
            override func resetCursorRects() {
                addCursorRect(bounds, cursor: .resizeLeftRight)
            }
        }

        func makeNSView(context _: Context) -> CursorView {
            CursorView()
        }

        func updateNSView(_ nsView: CursorView, context _: Context) {
            nsView.window?.invalidateCursorRects(for: nsView)
        }
    }

    public struct AssistantSidebarResizeHandle: View {
        @Environment(\.assistantTheme) private var theme

        @Binding var width: CGFloat
        let minWidth: CGFloat
        let maxWidth: CGFloat
        let defaultWidth: CGFloat

        @State private var isHovered = false
        @State private var isDragging = false
        @State private var startWidth: CGFloat?

        public init(
            width: Binding<CGFloat>,
            minWidth: CGFloat = 212,
            maxWidth: CGFloat = 340,
            defaultWidth: CGFloat = 256
        ) {
            _width = width
            self.minWidth = minWidth
            self.maxWidth = maxWidth
            self.defaultWidth = defaultWidth
        }

        public init(
            width: Binding<Double>,
            minWidth: CGFloat = 212,
            maxWidth: CGFloat = 340,
            defaultWidth: CGFloat = 256
        ) {
            _width = Binding(
                get: { CGFloat(width.wrappedValue) },
                set: { width.wrappedValue = Double($0) }
            )
            self.minWidth = minWidth
            self.maxWidth = maxWidth
            self.defaultWidth = defaultWidth
        }

        public var body: some View {
            ZStack {
                SidebarResizeCursorOverlay()
                Capsule()
                    .fill(isDragging ? theme.accentColor : (isHovered ? Color.primary.opacity(0.28) : Color.clear))
                    .frame(width: isDragging || isHovered ? 3 : 2, height: isDragging || isHovered ? 44 : 24)
                    .animation(.easeOut(duration: 0.14), value: isHovered || isDragging)
            }
            .frame(width: 10)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovered = hovering
            }
            .onDisappear {
                isHovered = false
                isDragging = false
            }
            .onTapGesture(count: 2) {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    width = defaultWidth
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if startWidth == nil {
                            startWidth = width
                            isDragging = true
                            NSCursor.resizeLeftRight.set()
                        }
                        let proposed = (startWidth ?? width) + value.translation.width
                        width = min(maxWidth, max(minWidth, proposed))
                    }
                    .onEnded { _ in
                        startWidth = nil
                        isDragging = false
                        NSCursor.arrow.set()
                    }
            )
            .help(String(localized: "Drag to resize · Double-click to reset", bundle: .module))
        }
    }
#endif
