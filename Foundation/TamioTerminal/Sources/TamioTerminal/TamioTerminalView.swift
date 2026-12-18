import GhosttyTerminal
import SwiftUI

#if os(macOS)
    import AppKit

    /// Ghostty's native terminal view on this platform.
    public typealias PlatformTerminalView = AppTerminalView
#else
    import UIKit

    /// Lockable Ghostty terminal view on iOS (inspired by iGhostVT's LockableTerminalView):
    /// - `isInteractionLocked`: refuses touch hit testing and first responder to prevent accidental taps.
    /// - `isSoftwareKeyboardLocked`: keeps touches, scrolling, selection, and hardware keys working while suppressing the on-screen keyboard.
    @MainActor
    public final class TamioUITerminalView: UITerminalView {
        public var isInteractionLocked = false {
            didSet {
                guard isInteractionLocked, isFirstResponder else { return }
                resignFirstResponder()
            }
        }

        #if !targetEnvironment(macCatalyst)
            private lazy var suppressedInputView = UIView(frame: .zero)

            public var isSoftwareKeyboardLocked = false {
                didSet {
                    guard isSoftwareKeyboardLocked != oldValue else { return }
                    if isSoftwareKeyboardLocked {
                        inputAssistantItem.leadingBarButtonGroups = []
                        inputAssistantItem.trailingBarButtonGroups = []
                    }
                    if isFirstResponder { reloadInputViews() }
                }
            }

            override public var inputView: UIView? {
                isSoftwareKeyboardLocked ? suppressedInputView : super.inputView
            }

            override public var inputAccessoryView: UIView? {
                isSoftwareKeyboardLocked ? nil : super.inputAccessoryView
            }

            override public func toggleSoftwareKeyboard() {
                guard !isInteractionLocked, !isSoftwareKeyboardLocked else { return }
                super.toggleSoftwareKeyboard()
            }
        #endif

        override public var canBecomeFirstResponder: Bool {
            !isInteractionLocked && super.canBecomeFirstResponder
        }

        override public func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            isInteractionLocked ? nil : super.hitTest(point, with: event)
        }
    }

    public typealias PlatformTerminalView = TamioUITerminalView
#endif

/// One native terminal per SSH context. Copies of this SwiftUI value share the
/// same view/session, preserving scrollback when a terminal moves between windows.
public struct TamioTerminalView: Sendable {
    nonisolated let session: TamioTerminalSession

    public nonisolated init() { session = TamioTerminalSession() }

    /// A terminal running a shell on this Mac, Ghostty's own way, instead of
    /// showing an SSH session's output: the user's login shell in their home
    /// folder. Input and output never pass through Tamio.
    public nonisolated init(localShell: Bool) { session = TamioTerminalSession(localShell: localShell) }

    public nonisolated func write(_ string: String) {
        guard !string.isEmpty else { return }
        let data = Data(string.utf8)
        session.transcript.append(data)
        session.output.write(data)
    }

    public nonisolated func write(_ data: Data) {
        guard !data.isEmpty else { return }
        session.transcript.append(data)
        session.output.write(data)
    }

    public nonisolated func setTerminalFontSize(with size: Int, preferConfigured: Bool = false) {
        session.callbacks.setFontSize(size)
        let session = session
        DispatchQueue.main.async { session.applyFontSize(preferConfigured: preferConfigured) }
    }

    public nonisolated func requestTerminalSize() -> CGSize { session.callbacks.terminalSize }

    /// For a terminal kept mounted while another page is shown: a hidden
    /// terminal stops rendering and gives up keyboard focus (so typing never
    /// lands in a session you can't see); shown again, it takes focus back.
    @MainActor public func setActive(_ active: Bool) { session.setActive(active) }

    /// Executes a Ghostty binding action (e.g. `search:needle`, `navigate_search:next`, `end_search`, `scroll_to_bottom`).
    @MainActor @discardableResult
    public func performBindingAction(_ action: String) -> Bool {
        session.platformView().performBindingAction(action)
    }

    /// Reads the currently visible terminal viewport text from Ghostty.
    @MainActor public func readViewportText() -> String? {
        session.backend.readViewportText()
    }

    /// Returns the recent plain-text transcript captured from this session's output.
    public nonisolated func readTranscript() -> String {
        session.transcript.snapshot()
    }

