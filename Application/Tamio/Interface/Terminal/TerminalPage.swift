//
//  TerminalPage.swift
//  Tamio (macOS)
//
//  A terminal inside the main window: the Terminal · Files · Monitor switcher,
//  text size, the snippets panel and Reconnect. The sidebar lists a server's
//  terminals, and its menu duplicates and closes them. Status bar: the
//  endpoint, then live figures while monitored.
//

import MachineStatusView
import SwiftUI
import TamioAssistant
import TamioAssistantUI
import TamioDesign
import TamioModule
import TamioTerminal

struct TerminalPage: View {
    @ObservedObject var context: TerminalManager.Context
    @EnvironmentObject var store: TamioStore

    @State private var interfaceToken = UUID()
    @StateObject private var findState = TerminalFindState()
    @ObservedObject private var floatingAI = MacTerminalAIFloatingController.shared
    @ObservedObject private var flightCoordinator = SSHFlightCoordinator.shared
    @Environment(\.isActivePage) private var isActive
    /// The snippets panel beside the terminal, shown or hidden for every terminal.
    @AppStorage(TerminalSnippetPanel.shownKey) private var snippetsShown = false
    @AppStorage(MacTerminalAIPanel.widthStorageKey) private var aiPanelWidth: Double = .init(MacTerminalAIPanel.defaultWidth)
    @State private var aiPanelShown = false
    @State private var aiPanelExpanded = false
    @State private var pageWidth: CGFloat = 1100

    private var isAIPoppedOutHere: Bool {
        floatingAI.isPoppedOut(for: context.id)
    }

    private var maxDockedAIWidth: CGFloat {
        max(500, min(860, pageWidth * 0.72))
    }

    private var effectiveAIWidth: CGFloat {
        if aiPanelExpanded {
            return max(560, min(840, pageWidth * 0.66))
        }
        return min(maxDockedAIWidth, max(MacTerminalAIPanel.minWidth, CGFloat(aiPanelWidth)))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    if context.closed {
                        disconnectedBanner
                    }
                    TerminalLiveAIBannerHost(
                        context: context,
                        isActive: isActive,
                        aiPanelShown: aiPanelShown,
                        isAIPoppedOutHere: isAIPoppedOutHere
                    ) {
                        if isAIPoppedOutHere {
                            floatingAI.focusFloatingWindow()
                        } else {
                            withAnimation(.snappy(duration: 0.22)) {
                                aiPanelShown = true
                                snippetsShown = false
                            }
                        }
                    }
                    ZStack(alignment: .topTrailing) {
                        surface
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if findState.isPresented {
                            MacTerminalFindBar(state: findState, terminal: context.termInterface)
                                .padding(12)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                        if let flight = flightCoordinator.activeFlights[context.id] {
                            SSHFlightOverlayView(flight: flight) {
                                withAnimation(.easeOut(duration: 0.28)) {
                                    flightCoordinator.dismiss(contextID: context.id)
                                }
                            }
                            .id(flight.id)
                            .transition(.opacity.combined(with: .scale(scale: 1.02)))
                            .zIndex(2)
                        }
                    }
                    .animation(.easeOut(duration: 0.28), value: flightCoordinator.activeFlights[context.id]?.id)
                }
                // No backdrop of our own: Ghostty paints its background with
                // `background-opacity`, so a translucent terminal shows the window
                // material underneath instead of an opaque fill.
                .clipShape(RoundedRectangle(cornerRadius: RX.Radius.lg, style: .continuous))
                // The terminal ends level with the sidebar's Settings row; the
                // live figures, while a monitor is open, take the margin under it.
                TerminalStatusBar(context: context)
                    .frame(height: RX.Space.s6)
            }
            .frame(minWidth: 260, maxWidth: .infinity)

