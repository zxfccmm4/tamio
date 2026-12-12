//
//  UpdateCenter.swift
//  Tamio (macOS)
//
//  Native GitHub Releases auto-updater + gentle sidebar notice:
//  - Works on every macOS build (ad-hoc and Developer ID signed, Release and Debug),
//    fetching the latest release from `zxfccmm4/tamio` on GitHub.
//  - Verifies SHA-256 asset digests when provided by GitHub, mounts the DMG,
//    stages `Tamio.app`, strips quarantine attributes, atomically swaps the
//    running app bundle (or installs into `/Applications/Tamio.app` when
//    launched from a read-only volume, App Translocation, or DerivedData),
//    and relaunches.
//

import AppKit
import SwiftUI
import TamioDesign
import TamioModule

@MainActor
final class UpdateCenter: ObservableObject {
    static let shared = UpdateCenter()

    static let repository = GitHubReleaseUpdater.defaultRepository

    typealias ReleaseInfo = GitHubReleaseInfo

    enum InstallStage: Equatable, Sendable {
        case verifying
        case extracting

        var title: String {
            switch self {
            case .verifying:
                String(localized: "Verifying checksum…")
            case .extracting:
                String(localized: "Extracting Tamio.app from disk image…")
            }
        }
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(ReleaseInfo)
        case downloading(ReleaseInfo, progress: Double, received: Int64, total: Int64, bytesPerSecond: Double)
        case installing(ReleaseInfo, stage: InstallStage)
        case readyToRelaunch(ReleaseInfo, stagedAppURL: URL)
        case relaunching(ReleaseInfo)
        case failed(String)
    }

    private static let autoCheckKey = "sb.moe.tamio.updates.autoCheck"
    private static let autoDownloadKey = "sb.moe.tamio.updates.autoDownload"
    private static let lastCheckKey = "sb.moe.tamio.updates.lastCheck"
    private static let skippedVersionKey = "sb.moe.tamio.updates.skippedVersion"
    private static let etagKey = "sb.moe.tamio.updates.etag"

    /// The version a background check found, shown in the sidebar until dealt with.
    @Published private(set) var available: String?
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

    var isRelaunching: Bool {
        if case .relaunching = state { return true }
        return false
    }

    /// Works across all macOS builds (Release and Debug, Developer ID and ad-hoc).
    let isSupported = true

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    static var releasesPageURL: URL {
        URL(string: "https://github.com/\(repository)/releases")!
    }

