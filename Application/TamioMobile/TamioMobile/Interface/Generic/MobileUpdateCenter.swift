//
//  MobileUpdateCenter.swift
//  TamioMobile
//
//  Native GitHub Releases auto-updater for sideloaded iOS / iPadOS builds:
//  - Periodically checks `zxfccmm4/tamio` GitHub Releases for newer `.ipa` assets.
//  - Streams downloads with live speed & progress, verifies SHA-256 digests when
//    published by GitHub, caches the `.ipa` on disk, and lets the user save a
//    copy to Files (`UIDocumentPickerViewController`) or share directly to a
//    signer app (AltStore, SideStore, Feather, LiveContainer, TrollStore, etc.).
//

import SPIndicator
import SwiftUI
import TamioDesign
import TamioModule
import UIKit

@MainActor
final class MobileUpdateBadgeStore: ObservableObject {
    static let shared = MobileUpdateBadgeStore()
    @Published fileprivate(set) var available: String?
    private init() {}
}

@MainActor
final class MobileUpdateCenter: ObservableObject {
    static let shared = MobileUpdateCenter()

    static let repository = GitHubReleaseUpdater.defaultRepository

    typealias ReleaseInfo = GitHubReleaseInfo

    enum State: Equatable {
        case idle
        case checking
        case upToDate(latestRelease: ReleaseInfo?)
        case available(ReleaseInfo)
        case downloading(ReleaseInfo, progress: Double, received: Int64, total: Int64, bytesPerSecond: Double)
        case verifying(ReleaseInfo)
        case readyToSave(ReleaseInfo, ipaURL: URL, verifiedSHA256: Bool)
        case failed(String)
    }

    private static let autoCheckKey = "sb.moe.tamio.ios.updates.autoCheck"
    private static let autoDownloadKey = "sb.moe.tamio.ios.updates.autoDownload"
    private static let lastCheckKey = "sb.moe.tamio.ios.updates.lastCheck"
    private static let skippedVersionKey = "sb.moe.tamio.ios.updates.skippedVersion"
    private static let etagKey = "sb.moe.tamio.ios.updates.etag"

    /// Set when a newer version is available, driving subtle badges in More & Settings.
    @Published private(set) var available: String? {
        didSet {
            if MobileUpdateBadgeStore.shared.available != available {
                MobileUpdateBadgeStore.shared.available = available
            }
        }
    }

    @Published private(set) var state: State = .idle
    @Published var isPresentingSheet = false

    @Published var automaticallyChecksForUpdates: Bool {
        didSet { UserDefaults.standard.set(automaticallyChecksForUpdates, forKey: Self.autoCheckKey) }
    }

    @Published var automaticallyDownloadsUpdates: Bool {
        didSet { UserDefaults.standard.set(automaticallyDownloadsUpdates, forKey: Self.autoDownloadKey) }
    }

    @Published private(set) var lastUpdateCheck: Date?

    var skippedVersion: String? {
        get { UserDefaults.standard.string(forKey: Self.skippedVersionKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.skippedVersionKey) }
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    static var releasesPageURL: URL {
        URL(string: "https://github.com/\(repository)/releases")!
    }

    private var scheduledLoopTask: Task<Void, Never>?
    private var activeTask: Task<Void, Never>?
    private var activeDownloader: UpdateDownloadSession?
    private var started = false

    private init() {
        automaticallyChecksForUpdates = UserDefaults.standard.object(forKey: Self.autoCheckKey) as? Bool ?? true
        automaticallyDownloadsUpdates = UserDefaults.standard.object(forKey: Self.autoDownloadKey) as? Bool ?? false
        lastUpdateCheck = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date
    }

    func start() {
        guard !started else { return }
        started = true

        #if DEBUG
            if let previewState = ProcessInfo.processInfo.environment["TAMIO_PREVIEW_IOS_UPDATE_STATE"], !previewState.isEmpty {
                applyDebugPreviewState(previewState)
                return
            }
        #endif

        scheduledLoopTask?.cancel()
        scheduledLoopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            while !Task.isCancelled {
                guard let self else { return }
                if automaticallyChecksForUpdates {
                    let stale = lastUpdateCheck.map { Date().timeIntervalSince($0) >= 6 * 3600 } ?? true
                    if stale {
                        await performCheck(userInitiated: false)
                    }
                }
                try? await Task.sleep(for: .seconds(24 * 3600))
            }
        }
    }

