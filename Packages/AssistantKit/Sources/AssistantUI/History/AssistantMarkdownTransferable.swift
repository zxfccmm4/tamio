//
//  AssistantMarkdownTransferable.swift
//  AssistantUI
//
//  Lazy `Transferable` wrapper for exporting conversation Markdown on demand.
//  Prevents `ShareLink` inside SwiftUI rows or toolbars from eagerly hydrating
//  conversation histories from disk on every `body` evaluation.
//

import AssistantKit
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

struct AssistantMarkdownTransferable: Transferable, Sendable {
    let conversationID: UUID
    let suggestedFilename: String
    private let exportHandler: @Sendable () async -> String

    @MainActor
    init(assistant: AssistantManager, conversationID: UUID, title: String) {
        self.conversationID = conversationID
        let sanitized = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        suggestedFilename = (sanitized.isEmpty ? "Conversation" : sanitized) + ".md"
        exportHandler = { [weak assistant] in
            guard let assistant else { return "" }
            return await assistant.exportMarkdownAsync(for: conversationID)
        }
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .utf8PlainText) { item in
            let markdown = await item.exportHandler()
            return Data(markdown.utf8)
        }
        .suggestedFileName { $0.suggestedFilename }
    }
}
