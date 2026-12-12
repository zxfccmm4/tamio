//
//  MonitorPage.swift
//  Tamio (macOS)
//
//  A server's monitor (a session in the sidebar): the Terminal · Files · Monitor
//  switcher, Show in Menu Bar, Close; the page header, then the card grid.
//

import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule

struct MonitorPage: View {
    let session: MonitorSession
    @Environment(\.isActivePage) private var isActive
    @State private var mode: Mode = .overview

    fileprivate enum Mode: String, CaseIterable {
        case overview
        case charts
        case processes
        case containers
    }

    var body: some View {
        // Keep the selected tab, but mount metric observers only while visible.
        if isActive {
            MonitorPageContent(session: session, mode: $mode)
                .onAppear { session.holdDetail() }
                .onDisappear { session.releaseDetail() }
        }
    }
}

private struct MonitorPageContent: View {
    @ObservedObject var session: MonitorSession
    @EnvironmentObject var store: TamioStore
    @Binding var mode: MonitorPage.Mode

    var body: some View {
        PageScaffold {} trailing: {
            RXSegmented(selection: $mode, options: [
                .init(.overview, "Overview"),
                .init(.charts, "Charts"),
                .init(.processes, "Processes"),
                .init(.containers, "Containers"),
            ], caps: false)
            ToolbarAction("Show in Menu Bar", systemImage: "menubar.rectangle") {
                AppRouter.shared.showInMenuBar(machine: session.machine.id)
            }
            ToolbarAction("Close Monitor", systemImage: "xmark") {
                MonitorCenter.shared.end(session.id)
            }
        } header: {
            VStack(alignment: .leading, spacing: RX.Space.s4) {
                HStack(alignment: .center, spacing: RX.Space.s3) {
                    if let flag = session.machine.countryFlag {
                        Text(flag)
                            .font(.title2)
                    }
                    PageTitle(store.machineRedacted == .all ? String(localized: "Server") : session.machine.name)
                    Spacer(minLength: RX.Space.s2)
                    liveBadge
                }
                MonitorFacts(session: session, redactAddress: store.machineRedacted != .none)
            }
        } content: {
            if session.phase == .connected, session.status.hasData {
                Group {
                    switch mode {
                    case .overview:
                        MonitorDashboard(session: session)
                            .transition(.opacity.combined(with: .offset(y: 6)))
                    case .charts:
                        MacChartsDashboard(session: session)
                            .transition(.opacity.combined(with: .offset(y: 6)))
                    case .processes:
                        MacProcessesTab(session: session)
                            .transition(.opacity.combined(with: .offset(y: 6)))
                    case .containers:
                        MacContainersTab(session: session)
                            .transition(.opacity.combined(with: .offset(y: 6)))
                    }
                }
                .transition(.opacity.combined(with: .offset(y: 8)))
            } else {
                MonitorPlaceholder(session: session)
                    .transition(.opacity)
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: session.phase == .connected && session.status.hasData)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: mode)
        .serverToolSwitcher(machine: session.machine.id, current: .monitor)
    }

    @ViewBuilder
    private var liveBadge: some View {
        let isLive = session.phase == .connected && session.status.hasData
        let badgeColor: Color = switch session.phase {
        case .connected: isLive ? .rxSuccess : .rxWarning
        case .connecting: .rxWarning
        case .failed, .closed: .rxDanger
        }
        let label: String = switch session.phase {
        case .connected: isLive ? String(localized: "Live · \(session.refreshInterval)s") : String(localized: "Connecting…")
        case .connecting: String(localized: "Connecting…")
        case .failed: String(localized: "Offline")
        case .closed: String(localized: "Closed")
        }

        HStack(spacing: 6) {
            RXLivePulseDot(color: badgeColor, size: 7, isActive: isLive)
            Text(label)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(badgeColor)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(badgeColor.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(badgeColor.opacity(0.24), lineWidth: 0.6))
    }
}