    /// Sends text through the terminal's input callback (e.g. from a snippet panel or custom bar).
    public nonisolated func sendInputText(_ text: String) {
        session.callbacks.receiveInput(Data(text.utf8))
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
        @MainActor public func snapshotImage() -> UIImage? {
            session.platformView().snapshotImage()
        }

        @MainActor public func setInteractionLocked(_ locked: Bool) {
            session.platformView().isInteractionLocked = locked
        }

        @MainActor public func setSoftwareKeyboardLocked(_ locked: Bool) {
            session.platformView().isSoftwareKeyboardLocked = locked
        }

        @MainActor public func setInputAccessoryItems(_ items: [TerminalInputAccessoryItem]) {
            session.platformView().inputAccessoryItems = items
        }
    #endif

    @discardableResult
    public nonisolated func setupBufferChain(callback: ((String) -> Void)?) -> Self {
        session.callbacks.setInput(callback)
        return self
    }

    @discardableResult
    public nonisolated func setupTitleChain(callback: ((String) -> Void)?) -> Self {
        session.callbacks.setTitle(callback)
        return self
    }

    @discardableResult
    public nonisolated func setupBellChain(callback: (() -> Void)?) -> Self {
        session.callbacks.setBell(callback)
        return self
    }

    @discardableResult
    public nonisolated func setupSizeChain(callback: ((CGSize) -> Void)?) -> Self {
        session.callbacks.setResize(callback)
        return self
    }

    /// Called when a local shell has exited.
    @discardableResult
    public nonisolated func setupCloseChain(callback: (() -> Void)?) -> Self {
        session.callbacks.setClose(callback)
        return self
    }
}

extension TamioTerminalView: View {
    public var body: some View {
        TerminalSurfaceHost(session: session)
            .overlay(alignment: .top) { RemoteClipboardNoticeBar(notice: session.clipboardNotice) }
    }
}

/// The platform view itself, under the notices `TamioTerminalView` lays over it.
private struct TerminalSurfaceHost {
    let session: TamioTerminalSession
}

#if os(macOS)
    extension TerminalSurfaceHost: NSViewRepresentable {
        func makeNSView(context _: Context) -> AppTerminalView { session.platformView() }
        func updateNSView(_: AppTerminalView, context _: Context) {}
    }
#else
    extension TerminalSurfaceHost: UIViewRepresentable {
        func makeUIView(context _: Context) -> PlatformTerminalView { session.platformView() }
        func updateUIView(_: PlatformTerminalView, context _: Context) {}
    }
#endif

/// Bounded raw-output ring buffer that strips ANSI escapes lazily on `snapshot()`,
/// keeping high-throughput terminal streaming O(1) per chunk without per-chunk parsing.
final class TerminalTranscriptBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [Data] = []
    private var headIndex = 0
    private var totalBytes = 0
    private let maxBytes = 512_000

    func append(_ raw: String) {
        guard !raw.isEmpty else { return }
        append(Data(raw.utf8))
    }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if data.count >= maxBytes {
            chunks.removeAll(keepingCapacity: true)
            headIndex = 0
            let tail = Data(data.suffix(maxBytes))
            chunks.append(tail)
            totalBytes = tail.count
            return
        }
        chunks.append(data)
        totalBytes += data.count
        while totalBytes > maxBytes, headIndex < chunks.count {
            totalBytes -= chunks[headIndex].count
            chunks[headIndex] = Data()
            headIndex += 1
        }
        if headIndex > 64, headIndex * 2 >= chunks.count {
            chunks.removeFirst(headIndex)
            headIndex = 0
        }
    }

    func snapshot() -> String {
        let combined: Data = lock.withLock {
            guard totalBytes > 0 else { return Data() }
            var out = Data()
            out.reserveCapacity(totalBytes)
            for idx in headIndex ..< chunks.count {
                out.append(chunks[idx])
            }
            return out
        }
        guard !combined.isEmpty else { return "" }
        return Self.stripANSIBytes(combined)
    }

    private static func stripANSIBytes(_ data: Data) -> String {
        var cleaned = [UInt8]()
        cleaned.reserveCapacity(data.count)
        data.withUnsafeBytes { rawBuf in
            guard let bytes = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = rawBuf.count
            var i = 0
            // Skip any orphaned UTF-8 continuation bytes left after ring eviction.
            while i < count, (bytes[i] & 0xC0) == 0x80 {
                i += 1
            }
            while i < count {
                let b = bytes[i]
                if b == 0x1B {
                    let next = i + 1
                    if next < count {
                        let intro = bytes[next]
                        if intro == 0x5B { // '[' CSI sequence: ESC [ ... final byte 0x40-0x7E
                            var j = next + 1
                            while j < count {
                                let c = bytes[j]
                                j += 1
                                if c >= 0x40, c <= 0x7E { break }
                            }
                            i = j
                            continue
                        } else if intro == 0x5D { // ']' OSC sequence: ESC ] ... BEL or ESC \
                            var j = next + 1
                            while j < count {
                                let c = bytes[j]
                                if c == 0x07 {
                                    j += 1
                                    break
                                }
                                if c == 0x1B, j + 1 < count, bytes[j + 1] == 0x5C {
                                    j += 2
                                    break
                                }
                                j += 1
                            }
                            i = j
                            continue
                        }
                    }
                    i = min(count, next + 1)
                    continue
                }
                if b != 0x0D { // Strip CR
                    cleaned.append(b)
                }
                i += 1
            }
        }
        return String(decoding: cleaned, as: UTF8.self)
    }
}

