//
//  AssistantIOSHistoryView.swift
//  AssistantUI
//
//  iOS/iPadOS conversation history browser grouped into date buckets with live
//  search, isolated per-card sections (preventing iOS 26+ grouped swipe overlap),
//  swipe actions (Pin, Delete), duplicate, compress, markdown share/copy, and
//  Erase All confirmation.
//

import AssistantKit
import SwiftUI

#if os(iOS)

    public struct AssistantIOSHistoryView<MetadataBadges: View>: View {
        @Environment(\.dismiss) private var dismiss
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Bindable var assistant: AssistantManager
        let showsMetadataRow: (AssistantConversation) -> Bool
        let metadataBadges: (AssistantConversation) -> MetadataBadges

        @State private var searchQuery = ""
        @State private var matchingIDs: Set<UUID>?
        @State private var renameTarget: AssistantConversation?
        @State private var confirmEraseAll = false
        @State private var disintegration = AssistantDisintegrationController()

        public init(
            assistant: AssistantManager,
            showsMetadataRow: @escaping (AssistantConversation) -> Bool = { _ in true },
            @ViewBuilder metadataBadges: @escaping (AssistantConversation) -> MetadataBadges
        ) {
            self.assistant = assistant
            self.showsMetadataRow = showsMetadataRow
            self.metadataBadges = metadataBadges
        }

        public var body: some View {
            let currentSections = AssistantHistoryGrouping.sections(
                for: assistant.conversations,
                searchMatchingIDs: matchingIDs
            )

            NavigationStack {
                Group {
                    if currentSections.isEmpty {
                        emptyStateView
                    } else {
                        historyList(sections: currentSections)
                    }
                }
                .assistantDisintegrationHost(
                    disintegration,
                    toastAlignment: .bottom,
                    toastBottomPadding: 14
                )
                .searchable(
                    text: $searchQuery,
                    prompt: Text(String(localized: "Search titles and messages", bundle: .module))
                )
                .navigationTitle(String(localized: "Conversations", bundle: .module))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Done", bundle: .module)) {
                            dismiss()
                        }
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button {
                            AssistantHaptics.play(.selection, strength: assistant.hapticStrength)
                            assistant.createNewConversation()
                            dismiss()
                        } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .accessibilityLabel(String(localized: "New Conversation", bundle: .module))

                        Menu {
                            Button(role: .destructive) {
                                confirmEraseAll = true
                            } label: {
                                Label(String(localized: "Erase All History", bundle: .module), systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel(String(localized: "More", bundle: .module))
                    }
                }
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
                .sheet(item: $renameTarget) { conv in
                    AssistantIOSRenameSheet(assistant: assistant, conversation: conv)
                }
                .confirmationDialog(
                    String(localized: "Erase All Conversations?", bundle: .module),
                    isPresented: $confirmEraseAll,
                    titleVisibility: .visible
                ) {
                    Button(String(localized: "Erase All", bundle: .module), role: .destructive) {
                        eraseAllWithDisintegration(sections: currentSections)
                    }
                    Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
                } message: {
                    Text(String(localized: "This permanently deletes all conversations and message history.", bundle: .module))
                }
            }
            .assistantHapticStrength(assistant.hapticStrength)
        }

        // MARK: - Empty State

        @ViewBuilder
        private var emptyStateView: some View {
            if !searchQuery.allSatisfy(\.isWhitespace) {
                ContentUnavailableView.search(text: searchQuery)
            } else {
                ContentUnavailableView {
                    Label(
                        String(localized: "No Conversations", bundle: .module),
                        systemImage: "bubble.left.and.bubble.right"
                    )
                } description: {
                    Text(String(localized: "Start a new conversation to chat with your AI assistant.", bundle: .module))
                } actions: {
                    Button(String(localized: "New Conversation", bundle: .module)) {
                        assistant.createNewConversation()
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }

        // MARK: - Isolated Per-Card List

        /// Renders each conversation in its own structurally identical `Section` so every
        /// card has independent rounded bounds, zero swipe overlap on iOS 26/27, and smooth
        /// upward slide animations when the first item of a bucket is deleted.
        private func historyList(sections: [AssistantHistorySection]) -> some View {
            List {
                ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIndex, section in
                    Section {
                        Text(section.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: sectionIndex > 0 ? 10 : 2, leading: 6, bottom: 0, trailing: 6))
                            .listRowSeparator(.hidden)
                    }

                    ForEach(section.items) { conv in
                        Section {
                            row(for: conv)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(10)
            .environment(\.defaultMinListRowHeight, 10)
        }

        // MARK: - Conversation Card Row

        private func row(for conv: AssistantConversation) -> some View {
            let isSelected = conv.id == assistant.activeConversationID
            let isExecuting = assistant.executingConversationIDs.contains(conv.id)
            let hasApproval = assistant.hasPendingApproval(for: conv.id)
            let preview = AssistantIOSHistoryFormatting.cleanedPreview(conv.lastMessagePreview)
            let hasCustomBadges = MetadataBadges.self != EmptyView.self && showsMetadataRow(conv)

            let isDeleting = disintegration.isDeleting(conv.id)

            return Button {
                AssistantHaptics.play(.selection, strength: assistant.hapticStrength)
                assistant.selectConversation(conv.id)
                dismiss()
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Text(conv.icon.isEmpty ? "💬" : conv.icon)
                        .font(.title3)
                        .frame(width: 36, height: 36)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(conv.title)
                                .font(.subheadline.weight(isSelected ? .bold : .semibold))
                                .foregroundStyle(isSelected ? Color.accentColor : .primary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)

                            Spacer(minLength: 4)

                            trailingStatus(
                                updatedAt: conv.updatedAt,
                                isExecuting: isExecuting,
                                hasApproval: hasApproval
                            )
                            .fixedSize()
                            .layoutPriority(1)
                        }

                        if !preview.isEmpty {
                            Text(preview)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                        } else {
                            Text(String(localized: "Empty conversation", bundle: .module))
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }

                        if hasCustomBadges || conv.messageCount > 0 || conv.isPinned {
                            HStack(spacing: 6) {
                                metadataBadges(conv)

                                if conv.messageCount > 0 {
                                    HStack(spacing: 3) {
                                        Image(systemName: "bubble.left")
                                            .font(.system(size: 9, weight: .medium))
                                        Text("\(conv.messageCount)")
                                            .font(.caption2.monospacedDigit())
                                    }
                                    .foregroundStyle(.tertiary)
                                }

                                if conv.isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.orange)
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .assistantDisintegrationTarget(id: conv.id, controller: disintegration)
            .listRowBackground(isDeleting ? Color.clear : nil)
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button {
                    AssistantHaptics.play(.lightTap, strength: assistant.hapticStrength)
                    withAnimation(.snappy(duration: 0.25)) {
                        assistant.togglePin(conv.id)
                    }
                } label: {
                    Label(
                        conv.isPinned
                            ? String(localized: "Unpin", bundle: .module)
                            : String(localized: "Pin", bundle: .module),
                        systemImage: conv.isPinned ? "pin.slash" : "pin"
                    )
                }
                .tint(.orange)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                // Omit `role: .destructive` and apply `.tint(.red)` explicitly:
                // (1) prevents ancestor `.tint(...)` from recoloring the pill on iOS 26/27;
                // (2) avoids UIKit swipe-removal conflicts when deleting the last conversation
                //     immediately inserts a fresh placeholder conversation or runs particle snap.
                Button {
                    deleteWithDisintegration(conv.id)
                } label: {
                    Label(String(localized: "Delete", bundle: .module), systemImage: "trash")
                }
                .tint(.red)
            }
            .contextMenu {
                Button {
                    withAnimation(.snappy(duration: 0.25)) {
                        assistant.togglePin(conv.id)
                    }
                } label: {
                    Label(
                        conv.isPinned
                            ? String(localized: "Unpin", bundle: .module)
                            : String(localized: "Pin", bundle: .module),
                        systemImage: conv.isPinned ? "pin.slash" : "pin"
                    )
                }

                Button {
                    renameTarget = conv
                } label: {
                    Label(String(localized: "Rename…", bundle: .module), systemImage: "pencil")
                }

                Button {
                    assistant.duplicateConversation(conv.id)
                    dismiss()
                } label: {
                    Label(String(localized: "Duplicate", bundle: .module), systemImage: "plus.square.on.square")
                }

                if conv.messageCount > 0 {
                    Button {
                        assistant.compressConversation(conv.id)
                        dismiss()
                    } label: {
                        Label(String(localized: "Compress into New Chat", bundle: .module), systemImage: "arrow.down.right.and.arrow.up.left")
                    }

                    ShareLink(
                        item: AssistantMarkdownTransferable(
                            assistant: assistant,
                            conversationID: conv.id,
                            title: conv.title
                        ),
                        preview: SharePreview(conv.title)
                    ) {
                        Label(String(localized: "Export Markdown", bundle: .module), systemImage: "square.and.arrow.up")
                    }

                    Button {
                        let targetID = conv.id
                        let strength = assistant.hapticStrength
                        Task { @MainActor in
                            let md = await assistant.exportMarkdownAsync(for: targetID)
                            AssistantPasteboard.copy(md)
                            AssistantHaptics.play(.success, strength: strength)
                        }
                    } label: {
                        Label(String(localized: "Copy as Markdown", bundle: .module), systemImage: "doc.on.doc")
                    }
                }

                Divider()

                Button(role: .destructive) {
                    deleteWithDisintegration(conv.id)
                } label: {
                    Label(String(localized: "Delete", bundle: .module), systemImage: "trash")
                }
            }
        }

        private func deleteWithDisintegration(_ id: UUID) {
            disintegration.disintegrate(
                id: id,
                reduceMotion: reduceMotion,
                toast: String(localized: "Conversation deleted", bundle: .module)
            ) {
                assistant.deleteConversation(id)
            }
        }

        private func eraseAllWithDisintegration(sections: [AssistantHistorySection]) {
            let visibleIDs = sections.flatMap { $0.items.map(\.id) }
            disintegration.disintegrateMultiple(
                ids: visibleIDs,
                reduceMotion: reduceMotion,
                toast: String(localized: "All conversations erased", bundle: .module),
                commitDelay: 0.46,
                stagger: 0.04
            ) {
                assistant.eraseAllConversations()
            }
        }

        @ViewBuilder
        private func trailingStatus(updatedAt: Date, isExecuting: Bool, hasApproval: Bool) -> some View {
            if hasApproval {
                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.circle.fill")
                    Text(String(localized: "Approval", bundle: .module))
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
            } else if isExecuting {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Text(AssistantIOSHistoryFormatting.relativeTimestamp(for: updatedAt))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    public extension AssistantIOSHistoryView where MetadataBadges == EmptyView {
        init(assistant: AssistantManager) {
            self.init(assistant: assistant, showsMetadataRow: { _ in false }) { _ in EmptyView() }
        }
    }

    @MainActor
    private enum AssistantIOSHistoryFormatting {
        private static let relativeDateFormatter: RelativeDateTimeFormatter = {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .abbreviated
            return formatter
        }()

        private static let fenceRegex = try? NSRegularExpression(pattern: #"```[a-zA-Z0-9_-]*\s*"#)
        private static let headingRegex = try? NSRegularExpression(pattern: #"(?m)^#{1,6}\s+"#)
        private static let whitespaceRegex = try? NSRegularExpression(pattern: #"\s+"#)

        static func relativeTimestamp(for date: Date) -> String {
            let now = Date()
            let delta = now.timeIntervalSince(date)
            if delta < 45 {
                return relativeDateFormatter.localizedString(fromTimeInterval: 0)
            }
            return relativeDateFormatter.localizedString(for: date, relativeTo: now)
        }

        static func cleanedPreview(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return "" }
            var cleaned = trimmed
            if cleaned.contains("```"), let regex = fenceRegex {
                let range = NSRange(cleaned.startIndex ..< cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
                    .replacingOccurrences(of: "```", with: "")
            }
            if cleaned.contains("#"), let regex = headingRegex {
                let range = NSRange(cleaned.startIndex ..< cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
            }
            if cleaned.contains("**") {
                cleaned = cleaned.replacingOccurrences(of: "**", with: "")
            }
            if cleaned.contains("__") {
                cleaned = cleaned.replacingOccurrences(of: "__", with: "")
            }
            if let regex = whitespaceRegex {
                let range = NSRange(cleaned.startIndex ..< cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: " ")
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty {
                cleaned = trimmed
            }
            return cleaned
        }
    }

    public struct AssistantIOSRenameSheet: View {
        @Environment(\.dismiss) private var dismiss
        let assistant: AssistantManager
        let conversation: AssistantConversation

        @State private var title: String
        @State private var icon: String

        private static let quickEmojis = ["💬", "🖥️", "🩺", "🐳", "🔒", "💾", "🌐", "⚡️", "🛠️", "📊", "🗜️", "🔥"]

        public init(assistant: AssistantManager, conversation: AssistantConversation) {
            self.assistant = assistant
            self.conversation = conversation
            _title = State(initialValue: conversation.title)
            _icon = State(initialValue: conversation.icon.isEmpty ? "💬" : conversation.icon)
        }

        public var body: some View {
            NavigationStack {
                Form {
                    Section(String(localized: "Title", bundle: .module)) {
                        TextField(String(localized: "Conversation Title", bundle: .module), text: $title)
                    }

                    Section(String(localized: "Icon", bundle: .module)) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 42), spacing: 8)], spacing: 8) {
                            ForEach(Self.quickEmojis, id: \.self) { emoji in
                                Button {
                                    icon = emoji
                                } label: {
                                    Text(emoji)
                                        .font(.title3)
                                        .frame(width: 40, height: 40)
                                        .background(
                                            icon == emoji ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(icon == emoji ? Color.accentColor : .clear, lineWidth: 1.5)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .navigationTitle(String(localized: "Rename Conversation", bundle: .module))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Save", bundle: .module)) {
                            assistant.renameConversation(conversation.id, title: title, icon: icon)
                            dismiss()
                        }
                        .fontWeight(.semibold)
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }
#endif
