//
//  MacProcessesAndContainers.swift
//  Tamio (macOS)
//
//  Native macOS Processes table (sortable, searchable, SIGTERM / SIGKILL) and
//  Docker Containers dashboard (start / restart / stop) inside MonitorPage,
//  matching iOS ServerDetailView's Processes & Containers tabs.
//

import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule

// MARK: - Processes Tab

struct MacProcessesTab: View {
    let session: MonitorSession

    struct ProcessRow: Identifiable, Hashable {
        let id: Int
        let user: String
        let cpu: Double
        let mem: Double
        let command: String
    }

    enum SortKey: String, CaseIterable {
        case cpu, mem, pid
    }

    @State private var rows: [ProcessRow] = []
    @State private var search = ""
    @State private var sort: SortKey = .cpu
    @State private var loading = false
    @State private var actionToast: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var displayed: [ProcessRow] {
        let filtered = search.isEmpty ? rows : rows.filter {
            $0.command.localizedCaseInsensitiveContains(search)
                || $0.user.localizedCaseInsensitiveContains(search)
                || "\($0.id)".contains(search)
        }
        switch sort {
        case .cpu: return filtered.sorted { $0.cpu > $1.cpu }
        case .mem: return filtered.sorted { $0.mem > $1.mem }
        case .pid: return filtered.sorted { $0.id < $1.id }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                TextField("Filter processes…", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)

                RXSegmented(selection: $sort, options: [
                    .init(.cpu, "CPU"),
                    .init(.mem, "Memory"),
                    .init(.pid, "PID"),
                ], caps: false)

                Spacer()

                if loading { ProgressView().controlSize(.small) }
                Button("Refresh") { Task { await refresh() } }
                    .buttonStyle(.rx)
            }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("PID").frame(width: 64, alignment: .leading)
                    Text("User").frame(width: 84, alignment: .leading)
                    Text("CPU").frame(width: 58, alignment: .trailing)
                    Text("Mem").frame(width: 58, alignment: .trailing)
                    Text("Command").frame(maxWidth: .infinity, alignment: .leading)
                    Text("").frame(width: 72)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.rxInkSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()

                if displayed.isEmpty {
                    Text(loading ? String(localized: "Loading processes…") : String(localized: "No processes"))
                        .font(.subheadline)
                        .foregroundStyle(.rxInkSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(displayed.prefix(80)) { row in
                            MacProcessRowView(row: row) { force in
                                Task { await signal(pid: row.id, force: force) }
                            }
                            Divider().opacity(0.35)
                        }
                    }
                    .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86), value: sort)
                }
            }
            .rxCard()
        }
        .overlay(alignment: .top) {
            if let actionToast {
                Text(actionToast)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.accentColor, in: Capsule())
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .task(id: session.id) {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(nanoseconds: 5 * NSEC_PER_SEC)
            }
        }
    }

    private func refresh() async {
        guard !loading, session.phase == .connected else { return }
        loading = true
        defer { loading = false }
        let cmd = "ps -eo pid,user,%cpu,%mem,comm --no-headers 2>/dev/null || ps -axo pid,user,%cpu,%mem,comm | tail -n +2"
        guard let output = await session.run(cmd, timeout: 10) else { return }
        var parsed: [ProcessRow] = []
        for line in output.split(separator: "\n") {
            let parts = line.split(maxSplits: 4, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count >= 5,
                  let pid = Int(parts[0]),
                  let cpu = Double(parts[2]),
                  let mem = Double(parts[3])
            else { continue }
            parsed.append(ProcessRow(id: pid, user: String(parts[1]), cpu: cpu, mem: mem, command: String(parts[4])))
        }
        rows = parsed
    }

    private func signal(pid: Int, force: Bool) async {
        let flag = force ? "-9" : "-15"
        _ = await session.run("kill \(flag) \(pid)", timeout: 10)
        let msg = force ? String(localized: "Sent SIGKILL to PID \(pid)") : String(localized: "Sent SIGTERM to PID \(pid)")
        withAnimation(.snappy) { actionToast = msg }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation(.snappy) {
                if actionToast == msg { actionToast = nil }
            }
        }
        await refresh()
    }
}

// MARK: - Isolated Row Views (keeps hover redraws local to one row)

private struct MacProcessRowView: View {
    let row: MacProcessesTab.ProcessRow
    let onSignal: (_ force: Bool) -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            Text("\(row.id)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.rxInkSecondary)
                .frame(width: 64, alignment: .leading)
            Text(row.user)
                .font(.caption)
                .foregroundStyle(.rxInkSecondary)
                .lineLimit(1)
                .frame(width: 84, alignment: .leading)

            VStack(alignment: .trailing, spacing: 3) {
                Text(String(format: "%.1f%%", row.cpu))
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(row.cpu >= 50 ? .orange : .rxInk)
                    .contentTransition(.numericText())
                UsageBar(fraction: min(1, row.cpu / 100), color: row.cpu >= 50 ? .rxWarning : .rxAccent, height: 3)
            }
            .frame(width: 58, alignment: .trailing)

            VStack(alignment: .trailing, spacing: 3) {
                Text(String(format: "%.1f%%", row.mem))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.rxInkSecondary)
                    .contentTransition(.numericText())
                UsageBar(fraction: min(1, row.mem / 100), color: .rxSeries2, height: 3)
            }
            .frame(width: 58, alignment: .trailing)

