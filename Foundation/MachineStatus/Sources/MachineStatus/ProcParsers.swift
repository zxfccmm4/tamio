//
//  ProcParsers.swift
//  MachineStatus
//
//  Pure parsers for Linux /proc and os-release payloads, extracted from
//  the ServerStatus remote initializers so they can be unit tested
//  offline with fixtures.
//

import Foundation

enum ProcParsers {
    /// Splits on runs of whitespace: /proc files and tool outputs pad
    /// columns with variable-width spaces.
    static func splitWhitespaceRuns(_ line: String) -> [Substring] {
        line.split(whereSeparator: \.isWhitespace)
    }

    static func splitWhitespaceRuns(_ line: Substring) -> [Substring] {
        line.split(whereSeparator: \.isWhitespace)
    }

    private static func trimASCIIWhitespace(_ slice: Substring) -> Substring {
        var start = slice.startIndex
        var end = slice.endIndex
        while start < end, slice[start].isWhitespace {
            start = slice.index(after: start)
        }
        while end > start, slice[slice.index(before: end)].isWhitespace {
            end = slice.index(before: end)
        }
        return slice[start ..< end]
    }

    // MARK: - /proc/meminfo

    /// Parses `/proc/meminfo` content into a keyed dictionary (values in kB).
    static func parseMeminfo(_ raw: String) -> [String: Double] {
        var info = [String: Double]()
        info.reserveCapacity(48)
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let cut = splitWhitespaceRuns(rawLine)
            guard cut.count == 3, cut[2].caseInsensitiveCompare("kB") == .orderedSame else {
                continue
            }
            let keySlice = cut[0].hasSuffix(":") ? cut[0].dropLast() : cut[0]
            if let value = Double(cut[1]) {
                info[keySlice.uppercased()] = value
            }
        }
        return info
    }

    // MARK: - /proc/stat

    /// Parses one `/proc/stat` sample into the aggregate "cpu" row and
    /// per-core rows.
    static func parseProcStat(_ raw: String)
        -> (summary: ServerStatus.ProcessInfoElement?, cores: [String: ServerStatus.ProcessInfoElement])
    {
        var result = [String: ServerStatus.ProcessInfoElement]()
        var summary: ServerStatus.ProcessInfoElement?
        for rawLine in raw.split(whereSeparator: \.isNewline) {
            let line = trimASCIIWhitespace(rawLine)
            guard line.hasPrefix("cpu") else {
                continue
            }
            let lineElement = splitWhitespaceRuns(line)
            guard lineElement.count == 11 else {
                continue
            }
            let key = String(lineElement[0])
            let element = ServerStatus.ProcessInfoElement(
                user: Float(lineElement[1]) ?? 0,
                nice: Float(lineElement[2]) ?? 0,
                system: Float(lineElement[3]) ?? 0,
                idle: Float(lineElement[4]) ?? 0,
                iowait: Float(lineElement[5]) ?? 0,
                irq: Float(lineElement[6]) ?? 0,
                softIrq: Float(lineElement[7]) ?? 0,
                steal: Float(lineElement[8]) ?? 0,
                guest: Float(lineElement[9]) ?? 0
            )
            if key == "cpu" {
                summary = element
            } else {
                result[key] = element
            }
        }
        return (summary, result)
    }

    /// Computes usage percentages between two /proc/stat samples.
    /// Returns zeros when counters did not advance (idle machine), rather
    /// than dividing by zero and feeding NaN into the UI.
    static func calculatePercent(
        priv: ServerStatus.ProcessInfoElement,
        curr: ServerStatus.ProcessInfoElement
    ) -> ServerStatus.ProcessPercentInfo {
        let preAll = priv.user + priv.nice + priv.system + priv.idle + priv.iowait + priv.irq + priv.softIrq + priv.steal + priv.guest
        let nowAll = curr.user + curr.nice + curr.system + curr.idle + curr.iowait + curr.irq + curr.softIrq + curr.steal + curr.guest

        let total = nowAll - preAll
        guard total > 0 else {
            return ServerStatus.ProcessPercentInfo()
        }
        let privUsedTotal = priv.user + priv.nice + priv.system + priv.iowait
        let currUsedTotal = curr.user + curr.nice + curr.system + curr.iowait

        return ServerStatus.ProcessPercentInfo(
            system: (curr.system - priv.system) / total * 100,
            user: (curr.user - priv.user) / total * 100,
            iowait: (curr.iowait - priv.iowait) / total * 100,
            nice: (curr.nice - priv.nice) / total * 100,
            sum: (currUsedTotal - privUsedTotal) / total * 100
        )
    }

    // MARK: - merged monitor script

    /// Splits the merged monitor script's output into named sections. The
    /// script echoes a marker line ahead of each command's payload and
    /// only a full-line match opens a section; kernel /proc payloads, df
    /// rows and os-release assignments can never consist of just the
    /// marker, so sections cannot collide with remote content the way a
    /// bare token like "[*******]" could sit inside one payload.
    static func splitMonitorSections(_ raw: String) -> [String: String] {
        var buckets = [String: [Substring]]()
        buckets.reserveCapacity(16)
        var current: String?
        let prefix = ServerStatus.sectionMarkerPrefix
        let suffix = ServerStatus.sectionMarkerSuffix
        for line in raw.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = trimASCIIWhitespace(line)
            if trimmed.hasPrefix(prefix), trimmed.hasSuffix(suffix) {
                let name = String(trimmed.dropFirst(prefix.count).dropLast(suffix.count))
                current = name
                buckets[name] = []
                continue
            }
            if let current {
                buckets[current, default: []].append(line)
            }
        }
        var sections = [String: String](minimumCapacity: buckets.count)
        for (name, lines) in buckets {
            sections[name] = lines.isEmpty ? "" : (lines.joined(separator: "\n") + "\n")
        }
        return sections
    }

    // MARK: - /proc/uptime

    /// Parses the first field of `/proc/uptime` ("773229.50 1531748.20").
    static func parseUptime(_ intake: String) -> Double {
        Double(splitWhitespaceRuns(intake).first ?? "") ?? 0
    }

    // MARK: - /etc/os-release

    static func stripSurroundingQuotes(_ str: String) -> String {
        guard str.count > 2 else { return str }
        let doubleQuoted = str.hasPrefix("\"") && str.hasSuffix("\"")
        let singleQuoted = str.hasPrefix("'") && str.hasSuffix("'")
        guard doubleQuoted || singleQuoted else { return str }
        return String(str.dropFirst().dropLast())
    }

    /// Extracts a display name from /etc/os-release content, preferring
    /// PRETTY_NAME over NAME, unquoting the value.
    static func parseOsReleaseName(_ intake: String) -> String {
        var pretty: String?
        var name: String?
        for line in intake.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("PRETTY_NAME=") {
                pretty = String(line.dropFirst("PRETTY_NAME=".count))
                break
            }
            if line.hasPrefix("NAME=") {
                name = String(line.dropFirst("NAME=".count))
            }
        }
        if let pretty {
            return stripSurroundingQuotes(pretty)
        }
        if let name {
            return stripSurroundingQuotes(name)
        }
        return "Generic Linux"
    }

    // MARK: - /proc/loadavg

    /// Parses `/proc/loadavg` ("0.27 0.34 0.39 2/916 23817") into
    /// load averages and process counters.
    static func parseLoadavg(_ intake: String) -> ServerStatus.SystemLoadInternal {
        var ret = ServerStatus.SystemLoadInternal()
        let cut = splitWhitespaceRuns(intake)
        guard cut.count == 5 else { return .init() }
        if let l1 = Float(cut[0]), l1 != .infinity { ret.load1avg = l1 } else { return .init() }
        if let l5 = Float(cut[1]), l5 != .infinity { ret.load5avg = l5 } else { return .init() }
        if let l15 = Float(cut[2]), l15 != .infinity { ret.load15avg = l15 } else { return .init() }
        let process = cut[3].split(separator: "/", omittingEmptySubsequences: false)
        if process.count == 2,
           let running = Int(process[0]),
           let total = Int(process[1])
        {
            ret.runningProcess = running
            ret.totalProcess = total
        } else {
            return .init()
        }
        return ret
    }

    // MARK: - df -Pk

    /// Formats a 1024-block count the way `df -h` would ("935M", "98G",
    /// "1.8T"), so the model keeps serving display-ready strings.
    static func formatKilobytes(_ kilobytes: Int) -> String {
        let units = ["K", "M", "G", "T", "P"]
        var value = Double(kilobytes)
        var index = 0
        while value >= 1024, index < units.count - 1 {
            value /= 1024
            index += 1
        }
        if index == 0 || value >= 10 {
            return "\(Int(value.rounded()))\(units[index])"
        }
        return String(format: "%.1f%@", value, units[index])
    }

    /// Filesystems that are not disks a person thinks of: memory-backed
    /// ones, container layers, snap images, and the system's own mounts.
    static let pseudoDevices: Set<String> = [
        "tmpfs", "devtmpfs", "udev", "shm", "overlay", "none", "nsfs", "cgroup", "cgroup2",
        "efivarfs", "squashfs", "devfs", "map auto_home", "proc", "sysfs", "fusectl",
    ]

    /// Mount points under which only containers, snaps and the system mount
    /// things: Docker's overlays, Kubernetes' volumes, /run, /sys, /proc, /dev.
    static let systemMountPrefixes = [
        "/var/lib/docker/", "/var/lib/containerd/", "/var/lib/containers/", "/var/lib/kubelet/",
        "/run/", "/var/run/", "/snap/", "/var/snap/", "/sys/", "/proc/", "/dev/",
        "/System/Volumes/", "/private/var/", "/Library/Developer/CoreSimulator/",
    ]

    /// Whether a df line is clutter rather than a disk: what `systemMountPrefixes`
    /// and `pseudoDevices` name, and loop devices (snaps). The Mac's data volume
    /// is the one /System/Volumes mount that is kept.
    static func isSystemMount(device: String, mount: String) -> Bool {
        if mount == "/System/Volumes/Data" { return false }
        if ["/run", "/var/run", "/sys", "/proc", "/dev"].contains(mount) { return true }
        if pseudoDevices.contains(device) || device.hasPrefix("/dev/loop") { return true }
        // Under a hidden folder: Time Machine's snapshots, and the like.
        if mount.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { return true }
        return systemMountPrefixes.contains { mount.hasPrefix($0) }
    }

    /// Parses `df -Pk` output (POSIX: one line per filesystem, sizes in
    /// 1024-blocks) into display-ready elements. Unlike `df -h`, -P never
    /// wraps a long device name onto its own line, and the mount point is
    /// the trailing columns, so spaces in it survive.
    static func parseDfPk(_ raw: String) -> [ServerStatus.FileSystemInfo.FileSystemInfoElement] {
        var result = [ServerStatus.FileSystemInfo.FileSystemInfoElement]()
        // Disks already listed, by device: a disk mounted again elsewhere
        // (a bind mount) shows once, at its first mount point.
        var devices = Set<String>()
        for line in raw.split(whereSeparator: \.isNewline).dropFirst() {
            let cut = splitWhitespaceRuns(line)
            guard cut.count >= 6,
                  let size = Int(cut[1]),
                  let used = Int(cut[2]),
                  let free = Int(cut[3]),
                  cut[4].hasSuffix("%"),
                  let percent = Float(cut[4].dropLast())
            else {
                continue
            }
            let mount = cut[5...].joined(separator: " ")
            // Skip pseudo and empty filesystems (udev reports 0 available).
            guard mount.hasPrefix("/"), free > 0 else {
                continue
            }
            let device = String(cut[0])
            guard !isSystemMount(device: device, mount: mount) else { continue }
            if device.hasPrefix("/dev/"), !devices.insert(device).inserted { continue }
            result.append(.init(
                mountPoint: mount,
                size: formatKilobytes(size),
                used: formatKilobytes(used),
                free: formatKilobytes(free),
                percent: percent
            ))
        }
        return result
    }
}
