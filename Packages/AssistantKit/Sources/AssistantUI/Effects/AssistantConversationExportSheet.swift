//
//  AssistantConversationExportSheet.swift
//  AssistantUI
//
//  Cross-platform conversation long-image export preview sheet supporting
//  `AssistantConversationCapture.LayoutPreset` (Small 380pt / Medium 680pt /
//  Large 1200pt), Light/Dark appearance toggle, live PNG preview, clipboard
//  copy, and native file export.
//

import AssistantKit
import CoreGraphics
import SwiftUI
import UniformTypeIdentifiers

public extension AssistantConversationCapture.LayoutPreset {
    var localizedShortTitle: String {
        switch self {
        case .small:
            String(localized: "Small", bundle: .module)
        case .medium:
            String(localized: "Medium", bundle: .module)
        case .large:
            String(localized: "Large", bundle: .module)
        }
    }

    var widthBadgeText: String {
        "\(Int(rawValue))pt"
    }
}

private struct ExportedPNGDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.png] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

public struct AssistantConversationExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var environmentColorScheme
    @Environment(\.assistantTheme) private var theme
    @Environment(\.assistantHapticStrength) private var hapticStrength

    public let title: String
    public let subtitle: String?
    public let messages: [AssistantChatMessage]

    private struct RenderKey: Equatable {
        let preset: AssistantConversationCapture.LayoutPreset
        let isDark: Bool
    }

    @State private var preset: AssistantConversationCapture.LayoutPreset = .medium
    @State private var exportDarkModeOverride: Bool?
    @State private var previewImage: Image?
    @State private var renderedPNG: Data?
    @State private var pixelSize: CGSize = .zero
    @State private var isRendering = false
    @State private var copied = false
    @State private var copyFeedbackTask: Task<Void, Never>?
    @State private var showFileExporter = false
    @State private var exportError: String?

    public init(
        title: String,
        subtitle: String? = nil,
        messages: [AssistantChatMessage]
    ) {
        self.title = title
        self.subtitle = subtitle
        self.messages = messages
    }

    private var sanitizedFileName: String {
        let cleaned = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Conversation" : cleaned
    }

    private var isExportDarkMode: Bool {
        exportDarkModeOverride ?? (environmentColorScheme == .dark)
    }

    private var exportDarkModeBinding: Binding<Bool> {
        Binding(
            get: { isExportDarkMode },
            set: { exportDarkModeOverride = $0 }
        )
    }

    private var exportColorScheme: ColorScheme {
        isExportDarkMode ? .dark : .light
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                controlsBar
                Divider()
                previewCanvas
                Divider()
                bottomActionBar
            }
            .navigationTitle(String(localized: "Export Conversation Image", bundle: .module))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", bundle: .module)) { dismiss() }
                    }
                }
        }
        .tint(theme.accentColor)
        #if os(macOS)
            .frame(minWidth: 560, idealWidth: 640, minHeight: 520, idealHeight: 620)
        #endif
            .task(id: RenderKey(preset: preset, isDark: isExportDarkMode)) {
                await renderPreview(preset: preset, scheme: exportColorScheme)
            }
            .onDisappear {
                copyFeedbackTask?.cancel()
                copyFeedbackTask = nil
            }
            .fileExporter(
                isPresented: $showFileExporter,
                document: ExportedPNGDocument(data: renderedPNG ?? Data()),
                contentType: .png,
                defaultFilename: sanitizedFileName
            ) { result in
                if case let .failure(error) = result {
                    exportError = error.localizedDescription
                }
            }
            .alert(
                String(localized: "Error", bundle: .module),
                isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })
            ) {
                Button(String(localized: "OK", bundle: .module), role: .cancel) {}
            } message: {
                Text(exportError ?? "")
            }
    }

    private var controlsBar: some View {
        HStack(spacing: 12) {
            Picker(String(localized: "Layout Width", bundle: .module), selection: $preset) {
                ForEach(AssistantConversationCapture.LayoutPreset.allCases) { item in
                    Text("\(item.localizedShortTitle) (\(item.widthBadgeText))").tag(item)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            Picker(String(localized: "Appearance", bundle: .module), selection: exportDarkModeBinding) {
                Image(systemName: "sun.max").tag(false)
                Image(systemName: "moon").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 84)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var previewCanvas: some View {
        ZStack {
            Color.primary.opacity(0.04)

            if isRendering, previewImage == nil {
                ProgressView(String(localized: "Rendering image…", bundle: .module))
            } else if let image = previewImage {
                ScrollView([.vertical]) {
                    image
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 520)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                        )
                        .shadow(color: Color.black.opacity(0.1), radius: 10, y: 3)
                        .padding(18)
                }
            } else {
                ContentUnavailableView(
                    String(localized: "Nothing to Export", bundle: .module),
                    systemImage: "photo"
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bottomActionBar: some View {
        HStack(spacing: 10) {
            if let png = renderedPNG {
                let bytes = ByteCountFormatter.string(fromByteCount: Int64(png.count), countStyle: .file)
                let dims = pixelSize.width > 0 ? "\(Int(pixelSize.width))×\(Int(pixelSize.height)) · " : ""
                Text("\(dims)\(bytes)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else if pixelSize.width > 0 {
                Text("\(Int(pixelSize.width))×\(Int(pixelSize.height))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                guard let png = renderedPNG else { return }
                AssistantPasteboard.copyImage(png)
                AssistantHaptics.play(.success, strength: hapticStrength)
                copied = true
                copyFeedbackTask?.cancel()
                copyFeedbackTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    copied = false
                }
            } label: {
                Label(
                    copied
                        ? String(localized: "Copied", bundle: .module)
                        : String(localized: "Copy Image", bundle: .module),
                    systemImage: copied ? "checkmark" : "doc.on.doc"
                )
            }
            .buttonStyle(.bordered)
            .disabled(renderedPNG == nil || isRendering)

            Button {
                showFileExporter = true
            } label: {
                Label(String(localized: "Save PNG…", bundle: .module), systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .disabled(renderedPNG == nil || isRendering)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func renderPreview(
        preset currentPreset: AssistantConversationCapture.LayoutPreset,
        scheme currentScheme: ColorScheme
    ) async {
        isRendering = true
        renderedPNG = nil
        await Task.yield()
        guard !Task.isCancelled else { return }

        guard let cgImage = AssistantConversationCapture.renderCGImage(
            title: title,
            subtitle: subtitle,
            messages: messages,
            theme: theme,
            colorScheme: currentScheme,
            preset: currentPreset
        ) else {
            previewImage = nil
            pixelSize = .zero
            isRendering = false
            return
        }

        guard !Task.isCancelled else { return }
        pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
        previewImage = Image(decorative: cgImage, scale: 2.0)

        let png = await Task.detached(priority: .userInitiated) {
            AssistantConversationCapture.encodePNG(cgImage)
        }.value
        guard !Task.isCancelled else { return }
        renderedPNG = png
        isRendering = false
    }
}
