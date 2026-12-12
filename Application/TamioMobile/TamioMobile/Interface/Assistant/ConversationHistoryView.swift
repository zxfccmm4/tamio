//
//  ConversationHistoryView.swift
//  TamioMobile
//
//  Hosts `AssistantUI`'s grouped & searchable `AssistantIOSHistoryView` with
//  Tamio's per-conversation server scope badges.
//

import SwiftUI
import TamioAssistant
import TamioAssistantUI

struct ConversationHistoryView: View {
    @Bindable var assistant: ServerAssistant

    var body: some View {
        AssistantIOSHistoryView(
            assistant: assistant,
            showsMetadataRow: { $0.targetScope.isFiltered }
        ) { conv in
            // Use `HStack` instead of `Label` because `List` stretches `Label`'s
            // icon column to align with standard list rows.
            if case let .group(group) = conv.targetScope {
                scopeTag(group, icon: "folder")
            } else if case let .hosts(ids) = conv.targetScope, !ids.isEmpty {
                scopeTag(String(localized: "\(ids.count) servers"), icon: "server.rack")
            }
        }
        .tamioAssistantTheme()
    }

    private func scopeTag(_ title: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
            Text(title)
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}