/// Keeps a main-actor object whose teardown must happen on the main actor.
///
/// An SSH worker may drop the last reference to a session, and Ghostty's
/// coordinator tears its surface down from `deinit`; releasing the view on a
/// worker thread traps. The box hands the value back to the main actor first.
private final class MainActorBox<T: AnyObject>: @unchecked Sendable {
    private var value: T?

    init(_ value: T) { self.value = value }

    @MainActor var current: T? { value }

    deinit {
        guard let value else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { _ = value }
        } else {
            nonisolated(unsafe) let handoff = value
            DispatchQueue.main.async {
                MainActor.assumeIsolated { _ = handoff }
            }
        }
    }
}

/// Only the immutable/thread-safe transport objects cross queues. AppKit storage
/// and all Ghostty view operations are explicitly main-actor isolated.
final class TamioTerminalSession: @unchecked Sendable {
    let callbacks: TerminalCallbacks
    let backend: InMemoryTerminalSession
    let output: TerminalOutputBuffer
    let transcript = TerminalTranscriptBuffer()
    let localShell: Bool
    let clipboardNotice = RemoteClipboardNotice()
    @MainActor private var presentation: MainActorBox<TerminalPresentation>?

    init(localShell: Bool = false) {
        self.localShell = localShell
        let callbacks = TerminalCallbacks()
        self.callbacks = callbacks
        let backend = InMemoryTerminalSession(
            write: { callbacks.receiveInput($0) },
            resize: { callbacks.receiveSize(columns: Int($0.columns), rows: Int($0.rows)) }
        )
        self.backend = backend
        output = TerminalOutputBuffer { backend.receive($0) }
    }

    @MainActor func platformView() -> PlatformTerminalView {
        if let presentation = presentation?.current { return presentation.view }
        let presentation = TerminalPresentation(session: self)
        self.presentation = MainActorBox(presentation)
        return presentation.view
    }

    @MainActor func applyFontSize(preferConfigured: Bool) {
        presentation?.current?.applyFontSize(preferConfigured: preferConfigured)
    }

    @MainActor func setActive(_ active: Bool) {
        let view = platformView()
        view.setSurfaceVisible(active)
        #if os(macOS)
            if active {
                // After SwiftUI has shown the page, so the view is in its window.
                DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
            } else if view.window?.firstResponder === view {
                view.window?.makeFirstResponder(nil)
            }
        #elseif targetEnvironment(macCatalyst)
            if active {
                DispatchQueue.main.async { view.becomeFirstResponder() }
            } else if view.isFirstResponder {
                view.resignFirstResponder()
            }
        #else
            // Taking focus would raise the software keyboard; only let it go.
            if !active, view.isFirstResponder { view.resignFirstResponder() }
        #endif
    }
}

