//
//  RDMachine+Group.swift
//  Tamio
//
//  Created by Lakr Aream on 2022/2/8.
//

import Foundation

public struct RDMachineGroup: Codable, Identifiable, Equatable, Sendable, RDGroup {
    public typealias AssociatedType = RDMachine

    public var id = UUID()

    public private(set) var machines: [AssociatedType] = []

    /// Transient O(1) lookup index kept out of `CodingKeys` so persistence format is unchanged.
    private var indexByID: [UUID: Int] = [:]

    enum CodingKeys: String, CodingKey {
        case id
        case machines
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        machines = try container.decode([RDMachine].self, forKey: .machines)
        rebuildIndex()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(machines, forKey: .machines)
    }

    public var items: [RDMachine] {
        get { machines }
        set {
            machines = newValue
            rebuildIndex()
        }
    }

    public mutating func insert(_ value: RDMachine) {
        guard Self.accepts(value) else { return }
        if let index = indexByID[value.id], index < machines.count, machines[index].id == value.id {
            machines[index] = value
        } else {
            indexByID[value.id] = machines.count
            machines.append(value)
        }
    }

    public subscript(_ id: RDMachine.ID) -> RDMachine {
        get {
            if let index = indexByID[id], index < machines.count, machines[index].id == id {
                return machines[index]
            }
            return .init()
        }
        set(newValue) {
            if let index = indexByID[newValue.id], index < machines.count, machines[index].id == newValue.id {
                machines[index] = newValue
            } else {
                debugPrint("setting subscript found nil when sending value, did you forget to call insert?")
            }
        }
    }

    public mutating func delete(_ value: RDMachine.ID) {
        guard let index = indexByID.removeValue(forKey: value),
              index < machines.count,
              machines[index].id == value
        else { return }
        machines.remove(at: index)
        for i in index ..< machines.count {
            indexByID[machines[i].id] = i
        }
    }

    private mutating func rebuildIndex() {
        var map = [UUID: Int](minimumCapacity: machines.count)
        for (i, machine) in machines.enumerated() {
            map[machine.id] = i
        }
        indexByID = map
    }

    public static func accepts(_ item: RDMachine) -> Bool {
        item.isNotPlaceholder()
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.machines == rhs.machines
    }
}
