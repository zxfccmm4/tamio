//
//  AssistantMacSkillsSheet.swift
//  AssistantUI
//
//  Card-based macOS Skills (SKILL.md) manager with sunken search bar,
//  collapsible URL/File/New Skill importer drawer, horizontal category filter
//  pills with counts, pin-to-chat toggles, inline instructions inspection, and
//  one-click execution.
//

import AssistantKit
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
    import AppKit

    public struct AssistantMacSkillsSheet: View {
        @Environment(\.dismiss) private var dismiss
        @Environment(\.assistantTheme) private var theme
        @Bindable var assistant: AssistantManager

        @State private var search = ""
        @State private var selectedCategoryID: String?
        @State private var showImporter = false
        @State private var showCreateSkill = false
        @State private var inspectingSkill: AssistantSkill?
        @State private var importURL = ""
        @State private var isImportingURL = false
        @State private var importStatus: String?
        @State private var importTask: Task<Void, Never>?

        public init(assistant: AssistantManager) {
            self.assistant = assistant
        }

        private var store: AssistantSkillStore { assistant.skillStore }

        private var filteredSkills: [AssistantSkill] {
            let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return store.skills.filter { skill in
                if let cat = selectedCategoryID, skill.category != cat { return false }
                if q.isEmpty { return true }
                return skill.name.lowercased().contains(q)
                    || skill.description.lowercased().contains(q)
                    || skill.id.lowercased().contains(q)
            }
        }

        public var body: some View {
            let visibleSkills = filteredSkills
            let categoryCounts: [String: Int] = {
                var counts: [String: Int] = [:]
                for skill in store.skills {
                    counts[skill.category, default: 0] += 1
                }
                return counts
            }()

            VStack(spacing: 0) {
                // Sheet title bar
                HStack {
                    Text(String(localized: "Assistant Skills", bundle: .module))
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Button {
                        showCreateSkill = true
                    } label: {
                        Label(String(localized: "New Skill…", bundle: .module), systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)

                AssistantHairline()

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.tertiary)
                            TextField(String(localized: "Search skills…", bundle: .module), text: $search)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13))
                            if !search.isEmpty {
                                Button { search = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(theme.secondarySurfaceColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(theme.borderColor, lineWidth: 0.5)
                        )

                        Button {
                            withAnimation(.snappy(duration: 0.22)) {
                                showImporter.toggle()
                            }
                        } label: {
                            Label(
                                String(localized: "Import SKILL.md", bundle: .module),
                                systemImage: showImporter ? "chevron.up" : "square.and.arrow.down"
                            )
                        }
                        .buttonStyle(.bordered)
                    }

                    if showImporter {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                TextField(String(localized: "GitHub or raw SKILL.md URL…", bundle: .module), text: $importURL)
                                    .textFieldStyle(.roundedBorder)
                                Button {
                                    importFromURL()
                                } label: {
                                    if isImportingURL {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Text(String(localized: "Import URL", bundle: .module))
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(importURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isImportingURL)

                                Button(String(localized: "Import File…", bundle: .module)) {
                                    importFromFile()
                                }
                                .buttonStyle(.bordered)
                            }

                            if let importStatus {
                                Text(importStatus)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(10)
                        .background(theme.secondarySurfaceColor.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(theme.borderColor, lineWidth: 0.5)
                        )
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    if store.categories.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                categoryChip(
                                    title: String(localized: "All (\(store.skills.count))", bundle: .module),
                                    icon: "square.grid.2x2",
                                    selected: selectedCategoryID == nil
                                ) {
                                    selectedCategoryID = nil
                                }

                                ForEach(store.categories) { cat in
                                    let count = categoryCounts[cat.id] ?? 0
                                    if count > 0 {
                                        categoryChip(
                                            title: "\(cat.displayName) (\(count))",
                                            icon: cat.systemImage,
                                            selected: selectedCategoryID == cat.id
                                        ) {
                                            selectedCategoryID = cat.id
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                AssistantHairline()

                if visibleSkills.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "wand.and.stars")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(String(localized: "No Skills Available", bundle: .module))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 9) {
                            ForEach(visibleSkills) { skill in
                                skillCard(skill)
                            }
                        }
                        .padding(16)
                    }
                }

                AssistantHairline()

                HStack {
                    Text(String(localized: "\(store.enabledSkills.count) enabled · \(assistant.pinnedSkillIDs.count) pinned to chat", bundle: .module))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(String(localized: "Done", bundle: .module)) {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .frame(width: 680, height: 570)
            .sheet(isPresented: $showCreateSkill) {
                AssistantMacNewSkillSheet(store: store)
            }
            .sheet(item: $inspectingSkill) { skill in
                AssistantMacSkillDetailSheet(skill: skill, store: store, assistant: assistant) {
                    inspectingSkill = nil
                    assistant.activeSession.send(skill.effectiveRunPrompt)
                    dismiss()
                }
            }
            .onDisappear {
                importTask?.cancel()
                importTask = nil
            }
        }

        private func categoryChip(title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
            Button {
                withAnimation(.snappy(duration: 0.18)) { action() }
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                    Text(title)
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(selected ? theme.accentColor : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    selected ? theme.accentFill : Color.primary.opacity(0.05),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(selected ? theme.accentColor.opacity(0.32) : Color.clear, lineWidth: 0.6)
                )
            }
            .buttonStyle(.plain)
        }

        private func skillCard(_ skill: AssistantSkill) -> some View {
            let isPinned = assistant.pinnedSkillIDs.contains(skill.id)
            let cat = store.categoryDescriptor(for: skill.category)
            return HStack(alignment: .center, spacing: 12) {
                Image(systemName: cat.systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(skill.isEnabled ? theme.accentColor : .secondary.opacity(0.6))
                    .frame(width: 32, height: 32)
                    .background(
                        (skill.isEnabled ? theme.accentColor : Color.primary).opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )

                Button {
                    inspectingSkill = skill
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(skill.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(skill.isEnabled ? .primary : .secondary)

                            if !skill.isBuiltIn {
                                Text(String(localized: "Custom", bundle: .module))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.purple.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.purple)
                            }

                            if isPinned {
                                Text(String(localized: "Pinned", bundle: .module))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Color.orange.opacity(0.14), in: Capsule())
                                    .foregroundStyle(.orange)
                            }
                        }

                        Text(skill.description)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 6) {
                    Toggle("", isOn: Binding(
                        get: { skill.isEnabled },
                        set: { _ in store.toggleEnabled(id: skill.id) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Button {
                        assistant.togglePinnedSkill(skill.id)
                    } label: {
                        Image(systemName: isPinned ? "pin.fill" : "pin")
                            .foregroundStyle(isPinned ? .orange : .secondary)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(isPinned
                        ? String(localized: "Unpin from Chat", bundle: .module)
                        : String(localized: "Pin to Active Chat", bundle: .module))

                    Button(String(localized: "Run", bundle: .module)) {
                        assistant.activeSession.send(skill.effectiveRunPrompt)
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!assistant.isReadyToChat || !skill.isEnabled)

                    if !skill.isBuiltIn {
                        Button(role: .destructive) {
                            store.deleteSkill(id: skill.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(String(localized: "Delete", bundle: .module))
                    }
                }
            }
            .padding(12)
            .background(AssistantCardBackground(radius: 13))
            .opacity(skill.isEnabled ? 1 : 0.72)
        }

        private func importFromFile() {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText, .plainText]
            panel.allowsMultipleSelection = false
            let handleSelection: (NSApplication.ModalResponse) -> Void = { response in
                guard response == .OK, let url = panel.url else { return }
                importTask?.cancel()
                importTask = Task { @MainActor in
                    do {
                        let text = try await Task.detached(priority: .userInitiated) {
                            try String(contentsOf: url, encoding: .utf8)
                        }.value
                        guard !Task.isCancelled else { return }
                        let skill = store.importFromMarkdown(text, sourceURL: url.lastPathComponent)
                        importStatus = String(localized: "Imported skill \"\(skill.name)\".", bundle: .module)
                    } catch {
                        if !Task.isCancelled {
                            importStatus = error.localizedDescription
                        }
                    }
                }
            }
            if let window = NSApp.keyWindow ?? NSApp.mainWindow {
                panel.beginSheetModal(for: window, completionHandler: handleSelection)
            } else {
                panel.begin(completionHandler: handleSelection)
            }
        }

        private func importFromURL() {
            let raw = importURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return }
            importTask?.cancel()
            isImportingURL = true
            importStatus = nil
            importTask = Task {
                do {
                    let skill = try await store.importFromURL(raw)
                    guard !Task.isCancelled else { return }
                    importURL = ""
                    importStatus = String(localized: "Imported skill \"\(skill.name)\".", bundle: .module)
                } catch {
                    if !Task.isCancelled {
                        importStatus = error.localizedDescription
                    }
                }
                isImportingURL = false
            }
        }
    }

    private struct AssistantMacSkillDetailSheet: View {
        @Environment(\.dismiss) private var dismiss
        let skill: AssistantSkill
        let store: AssistantSkillStore
        @Bindable var assistant: AssistantManager
        let onRun: () -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(skill.name)
                            .font(.title3.weight(.semibold))
                        Text(skill.description)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button(String(localized: "Done", bundle: .module)) { dismiss() }
                        .buttonStyle(.bordered)
                }

                ScrollView {
                    Text(skill.instructions)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                HStack {
                    let isPinned = assistant.pinnedSkillIDs.contains(skill.id)
                    Button {
                        assistant.togglePinnedSkill(skill.id)
                    } label: {
                        Label(
                            isPinned ? String(localized: "Pinned to Chat", bundle: .module) : String(localized: "Pin to Active Chat", bundle: .module),
                            systemImage: isPinned ? "pin.fill" : "pin"
                        )
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button(action: onRun) {
                        Label(String(localized: "Run Now", bundle: .module), systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!assistant.isReadyToChat || !skill.isEnabled)
                }
            }
            .padding(18)
            .frame(width: 560, height: 440)
        }
    }

    private struct AssistantMacNewSkillSheet: View {
        @Environment(\.dismiss) private var dismiss
        let store: AssistantSkillStore

        @State private var name = ""
        @State private var description = ""
        @State private var instructions = ""

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                Text(String(localized: "New Skill", bundle: .module))
                    .font(.headline)

                TextField(String(localized: "Name", bundle: .module), text: $name)
                    .textFieldStyle(.roundedBorder)
                TextField(String(localized: "Description", bundle: .module), text: $description)
                    .textFieldStyle(.roundedBorder)

                TextEditor(text: $instructions)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 160)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )

                HStack {
                    Spacer()
                    Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                    Button(String(localized: "Create", bundle: .module)) {
                        let skill = AssistantSkill(
                            id: SkillMDParser.slugify(name),
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
                            category: store.categories.first?.id ?? "general",
                            instructions: instructions.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        store.addSkill(skill)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(18)
            .frame(width: 460)
        }
    }
#endif
