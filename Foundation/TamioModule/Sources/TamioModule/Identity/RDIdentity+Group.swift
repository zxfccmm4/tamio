//
//  RDIdentity+Group.swift
//  Tamio
//
//  Created by Lakr Aream on 2022/2/9.
//

import Foundation

public struct RDIdentityGroup: Codable, Identifiable, Equatable, Sendable, RDGroup {
    public typealias AssociatedType = RDIdentity

    public var id = UUID()

    public private(set) var identities: [AssociatedType] = []

    /// Transient O(1) lookup index kept out of `CodingKeys` so persistence format is unchanged.
    private var indexByID: [UUID: Int] = [:]

    enum CodingKeys: String, CodingKey {
        case id
        case identities
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        identities = try container.decode([RDIdentity].self, forKey: .identities)
        rebuildIndex()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(identities, forKey: .identities)
    }

    public var items: [RDIdentity] {
        get { identities }
        set {
            identities = newValue
            rebuildIndex()
        }
    }

    public mutating func insert(_ value: RDIdentity) {
        guard Self.accepts(value) else { return }
        if let index = indexByID[value.id], index < identities.count, identities[index].id == value.id {
            identities[index] = value
        } else {
            indexByID[value.id] = identities.count
            identities.append(value)
        }
    }

    public subscript(_ id: RDIdentity.ID) -> RDIdentity {
        get {
            if let index = indexByID[id], index < identities.count, identities[index].id == id {
                return identities[index]
            }
            return .init()
        }
        set(newValue) {
            if let index = indexByID[newValue.id], index < identities.count, identities[index].id == newValue.id {
                identities[index] = newValue
            } else {
                debugPrint("setting subscript found nil when sending value, did you forget to call insert?")
            }
        }
    }

    public mutating func delete(_ value: RDIdentity.ID) {
        guard let index = indexByID.removeValue(forKey: value),
              index < identities.count,
              identities[index].id == value
        else { return }
        identities.remove(at: index)
        for i in index ..< identities.count {
            indexByID[identities[i].id] = i
        }
    }

    private mutating func rebuildIndex() {
        var map = [UUID: Int](minimumCapacity: identities.count)
        for (i, identity) in identities.enumerated() {
            map[identity.id] = i
        }
        indexByID = map
    }

    /// The identities shown in Identities and offered to every server: all
    /// but the private ones a server editor keeps for its own server.
    public var shared: [RDIdentity] {
        identities.filter { !$0.isPrivate }
    }

    public static func accepts(_ item: RDIdentity) -> Bool {
        item.hasCredentials || !item.name.isEmpty
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identities == rhs.identities
    }
}