            if aiPanelShown, !isAIPoppedOutHere {
                MacPanelResizeHandle(
                    width: $aiPanelWidth,
                    minWidth: MacTerminalAIPanel.minWidth,
                    maxWidth: maxDockedAIWidth,
                    defaultWidth: MacTerminalAIPanel.defaultWidth,
                    onDragBegan: {
                        if aiPanelExpanded {
                            aiPanelWidth = Double(effectiveAIWidth)
                            aiPanelExpanded = false
                        }
                    }
                )
                .padding(.bottom, RX.Space.s6)

                MacTerminalAIPanel(
                    context: context,
                    presentation: .docked,
                    isExpanded: aiPanelExpanded,
                    availableWidth: effectiveAIWidth,
                    onToggleExpand: {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                            aiPanelExpanded.toggle()
                        }
                    },
                    onPopOut: {
                        withAnimation(.snappy(duration: 0.22)) {
                            aiPanelShown = false
                            aiPanelExpanded = false
                        }
                        floatingAI.popOut(context: context) {
                            withAnimation(.snappy(duration: 0.24)) {
                                aiPanelShown = true
                                snippetsShown = false
                            }
                        }
                    },
                    close: {
                        withAnimation(.snappy(duration: 0.2)) {
                            aiPanelShown = false
                            aiPanelExpanded = false
                        }
                    }
                )
                .frame(width: effectiveAIWidth)
                .padding(.bottom, RX.Space.s6)
                .transition(.move(edge: .trailing).combined(with: .opacity)
                    .animation(.spring(response: 0.3, dampingFraction: 0.9)))
            } else if snippetsShown {
                TerminalSnippetPanel(context: context) { snippetsShown = false }
                    .frame(width: TerminalSnippetPanel.width)
                    .padding(.leading, RX.Space.s3)
                    .padding(.bottom, RX.Space.s6)
                    // Only the panel moves: the terminal takes its new width at
                    // once, not frame by frame, so its text never stutters.
                    .transition(.move(edge: .trailing).combined(with: .opacity)
                        .animation(.spring(response: 0.3, dampingFraction: 0.9)))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(width - pageWidth) > 1 { pageWidth = width }
        }
        .padding(.horizontal, RX.Space.s6)
        .padding(.top, RX.Space.s3)
        .pageChrome()
        // Closing and duplicating are in the sidebar's menu.
        .pageToolbar(
            primary: context.closed
                ? ToolbarAction(context.remoteType == .local ? LocalizedStringKey("New Shell") : LocalizedStringKey("Reconnect"), systemImage: "arrow.clockwise", primary: true) { context.reconnect() }
                : nil,
            trailingMetrics: .controlGroup
        ) {
            EmptyView()
        } trailing: {
            Group {
                Button {
                    store.terminalFontSize -= 1
                } label: {
                    Label("Smaller Text", rx: "textformat.size.smaller")
                }
                .disabled(store.terminalFontSize <= 4)
                .keyboardShortcut("-", modifiers: .command)
                .help(String(localized: "Smaller Text (\(store.terminalFontSize) pt)"))
                Button {
                    store.terminalFontSize += 1
                } label: {
                    Label("Larger Text", rx: "textformat.size.larger")
                }
                .disabled(store.terminalFontSize >= 30)
                .keyboardShortcut("+", modifiers: .command)
                .help(String(localized: "Larger Text (\(store.terminalFontSize) pt)"))
            }
            Toggle(isOn: Binding(
                get: { findState.isPresented },
                set: { next in
                    withAnimation(.snappy(duration: 0.18)) {
                        if next {
                            findState.present(on: context.termInterface)
                        } else {
                            findState.dismiss(on: context.termInterface)
                        }
                    }
                }
            )) {
                Label("Find", systemImage: "magnifyingglass")
            }
            .keyboardShortcut("f", modifiers: .command)
            .help(String(localized: "Find in terminal (⌘F)"))
            Toggle(isOn: Binding(
                get: { aiPanelShown || isAIPoppedOutHere },
                set: { next in
                    if isAIPoppedOutHere {
                        if next {
                            floatingAI.focusFloatingWindow()
                        } else {
                            floatingAI.closeFloatingWindow(redock: false)
                        }
                        return
                    }
                    withAnimation(.snappy(duration: 0.2)) {
                        aiPanelShown = next
                        if next { snippetsShown = false }
                    }
                }
            )) {
                Label("AI Copilot", systemImage: "sparkles")
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .help(String(localized: "Show or hide SSH AI Copilot (⇧⌘A)"))
            Toggle(isOn: Binding(
                get: { snippetsShown },
                set: { next in
                    withAnimation(.snappy(duration: 0.2)) {
                        snippetsShown = next
                        if next { aiPanelShown = false }
                    }
                }
            )) {
                // The Mac's own symbol, the mirror of the sidebar button's.
                Label("Snippets", systemImage: "sidebar.trailing")
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            .help(String(localized: "Show or hide the snippets panel (⌥⌘S)"))
        }
        .serverToolSwitcher(
            machine: context.remoteType == .machine && context.machine.isNotPlaceholder() ? context.machine.id : nil,
            current: .terminal
        )
        .onAppear {
            context.interfaceToken = interfaceToken
            context.termInterface.setActive(isActive)
        }
        .onChange(of: isActive) { active in
            context.termInterface.setActive(active)
        }
        .onDisappear {
            context.termInterface.setActive(false)
        }
    }

    @ViewBuilder var surface: some View {
        if context.interfaceToken == interfaceToken {
            context.termInterface
                .onChange(of: store.terminalFontSize) { newValue in
                    context.termInterface.setTerminalFontSize(with: newValue)
                }
                .onAppear {
                    context.termInterface.setTerminalFontSize(with: store.terminalFontSize, preferConfigured: false)
                }
        } else {
            EmptyStateView(
                "Terminal moved to another window",
                systemImage: "macwindow",
                actionTitle: "Bring Back Here"
            ) {
                context.interfaceToken = interfaceToken
            }
            .environment(\.colorScheme, .dark)
            .background(Color.rxTerminalBackground)
        }
    }

    var disconnectedBanner: some View {
        HStack(spacing: RX.Space.s2) {
            Text(context.remoteType == .local ? String(localized: "Shell exited") : String(localized: "Connection closed"))
                .foregroundStyle(.rxInk)
            Spacer()
        }
        .font(.rxBody)
        .padding(.horizontal, RX.Space.s3)
        .frame(height: 36)
        // Over the terminal, which is light in Light mode on glass.
        .background(Color.primary.opacity(0.1))
    }
}

