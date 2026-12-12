//
//  ConversationHistoryGrouping.swift
//  AssistantUI
//
//  Shared grouping of AI conversations into sidebar / sheet date buckets
//  (Pinned, Today, Yesterday, Previous 7 Days, Older).
//

import AssistantKit
import Foundation

public struct AssistantHistorySection: Identifiable, Hashable, Sendable {
    public enum Bucket: String, Hashable, Sendable {
        case pinned
        case today
        case yesterday
        case previous7Days
        case older

        public var title: String {
            switch self {
            case .pinned: String(localized: "Pinned", bundle: .module)
            case .today: String(localized: "Today", bundle: .module)
            case .yesterday: String(localized: "Yesterday", bundle: .module)
            case .previous7Days: String(localized: "Previous 7 Days", bundle: .module)
            case .older: String(localized: "Earlier", bundle: .module)
            }
        }

        public var sortOrder: Int {
            switch self {
            case .pinned: 0
            case .today: 1
            case .yesterday: 2
            case .previous7Days: 3
            case .older: 4
            }
        }
    }

    public let bucket: Bucket
    public let items: [AssistantConversation]

    public var id: String { bucket.rawValue }
    public var title: String { bucket.title }

    public init(bucket: Bucket, items: [AssistantConversation]) {
        self.bucket = bucket
        self.items = items
    }
}

public enum AssistantHistoryGrouping {
    public static func sections(
        for conversations: [AssistantConversation],
        searchMatchingIDs: Set<UUID>? = nil,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> [AssistantHistorySection] {
        let startOfToday = calendar.startOfDay(for: now)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday.addingTimeInterval(86400)
        let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday.addingTimeInterval(-86400)
        let sevenDaysAgo = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfToday

        var pinned: [AssistantConversation] = []
        var today: [AssistantConversation] = []
        var yesterday: [AssistantConversation] = []
        var previous7Days: [AssistantConversation] = []
        var older: [AssistantConversation] = []

        for conv in conversations {
            if let searchMatchingIDs, !searchMatchingIDs.contains(conv.id) {
                continue
            }
            if conv.isPinned {
                pinned.append(conv)
            } else if conv.updatedAt >= startOfToday, conv.updatedAt < startOfTomorrow {
                today.append(conv)
            } else if conv.updatedAt >= startOfYesterday, conv.updatedAt < startOfToday {
                yesterday.append(conv)
            } else if conv.updatedAt >= sevenDaysAgo {
                previous7Days.append(conv)
            } else {
                older.append(conv)
            }
        }

        var result: [AssistantHistorySection] = []
        result.reserveCapacity(5)
        if !pinned.isEmpty { result.append(AssistantHistorySection(bucket: .pinned, items: pinned)) }
        if !today.isEmpty { result.append(AssistantHistorySection(bucket: .today, items: today)) }
        if !yesterday.isEmpty { result.append(AssistantHistorySection(bucket: .yesterday, items: yesterday)) }
        if !previous7Days.isEmpty { result.append(AssistantHistorySection(bucket: .previous7Days, items: previous7Days)) }
        if !older.isEmpty { result.append(AssistantHistorySection(bucket: .older, items: older)) }
        return result
    }
}