    func checkInBackgroundIfStale() {
        guard started, automaticallyChecksForUpdates else { return }
        #if DEBUG
            if let previewState = ProcessInfo.processInfo.environment["TAMIO_PREVIEW_IOS_UPDATE_STATE"], !previewState.isEmpty {
                return
            }
        #endif
        switch state {
        case .checking, .available, .downloading, .verifying, .readyToSave:
            return
        default:
            break
        }
        let stale = lastUpdateCheck.map { Date().timeIntervalSince($0) >= 6 * 3600 } ?? true
        guard stale else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.performCheck(userInitiated: false)
        }
    }

    #if DEBUG
        private func applyDebugPreviewState(_ mode: String) {
            let sample = ReleaseInfo(
                version: "0.6.1",
                tagName: "v0.6.1-b50",
                title: "Tamio v0.6.1-b50",
                notes: """
                ### Changes
                - feat(ios): add native Software Update with IPA download, SHA-256 verification, and Save to Files / Share for self-signing
                - fix(macos): ensure Software Update closes sheets cleanly before restarting
                - perf(monitor): reduce background SSH polling overhead on large fleets

                ---
                ### Downloads
                - **iOS / iPadOS**: `TamioMobile-v0.6.1-b50.ipa` (unsigned sideloadable IPA for AltStore, SideStore, Sideloadly, Feather, or TrollStore)
                - **macOS**: `Tamio-v0.6.1-b50-macOS.dmg` (ad-hoc signed DMG)
                """,
                htmlURL: URL(string: "https://github.com/\(Self.repository)/releases/tag/v0.6.1-b50")!,
                downloadURL: URL(string: "https://github.com/\(Self.repository)/releases/download/v0.6.1-b50/TamioMobile-v0.6.1-b50.ipa")!,
                assetName: "TamioMobile-v0.6.1-b50.ipa",
                assetSize: 38_400_000,
                sha256: "8f3c2a9b4d71e60a1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b",
                publishedAt: Date().addingTimeInterval(-12 * 60)
            )
            let dummyIPA = Self.updatesCacheDirectory().appendingPathComponent(sample.assetName)
            try? FileManager.default.createDirectory(at: dummyIPA.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: dummyIPA.path) {
                try? Data("preview-ipa".utf8).write(to: dummyIPA)
            }

            switch mode.lowercased() {
            case "checking":
                state = .checking
            case "uptodate":
                lastUpdateCheck = Date().addingTimeInterval(-60)
                state = .upToDate(latestRelease: sample)
            case "available":
                available = sample.version
                state = .available(sample)
            case "downloading":
                available = sample.version
                state = .downloading(sample, progress: 0.74, received: 28_416_000, total: 38_400_000, bytesPerSecond: 12_400_000)
            case "verifying":
                available = sample.version
                state = .verifying(sample)
            case "ready":
                available = sample.version
                state = .readyToSave(sample, ipaURL: dummyIPA, verifiedSHA256: true)
            case "failed":
                state = .failed("Downloaded IPA failed SHA-256 verification. Check your network connection and try again.")
            default:
                available = sample.version
                state = .available(sample)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                self.isPresentingSheet = true
            }
        }
    #endif

    func checkNow(force: Bool = false) {
        if !force {
            if case let .readyToSave(release, ipaURL, _) = state {
                if FileManager.default.fileExists(atPath: ipaURL.path) {
                    isPresentingSheet = true
                    return
                }
                state = .available(release)
                isPresentingSheet = true
                return
            }
            if case .downloading = state {
                isPresentingSheet = true
                return
            }
            if case .verifying = state {
                isPresentingSheet = true
                return
            }
            if case .available = state {
                isPresentingSheet = true
                return
            }
        }
        isPresentingSheet = true
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.performCheck(userInitiated: true)
        }
    }

    func downloadIPA(_ release: ReleaseInfo) {
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.performDownloadAndVerify(release)
        }
    }

    func cancelActiveOperation() {
        activeDownloader?.cancel()
        activeDownloader = nil
        activeTask?.cancel()
        activeTask = nil
        switch state {
        case let .downloading(release, _, _, _, _), let .verifying(release):
            state = .available(release)
        case .checking:
            state = .idle
        default:
            break
        }
    }

    func skipVersion(_ version: String) {
        skippedVersion = version
        if available == version {
            available = nil
        }
        state = .idle
        isPresentingSheet = false
    }

    func deleteCachedIPA(for release: ReleaseInfo) {
        let ipaURL = Self.updatesCacheDirectory().appendingPathComponent(release.assetName)
        try? FileManager.default.removeItem(at: ipaURL)
        state = .available(release)
    }

    // MARK: - Semver Comparison

    nonisolated static func normalizedVersion(_ raw: String) -> String {
        GitHubReleaseUpdater.normalizedVersion(raw)
    }

    nonisolated static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        GitHubReleaseUpdater.compareVersions(lhs, rhs)
    }

    // MARK: - Check Implementation

    private func performCheck(userInitiated: Bool) async {
        if userInitiated {
            state = .checking
        }

        let apiURL: URL = {
            #if DEBUG
                if let custom = ProcessInfo.processInfo.environment["TAMIO_UPDATE_API_URL"],
                   let url = URL(string: custom)
                {
                    return url
                }
            #endif
            return URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!
        }()

        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TamioMobile/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        if !userInitiated, let etag = UserDefaults.standard.string(forKey: Self.etagKey), !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                if userInitiated { state = .failed(String(localized: "Invalid response from GitHub.")) }
                return
            }

            let now = Date()
            lastUpdateCheck = now
            UserDefaults.standard.set(now, forKey: Self.lastCheckKey)

            if http.statusCode == 304 {
                if userInitiated { state = .upToDate(latestRelease: nil) }
                return
            }

            guard (200 ..< 300).contains(http.statusCode) else {
                if userInitiated {
                    let message = Self.parseGitHubError(data: data) ?? "HTTP \(http.statusCode)"
                    state = .failed(String(localized: "Could not check for updates: \(message)"))
                }
                return
            }

            if let etag = http.value(forHTTPHeaderField: "ETag") {
                UserDefaults.standard.set(etag, forKey: Self.etagKey)
            }

            guard let release = Self.parseGitHubRelease(data: data) else {
                if userInitiated {
                    state = .failed(String(localized: "No iOS IPA package was found in the latest GitHub release."))
                }
                return
            }

            let isNewer = Self.compareVersions(release.version, Self.currentVersion) == .orderedDescending
            guard isNewer else {
                available = nil
                if userInitiated {
                    state = .upToDate(latestRelease: release)
                } else {
                    state = .idle
                }
                return
            }

            if !userInitiated, skippedVersion == release.version {
                return
            }

            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                available = release.version
            }

            let cachedIPA = Self.updatesCacheDirectory().appendingPathComponent(release.assetName)
            if FileManager.default.fileExists(atPath: cachedIPA.path) {
                let verified = await Self.matchesExpectedDigest(of: cachedIPA, expectedSHA256: release.sha256, expectedSize: release.assetSize)
                if verified {
                    state = .readyToSave(release, ipaURL: cachedIPA, verifiedSHA256: release.sha256 != nil)
                    return
                }
            }

            state = .available(release)

            if !userInitiated, automaticallyDownloadsUpdates {
                await performDownloadAndVerify(release)
            }
        } catch is CancellationError {
            if userInitiated { state = .idle }
        } catch {
            if userInitiated {
                state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Download & Verify IPA

    private func performDownloadAndVerify(_ release: ReleaseInfo) async {
        let updatesDir = Self.updatesCacheDirectory()
        let ipaURL = updatesDir.appendingPathComponent(release.assetName)

        // Reuse an already-downloaded valid IPA for this exact asset.
        if FileManager.default.fileExists(atPath: ipaURL.path) {
            state = .verifying(release)
            let valid = await Self.matchesExpectedDigest(of: ipaURL, expectedSHA256: release.sha256, expectedSize: release.assetSize)
            if valid {
                state = .readyToSave(release, ipaURL: ipaURL, verifiedSHA256: release.sha256 != nil)
                return
            }
            try? FileManager.default.removeItem(at: ipaURL)
        }

        state = .downloading(release, progress: 0, received: 0, total: release.assetSize, bytesPerSecond: 0)

        do {
            try FileManager.default.createDirectory(at: updatesDir, withIntermediateDirectories: true)
            Self.cleanupOldIPAs(in: updatesDir, keeping: release.assetName)

            let downloader = UpdateDownloadSession(tempFileExtension: "ipa", errorDomain: "MobileUpdateCenter")
            activeDownloader = downloader
            let downloadedTempURL = try await downloader.download(from: release.downloadURL) { [weak self] received, total, speed in
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = state else { return }
                    let expected = total > 0 ? total : release.assetSize
                    let progress = expected > 0 ? min(1.0, Double(received) / Double(expected)) : 0
                    state = .downloading(
                        release,
                        progress: progress,
                        received: received,
                        total: expected,
                        bytesPerSecond: speed
                    )
                }
            }
            activeDownloader = nil

            try? FileManager.default.removeItem(at: ipaURL)
            try FileManager.default.moveItem(at: downloadedTempURL, to: ipaURL)

            var verifiedSHA = false
            if let expectedSHA = release.sha256 {
                state = .verifying(release)
                let actualSHA = try await Task.detached(priority: .userInitiated) {
                    try Self.sha256Hex(of: ipaURL)
                }.value
                guard actualSHA.caseInsensitiveCompare(expectedSHA) == .orderedSame else {
                    try? FileManager.default.removeItem(at: ipaURL)
                    state = .failed(String(localized: "Downloaded IPA failed SHA-256 verification."))
                    return
                }
                verifiedSHA = true
            }

            if Self.compareVersions(release.version, Self.currentVersion) == .orderedDescending {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    available = release.version
                }
            }
            HapticsPreference.impact()
            state = .readyToSave(release, ipaURL: ipaURL, verifiedSHA256: verifiedSHA)
        } catch is CancellationError {
            state = .available(release)
        } catch {
            activeDownloader = nil
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: - GitHub JSON & Disk Helpers

    private nonisolated static func parseGitHubError(data: Data) -> String? {
        GitHubReleaseUpdater.parseError(data: data)
    }

    private nonisolated static func parseGitHubRelease(data: Data) -> ReleaseInfo? {
        GitHubReleaseUpdater.parseRelease(data: data, assetExtension: ".ipa", preferredNameKeywords: ["tamiomobile", "ios"])
    }

    private nonisolated static func updatesCacheDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return caches.appendingPathComponent("Updates", isDirectory: true)
    }

    private nonisolated static func cleanupOldIPAs(in directory: URL, keeping keepName: String) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for item in items where item.pathExtension.lowercased() == "ipa" && item.lastPathComponent != keepName {
            try? FileManager.default.removeItem(at: item)
        }
    }

    private nonisolated static func matchesExpectedDigest(
        of fileURL: URL,
        expectedSHA256: String?,
        expectedSize: Int64
    ) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            if let expectedSHA256 {
                guard let actual = try? sha256Hex(of: fileURL) else { return false }
                return actual.caseInsensitiveCompare(expectedSHA256) == .orderedSame
            }
            if expectedSize > 0,
               let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
               let fileSize = (attrs[.size] as? NSNumber)?.int64Value
            {
                return fileSize == expectedSize
            }
            return FileManager.default.fileExists(atPath: fileURL.path)
        }.value
    }

    private nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        try GitHubReleaseUpdater.sha256Hex(of: fileURL)
    }
}