/// Isolates live SSH operation observation to the active terminal page so inactive
/// mounted terminals never re-evaluate when AI streams or runs tools.
private struct TerminalLiveAIBannerHost: View {
    @ObservedObject var context: TerminalManager.Context
    let isActive: Bool
    let aiPanelShown: Bool
    let isAIPoppedOutHere: Bool
    let onInspect: () -> Void

    @State private var assistant = ServerAssistant.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeOperation: AssistantActivitySummary.SSHOperation? {
        let session = assistant.activeSession
        if session.approvalGate.hasPendingRequest, aiPanelShown || isAIPoppedOutHere {
            return nil
        }
        guard isActive, let op = session.activeSSHOperation else { return nil }
        if context.remoteType == .machine, context.machine.isNotPlaceholder() {
            if op.hosts.isEmpty || op.hosts.contains(context.machine.name) || op.hosts.contains(String(localized: "All Hosts")) {
                return op
            }
            return nil
        }
        return aiPanelShown || isAIPoppedOutHere ? op : nil
    }

    var body: some View {
        let op = activeOperation
        Group {
            if let op {
                TerminalLiveAIBanner(operation: op, onInspect: onInspect)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86), value: op?.id)
    }
}

/// Non-intrusive live banner above the SSH terminal while AI executes a remote command.
private struct TerminalLiveAIBanner: View {
    let operation: AssistantActivitySummary.SSHOperation
    let onInspect: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var pulse = false

