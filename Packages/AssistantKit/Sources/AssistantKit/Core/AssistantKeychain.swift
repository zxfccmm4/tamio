//
//  AssistantKeychain.swift
//  AssistantKit
//
//  Service-scoped generic-password Keychain wrapper using Apple's Security
//  framework. Trimmed-down derivative of KeychainAccess (MIT License).
//

import Foundation
import Security

public nonisolated struct AssistantKeychainError: Error, LocalizedError, CustomStringConvertible, Sendable {
    public let status: OSStatus

    public init(status: OSStatus) {
        self.status = status
    }

    public var description: String {
        if let message = SecCopyErrorMessageString(status, nil) as String? {
            return message
        }
        return "Keychain error \(status)"
    }

    public var errorDescription: String? {
        description
    }
}

/// Service-scoped generic-password keychain access.
public final nonisolated class AssistantKeychain: Sendable {
    public let service: String
    private let labelValue: String?
    private let commentValue: String?

    public init(service: String) {
        self.service = service
        labelValue = nil
        commentValue = nil
    }

    private init(service: String, label: String?, comment: String?) {
        self.service = service
        labelValue = label
        commentValue = comment
    }

    public func label(_ label: String) -> AssistantKeychain {
        AssistantKeychain(service: service, label: label, comment: commentValue)
    }

    public func comment(_ comment: String) -> AssistantKeychain {
        AssistantKeychain(service: service, label: labelValue, comment: comment)
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
    }

    /// Returns the string for `key`, or `nil` when no such item exists.
    public func getString(_ key: String) throws -> String? {
        var query = baseQuery
        query[kSecAttrAccount as String] = key
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = kCFBooleanTrue

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data,
                  let string = String(data: data, encoding: .utf8)
            else {
                throw AssistantKeychainError(status: errSecParam)
            }
            return string
        case errSecItemNotFound:
            return nil
        default:
            throw AssistantKeychainError(status: status)
        }
    }

    /// Adds or updates the item, applying any chained label/comment.
    public func set(_ value: String, key: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw AssistantKeychainError(status: errSecParam)
        }

        var lookup = baseQuery
        lookup[kSecAttrAccount as String] = key

        var attributes: [String: Any] = [kSecValueData as String: data]
        if let labelValue { attributes[kSecAttrLabel as String] = labelValue }
        if let commentValue { attributes[kSecAttrComment as String] = commentValue }

        var insert = lookup
        attributes.forEach { insert[$0] = $1 }
        let add = SecItemAdd(insert as CFDictionary, nil)
        switch add {
        case errSecSuccess:
            return
        case errSecDuplicateItem:
            let update = SecItemUpdate(lookup as CFDictionary, attributes as CFDictionary)
            guard update == errSecSuccess else {
                throw AssistantKeychainError(status: update)
            }
        default:
            throw AssistantKeychainError(status: add)
        }
    }

    /// Removes the item; removing a missing key is not an error.
    public func remove(_ key: String) throws {
        var query = baseQuery
        query[kSecAttrAccount as String] = key
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AssistantKeychainError(status: status)
        }
    }
}
