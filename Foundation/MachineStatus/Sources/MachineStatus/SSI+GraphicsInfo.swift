//
//  SSI+GraphicsInfo.swift
//
//
//  Created by Lakr Aream on 2022/3/2.
//

import Foundation
import NSRemoteShell

public extension ServerStatus {
    /// Emitted by `graphicsScript` when `nvidia-smi` is absent or returns no
    /// usable GPU so subsequent monitor ticks skip spawning the GPU channel.
    static let noNvidiaGPUSentinel = "__TAMIO_NO_GPU__"

    /// Server NVIDIA GPU readings parsed from compact `nvidia-smi --query-gpu` CSV.
    struct GraphicsInfo: Codable, Equatable, Sendable {
        /// Driver version reported by `nvidia-smi` (displayed in the GPU card header).
        public let version: String
        public let units: [SingleGraphicsInfo]

        public enum ProbeOutcome: Equatable, Sendable {
            case available(GraphicsInfo)
            case unavailable
            case transientFailure
        }

        enum CodingKeys: String, CodingKey {
            case version = "cuda_version"
            case units = "gpu"
        }

        public init(version: String = "unknown", units: [SingleGraphicsInfo] = []) {
            self.version = version
            self.units = units
        }

        public init?(withRemote shell: NSRemoteShell, timeout: Double) {
            guard case let .available(info) = Self.probe(withRemote: shell, timeout: timeout) else {
                return nil
            }
            self = info
        }

        public static func probe(withRemote shell: NSRemoteShell, timeout: Double) -> ProbeOutcome {
            let output = downloadResultFrom(shell: shell, command: ServerStatus.graphicsScript, timeout: timeout)
            return parseCSV(output)
        }

        /// Parses CSV rows from:
        /// `nvidia-smi --query-gpu=uuid,name,memory.total,memory.used,memory.free,vbios_version,fan.speed,utilization.gpu,utilization.memory,driver_version --format=csv,noheader,nounits`
        public static func parseCSV(_ raw: String) -> ProbeOutcome {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .transientFailure }
            if trimmed.contains(ServerStatus.noNvidiaGPUSentinel) {
                return .unavailable
            }

            var units: [SingleGraphicsInfo] = []
            var driverVersion = "unknown"

            for lineSub in trimmed.split(whereSeparator: \.isNewline) {
                let line = lineSub.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                let fields = line.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard fields.count >= 10 else { continue }

                let uuid = fields[0]
                guard !uuid.isEmpty else { continue }
                let name = fields[1]
                let memTotal = parseNumericField(fields[2])
                let memUsed = parseNumericField(fields[3])
                let memFree = parseNumericField(fields[4])
                let vbios = normalizeDisplayField(fields[5])
                let fan = normalizeFanSpeed(fields[6])
                let gpuUtil = parseNumericField(fields[7])
                let memUtil = parseNumericField(fields[8])
                let driver = normalizeDisplayField(fields[9])
                if driverVersion == "unknown", !driver.isEmpty, driver != "N/A" {
                    driverVersion = driver
                }

                units.append(
                    SingleGraphicsInfo(
                        uuid: uuid,
                        name: name,
                        memory: .init(total: memTotal, used: memUsed, free: memFree),
                        vbios_version: vbios,
                        fan_speed: fan,
                        utilization: .init(gpu_util: gpuUtil, memory_util: memUtil)
                    )
                )
            }

            guard !units.isEmpty else { return .transientFailure }
            return .available(GraphicsInfo(version: driverVersion, units: units))
        }

        private static func parseNumericField(_ raw: String) -> Float {
            if raw.isEmpty || raw.hasPrefix("[") || raw.caseInsensitiveCompare("N/A") == .orderedSame {
                return 0
            }
            if let direct = Float(raw) {
                return direct
            }
            let firstToken = raw.prefix { !$0.isWhitespace && $0 != "%" }
            return Float(firstToken) ?? 0
        }

        private static func normalizeDisplayField(_ raw: String) -> String {
            if raw.isEmpty || raw == "[N/A]" || raw == "[Not Supported]" {
                return "N/A"
            }
            return raw
        }

        private static func normalizeFanSpeed(_ raw: String) -> String {
            if raw.isEmpty || raw == "[N/A]" || raw == "[Not Supported]" || raw.caseInsensitiveCompare("N/A") == .orderedSame {
                return "N/A"
            }
            if raw.hasSuffix("%") {
                return raw
            }
            return "\(raw) %"
        }
    }

    /// Readings for a single GPU.
    struct SingleGraphicsInfo: Codable, Equatable, Identifiable, Sendable {
        /// Stable across refreshes: nvidia-smi reports the GPU's own uuid.
        public var id: String { uuid }

        public let uuid: String
        public let name: String
        public let memory: Memory
        public let vbios_version: String
        public let fan_speed: String
        public let utilization: Utilization

        public struct Memory: Codable, Equatable, Sendable {
            public let total: Float
            public let used: Float
            public let free: Float

            public init(total: Float = 0, used: Float = 0, free: Float = 0) {
                self.total = total
                self.used = used
                self.free = free
            }
        }

        public struct Utilization: Codable, Equatable, Sendable {
            public let gpu_util: Float
            public let memory_util: Float
            public let encoder_util: Float
            public let decoder_util: Float

            public init(gpu_util: Float = 0, memory_util: Float = 0, encoder_util: Float = 0, decoder_util: Float = 0) {
                self.gpu_util = gpu_util
                self.memory_util = memory_util
                self.encoder_util = encoder_util
                self.decoder_util = decoder_util
            }
        }

        public enum CodingKeys: String, CodingKey {
            case uuid
            case name = "product_name"
            case memory = "fb_memory_usage"
            case vbios_version
            case fan_speed
            case utilization
        }

        public init(
            uuid: String = "",
            name: String = "",
            memory: Memory = .init(),
            vbios_version: String = "",
            fan_speed: String = "",
            utilization: Utilization = .init()
        ) {
            self.uuid = uuid
            self.name = name
            self.memory = memory
            self.vbios_version = vbios_version
            self.fan_speed = fan_speed
            self.utilization = utilization
        }

        public func description() -> String {
            """
            uuid: \(uuid) name: \(name)
            """
        }
    }
}