    static var releaseNotesURL: URL {
        URL(string: "https://github.com/\(repository)/releases/tag/v\(currentVersion)")!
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
            if let preview = UserDefaults.standard.string(forKey: "TamioPreviewUpdate"), !preview.isEmpty {
                available = preview
            }
            if let previewState = ProcessInfo.processInfo.environment["TAMIO_PREVIEW_UPDATE_STATE"], !previewState.isEmpty {
                applyDebugPreviewState(previewState)
                return
            }
        #endif

        // Keep Sparkle disabled unless explicitly testing a Sparkle feed, so its
        // unconfigured ed25519 signature check never blocks ad-hoc GitHub builds.
        if Self.debugFeed != nil {
            Mac.startUpdater()
        }

        scheduledLoopTask?.cancel()
        scheduledLoopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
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

    #if DEBUG
        private func applyDebugPreviewState(_ mode: String) {
            let sample = ReleaseInfo(
                version: "0.6.0",
                tagName: "v0.6.0-b46",
                title: "Tamio v0.6.0-b46",
                notes: """
                ### Changes
                - fix(monitor): tighten fleet polling edge cases and credit @dong4j
                - perf(macOS): reduce CPU usage with large SSH fleets (#1)
                - feat(update): redesign native Software Update sheet and ensure reliable restart

                ---
                ### Downloads
                - **iOS / iPadOS**: `TamioMobile-v0.6.0-b46.ipa` (unsigned sideloadable IPA for AltStore, SideStore, Sideloadly, Feather, or TrollStore)
                - **macOS**: `Tamio-v0.6.0-b46-macOS.dmg` (ad-hoc signed DMG; right-click → Open on first launch if Gatekeeper prompts)
                """,
                htmlURL: URL(string: "https://github.com/\(Self.repository)/releases/tag/v0.6.0-b46")!,
                downloadURL: URL(string: "https://github.com/\(Self.repository)/releases/download/v0.6.0-b46/Tamio-v0.6.0-b46-macOS.dmg")!,
                assetName: "Tamio-v0.6.0-b46-macOS.dmg",
                assetSize: 54_500_000,
                sha256: "8f3c2a9b4d71e60a1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d1e2f3a4b",
                publishedAt: Date().addingTimeInterval(-9 * 60)
            )
            let stagedPath = ProcessInfo.processInfo.environment["TAMIO_PREVIEW_UPDATE_STAGED_APP"]
                ?? Self.updatesCacheDirectory().appendingPathComponent("staged/Tamio.app").path
            let stagedURL = URL(fileURLWithPath: stagedPath)

            switch mode.lowercased() {
            case "checking":
                state = .checking
            case "uptodate":
                lastUpdateCheck = Date()
                state = .upToDate
            case "available":
                available = sample.version
                state = .available(sample)
            case "downloading":
                available = sample.version
                state = .downloading(sample, progress: 0.78, received: 42_510_000, total: 54_500_000, bytesPerSecond: 14_800_000)
            case "verifying":
                available = sample.version
                state = .installing(sample, stage: .verifying)
            case "extracting":
                available = sample.version
                state = .installing(sample, stage: .extracting)
            case "ready":
                available = sample.version
                state = .readyToRelaunch(sample, stagedAppURL: stagedURL)
            case "relaunching":
                available = sample.version
                state = .relaunching(sample)
            case "failed":
                state = .failed("Could not verify SHA-256 digest for Tamio-v0.6.0-b46-macOS.dmg. Check your connection and try again.")
            default:
                available = sample.version
                state = .available(sample)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                self.isPresentingSheet = true
            }
        }
    #endif

    static var debugFeed: String? {
        #if DEBUG
            ProcessInfo.processInfo.environment["TAMIO_UPDATE_FEED"]
        #else
            nil
        #endif
    }

    func checkNow(force: Bool = false) {
        if !force {
            if case let .readyToRelaunch(release, stagedAppURL) = state {
                if Self.isValidAppBundle(at: stagedAppURL) {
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
            if case .installing = state {
                isPresentingSheet = true
                return
            }
            if case .relaunching = state {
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

    func downloadAndInstall(_ release: ReleaseInfo) {
        guard !isRelaunching else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.performDownloadAndStage(release)
        }
    }

    func cancelActiveOperation() {
        guard !isRelaunching else { return }
        activeDownloader?.cancel()
        activeDownloader = nil
        activeTask?.cancel()
        activeTask = nil
        if case let .downloading(release, _, _, _, _) = state {
            state = .available(release)
        } else if case let .installing(release, _) = state {
            state = .available(release)
        } else if case .checking = state {
            state = .idle
        }
    }

    func skipVersion(_ version: String) {
        guard !isRelaunching else { return }
        skippedVersion = version
        if available == version {
            available = nil
        }
        state = .idle
        isPresentingSheet = false
    }

    func installDestinationURL() -> URL {
        #if DEBUG
            if let override = ProcessInfo.processInfo.environment["TAMIO_UPDATE_INSTALL_TARGET"], !override.isEmpty {
                return URL(fileURLWithPath: override).standardizedFileURL
            }
        #endif
        let currentURL = Bundle.main.bundleURL.standardizedFileURL
        let path = currentURL.path
        let isDevOrReadOnly = path.hasPrefix("/Volumes/")
            || path.contains("/AppTranslocation/")
            || path.contains("/DerivedData/")
            || path.contains("/Xcode/")
        if !isDevOrReadOnly, path.hasSuffix(".app"),
           FileManager.default.isWritableFile(atPath: currentURL.deletingLastPathComponent().path)
        {
            return currentURL
        }
        return URL(fileURLWithPath: "/Applications/Tamio.app")
    }

    func installAndRelaunch(_ release: ReleaseInfo, stagedAppURL: URL) {
        guard !isRelaunching else { return }
        guard Self.isValidAppBundle(at: stagedAppURL) else {
            state = .failed(String(localized: "The staged update could not be found on disk. Please download the update again."))
            return
        }

        let targetURL = installDestinationURL()
        state = .relaunching(release)

        do {
            try Self.launchSwapAndRelaunchScript(stagedAppURL: stagedAppURL, targetAppURL: targetURL)
            AppDelegate.shared?.prepareForUpdaterRestart()
            // Close the modal sheet before asking AppKit to terminate; calling
            // `NSApp.terminate(nil)` while a sheet is attached is silently ignored.
            isPresentingSheet = false
            Mac.terminate(forceFallback: true)
        } catch {
            state = .failed(error.localizedDescription)
        }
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
        request.setValue("Tamio/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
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
                if userInitiated { state = .upToDate }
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
                    state = .failed(String(localized: "No macOS disk image was found in the latest GitHub release."))
                }
                return
            }

            let isNewer = Self.compareVersions(release.version, Self.currentVersion) == .orderedDescending
            guard isNewer else {
                available = nil
                if userInitiated {
                    state = .upToDate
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
            state = .available(release)

            if !userInitiated, automaticallyDownloadsUpdates {
                await performDownloadAndStage(release)
            }
        } catch is CancellationError {
            if userInitiated { state = .idle }
        } catch {
            if userInitiated {
                state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Download, Verify & Stage

    private func performDownloadAndStage(_ release: ReleaseInfo) async {
        let updatesDir = Self.updatesCacheDirectory()
        let dmgURL = updatesDir.appendingPathComponent(release.assetName)
        let stagedAppURL = updatesDir.appendingPathComponent("staged/Tamio.app")

        state = .downloading(release, progress: 0, received: 0, total: release.assetSize, bytesPerSecond: 0)

        do {
            try FileManager.default.createDirectory(at: updatesDir, withIntermediateDirectories: true)
            let downloader = UpdateDownloadSession(tempFileExtension: "dmg", errorDomain: "UpdateCenter")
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

            try? FileManager.default.removeItem(at: dmgURL)
            try FileManager.default.moveItem(at: downloadedTempURL, to: dmgURL)

            if let expectedSHA = release.sha256 {
                state = .installing(release, stage: .verifying)
                let actualSHA = try await Task.detached(priority: .userInitiated) {
                    try Self.sha256Hex(of: dmgURL)
                }.value
                guard actualSHA.caseInsensitiveCompare(expectedSHA) == .orderedSame else {
                    try? FileManager.default.removeItem(at: dmgURL)
                    state = .failed(String(localized: "Downloaded update failed SHA-256 verification."))
                    return
                }
            }

            state = .installing(release, stage: .extracting)
            try await Task.detached(priority: .userInitiated) {
                try Self.extractAppFromDMG(dmgURL: dmgURL, stagedAppURL: stagedAppURL)
            }.value

            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                available = release.version
            }
            state = .readyToRelaunch(release, stagedAppURL: stagedAppURL)
        } catch is CancellationError {
            state = .available(release)
        } catch {
            activeDownloader = nil
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: - GitHub JSON & Disk Helpers

    private nonisolated static func isValidAppBundle(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else { return false }
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        return FileManager.default.fileExists(atPath: plistURL.path)
    }

    private nonisolated static func parseGitHubError(data: Data) -> String? {
        GitHubReleaseUpdater.parseError(data: data)
    }

    private nonisolated static func parseGitHubRelease(data: Data) -> ReleaseInfo? {
        GitHubReleaseUpdater.parseRelease(data: data, assetExtension: ".dmg", preferredNameKeywords: ["macos"])
    }

    private nonisolated static func updatesCacheDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let bundleID = Bundle.main.bundleIdentifier ?? "sb.moe.tamio"
        return caches.appendingPathComponent(bundleID, isDirectory: true).appendingPathComponent("Updates", isDirectory: true)
    }

    private nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        try GitHubReleaseUpdater.sha256Hex(of: fileURL)
    }

    private nonisolated static func extractAppFromDMG(dmgURL: URL, stagedAppURL: URL) throws {
        let attachResult = try runProcess(
            "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-nobrowse", "-readonly", "-plist"]
        )
        guard attachResult.status == 0,
              let plist = try? PropertyListSerialization.propertyList(from: attachResult.stdout, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let mountPath = entities.compactMap({ $0["mount-point"] as? String }).first
        else {
            throw NSError(domain: "UpdateCenter", code: 1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Could not mount the downloaded disk image."),
            ])
        }

        defer {
            _ = try? runProcess("/usr/bin/hdiutil", arguments: ["detach", mountPath, "-force"])
        }

        let mountURL = URL(fileURLWithPath: mountPath, isDirectory: true)
        let sourceAppURL = mountURL.appendingPathComponent("Tamio.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: sourceAppURL.path) else {
            throw NSError(domain: "UpdateCenter", code: 2, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Tamio.app was not found inside the downloaded disk image."),
            ])
        }

        let infoPlistURL = sourceAppURL.appendingPathComponent("Contents/Info.plist")
        if let infoData = try? Data(contentsOf: infoPlistURL),
           let info = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
           let bundleID = info["CFBundleIdentifier"] as? String
        {
            guard bundleID == "sb.moe.tamio" || bundleID == "sb.moe.tamio.debug" else {
                throw NSError(domain: "UpdateCenter", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: String(localized: "Unexpected bundle identifier in update: \(bundleID)"),
                ])
            }
        }

        let stagingRoot = stagedAppURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: stagedAppURL)

        let copyResult = try runProcess("/usr/bin/ditto", arguments: [sourceAppURL.path, stagedAppURL.path])
        guard copyResult.status == 0 else {
            throw NSError(domain: "UpdateCenter", code: 4, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Failed to stage Tamio.app for installation."),
            ])
        }

        // Remove quarantine on staged bundle so ad-hoc signed GitHub builds launch cleanly.
        _ = try? runProcess("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", stagedAppURL.path])
    }

    private nonisolated static func launchSwapAndRelaunchScript(stagedAppURL: URL, targetAppURL: URL) throws {
        let updatesDir = updatesCacheDirectory()
        try FileManager.default.createDirectory(at: updatesDir, withIntermediateDirectories: true)
        let scriptURL = updatesDir.appendingPathComponent("apply-update.sh")
        let logURL = updatesDir.deletingLastPathComponent().appendingPathComponent("update-apply.log")
        let pid = ProcessInfo.processInfo.processIdentifier

        let script = """
        #!/bin/sh
        set -eu

        OLD_PID="$1"
        STAGED="$2"
        TARGET="$3"
        STAGING_ROOT="$4"

        log() {
          printf '[%s] %s\\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1"
        }

        log "Updater started (pid=$$, waiting for old pid=$OLD_PID)"
        log "Staged: $STAGED"
        log "Target: $TARGET"

        i=0
        while kill -0 "$OLD_PID" 2>/dev/null; do
          i=$((i + 1))
          if [ "$i" -ge 75 ]; then
            log "Old process $OLD_PID still alive after 15s; sending SIGTERM"
            kill -TERM "$OLD_PID" 2>/dev/null || true
            break
          fi
          sleep 0.2
        done

        j=0
        while kill -0 "$OLD_PID" 2>/dev/null; do
          j=$((j + 1))
          if [ "$j" -ge 15 ]; then
            log "Old process $OLD_PID did not exit; aborting swap"
            exit 1
          fi
          sleep 0.2
        done

        # Brief pause so LaunchServices clears the exited process before relaunch.
        sleep 0.3

        if [ ! -d "$STAGED" ]; then
          log "Staged app missing at $STAGED"
          exit 1
        fi

        TARGET_DIR="$(dirname "$TARGET")"
        BACKUP="${TARGET}.previous"

        swap_unprivileged() {
          mkdir -p "$TARGET_DIR" || return 1
          rm -rf "$BACKUP" || return 1
          if [ -e "$TARGET" ]; then
            mv "$TARGET" "$BACKUP" || return 1
          fi
          if mv "$STAGED" "$TARGET" 2>/dev/null || { /usr/bin/ditto "$STAGED" "$TARGET" && rm -rf "$STAGED"; }; then
            rm -rf "$BACKUP" 2>/dev/null || true
            return 0
          fi
          if [ -e "$BACKUP" ] && [ ! -e "$TARGET" ]; then
            mv "$BACKUP" "$TARGET" 2>/dev/null || true
          fi
          return 1
        }

        if swap_unprivileged; then
          log "Swapped app bundle directly"
        else
          log "Direct swap failed; requesting administrator privileges"
          SWAP_HELPER="${STAGING_ROOT}/privileged-swap.sh"
          cat > "$SWAP_HELPER" << 'SWAPEOF'
        #!/bin/sh
        set -eu
        STAGED="$1"
        TARGET="$2"
        BACKUP="${TARGET}.previous"
        mkdir -p "$(dirname "$TARGET")"
        rm -rf "$BACKUP"
        if [ -e "$TARGET" ]; then
          mv "$TARGET" "$BACKUP"
        fi
        if mv "$STAGED" "$TARGET" 2>/dev/null || { /usr/bin/ditto "$STAGED" "$TARGET" && rm -rf "$STAGED"; }; then
          rm -rf "$BACKUP" 2>/dev/null || true
        else
          if [ -e "$BACKUP" ] && [ ! -e "$TARGET" ]; then
            mv "$BACKUP" "$TARGET" 2>/dev/null || true
          fi
          exit 1
        fi
        /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
        SWAPEOF
          chmod 700 "$SWAP_HELPER"
          if /usr/bin/osascript - "$SWAP_HELPER" "$STAGED" "$TARGET" << 'ASEOF'
        on run argv
          set helperPath to quoted form of (item 1 of argv)
          set stagedPath to quoted form of (item 2 of argv)
          set targetPath to quoted form of (item 3 of argv)
          do shell script helperPath & " " & stagedPath & " " & targetPath with administrator privileges
        end run
        ASEOF
          then
            log "Swapped app bundle with administrator privileges"
          else
            log "Privileged swap failed; restoring previous app if available"
            if [ -e "$BACKUP" ] && [ ! -e "$TARGET" ]; then
              mv "$BACKUP" "$TARGET" 2>/dev/null || true
            fi
            if [ -d "$TARGET" ]; then
              /usr/bin/open -n "$TARGET" 2>/dev/null || true
            fi
            exit 1
          fi
        fi

        /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
        /usr/bin/touch "$TARGET" 2>/dev/null || true
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET" 2>/dev/null || true

        log "Relaunching $TARGET"
        launched=0
        for attempt in 1 2 3; do
          if /usr/bin/open -n "$TARGET"; then
            launched=1
            break
          fi
          log "open -n attempt $attempt failed; retrying"
          sleep 0.5
        done
        if [ "$launched" -eq 0 ]; then
          log "open -n failed; falling back to plain open"
          /usr/bin/open "$TARGET" || true
        fi

        log "Cleaning up staging directory $STAGING_ROOT"
        rm -rf "$STAGING_ROOT"
        log "Update completed"
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        // Launch detached via nohup in a background subshell so the updater
        // script is reparented to launchd and survives the app's exit cleanly.
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = [
            "-c",
            "nohup /bin/sh \"$1\" \"$2\" \"$3\" \"$4\" \"$5\" </dev/null >\"$6\" 2>&1 &",
            "_",
            scriptURL.path,
            String(pid),
            stagedAppURL.path,
            targetAppURL.path,
            updatesDir.path,
            logURL.path,
        ]
        launcher.standardInput = FileHandle.nullDevice
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()
        launcher.waitUntilExit()
        guard launcher.terminationStatus == 0 else {
            throw NSError(domain: "UpdateCenter", code: 5, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Could not launch the update installer helper."),
            ])
        }
    }

    private nonisolated static func runProcess(_ path: String, arguments: [String]) throws -> (status: Int32, stdout: Data) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return (proc.terminationStatus, data)
    }
}

// MARK: - Sidebar Notice

/// "New version available" pill above Settings, reflecting live download / ready states.
struct UpdateNotice: View {
    @ObservedObject private var center = UpdateCenter.shared

    private var iconName: String {
        switch center.state {
        case .readyToRelaunch:
            "checkmark.circle.fill"
        default:
            "arrow.down.circle.fill"
        }
    }

    private var accentColor: Color {
        switch center.state {
        case .readyToRelaunch:
            .rxSuccess
        default:
            .rxAccent
        }
    }

    private var fillColor: Color {
        switch center.state {
        case .readyToRelaunch:
            .rxSuccessHalo
        default:
            .rxAccentFill
        }
    }

    private var headline: LocalizedStringKey {
        switch center.state {
        case .downloading:
            "Downloading update…"
        case .installing:
            "Preparing update…"
        case .readyToRelaunch:
            "Ready to restart"
        case .relaunching:
            "Restarting…"
        default:
            "New version available"
        }
    }

    private func subtitle(version: String) -> String {
        if case let .downloading(_, progress, _, _, _) = center.state {
            return "Tamio \(version) · \(Int((progress * 100).rounded()))%"
        }
        return "Tamio \(version)"
    }

    var body: some View {
        if let version = center.available {
            Button {
                center.checkNow()
            } label: {
                HStack(spacing: RX.Space.s2) {
                    Image(rx: iconName)
                        .font(.system(size: 15))
                        .foregroundStyle(accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(headline)
                            .font(.rxBodyStrong)
                            .foregroundStyle(.rxInk)
                            .fixedSize()
                        Text(verbatim: subtitle(version: version))
                            .font(.rxHelp.monospacedDigit())
                            .foregroundStyle(.rxInkSecondary)
                            .fixedSize()
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, RX.Space.s3)
                .padding(.vertical, RX.Space.s2)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(fillColor)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Show what is new and update"))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Redesigned Native Software Update Sheet

struct MacUpdateSheet: View {
    @ObservedObject private var center = UpdateCenter.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity)
                .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.88), value: stateAnimationKey)

            Hairline()

            HStack(spacing: RX.Space.s2) {
                footerButtons
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 540)
        .interactiveDismissDisabled(center.isRelaunching)
        .onExitCommand {
            guard !center.isRelaunching else { return }
            dismiss()
        }
    }

    private var stateAnimationKey: String {
        switch center.state {
        case .idle, .checking: "checking"
        case .upToDate: "upToDate"
        case let .available(r): "available-\(r.tagName)"
        case let .downloading(r, _, _, _, _): "downloading-\(r.tagName)"
        case let .installing(r, stage): "installing-\(r.tagName)-\(stage)"
        case let .readyToRelaunch(r, _): "ready-\(r.tagName)"
        case let .relaunching(r): "relaunching-\(r.tagName)"
        case .failed: "failed"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch center.state {
        case .idle, .checking:
            centeredStatusView(
                badge: .spinner,
                haloColor: .rxAccent,
                title: "Checking for Updates…",
                subtitle: "Looking for the latest Tamio release on GitHub.",
                metaPill: String(localized: "Current version \(UpdateCenter.currentVersion)")
            )

        case .upToDate:
            centeredStatusView(
                badge: .symbol("checkmark", .rxSuccess),
                haloColor: .rxSuccess,
                title: "Tamio Is Up to Date",
                subtitle: "Tamio \(UpdateCenter.currentVersion) is the latest available release.",
                metaPill: upToDateMetaPill
            )

        case let .available(release):
            releaseView(release, badge: StatusBadge(label: "New Update", symbol: "sparkles", tint: .rxAccent), hasStatus: false) {
                EmptyView()
            }

        case let .downloading(release, progress, received, total, speed):
            let pct = Int((progress * 100).rounded())
            releaseView(release, badge: StatusBadge(verbatim: "\(pct)%", symbol: "arrow.down", tint: .rxAccent), hasStatus: true) {
                statusCard(tint: .rxAccent, activeStep: 0, isRelaunchReady: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: RX.Space.s2) {
                            Text("Downloading \(release.assetName)")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.rxInk)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: RX.Space.s2)
                            Text(verbatim: "\(pct)%")
                                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.rxAccent)
                                .contentTransition(.numericText())
                        }

                        UpdateProgressBar(progress: progress)

                        HStack(spacing: RX.Space.s2) {
                            Text(verbatim: "\(RXFormat.bytesString(Double(received))) / \(RXFormat.bytesString(Double(total)))")
                                .font(.rxHelp.monospacedDigit())
                                .foregroundStyle(.rxInkSecondary)
                            Spacer(minLength: RX.Space.s2)
                            if speed > 0 {
                                Text(verbatim: RXFormat.rateString(speed))
                                    .font(.rxHelp.monospacedDigit())
                                    .foregroundStyle(.rxInkTertiary)
                            }
                        }
                    }
                }
            }

        case let .installing(release, stage):
            releaseView(
                release,
                badge: StatusBadge(
                    label: stage == .verifying ? "Verifying" : "Extracting",
                    symbol: stage == .verifying ? "checkmark.shield" : "shippingbox",
                    tint: .rxAccent
                ),
                hasStatus: true
            ) {
                statusCard(tint: .rxAccent, activeStep: 1, isRelaunchReady: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: RX.Space.s2) {
                            ProgressView()
                                .controlSize(.small)
                            Text(verbatim: stage.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.rxInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        UpdateIndeterminateBar()
                    }
                }
            }

        case let .readyToRelaunch(release, _):
            releaseView(release, badge: StatusBadge(label: "Ready", symbol: "checkmark.circle.fill", tint: .rxSuccess), hasStatus: true) {
                statusCard(tint: .rxSuccess, activeStep: 2, isRelaunchReady: true) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.rxSuccess)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Ready to Install & Relaunch")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.rxInk)
                            Text("Tamio will update \(center.installDestinationURL().path) and reopen automatically.")
                                .font(.rxHelp)
                                .foregroundStyle(.rxInkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
            }

        case let .relaunching(release):
            releaseView(release, badge: StatusBadge(label: "Restarting", symbol: "arrow.triangle.2.circlepath", tint: .rxAccent), hasStatus: true) {
                statusCard(tint: .rxAccent, activeStep: 2, isRelaunchReady: false) {
                    HStack(alignment: .center, spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Restarting Tamio…")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.rxInk)
                            Text("Applying the update and reopening automatically.")
                                .font(.rxHelp)
                                .foregroundStyle(.rxInkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

        case let .failed(message):
            failedView(message: message)
        }
    }

    private var upToDateMetaPill: String {
        if let last = center.lastUpdateCheck {
            return String(localized: "Version \(UpdateCenter.currentVersion) · Checked \(RXFormat.relative(last))")
        }
        return String(localized: "Version \(UpdateCenter.currentVersion)")
    }

    // MARK: - Release Layout

    private struct StatusBadge {
        enum LabelText {
            case localized(LocalizedStringKey)
            case verbatim(String)
        }

        let text: LabelText
        let symbol: String
        let tint: Color

        init(label: LocalizedStringKey, symbol: String, tint: Color) {
            text = .localized(label)
            self.symbol = symbol
            self.tint = tint
        }

        init(verbatim: String, symbol: String, tint: Color) {
            text = .verbatim(verbatim)
            self.symbol = symbol
            self.tint = tint
        }
    }

    private func releaseView(
        _ release: UpdateCenter.ReleaseInfo,
        badge: StatusBadge,
        hasStatus: Bool,
        @ViewBuilder status: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            releaseHeader(release, badge: badge)
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 16)

            if !release.notes.isEmpty {
                releaseNotesCard(release)
                    .padding(.horizontal, 24)
            }

            if hasStatus {
                status()
                    .padding(.horizontal, 24)
                    .padding(.top, release.notes.isEmpty ? 0 : 14)
            }
        }
        .padding(.bottom, 18)
    }

    private func releaseHeader(_ release: UpdateCenter.ReleaseInfo, badge: StatusBadge) -> some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                badge.tint.opacity(colorScheme == .dark ? 0.28 : 0.14),
                                Color.clear,
                            ],
                            center: .center,
                            startRadius: 6,
                            endRadius: 36
                        )
                    )
                    .frame(width: 72, height: 72)

                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 54, height: 54)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.14), radius: 8, y: 3)
            }
            .frame(width: 58, height: 58)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: RX.Space.s2) {
                    Text(verbatim: release.title)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.rxInk)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: RX.Space.s2)

                    HStack(spacing: 4) {
                        Image(systemName: badge.symbol)
                            .font(.system(size: 10, weight: .semibold))
                        Group {
                            switch badge.text {
                            case let .localized(key): Text(key)
                            case let .verbatim(raw): Text(verbatim: raw)
                            }
                        }
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    }
                    .foregroundStyle(badge.tint)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .circular)
                            .fill(badge.tint.opacity(colorScheme == .dark ? 0.20 : 0.11))
                            .overlay(
                                Capsule(style: .circular)
                                    .strokeBorder(badge.tint.opacity(0.26), lineWidth: 0.5)
                            )
                    )
                    .fixedSize()
                }

                HStack(spacing: 8) {
                    let targetLabel = release.version == UpdateCenter.currentVersion
                        ? release.tagName
                        : "v\(release.version)"
                    HStack(spacing: 4) {
                        Text(verbatim: "v\(UpdateCenter.currentVersion)")
                            .foregroundStyle(.rxInkSecondary)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.rxAccent)
                        Text(verbatim: targetLabel)
                            .foregroundStyle(.rxAccent)
                    }
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Color.rxAccentFill, in: Capsule(style: .circular))

                    if release.assetSize > 0 {
                        metaChip(icon: "internaldrive", text: RXFormat.bytesString(Double(release.assetSize)))
                    }

                    if let date = release.publishedAt {
                        metaChip(icon: "clock", text: RXFormat.relative(date))
                    }

                    if let sha = release.sha256 {
                        metaChip(icon: "checkmark.shield", text: "SHA-256")
                            .help("SHA-256: \(sha)")
                    }
                }
            }
        }
    }

    private func metaChip(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.rxInkTertiary)
            Text(verbatim: text)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.rxInkSecondary)
        }
        .fixedSize()
    }

    private func releaseNotesCard(_ release: UpdateCenter.ReleaseInfo) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: RX.Space.s2) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.plaintext")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.rxInkSecondary)
                    CapsLabel("Release Notes")
                }
                Spacer()
                Link(destination: release.htmlURL) {
                    HStack(spacing: 3) {
                        Text("View on GitHub")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.rxAccent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

            Hairline()

            ScrollView {
                UpdateReleaseNotesView(markdown: release.notes)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .frame(height: 220)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.rxSurfaceSunken.opacity(colorScheme == .dark ? 0.78 : 0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.rxHairline, lineWidth: 0.75)
        )
    }

    private func statusCard(
        tint: Color,
        activeStep: Int,
        isRelaunchReady: Bool,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            UpdatePipelineStepper(activeStep: activeStep, isRelaunchReady: isRelaunchReady)
            Hairline()
                .opacity(0.6)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(colorScheme == .dark ? 0.11 : 0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(colorScheme == .dark ? 0.30 : 0.22), lineWidth: 0.75)
        )
    }

    // MARK: - Centered Compact States

    private enum HeroBadge {
        case spinner
        case symbol(String, Color)
    }

    private func centeredStatusView(
        badge: HeroBadge,
        haloColor: Color,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        metaPill: String?
    ) -> some View {
        VStack(spacing: 14) {
            heroIconWithBadge(badge: badge, haloColor: haloColor)

            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.rxInk)
                    .multilineTextAlignment(.center)

                Text(subtitle)
                    .font(.rxBody)
                    .foregroundStyle(.rxInkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 380)
            }

            if let metaPill {
                Text(verbatim: metaPill)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.rxInkSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule(style: .circular)
                            .fill(Color.rxSurfaceSunken)
                            .overlay(Capsule(style: .circular).strokeBorder(Color.rxHairline, lineWidth: 0.75))
                    )
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .padding(.vertical, 36)
    }

    private func failedView(message: String) -> some View {
        VStack(spacing: 16) {
            heroIconWithBadge(badge: .symbol("exclamationmark", .rxWarning), haloColor: .rxWarning)

            VStack(spacing: 5) {
                Text("Update Failed")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.rxInk)
                Text("Tamio could not complete the software update.")
                    .font(.rxBody)
                    .foregroundStyle(.rxInkSecondary)
            }

            Text(verbatim: message)
                .font(.system(size: 12))
                .foregroundStyle(.rxInkSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: RX.Radius.lg, style: .continuous)
                        .fill(Color.rxSurfaceSunken)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: RX.Radius.lg, style: .continuous)
                        .strokeBorder(Color.rxHairline, lineWidth: 0.75)
                )
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 28)
        .padding(.vertical, 28)
    }

    private func heroIconWithBadge(badge: HeroBadge, haloColor: Color) -> some View {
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
                            endRadius: 48
                        )
                    )
                    .frame(width: 96, height: 96)

                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 68, height: 68)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.38 : 0.15), radius: 10, y: 4)
            }

            Group {
                switch badge {
                case .spinner:
                    Circle()
                        .fill(Color.rxSurface)
                        .frame(width: 26, height: 26)
                        .overlay(
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        )
                        .overlay(Circle().strokeBorder(Color.rxHairline, lineWidth: 0.75))
                        .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
                case let .symbol(name, color):
                    Circle()
                        .fill(color)
                        .frame(width: 24, height: 24)
                        .overlay(
                            Image(systemName: name)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                        )
                        .overlay(Circle().strokeBorder(Color.rxSurface, lineWidth: 2))
                        .shadow(color: color.opacity(0.35), radius: 4, y: 2)
                }
            }
            .offset(x: -10, y: -10)
        }
        .frame(width: 96, height: 86)
    }

    // MARK: - Footer Actions

    @ViewBuilder
    private var footerButtons: some View {
        switch center.state {
        case .checking:
            Text(verbatim: UpdateCenter.repository)
                .font(.rxHelp)
                .foregroundStyle(.rxInkTertiary)
            Spacer()
            Button("Cancel") {
                center.cancelActiveOperation()
                dismiss()
            }
            .buttonStyle(.rx)

        case .idle, .upToDate:
            Link(destination: UpdateCenter.releasesPageURL) {
                HStack(spacing: 4) {
                    Text("View Releases on GitHub")
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .font(.rxBody)
                .foregroundStyle(.rxAccent)
            }
            Spacer()
            Button("Check Again") {
                center.checkNow(force: true)
            }
            .buttonStyle(.rx)
            Button("Done") { dismiss() }
                .buttonStyle(.rxPrimary)
                .keyboardShortcut(.defaultAction)

        case let .available(release):
            Button("Skip This Version") {
                center.skipVersion(release.version)
            }
            .buttonStyle(.rxPlain)
            Spacer()
            Button("Later") { dismiss() }
                .buttonStyle(.rx)
            Button("Download & Install") {
                center.downloadAndInstall(release)
            }
            .buttonStyle(.rxPrimary)
            .keyboardShortcut(.defaultAction)

        case .downloading, .installing:
            Button("Cancel") {
                center.cancelActiveOperation()
            }
            .buttonStyle(.rx)
            Spacer()
            Button("Continue in Background") {
                dismiss()
            }
            .buttonStyle(.rx)

        case let .readyToRelaunch(release, stagedAppURL):
            Button("Later") { dismiss() }
                .buttonStyle(.rx)
            Spacer()
            Button("Install & Relaunch") {
                center.installAndRelaunch(release, stagedAppURL: stagedAppURL)
            }
            .buttonStyle(.rxPrimary)
            .keyboardShortcut(.defaultAction)

        case .relaunching:
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.rxAccent)
                Text("Closing Tamio to finish installation…")
                    .font(.rxHelp)
                    .foregroundStyle(.rxInkSecondary)
            }
            Spacer()

        case .failed:
            Link(destination: UpdateCenter.releasesPageURL) {
                HStack(spacing: 4) {
                    Text("Open Releases Page")
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .font(.rxBody)
                .foregroundStyle(.rxAccent)
            }
            Spacer()
            Button("Close") { dismiss() }
                .buttonStyle(.rx)
            Button("Retry") {
                center.checkNow(force: true)
            }
            .buttonStyle(.rxPrimary)
            .keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: - Pipeline Stepper & Progress Bars

private struct UpdatePipelineStepper: View {
    let activeStep: Int
    let isRelaunchReady: Bool

    private let steps: [LocalizedStringKey] = [
        "Download",
        "Verify & Extract",
        "Restart",
    ]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(steps.indices, id: \.self) { index in
                if index > 0 {
                    let connectorColor: Color = {
                        if index <= activeStep {
                            return isRelaunchReady ? Color.rxSuccess.opacity(0.42) : Color.rxAccent.opacity(0.45)
                        }
                        return Color.rxHairline
                    }()
                    Capsule(style: .circular)
                        .fill(connectorColor)
                        .frame(height: 1.5)
                        .frame(maxWidth: .infinity)
                }

                let isDone = index < activeStep
                let isCurrent = index == activeStep
                let currentTint: Color = isRelaunchReady ? .rxSuccess : .rxAccent
                let currentFill: Color = isRelaunchReady ? .rxSuccessHalo : .rxAccentFill

                HStack(spacing: 5) {
                    Group {
                        if isDone {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.rxSuccess)
                        } else if isCurrent {
                            Circle()
                                .fill(currentTint)
                                .frame(width: 8, height: 8)
                                .padding(2)
                                .background(currentFill, in: Circle())
                        } else {
                            Circle()
                                .strokeBorder(Color.rxInkTertiary.opacity(0.55), lineWidth: 1.25)
                                .frame(width: 10, height: 10)
                                .padding(1)
                        }
                    }

                    Text(steps[index])
                        .font(.system(size: 11, weight: isCurrent || isDone ? .semibold : .medium))
                        .foregroundStyle(isCurrent ? Color.rxInk : (isDone ? Color.rxSuccess : Color.rxInkTertiary))
                        .fixedSize()
                }
            }
        }
    }
}

private struct UpdateProgressBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            let clamped = max(0, min(1, progress))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.09))
                Capsule()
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
        .frame(height: 6)
    }
}

private struct UpdateIndeterminateBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var travel = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let barWidth = max(48, width * 0.34)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.09))
                Capsule()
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
        .clipShape(Capsule())
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                travel = true
            }
        }
    }
}

// MARK: - Native Release Notes Markdown Renderer

private struct UpdateReleaseNotesView: View {
    let markdown: String

    private var blocks: [ReleaseNotesBlock] {
        ReleaseNotesParser.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                switch block {
                case let .heading(level, text):
                    Text(styledInline(text))
                        .font(.system(size: level <= 2 ? 13.5 : 12.5, weight: .semibold))
                        .foregroundStyle(.rxInk)
                        .padding(.top, index == 0 ? 0 : 6)
                        .fixedSize(horizontal: false, vertical: true)

                case .divider:
                    Hairline()
                        .padding(.vertical, 4)

                case let .bullet(indent, text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle()
                            .fill(indent == 0 ? Color.rxAccent.opacity(0.75) : Color.rxInkTertiary)
                            .frame(width: indent == 0 ? 4.5 : 3.5, height: indent == 0 ? 4.5 : 3.5)
                            .offset(y: -2)
                        Text(styledBullet(text))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.rxInkSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(indent) * 14)

                case let .numbered(number, text):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(verbatim: "\(number).")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(.rxInkTertiary)
                        Text(styledInline(text))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.rxInkSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                case let .codeBlock(code):
                    CodeBlock(code)

                case let .paragraph(text):
                    Text(styledInline(text))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.rxInkSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func styledBullet(_ raw: String) -> AttributedString {
        // Highlight conventional-commit prefixes like `fix(monitor): ` cleanly
        // while keeping the entire bullet as one selectable attributed string.
        if let colonRange = raw.range(of: ": "),
           colonRange.lowerBound > raw.startIndex
        {
            let prefix = String(raw[..<colonRange.lowerBound])
            let body = String(raw[colonRange.upperBound...])
            if let tint = conventionalCommitTint(for: prefix) {
                var head = AttributedString("\(prefix): ")
                head.font = .system(size: 12, weight: .semibold, design: .monospaced)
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
        case "fix": return .rxWarning
        case "perf": return .rxSuccess
        case "refactor", "ci", "chore", "docs", "style", "test", "build": return .rxInk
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
                    attributed[range].font = .system(size: 11.5, weight: .medium, design: .monospaced)
                    attributed[range].foregroundColor = .rxInk
                    attributed[range].backgroundColor = Color.primary.opacity(0.07)
                } else if intent.contains(.stronglyEmphasized) {
                    attributed[range].foregroundColor = .rxInk
                }
            }
            if run.link != nil {
                attributed[range].foregroundColor = .rxAccent
            }
        }
        return attributed
    }
}

private enum ReleaseNotesBlock: Sendable {
    case heading(level: Int, text: String)
    case divider
    case bullet(indent: Int, text: String)
    case numbered(number: String, text: String)
    case codeBlock(String)
    case paragraph(String)
}

private enum ReleaseNotesParser {
    static func parse(_ markdown: String) -> [ReleaseNotesBlock] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [ReleaseNotesBlock] = []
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