    var body: some View {
        let bannerBackground = Color.accentColor.opacity(0.12)
        return HStack(alignment: .top, spacing: 8) {
            ZStack {
                if !reduceMotion, scenePhase == .active {
                    Circle()
                        .fill(Color.accentColor.opacity(0.32))
                        .frame(width: 14, height: 14)
                        .scaleEffect(pulse ? 1.35 : 0.85)
                        .opacity(pulse ? 0.15 : 0.85)
                        .onAppear {
                            withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                                pulse = true
                            }
                        }
                        .onDisappear { pulse = false }
                }
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
            }
            .frame(width: 14, height: 14)
            .padding(.top, 2)

            Image(systemName: "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.top, 2)

            Text(String(localized: "AI running on SSH:"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.rxInk)
                .fixedSize()
                .padding(.top, 1)

            if let cmd = operation.command, !cmd.isEmpty {
                AssistantBoundedScrollView(maxHeight: 36, showsIndicators: false) {
                    Text("$ \(cmd)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.rxInkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .help("$ \(cmd)")
            } else if let reason = operation.reason, !reason.isEmpty {
                AssistantBoundedScrollView(maxHeight: 36, showsIndicators: false) {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.rxInkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .help(reason)
            } else {
                Spacer(minLength: 8)
            }

            Button(String(localized: "Inspect"), action: onInspect)
                .font(.caption2.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .fixedSize()
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
        }
        .padding(.horizontal, RX.Space.s3)
        .padding(.vertical, 7)
        .background(bannerBackground)
    }
}

/// Live CPU, memory and traffic while a monitor is open on the server. The
/// address is not repeated here: the sidebar and the window title name the
/// server already.
private struct TerminalStatusBar: View {
    @ObservedObject var context: TerminalManager.Context
    @ObservedObject var monitors = MonitorCenter.shared

    var body: some View {
        HStack(spacing: RX.Space.s4) {
            Spacer(minLength: RX.Space.s2)
            if let session = monitors.session(for: context.machine.id) {
                LiveFigures(session: session)
            }
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(.rxInkSecondary)
        .padding(.horizontal, RX.Space.s1)
    }

    private struct LiveFigures: View {
        @ObservedObject var session: MonitorSession
        var body: some View {
            if session.status.hasData {
                Text("CPU \(RXFormat.percent(Double(session.status.processor.summary.sumUsed)))%")
                Text("Mem \(RXFormat.percent(session.status.memoryUsedPercent))%")
                Text("↓ \(RXFormat.rateString(Double(session.status.totalReceivePerSecond))) ↑ \(RXFormat.rateString(Double(session.status.totalTransmitPerSecond)))")
            }
        }
    }
}

enum TerminalSessionActions {
    @MainActor
    static func close(_ context: TerminalManager.Context) {
        let manager = TerminalManager.shared
        if manager.sessionAlive(forContext: context.id) {
            Dialogs.requiresConfirmation(
                message: String(localized: "Close the session on \(context.displayName)?"),
                confirmTitle: String(localized: "Close Session"),
                destructive: true
            ) { confirmed in
                if confirmed { manager.closeSession(withContextID: context.id) }
            }
        } else {
            manager.closeSession(withContextID: context.id)
        }
    }
}

extension TerminalManager.Context {
    /// The server's name, or `user@host` for a Quick Connect session.
    var displayName: String {
        if remoteType == .machine { return machine.name }
        if let command { return "\(command.username)@\(command.remoteAddress)" }
        return navigationTitle
    }

    /// A new terminal on the same server, with the same Quick Connect
    /// command, or on this Mac.
    @MainActor
    func duplicate() {
        if remoteType == .machine {
            AppRouter.shared.openTerminal(machine: machine.id, force: true)
        } else if remoteType == .local {
            AppRouter.shared.openLocalTerminal()
        } else if let command {
            AppRouter.shared.openTerminal(command: command)
        }
    }

    /// "Terminal" and its place among the server's terminals; the shell's
    /// own title (user@host: path) is too long for a row, so it is the
    /// row's tooltip.
    @MainActor
    var sidebarTitle: String {
        let siblings = TerminalManager.shared.sessionContexts.filter { $0.remoteType == .machine && $0.machine.id == machine.id }
        if let index = siblings.firstIndex(where: { $0.id == id }), siblings.count > 1 { return String(localized: "Terminal \(index + 1)") }
        return String(localized: "Terminal")
    }

    /// Reconnects with the details from when this session started. A local
    /// terminal gets a new shell in its place instead.
    @MainActor
    func reconnect() {
        guard closed else { return }
        if remoteType == .local {
            let fresh = TerminalManager.shared.restartLocalSession(self)
            if AppRouter.shared.route == .terminal(id) { AppRouter.shared.route = .terminal(fresh.id) }
            return
        }
        DispatchQueue.global().async {
            self.putInformation(String(localized: "[i] Reconnecting with the details from when this session started."))
            self.putInformation(String(localized: "    If the server was edited, open a new terminal instead."))
            self.processBootstrap()
        }
    }
}