            Text(row.command)
                .font(.caption.monospaced())
                .lineLimit(1)
                .help(row.command)
                .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button("Send SIGTERM (kill)") { onSignal(false) }
                Button("Force Kill (kill -9)", role: .destructive) { onSignal(true) }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(isHovered ? .rxInk : .rxInkSecondary)
            }
            .menuStyle(.borderlessButton)
            .frame(width: 72, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(isHovered ? Color.rxRowHover.opacity(0.65) : Color.clear, in: Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}

private struct MacContainerRowView: View {
    let item: MacContainersTab.ContainerRow
    let index: Int
    let isBusy: Bool
    let onAction: (String) -> Void
    @State private var isHovered = false

    var body: some View {
        let running = item.state.lowercased() == "running"
        HStack(spacing: 12) {
            RXLivePulseDot(color: running ? .green : .orange, size: 8, isActive: running)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.rxBodyStrong)
                Text("\(item.image) · \(item.status)")
                    .font(.caption)
                    .foregroundStyle(.rxInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .padding(.horizontal, 8)
            } else if running {
                Button("Restart") { onAction("restart") }
                    .buttonStyle(.rx)
                Button("Stop") { onAction("stop") }
                    .buttonStyle(.rx)
            } else {
                Button("Start") { onAction("start") }
                    .buttonStyle(.rxPrimary)
            }
        }
        .padding(12)
        .rxCard()
        .overlay(
            RoundedRectangle(cornerRadius: RX.Radius.card, style: .continuous)
                .strokeBorder(isHovered ? (running ? Color.green.opacity(0.32) : Color.orange.opacity(0.32)) : Color.clear, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .rxRise(index)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - Docker Containers Tab

struct MacContainersTab: View {
    let session: MonitorSession

    struct ContainerRow: Identifiable, Hashable {
        let id: String
        let name: String
        let image: String
        let state: String
        let status: String
    }

    @State private var containers: [ContainerRow] = []
    @State private var loading = false
    @State private var unavailable = false
    @State private var busyIDs: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(localized: "\(containers.count) containers"))
                    .font(.rxBodyStrong)
                    .foregroundStyle(.rxInkSecondary)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button("Refresh") { Task { await refresh() } }
                    .buttonStyle(.rx)
            }

            if unavailable {
                VStack(spacing: 8) {
                    Image(systemName: "shippingbox")
                        .font(.title2)
                        .foregroundStyle(.rxInkTertiary)
                    Text("Docker is not available on this server")
                        .font(.rxBodyStrong)
                        .foregroundStyle(.rxInkSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
                .rxCard()
            } else if containers.isEmpty {
                Text(loading ? String(localized: "Loading containers…") : String(localized: "No containers found"))
                    .font(.subheadline)
                    .foregroundStyle(.rxInkSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                    .rxCard()
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(Array(containers.enumerated()), id: \.element.id) { index, item in
                        MacContainerRowView(
                            item: item,
                            index: index,
                            isBusy: busyIDs.contains(item.id)
                        ) { action in
                            Task { await runDocker(action, id: item.id) }
                        }
                    }
                }
            }
        }
        .task(id: session.id) {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(nanoseconds: 8 * NSEC_PER_SEC)
            }
        }
    }

    private func refresh() async {
        guard !loading, session.phase == .connected else { return }
        loading = true
        defer { loading = false }
        let cmd = "command -v docker >/dev/null 2>&1 || { echo __NO_DOCKER__; exit 0; }; docker ps -a --format '{{.ID}}\\t{{.Names}}\\t{{.Image}}\\t{{.State}}\\t{{.Status}}' 2>/dev/null"
        guard let output = await session.run(cmd, timeout: 10) else { return }
        if output.contains("__NO_DOCKER__") {
            unavailable = true
            containers = []
            return
        }
        unavailable = false
        var parsed: [ContainerRow] = []
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 5 else { continue }
            parsed.append(ContainerRow(id: parts[0], name: parts[1], image: parts[2], state: parts[3], status: parts[4]))
        }
        containers = parsed
    }

    private func runDocker(_ action: String, id: String) async {
        busyIDs.insert(id)
        defer { busyIDs.remove(id) }
        _ = await session.run("docker \(action) \(id)", timeout: 20)
        await refresh()
    }
}
