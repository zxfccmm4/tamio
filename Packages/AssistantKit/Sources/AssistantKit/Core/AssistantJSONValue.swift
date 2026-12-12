//
//  AssistantJSONValue.swift
//  AssistantKit
//
//  Self-contained Sendable JSON value used across tool schemas, tool calls,
//  and extensible conversation metadata.
//

import Foundation

public nonisolated enum AssistantJSONValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([AssistantJSONValue])
    case object([String: AssistantJSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode([String: AssistantJSONValue].self) { self = .object(value) }
        else { self = try .array(container.decode([AssistantJSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case let .bool(value):
            try container.encode(value)
        case let .number(value):
            if value.isFinite, value.rounded() == value, abs(value) < 1e15 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case let .string(value):
            try container.encode(value)
        case let .array(value):
            try container.encode(value)
        case let .object(value):
            try container.encode(value)
        }
    }

    public subscript(key: String) -> AssistantJSONValue? {
        if case let .object(object) = self { return object[key] }
        return nil
    }

    public var string: String? {
        switch self {
        case let .string(value): return value
        case let .number(value):
            if value.isFinite, value.rounded() == value, abs(value) < 1e15 {
                return String(Int64(value))
            }
            return String(value)
        default: return nil
        }
    }

    public var int: Int? {
        switch self {
        case let .number(value):
            guard value.isFinite, value >= Double(Int.min), value < 9_223_372_036_854_775_808.0 else {
                return nil
            }
            return Int(value)
        case let .string(value): return Int(value)
        default: return nil
        }
    }

    public var bool: Bool? {
        if case let .bool(value) = self { return value }
        return nil
    }

    public var array: [AssistantJSONValue]? {
        if case let .array(value) = self { return value }
        return nil
    }

    public var object: [String: AssistantJSONValue]? {
        if case let .object(value) = self { return value }
        return nil
    }

    /// A list of strings: an array of them, or one string.
    public var strings: [String] {
        if let array { return array.compactMap(\.string) }
        return string.map { [$0] } ?? []
    }

    public static func from(_ value: some Encodable) -> AssistantJSONValue {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value),
              let json = try? JSONDecoder().decode(AssistantJSONValue.self, from: data)
        else { return .null }
        return json
    }

    public func decode<T: Decodable>(_ type: T.Type) -> T? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    public func encodedString(pretty: Bool = false) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}

extension AssistantJSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral
{
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(arrayLiteral elements: AssistantJSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, AssistantJSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { first, _ in first }))
    }
}