// MARK: - Native UIKit IPA Export & Share Presenters

@MainActor
private final class MobileIPAExportCoordinator: NSObject, UIDocumentPickerDelegate {
    static let shared = MobileIPAExportCoordinator()
    private var completion: ((Bool) -> Void)?

    /// Streams the `.ipa` directly from disk to the user's chosen Files location
    /// without loading the entire archive into RAM.
    func saveToFiles(url: URL, completion: @escaping (Bool) -> Void) {
        guard let presenter = UIWindow.shutUpKeyWindow?.topMostViewController else {
            completion(false)
            return
        }
        self.completion = completion
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = self
        picker.shouldShowFileExtensions = true
        presenter.present(picker, animated: true)
    }

    /// Presents the system Share Sheet so users can hand off the `.ipa` directly
    /// to AltStore, SideStore, Feather, LiveContainer, TrollStore, or AirDrop.
    func shareIPA(url: URL) {
        guard let presenter = UIWindow.shutUpKeyWindow?.topMostViewController else { return }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: presenter.view.bounds.midX,
                y: presenter.view.bounds.maxY - 80,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = [.down, .up]
        }
        presenter.present(activity, animated: true)
    }

    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let cb = completion
        completion = nil
        cb?(!urls.isEmpty)
    }

    func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
        let cb = completion
        completion = nil
        cb?(false)
    }
}

// MARK: - Root Presentation Host

/// Observes `MobileUpdateCenter.shared` without causing `TamioMobileApp` to
/// re-evaluate its whole scene on every download progress tick.
struct MobileUpdateSheetHost: ViewModifier {
    @ObservedObject private var center = MobileUpdateCenter.shared