@MainActor
private final class TerminalPresentation: NSObject, TerminalSurfaceTitleDelegate,
    TerminalSurfaceBellDelegate, TerminalSurfaceLifecycleDelegate,
    TerminalSurfaceCloseDelegate, TerminalSurfaceClipboardConfirmationDelegate
{
    let view: PlatformTerminalView
    private let callbacks: TerminalCallbacks
    private let output: TerminalOutputBuffer
    private let clipboardNotice: RemoteClipboardNotice
    private var initialFontPreferenceApplied = false
    private var hasExplicitFontOverride = false
    private var didAttach = false

    /// Reached through the session's `MainActorBox`, so this runs on the main
    /// actor even when an SSH worker released the session's last reference.
    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        clipboardNotice.cancel()
    }

    init(session: TamioTerminalSession) {
        callbacks = session.callbacks
        output = session.output
        clipboardNotice = session.clipboardNotice
        view = PlatformTerminalView(frame: .zero)
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(configurationDidApply), name: TamioTerminalConfiguration.didApply, object: nil)
        view.delegate = self
        view.controller = TamioTerminalConfiguration.controller
        let fontSize = Float(Self.surfaceFontSize(TamioTerminalConfiguration.appliedFontSize ?? Double(callbacks.fontSize)))
        if session.localShell {
            // Ghostty runs the user's shell itself, in a pty of its own, and
            // asks to close once it exits (no wait, so that is at once).
            view.configuration = TerminalSurfaceOptions(
                backend: .exec, fontSize: fontSize, workingDirectory: NSHomeDirectory(), waitAfterCommand: false
            )
        } else {
            // Never the .exec backend for a server: SSH remains owned by Tamio.
            view.configuration = TerminalSurfaceOptions(backend: .inMemory(session.backend), fontSize: fontSize)
        }
    }

    func applyFontSize(preferConfigured: Bool) {
        if preferConfigured && initialFontPreferenceApplied { return }
        initialFontPreferenceApplied = true
        if preferConfigured, let configured = TamioTerminalConfiguration.appliedFontSize {
            _ = view.performBindingAction("set_font_size:\(Self.surfaceFontSize(configured))")
            return
        }
        hasExplicitFontOverride = !preferConfigured
        // Changing configuration.fontSize would recreate the surface and erase
        // scrollback. A binding action updates the existing surface in place.
        _ = view.performBindingAction("set_font_size:\(Self.surfaceFontSize(Double(callbacks.fontSize)))")
    }

    /// The size to give the surface for a font size in points. Ghostty's UIKit
    /// surface converts points at 96 dpi, as on iOS; on the Mac, Catalyst
    /// included, a point is 1/72 inch, as the AppKit surface takes it.
    static func surfaceFontSize(_ points: Double) -> Double {
        #if targetEnvironment(macCatalyst)
            points * 72 / 96
        #else
            points
        #endif
    }

    @objc private func configurationDidApply() {
        initialFontPreferenceApplied = true
        applyConfiguredFontSize()
    }

    private func applyConfiguredFontSize() {
        let size = TamioTerminalConfiguration.appliedFontSize ?? Double(callbacks.fontSize)
        _ = view.performBindingAction("set_font_size:\(Self.surfaceFontSize(size))")
    }

    func terminalDidAttachSurface(_: TerminalSurface) {
        if !didAttach {
            if hasExplicitFontOverride {
                _ = view.performBindingAction("set_font_size:\(Self.surfaceFontSize(Double(callbacks.fontSize)))")
            } else {
                applyConfiguredFontSize()
            }
            didAttach = true
        }
        output.setAttached(true)
    }

    func terminalDidDetachSurface() { output.setAttached(false) }
    func terminalDidChangeTitle(_ title: String) { callbacks.receiveTitle(title) }
    func terminalDidRingBell() { callbacks.receiveBell() }
    func terminalDidClose(processAlive _: Bool) { callbacks.receiveClose() }

    func terminalDidRequestClipboardConfirmation(_ request: TerminalClipboardConfirmationRequest) {
        switch request.kind {
        case .paste:
            break
        case .osc52Write:
            // A program copying (OSC 52) replaces what the user copied, so it
            // waits for the setting or for Allow Once on the notice.
            if RemoteClipboardPreference.allowsWrite {
                request.respond(allow: true)
            } else {
                clipboardNotice.hold(request)
            }
            return
        case .osc52Read:
            // Never: the clipboard may hold a password copied a moment ago.
            request.respond(allow: false)
            return
        }
        #if os(macOS)
            // Paste protection (Settings › Mouse & Clipboard) found line breaks
            // or control characters the shell would act on at once: ask first.
            let alert = NSAlert()
            alert.messageText = "Paste text that could run commands?"
            alert.informativeText = "It has line breaks or control characters, which a shell runs as soon as they are pasted. This warning is Paste protection under Settings › Mouse & Clipboard."
            alert.addButton(withTitle: "Paste")
            alert.addButton(withTitle: "Cancel")
            alert.accessoryView = Self.pastePreview(request.contents)
            let finish: (NSApplication.ModalResponse) -> Void = { response in
                request.respond(allow: response == .alertFirstButtonReturn)
            }
            if let window = view.window {
                alert.beginSheetModal(for: window, completionHandler: finish)
            } else {
                finish(alert.runModal())
            }
        #else
            request.respond(allow: true)
        #endif
    }

    #if os(macOS)
        /// The text about to be pasted, in a scrolling box, so what would run
        /// can be read before deciding.
        private static func pastePreview(_ contents: String) -> NSView {
            let frame = NSRect(x: 0, y: 0, width: 440, height: 110)
            let text = NSTextView(frame: frame)
            text.string = String(contents.prefix(4000))
            text.isEditable = false
            text.isSelectable = true
            text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            text.textContainerInset = NSSize(width: 4, height: 6)
            text.autoresizingMask = [.width]
            text.isVerticallyResizable = true
            text.textContainer?.widthTracksTextView = true
            let scroll = NSScrollView(frame: frame)
            scroll.documentView = text
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            return scroll
        }
    #endif
}
