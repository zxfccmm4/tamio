//
//  TamioBackupManager.swift
//  TamioMobile
//
//  iOS SwiftUI FileDocument wrapper and compatibility alias over the shared
//  `TamioBackupEngine` in `TamioAssistant`.
//

import SwiftUI
import TamioAssistant
import UniformTypeIdentifiers

typealias TamioBackupManager = TamioBackupEngine

struct TamioBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .data] }

    let data: Data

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