    func body(content: Content) -> some View {
        content
            .background(
                Color.clear
                    .sheet(isPresented: $center.isPresentingSheet) {
                        MobileUpdateSheet()
                    }
            )
    }
}

extension View {
    func mobileUpdateSheetHost() -> some View {
        modifier(MobileUpdateSheetHost())
    }
}

// MARK: - Update Banner for More Hub

struct MobileUpdateNoticeCard: View {
    @ObservedObject private var center = MobileUpdateCenter.shared
    @Environment(\.colorScheme) private var colorScheme

    private var iconName: String {
        switch center.state {
        case .readyToSave: "checkmark.circle.fill"
        default: "arrow.down.circle.fill"
        }
    }

    private var tint: Color {
        switch center.state {
        case .readyToSave: .green
        default: .rxAccent
        }
    }

    private var headline: LocalizedStringKey {
        switch center.state {
        case .downloading: "Downloading IPA…"
        case .verifying: "Verifying IPA…"
        case .readyToSave: "IPA Ready to Save"
        default: "New Version Available"
        }
    }

    private func subtitle(version: String) -> String {
        switch center.state {
        case let .downloading(_, progress, _, _, _):
            "Tamio \(version) · \(Int((progress * 100).rounded()))%"
        case .readyToSave:
            String(localized: "Tamio \(version) · Tap to save or self-sign")
        default:
            String(localized: "Tamio \(version) · Tap to view & download IPA")
        }
    }

