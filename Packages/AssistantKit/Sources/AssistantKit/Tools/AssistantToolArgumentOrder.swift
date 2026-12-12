//
//  AssistantToolArgumentOrder.swift
//  AssistantKit
//
//  Preserves the key declaration order from the raw JSON object the model sent,
//  layered after any tool-specified schema order, because `JSONSerialization`
//  decodes dictionaries without preserving key order.
//

import Foundation

public nonisolated enum AssistantToolArgumentOrder {
    /// Tool schema order first, then any remaining keys in wire JSON order.
    public static func order(schema: [String], arguments json: String) -> [String] {
        var seen = Set(schema)
        return schema + keys(in: json).filter { seen.insert($0).inserted }
    }

    /// Extracts top-level keys of a JSON object in appearance order.
    public static func keys(in json: String) -> [String] {
        var scanner = Scanner(json.utf8)
        guard scanner.take(UInt8(ascii: "{")) else { return [] }
        var result: [String] = []
        var seen = Set<String>()
        if scanner.take(UInt8(ascii: "}")) { return [] }
        repeat {
            guard let key = scanner.string(),
                  scanner.take(UInt8(ascii: ":")),
                  scanner.skipValue()
            else {
                return result
            }
            if seen.insert(key).inserted {
                result.append(key)
            }
        } while scanner.take(UInt8(ascii: ","))
        return result
    }

    private struct Scanner {
        private let bytes: String.UTF8View
        private var index: String.UTF8View.Index

        init(_ bytes: String.UTF8View) {
            self.bytes = bytes
            index = bytes.startIndex
        }

        mutating func take(_ byte: UInt8) -> Bool {
            skipWhitespace()
            guard index < bytes.endIndex, bytes[index] == byte else { return false }
            bytes.formIndex(after: &index)
            return true
        }

        mutating func string() -> String? {
            skipWhitespace()
            guard index < bytes.endIndex, bytes[index] == UInt8(ascii: "\"") else { return nil }
            let start = index
            let contentStart = bytes.index(after: start)
            var hasEscape = false
            guard skipString(hasEscape: &hasEscape) else { return nil }
            if !hasEscape {
                let contentEnd = bytes.index(before: index)
                return String(decoding: bytes[contentStart ..< contentEnd], as: UTF8.self)
            }
            let slice = Data(bytes[start ..< index])
            return try? JSONDecoder().decode(String.self, from: slice)
        }

        mutating func skipValue() -> Bool {
            skipWhitespace()
            guard index < bytes.endIndex else { return false }
            var depth = 0
            while index < bytes.endIndex {
                let b = bytes[index]
                switch b {
                case UInt8(ascii: "\""):
                    var ignored = false
                    guard skipString(hasEscape: &ignored) else { return false }
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                    bytes.formIndex(after: &index)
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    if depth == 0 { return true }
                    depth -= 1
                    bytes.formIndex(after: &index)
                case UInt8(ascii: ","):
                    if depth == 0 { return true }
                    bytes.formIndex(after: &index)
                default:
                    bytes.formIndex(after: &index)
                }
            }
            return depth == 0
        }

        private mutating func skipString(hasEscape: inout Bool) -> Bool {
            guard index < bytes.endIndex, bytes[index] == UInt8(ascii: "\"") else { return false }
            bytes.formIndex(after: &index)
            while index < bytes.endIndex {
                switch bytes[index] {
                case UInt8(ascii: "\\"):
                    hasEscape = true
                    bytes.formIndex(after: &index)
                    guard index < bytes.endIndex else { return false }
                    bytes.formIndex(after: &index)
                case UInt8(ascii: "\""):
                    bytes.formIndex(after: &index)
                    return true
                default:
                    bytes.formIndex(after: &index)
                }
            }
            return false
        }

        private mutating func skipWhitespace() {
            while index < bytes.endIndex {
                let b = bytes[index]
                guard b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D else { break }
                bytes.formIndex(after: &index)
            }
        }
    }
}
