//
//  AssistantIOSSkillsView.swift
//  AssistantUI
//
//  iOS/iPadOS Skills (SKILL.md) management, import, and runbook inspection views.
//

import AssistantKit
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
    import UIKit

    // MARK: - iOS Skills Management

    public struct AssistantIOSSkillsView: View {
        @Environment(\.dismiss) private var dismiss
        @Environment(\.assistantTheme) private var theme
        @Bindable var assistant: AssistantManager
        var showsDoneButton: Bool
        var onRunSkill: ((AssistantSkill) -> Void)?

        @State private var searchQuery = ""
        @State private var selectedCategoryID: String?
        @State private var showImportSheet = false
        @State private var showFileImporter = false
        @State private var importURL = ""
        @State private var importMarkdown = ""
        @State private var importError: String?
        @State private var isImporting = false
        @State private var importTask: Task<Void, Never>?

        public init(
            assistant: AssistantManager,
            showsDoneButton: Bool = false,
            onRunSkill: ((AssistantSkill) -> Void)? = nil
        ) {
            self.assistant = assistant
            self.showsDoneButton = showsDoneButton
            self.onRunSkill = onRunSkill
        }

        private var store: AssistantSkillStore { assistant.skillStore }

        private var filteredSkills: [AssistantSkill] {
            let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return store.skills.filter { skill in
                if let selectedCategoryID, skill.category != selectedCategoryID {
                    return false
                }
                guard !query.isEmpty else { return true }
                let catName = store.categoryDescriptor(for: skill.category).displayName.lowercased()
                return skill.name.lowercased().contains(query)
                    || skill.description.lowercased().contains(query)
                    || catName.contains(query)
            }
        }

        public var body: some View {
            let visibleSkills = filteredSkills
            List {
                if store.categories.count > 1 {
                    Section {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                categoryChip(
                                    String(localized: "All", bundle: .module),
                                    icon: "square.grid.2x2",
                                    active: selectedCategoryID == nil
                                ) {
                                    selectedCategoryID = nil
                                }
                                ForEach(store.categories) { cat in
                                    categoryChip(
                                        cat.displayName,
                                        icon: cat.systemImage,
                                        active: selectedCategoryID == cat.id
                                    ) {
                                        selectedCategoryID = selectedCategoryID == cat.id ? nil : cat.id
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                }

                Section {
                    ForEach(visibleSkills) { skill in
                        let category = store.categoryDescriptor(for: skill.category)
                        let isPinned = assistant.pinnedSkillIDs.contains(skill.id)

                        NavigationLink {
                            AssistantIOSSkillDetailView(assistant: assistant, skill: skill) { chosen in
                                runSkill(chosen)
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: category.systemImage)
                                    .font(.body)
                                    .foregroundStyle(skill.isEnabled ? theme.accentColor : .secondary)
                                    .frame(width: 24)
                                    .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(skill.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(skill.isEnabled ? .primary : .secondary)
                                        if isPinned {
                                            Text(String(localized: "Pinned", bundle: .module))
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(theme.accentColor)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(theme.accentFill, in: Capsule())
                                        }
                                        if !skill.isBuiltIn {
                                            Text(String(localized: "Custom", bundle: .module))
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(Color.primary.opacity(0.06), in: Capsule())
                                        }
                                    }
                                    Text(skill.description)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Spacer(minLength: 4)

                                Toggle("", isOn: Binding(
                                    get: { skill.isEnabled },
                                    set: { _ in store.toggleEnabled(id: skill.id) }
                                ))
                                .labelsHidden()
                            }
                        }
                        .swipeActions(edge: .leading) {
                            if skill.isEnabled {
                                Button {
                                    runSkill(skill)
                                } label: {
                                    Label(String(localized: "Run", bundle: .module), systemImage: "play.fill")
                                }
                                .tint(.green)

                                Button {
                                    assistant.togglePinnedSkill(skill.id)
                                } label: {
                                    Label(
                                        isPinned
                                            ? String(localized: "Unpin", bundle: .module)
                                            : String(localized: "Pin", bundle: .module),
                                        systemImage: isPinned ? "pin.slash" : "pin"
                                    )
                                }
                                .tint(.orange)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            if !skill.isBuiltIn {
                                Button(String(localized: "Delete", bundle: .module)) {
                                    store.deleteSkill(id: skill.id)
                                }
                                .tint(.red)
                            }
                        }
                    }
                } header: {
                    Text("\(String(localized: "Skills", bundle: .module)) · \(visibleSkills.count)")
                } footer: {
                    Text(String(localized: "Enabled skills guide the AI assistant with reusable runbooks. Tap any skill to inspect its instructions or run it immediately.", bundle: .module))
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchQuery, prompt: Text(String(localized: "Search skills…", bundle: .module)))
            .navigationTitle(String(localized: "Skills", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDoneButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Done", bundle: .module)) { dismiss() }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        importError = nil
                        showImportSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel(String(localized: "Import Skill", bundle: .module))
                }
            }
            .sheet(isPresented: $showImportSheet) {
                importSkillSheet
            }
            .onDisappear {
                importTask?.cancel()
                importTask = nil
            }
        }

        private func runSkill(_ skill: AssistantSkill) {
            if let onRunSkill {
                onRunSkill(skill)
            } else {
                if !assistant.pinnedSkillIDs.contains(skill.id) {
                    assistant.togglePinnedSkill(skill.id)
                }
                assistant.send(skill.effectiveRunPrompt)
            }
            if showsDoneButton {
                dismiss()
            }
        }

        private var importSkillSheet: some View {
            NavigationStack {
                Form {
                    Section(String(localized: "Import from GitHub or URL", bundle: .module)) {
                        TextField("https://github.com/user/repo/blob/main/SKILL.md", text: $importURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        Button {
                            importTask?.cancel()
                            importTask = Task { await performURLImport() }
                        } label: {
                            if isImporting {
                                ProgressView().controlSize(.small)
                            } else {
                                Text(String(localized: "Fetch SKILL.md", bundle: .module))
                            }
                        }
                        .disabled(isImporting || importURL.allSatisfy(\.isWhitespace))

                        Button {
                            showFileImporter = true
                        } label: {
                            Label(String(localized: "Import SKILL.md File…", bundle: .module), systemImage: "doc")
                        }
                    }

                    Section(String(localized: "Or Paste SKILL.md", bundle: .module)) {
                        TextEditor(text: $importMarkdown)
                            .font(.caption.monospaced())
                            .frame(minHeight: 160)
                        Button(String(localized: "Save Custom Skill", bundle: .module)) {
                            store.importFromMarkdown(importMarkdown)
                            importMarkdown = ""
                            showImportSheet = false
                        }
                        .disabled(importMarkdown.allSatisfy(\.isWhitespace))
                    }

                    if let importError {
                        Section {
                            Text(importError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .navigationTitle(String(localized: "Import Skill", bundle: .module))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", bundle: .module)) {
                            showImportSheet = false
                        }
                    }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.plainText, UTType(filenameExtension: "md") ?? .text],
                allowsMultipleSelection: true
            ) { result in
                if case let .success(urls) = result {
                    importTask?.cancel()
                    importTask = Task { @MainActor in
                        let loadedContents: [String] = await Task.detached(priority: .userInitiated) {
                            var texts: [String] = []
                            for url in urls {
                                let scoped = url.startAccessingSecurityScopedResource()
                                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                                if let raw = try? String(contentsOf: url, encoding: .utf8) {
                                    texts.append(raw)
                                }
                            }
                            return texts
                        }.value
                        guard !Task.isCancelled else { return }
                        for raw in loadedContents {
                            store.importFromMarkdown(raw)
                        }
                        showImportSheet = false
                    }
                }
            }
        }

        private func categoryChip(_ title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Label(title, systemImage: icon)
                    .font(.caption.weight(active ? .semibold : .medium))
                    .foregroundStyle(active ? .white : .primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(active ? theme.accentSolid : Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
            }
            .buttonStyle(.plain)
        }

        private func performURLImport() async {
            isImporting = true
            importError = nil
            defer { isImporting = false }
            do {
                _ = try await store.importFromURL(importURL)
                importURL = ""
                showImportSheet = false
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    // MARK: - Skill Detail View

    private struct AssistantIOSSkillDetailView: View {
        @Environment(\.assistantTheme) private var theme
        @Bindable var assistant: AssistantManager
        let skill: AssistantSkill
        let onRunSkill: (AssistantSkill) -> Void

        private var currentSkill: AssistantSkill {
            assistant.skillStore.skills.first(where: { $0.id == skill.id }) ?? skill
        }

        var body: some View {
            let category = assistant.skillStore.categoryDescriptor(for: currentSkill.category)

            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: category.systemImage)
                            .font(.title3)
                            .foregroundStyle(theme.accentColor)
                            .frame(width: 38, height: 38)
                            .background(theme.accentFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(currentSkill.name)
                                .font(.headline)
                            Text(category.displayName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)

                    Text(currentSkill.description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if currentSkill.isEnabled {
                        Button {
                            onRunSkill(currentSkill)
                        } label: {
                            Label(String(localized: "Run This Skill Now", bundle: .module), systemImage: "play.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!assistant.isReadyToChat)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    }
                }

                Section(String(localized: "Status", bundle: .module)) {
                    Toggle(String(localized: "Enabled", bundle: .module), isOn: Binding(
                        get: { currentSkill.isEnabled },
                        set: { _ in assistant.skillStore.toggleEnabled(id: currentSkill.id) }
                    ))
                    Toggle(String(localized: "Pin in Chat", bundle: .module), isOn: Binding(
                        get: { assistant.pinnedSkillIDs.contains(currentSkill.id) },
                        set: { _ in assistant.togglePinnedSkill(currentSkill.id) }
                    ))
                    .disabled(!currentSkill.isEnabled)
                }

                Section(String(localized: "Runbook Instructions", bundle: .module)) {
                    Text(currentSkill.instructions)
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(currentSkill.name)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
#endif