    var body: some View {
        if let version = center.available {
            Button {
                HapticsPreference.impact()
                center.checkNow()
            } label: {
                HStack(spacing: 12) {
                    AppleFeatureBadge(systemImage: iconName, tint: tint, size: 36)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(headline)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(verbatim: subtitle(version: version))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(14)
                .background(
                    tint.opacity(colorScheme == .dark ? 0.16 : 0.09),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(tint.opacity(colorScheme == .dark ? 0.34 : 0.24), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - Settings Section Helper

struct MobileUpdateSettingsSection: View {
    @ObservedObject private var center = MobileUpdateCenter.shared

    private var statusText: String {
        switch center.state {
        case .checking:
            return String(localized: "Checking GitHub Releases…")
        case let .available(release):
            return String(localized: "Tamio \(release.version) is available")
        case let .downloading(release, progress, _, _, _):
            let pct = Int((progress * 100).rounded())
            return String(localized: "Downloading Tamio \(release.version) (\(pct)%)…")
        case let .verifying(release):
            return String(localized: "Verifying Tamio \(release.version) IPA…")
        case let .readyToSave(release, _, _):
            return String(localized: "Tamio \(release.version) IPA ready to save")
        case .upToDate:
            return String(localized: "Up to date (Tamio \(MobileUpdateCenter.currentVersion))")
        case let .failed(message):
            return message
        case .idle:
            if let version = center.available {
                return String(localized: "Tamio \(version) is available")
            }
            if let last = center.lastUpdateCheck {
                return String(localized: "Last checked \(RXFormat.relative(last))")
            }
            return String(localized: "Check GitHub Releases for new IPA builds")
        }
    }

    private var badgeTint: Color {
        switch center.state {
        case .readyToSave, .upToDate: .green
        case .failed: .orange
        default: .rxAccent
        }
    }

    private var badgeLabel: String? {
        switch center.state {
        case let .available(release):
            "v\(release.version)"
        case let .downloading(_, progress, _, _, _):
            "\(Int((progress * 100).rounded()))%"
        case .readyToSave:
            String(localized: "Ready")
        case .idle:
            center.available.map { "v\($0)" }
        default:
            nil
        }
    }

    var body: some View {
        Section {
            Button {
                HapticsPreference.impact()
                center.checkNow()
            } label: {
                HStack(spacing: 12) {
                    AppleFeatureBadge(systemImage: "arrow.down.circle.fill", tint: badgeTint, size: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Software Update")
                            .font(.body)
                            .foregroundStyle(.primary)
                        Text(verbatim: statusText)
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    if case .checking = center.state {
                        ProgressView()
                            .controlSize(.small)
                    } else if let badgeLabel {
                        Text(verbatim: badgeLabel)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(badgeTint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(badgeTint.opacity(0.14), in: Capsule(style: .circular))
                    }

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 1)
            }

            Toggle(isOn: $center.automaticallyChecksForUpdates) {
                HStack(spacing: 12) {
                    AppleFeatureBadge(systemImage: "arrow.triangle.2.circlepath.circle.fill", tint: .blue, size: 28)
                    Text("Check Automatically")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Toggle(isOn: $center.automaticallyDownloadsUpdates) {
                HStack(spacing: 12) {
                    AppleFeatureBadge(systemImage: "icloud.and.arrow.down.fill", tint: .indigo, size: 28)
                    Text("Download IPA Automatically")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(!center.automaticallyChecksForUpdates)
        } header: {
            Text("Software Update")
        } footer: {
            Text("Checks zxfccmm4/tamio GitHub Releases for new unsigned iOS IPA builds so you can save or share them for self-signing.")
        }
    }
}

// MARK: - Native iOS Software Update Sheet

struct MobileUpdateSheet: View {
    @ObservedObject private var center = MobileUpdateCenter.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var savedConfirmation = false

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                    .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.88), value: stateKey)
            }
            .appleGroupedBackground()
            .navigationTitle("Software Update")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel(String(localized: "Close"))
                }
            }
            .safeAreaInset(edge: .bottom) {
                bottomDock
            }
        }
    }

    private var stateKey: String {
        switch center.state {
        case .idle, .checking: "checking"
        case .upToDate: "upToDate"
        case let .available(r): "available-\(r.tagName)"
        case let .downloading(r, _, _, _, _): "downloading-\(r.tagName)"
        case let .verifying(r): "verifying-\(r.tagName)"
        case let .readyToSave(r, _, _): "ready-\(r.tagName)"
        case .failed: "failed"
        }
    }

    // MARK: - Content by State

    @ViewBuilder
    private var content: some View {
        switch center.state {
        case .idle:
            centeredHeroState(
                badge: .symbol("arrow.down", .rxAccent),
                haloColor: .rxAccent,
                title: "Software Update",
                subtitle: "Check GitHub Releases for new unsigned iOS IPA builds.",
                metaPill: String(localized: "Current version \(MobileUpdateCenter.currentVersion)")
            )

        case .checking:
            centeredHeroState(
                badge: .spinner,
                haloColor: .rxAccent,
                title: "Checking for Updates…",
                subtitle: "Looking for the latest Tamio IPA release on GitHub.",
                metaPill: String(localized: "Current version \(MobileUpdateCenter.currentVersion)")
            )

        case let .upToDate(latestRelease):
            VStack(spacing: 16) {
                centeredHeroState(
                    badge: .symbol("checkmark", .green),
                    haloColor: .green,
                    title: "Tamio Is Up to Date",
                    subtitle: "Tamio \(MobileUpdateCenter.currentVersion) is the latest available release.",
                    metaPill: upToDateMetaPill
                )

                if let latestRelease {
                    latestBuildDownloadCard(latestRelease)
                }
            }

        case let .available(release):
            releaseContent(release, badge: BadgeSpec(localized: "New Update", symbol: "sparkles", tint: .rxAccent)) {
                EmptyView()
            }

        case let .downloading(release, progress, received, total, speed):
            let pct = Int((progress * 100).rounded())
            releaseContent(release, badge: BadgeSpec(verbatim: "\(pct)%", symbol: "arrow.down", tint: .rxAccent)) {
                progressCard(tint: .rxAccent, activeStep: 0, isReady: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("Downloading \(release.assetName)")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Text(verbatim: "\(pct)%")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Color.rxAccent)
                                .contentTransition(.numericText())
                        }

                        MobileUpdateProgressBar(progress: progress)

                        HStack(spacing: 8) {
                            Text(verbatim: "\(RXFormat.bytesString(Double(received))) / \(RXFormat.bytesString(Double(total)))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            if speed > 0 {
                                Text(verbatim: RXFormat.rateString(speed))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }

        case let .verifying(release):
            releaseContent(release, badge: BadgeSpec(localized: "Verifying", symbol: "checkmark.shield", tint: .rxAccent)) {
                progressCard(tint: .rxAccent, activeStep: 1, isReady: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Verifying SHA-256 checksum…")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                        }
                        MobileUpdateIndeterminateBar()
                    }
                }
            }

        case let .readyToSave(release, ipaURL, verifiedSHA):
            releaseContent(release, badge: BadgeSpec(localized: "Ready", symbol: "checkmark.circle.fill", tint: .green)) {
                progressCard(tint: .green, activeStep: 2, isReady: true) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.green)

                            VStack(alignment: .leading, spacing: 3) {
                                Text("IPA Ready for Self-Signing")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(verbatim: ipaURL.lastPathComponent)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        HStack(spacing: 10) {
                            if verifiedSHA {
                                Label("SHA-256 Verified", systemImage: "checkmark.shield.fill")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.green)
                            }
                            if let size = fileSize(at: ipaURL) {
                                Label(RXFormat.bytesString(Double(size)), systemImage: "internaldrive")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Text("Save to Files or share directly to AltStore, SideStore, Feather, LiveContainer, or TrollStore to sign and install.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case let .failed(message):
            VStack(spacing: 16) {
                centeredHeroState(
                    badge: .symbol("exclamationmark", .orange),
                    haloColor: .orange,
                    title: "Update Failed",
                    subtitle: "Tamio could not complete the software update.",
                    metaPill: nil
                )

                Text(verbatim: message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), lineWidth: 0.5)
                    )
            }
        }
    }

    private var upToDateMetaPill: String {
        if let last = center.lastUpdateCheck {
            return String(localized: "Version \(MobileUpdateCenter.currentVersion) · Checked \(RXFormat.relative(last))")
        }
        return String(localized: "Version \(MobileUpdateCenter.currentVersion)")
    }

    private func fileSize(at url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let num = attrs[.size] as? NSNumber
        else { return nil }
        return num.int64Value
    }

    // MARK: - Release View Components

    private struct BadgeSpec {
        enum LabelText {
            case localized(LocalizedStringKey)
            case verbatim(String)
        }

        let text: LabelText
        let symbol: String
        let tint: Color

        init(localized: LocalizedStringKey, symbol: String, tint: Color) {
            text = .localized(localized)
            self.symbol = symbol
            self.tint = tint
        }

        init(verbatim: String, symbol: String, tint: Color) {
            text = .verbatim(verbatim)
            self.symbol = symbol
            self.tint = tint
        }
    }

    private func releaseContent(
        _ release: MobileUpdateCenter.ReleaseInfo,
        badge: BadgeSpec,
        @ViewBuilder status: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            releaseHeroCard(release, badge: badge)

            status()

            if !release.notes.isEmpty {
                releaseNotesCard(release)
            }
        }
    }

    private func releaseHeroCard(_ release: MobileUpdateCenter.ReleaseInfo, badge: BadgeSpec) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    badge.tint.opacity(colorScheme == .dark ? 0.28 : 0.15),
                                    Color.clear,
                                ],
                                center: .center,
                                startRadius: 8,
                                endRadius: 38
                            )
                        )
                        .frame(width: 72, height: 72)

                    Image("TamioLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 13.5, style: .continuous))
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.14), radius: 8, y: 3)
                }
                .frame(width: 60, height: 60)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: release.title)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 4)

                        HStack(spacing: 4) {
                            Image(systemName: badge.symbol)
                                .font(.system(size: 10, weight: .semibold))
                            Group {
                                switch badge.text {
                                case let .localized(key): Text(key)
                                case let .verbatim(raw): Text(verbatim: raw)
                                }
                            }
                            .font(.caption2.weight(.semibold).monospacedDigit())
                        }
                        .foregroundStyle(badge.tint)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .circular)
                                .fill(badge.tint.opacity(colorScheme == .dark ? 0.22 : 0.12))
                                .overlay(
                                    Capsule(style: .circular)
                                        .strokeBorder(badge.tint.opacity(0.28), lineWidth: 0.5)
                                )
                        )
                        .fixedSize()
                    }

                    let targetLabel = release.version == MobileUpdateCenter.currentVersion
                        ? release.tagName
                        : "v\(release.version)"
                    HStack(spacing: 4) {
                        Text(verbatim: "v\(MobileUpdateCenter.currentVersion)")
                            .foregroundStyle(.secondary)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.rxAccent)
                        Text(verbatim: targetLabel)
                            .foregroundStyle(Color.rxAccent)
                    }
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Color.rxAccentFill, in: Capsule(style: .circular))
                }
            }

            Divider()
                .opacity(colorScheme == .dark ? 0.5 : 0.4)

            HStack(spacing: 14) {
                if release.assetSize > 0 {
                    metaChip(icon: "internaldrive", text: RXFormat.bytesString(Double(release.assetSize)))
                }
                if let date = release.publishedAt {
                    metaChip(icon: "clock", text: RXFormat.relative(date))
                }
                if release.sha256 != nil {
                    metaChip(icon: "checkmark.shield", text: "SHA-256")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), lineWidth: 0.5)
        )
    }

    private func metaChip(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.tertiary)
            Text(verbatim: text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .fixedSize()
    }

    private func progressCard(
        tint: Color,
        activeStep: Int,
        isReady: Bool,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            MobileUpdateStepper(activeStep: activeStep, isReady: isReady)
            Divider()
                .opacity(colorScheme == .dark ? 0.45 : 0.35)
            content()
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            tint.opacity(colorScheme == .dark ? 0.14 : 0.07),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(tint.opacity(colorScheme == .dark ? 0.32 : 0.24), lineWidth: 0.75)
        )
    }

    private func releaseNotesCard(_ release: MobileUpdateCenter.ReleaseInfo) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.plaintext")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("Release Notes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                }
                Spacer()
                Link(destination: release.htmlURL) {
                    HStack(spacing: 3) {
                        Text("View on GitHub")
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.rxAccent)
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 11)

            Divider()
                .opacity(colorScheme == .dark ? 0.5 : 0.4)

            MobileReleaseNotesView(markdown: release.notes)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(15)
        }
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), lineWidth: 0.5)
        )
    }

    private func latestBuildDownloadCard(_ release: MobileUpdateCenter.ReleaseInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AppleFeatureBadge(systemImage: "shippingbox.fill", tint: .rxAccent, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: release.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 8) {
                        if release.assetSize > 0 {
                            Text(verbatim: RXFormat.bytesString(Double(release.assetSize)))
                        }
                        if let date = release.publishedAt {
                            Text(verbatim: "· \(RXFormat.relative(date))")
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Button {
                HapticsPreference.impact()
                center.downloadIPA(release)
            } label: {
                Label("Download Latest IPA", systemImage: "arrow.down.circle")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
            }
            .appleGlassButton()
            .controlSize(.regular)
        }
        .padding(15)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), lineWidth: 0.5)
        )
    }

    // MARK: - Centered Hero States

    private enum HeroBadge {
        case spinner
        case symbol(String, Color)
    }

    private func centeredHeroState(
        badge: HeroBadge,
        haloColor: Color,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        metaPill: String?
    ) -> some View {
        VStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    haloColor.opacity(colorScheme == .dark ? 0.30 : 0.16),
                                    Color.clear,
                                ],
                                center: .center,
                                startRadius: 10,
                                endRadius: 52
                            )
                        )
                        .frame(width: 108, height: 108)

                    Image("TamioLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 74, height: 74)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.40 : 0.16), radius: 10, y: 4)
                }

                Group {
                    switch badge {
                    case .spinner:
                        Circle()
                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            .frame(width: 28, height: 28)
                            .overlay(ProgressView().controlSize(.small))
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75))
                            .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
                    case let .symbol(name, color):
                        Circle()
                            .fill(color)
                            .frame(width: 26, height: 26)
                            .overlay(
                                Image(systemName: name)
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                            )
                            .overlay(Circle().strokeBorder(Color(uiColor: .systemGroupedBackground), lineWidth: 2.5))
                            .shadow(color: color.opacity(0.35), radius: 4, y: 2)
                    }
                }
                .offset(x: -10, y: -10)
            }
            .frame(width: 108, height: 96)

            VStack(spacing: 6) {
                Text(title)
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)

                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let metaPill {
                Text(verbatim: metaPill)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .circular)
                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            .overlay(
                                Capsule(style: .circular)
                                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.75)
                            )
                    )
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    // MARK: - Bottom Action Dock

    private var bottomDock: some View {
        VStack(spacing: 10) {
            dockContent
        }
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider().opacity(0.45)
        }
    }

    @ViewBuilder
    private var dockContent: some View {
        switch center.state {
        case .checking:
            Button {
                center.cancelActiveOperation()
                dismiss()
            } label: {
                Text("Cancel")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .appleGlassButton()
            .controlSize(.large)

        case .idle, .upToDate:
            Link(destination: MobileUpdateCenter.releasesPageURL) {
                HStack(spacing: 4) {
                    Text("View Releases on GitHub")
                    Image(systemName: "arrow.up.right")
                        .font(.caption2.weight(.semibold))
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color.rxAccent)
            }

            HStack(spacing: 10) {
                Button {
                    HapticsPreference.impact()
                    center.checkNow(force: true)
                } label: {
                    Text("Check Again")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .appleGlassButton()
                .controlSize(.large)

                Button {
                    dismiss()
                } label: {
                    Text("Done")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .appleProminentButton()
                .tint(Color.rxAccentSolid)
                .controlSize(.large)
            }

        case let .available(release):
            Button {
                HapticsPreference.impact()
                center.downloadIPA(release)
            } label: {
                Label("Download IPA", systemImage: "arrow.down.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .appleProminentButton()
            .tint(Color.rxAccentSolid)
            .controlSize(.large)

            HStack {
                Button("Skip This Version") {
                    center.skipVersion(release.version)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)

                Spacer()

                Button("Later") {
                    dismiss()
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color.rxAccent)
            }
            .padding(.horizontal, 4)

        case .downloading, .verifying:
            HStack(spacing: 10) {
                Button(role: .destructive) {
                    center.cancelActiveOperation()
                } label: {
                    Text("Cancel")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .appleGlassButton()
                .controlSize(.large)

                Button {
                    dismiss()
                } label: {
                    Text("Continue in Background")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .appleGlassButton()
                .controlSize(.large)
            }

        case let .readyToSave(release, ipaURL, _):
            Button {
                HapticsPreference.impact()
                MobileIPAExportCoordinator.shared.saveToFiles(url: ipaURL) { saved in
                    guard saved else { return }
                    savedConfirmation = true
                    let indicator = SPIndicatorView(title: String(localized: "IPA Saved to Files"), preset: .done)
                    indicator.presentWindow = UIWindow.shutUpKeyWindow
                    indicator.present(haptic: .success, completion: nil)
                }
            } label: {
                Label(
                    savedConfirmation ? "Saved — Save Another Copy…" : "Save IPA to Files…",
                    systemImage: savedConfirmation ? "checkmark.circle.fill" : "folder.badge.plus"
                )
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .appleProminentButton()
            .tint(Color.rxAccentSolid)
            .controlSize(.large)

            Button {
                HapticsPreference.impact()
                MobileIPAExportCoordinator.shared.shareIPA(url: ipaURL)
            } label: {
                Label("Share / Open in Signer…", systemImage: "square.and.arrow.up")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .appleGlassButton()
            .controlSize(.large)

            HStack {
                Button("Re-download IPA") {
                    center.deleteCachedIPA(for: release)
                    center.downloadIPA(release)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)

                Spacer()

                Button("Done") {
                    dismiss()
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.rxAccent)
            }
            .padding(.horizontal, 4)

        case .failed:
            Link(destination: MobileUpdateCenter.releasesPageURL) {
                HStack(spacing: 4) {
                    Text("Open Releases Page")
                    Image(systemName: "arrow.up.right")
                        .font(.caption2.weight(.semibold))
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color.rxAccent)
            }

            HStack(spacing: 10) {
                Button {
                    dismiss()
                } label: {
                    Text("Close")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .appleGlassButton()
                .controlSize(.large)

                Button {
                    HapticsPreference.impact()
                    center.checkNow(force: true)
                } label: {
                    Text("Retry")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .appleProminentButton()
                .tint(Color.rxAccentSolid)
                .controlSize(.large)
            }
        }
    }
}

// MARK: - Stepper & Progress Bars

private struct MobileUpdateStepper: View {
    let activeStep: Int
    let isReady: Bool

    private let steps: [LocalizedStringKey] = [
        "Download",
        "Verify",
        "Save IPA",
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(steps.indices, id: \.self) { index in
                if index > 0 {
                    let color: Color = {
                        if index <= activeStep {
                            return isReady ? Color.green.opacity(0.45) : Color.rxAccent.opacity(0.45)
                        }
                        return Color.primary.opacity(0.12)
                    }()
                    Capsule(style: .circular)
                        .fill(color)
                        .frame(height: 1.5)
                        .frame(maxWidth: .infinity)
                }

                let isDone = index < activeStep
                let isCurrent = index == activeStep
                let currentTint: Color = isReady ? .green : .rxAccent

                HStack(spacing: 4) {
                    if isDone {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    } else if isCurrent {
                        Circle()
                            .fill(currentTint)
                            .frame(width: 8, height: 8)
                            .padding(2)
                            .background(currentTint.opacity(0.18), in: Circle())
                    } else {
                        Circle()
                            .strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1.25)
                            .frame(width: 10, height: 10)
                            .padding(1)
                    }

                    Text(steps[index])
                        .font(.caption.weight(isCurrent || isDone ? .semibold : .medium))
                        .foregroundStyle(isCurrent ? Color.primary : (isDone ? Color.green : Color.secondary))
                        .fixedSize()
                }
            }
        }
    }
}

private struct MobileUpdateProgressBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            let clamped = max(0, min(1, progress))
            ZStack(alignment: .leading) {
                Capsule(style: .circular)
                    .fill(Color.primary.opacity(0.10))
                Capsule(style: .circular)
                    .fill(
                        LinearGradient(
                            colors: [Color.rxAccentSolid, Color.rxAccent],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(clamped > 0 ? 6 : 0, proxy.size.width * clamped))
                    .animation(.easeOut(duration: 0.16), value: clamped)
            }
        }
        .frame(height: 7)
    }
}

private struct MobileUpdateIndeterminateBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var travel = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let barWidth = max(56, width * 0.34)
            ZStack(alignment: .leading) {
                Capsule(style: .circular)
                    .fill(Color.primary.opacity(0.10))
                Capsule(style: .circular)
                    .fill(
                        LinearGradient(
                            colors: [Color.rxAccent.opacity(0.4), Color.rxAccentSolid, Color.rxAccent.opacity(0.4)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: barWidth)
                    .offset(x: travel ? (width - barWidth) : 0)
            }
        }
        .frame(height: 5)
        .clipShape(Capsule(style: .circular))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                travel = true
            }
        }
    }
}

// MARK: - Native Release Notes Markdown Renderer

private struct MobileReleaseNotesView: View {
    let markdown: String

    private var blocks: [MobileReleaseNotesBlock] {
        MobileReleaseNotesParser.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                switch block {
                case let .heading(level, text):
                    Text(styledInline(text))
                        .font(level <= 2 ? .subheadline.weight(.semibold) : .footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.top, index == 0 ? 0 : 6)
                        .fixedSize(horizontal: false, vertical: true)

                case .divider:
                    Divider()
                        .padding(.vertical, 4)

                case let .bullet(indent, text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle()
                            .fill(indent == 0 ? Color.rxAccent.opacity(0.8) : Color.secondary.opacity(0.6))
                            .frame(width: indent == 0 ? 5 : 3.5, height: indent == 0 ? 5 : 3.5)
                            .offset(y: -2)
                        Text(styledBullet(text))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(indent) * 14)

                case let .numbered(number, text):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(verbatim: "\(number).")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Text(styledInline(text))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                case let .codeBlock(code):
                    CodeBlock(code)

                case let .paragraph(text):
                    Text(styledInline(text))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func styledBullet(_ raw: String) -> AttributedString {
        if let colonRange = raw.range(of: ": "),
           colonRange.lowerBound > raw.startIndex
        {
            let prefix = String(raw[..<colonRange.lowerBound])
            let body = String(raw[colonRange.upperBound...])
            if let tint = conventionalCommitTint(for: prefix) {
                var head = AttributedString("\(prefix): ")
                head.font = .system(size: 12.5, weight: .semibold, design: .monospaced)
                head.foregroundColor = tint
                return head + styledInline(body)
            }
        }
        return styledInline(raw)
    }

    private func conventionalCommitTint(for prefix: String) -> Color? {
        let base: String = {
            if let paren = prefix.firstIndex(of: "("), prefix.hasSuffix(")") {
                return String(prefix[..<paren])
            }
            return prefix
        }()
        let cleaned = base.hasSuffix("!") ? String(base.dropLast()) : base
        switch cleaned {
        case "feat": return .rxAccent
        case "fix": return .orange
        case "perf": return .green
        case "refactor", "ci", "chore", "docs", "style", "test", "build": return .primary
        default: return nil
        }
    }

    private func styledInline(_ raw: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        guard var attributed = try? AttributedString(markdown: raw, options: options) else {
            return AttributedString(raw)
        }
        for run in attributed.runs {
            let range = run.range
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    attributed[range].font = .system(size: 12, weight: .medium, design: .monospaced)
                    attributed[range].foregroundColor = .primary
                    attributed[range].backgroundColor = Color.primary.opacity(0.08)
                } else if intent.contains(.stronglyEmphasized) {
                    attributed[range].foregroundColor = .primary
                }
            }
            if run.link != nil {
                attributed[range].foregroundColor = .rxAccent
            }
        }
        return attributed
    }
}

private enum MobileReleaseNotesBlock: Sendable {
    case heading(level: Int, text: String)
    case divider
    case bullet(indent: Int, text: String)
    case numbered(number: String, text: String)
    case codeBlock(String)
    case paragraph(String)
}

private enum MobileReleaseNotesParser {
    static func parse(_ markdown: String) -> [MobileReleaseNotesBlock] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MobileReleaseNotesBlock] = []
        var paragraphBuffer: [String] = []
        var inCodeFence = false
        var codeBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            blocks.append(.paragraph(paragraphBuffer.joined(separator: " ")))
            paragraphBuffer.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushParagraph()
                if inCodeFence {
                    blocks.append(.codeBlock(codeBuffer.joined(separator: "\n")))
                    codeBuffer.removeAll()
                    inCodeFence = false
                } else {
                    inCodeFence = true
                }
                continue
            }

            if inCodeFence {
                codeBuffer.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if isHorizontalRule(trimmed) {
                flushParagraph()
                blocks.append(.divider)
                continue
            }

            if let (level, heading) = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: level, text: heading))
                continue
            }

            if let (indent, text) = parseBullet(line) {
                flushParagraph()
                blocks.append(.bullet(indent: indent, text: text))
                continue
            }

            if let (number, text) = parseNumbered(trimmed) {
                flushParagraph()
                blocks.append(.numbered(number: number, text: text))
                continue
            }

            paragraphBuffer.append(trimmed)
        }

        if inCodeFence, !codeBuffer.isEmpty {
            blocks.append(.codeBlock(codeBuffer.joined(separator: "\n")))
        }
        flushParagraph()
        return blocks
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3 else { return false }
        return stripped.allSatisfy { $0 == "-" }
            || stripped.allSatisfy { $0 == "*" }
            || stripped.allSatisfy { $0 == "_" }
    }

    private static func parseHeading(_ trimmed: String) -> (Int, String)? {
        var hashes = 0
        for ch in trimmed {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard (1 ... 6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        let title = rest.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : (hashes, title)
    }

    private static func parseBullet(_ line: String) -> (Int, String)? {
        let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" })
        let rest = line.dropFirst(leadingSpaces.count)
        guard rest.count >= 2,
              let first = rest.first,
              first == "-" || first == "*" || first == "+",
              rest.dropFirst().first == " "
        else { return nil }
        let text = rest.dropFirst(2).trimmingCharacters(in: .whitespaces)
        let indent = leadingSpaces.contains("\t") ? 1 : (leadingSpaces.count / 2)
        return text.isEmpty ? nil : (min(indent, 2), text)
    }

    private static func parseNumbered(_ trimmed: String) -> (String, String)? {
        let digits = trimmed.prefix(while: \.isNumber)
        guard !digits.isEmpty else { return nil }
        let afterDigits = trimmed.dropFirst(digits.count)
        guard afterDigits.hasPrefix(". ") else { return nil }
        let text = afterDigits.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (String(digits), text)
    }
}
