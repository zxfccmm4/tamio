//
//  RDMachine+Redacted.swift
//  Tamio (macOS)
//
//  Created by Lakr Aream on 2022/3/1.
//

import Foundation

public extension RDMachine {
    enum RedactedLevel: Int, Codable, Sendable {
        case none = 0
        case sensitive = 1
        case all = 2
    }
}

public extension RDMachine.RedactedLevel {
    /// Hover tooltip describing the current redaction state.
    var tooltip: String {
        switch self {
        case .none:
            String(localized: "Show Everything")
        case .sensitive:
            String(localized: "Hide Addresses")
        case .all:
            String(localized: "Hide Names and Addresses")
        }
    }
}
