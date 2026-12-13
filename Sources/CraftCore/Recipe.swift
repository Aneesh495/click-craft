#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Foundation

public struct CraftError: Error, LocalizedError, Equatable {
    public let message: String

    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum Limits {
    public static let fileBytes = 256 * 1024
    public static let nodes = 256
    public static let actions = 120_000
    public static let duration = 3_700_000
    public static let gap = 5
    public static let hold = 2_000
    public static let graphDepth = 16
}

public struct Point: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public enum Button: String, Codable, Sendable {
    case left, right
}

public enum SwatchColor: String, Codable, Sendable {
    case amber, teal

    public var rgb: Int { self == .amber ? 0xBE7A10 : 0x167B72 }

    public func matches(_ sampled: Int) -> Bool {
        guard (0...0xFFFFFF).contains(sampled) else { return false }
        return [16, 8, 0].allSatisfy { shift in
            abs(((sampled >> shift) & 255) - ((rgb >> shift) & 255)) <= 5
        }
    }
}

public enum Node: Equatable, Sendable {
    case sequence([String])
    case repeatNode(String, Int)
    case wait(Int)
    case waitForReady(Int)
    case waitForPixel(SwatchColor, Int)
    case click(Point, Button, Bool)
    case down(Point, Button)
    case up(Point, Button)
    case drag(Point, Point, Button, Int, Int)
    case scroll(Point, Int)
}

public enum Variable: Equatable, Sendable {
    case point(Point)
    case milliseconds(Int)
    case count(Int)
}

public struct Recipe: Equatable, Sendable {
    public let name: String
    public let entry: String
    public let nodes: [String: Node]
    public let variables: [String: Variable]
    public let sourceVersion: Int
}

public enum RecipeLoader {
    public static func read(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true else { throw CraftError("Recipe must be a regular file.") }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Limits.fileBytes + 1) ?? Data()
        guard !data.isEmpty, data.count <= Limits.fileBytes else {
            throw CraftError("Recipe must be 1 to \(Limits.fileBytes) bytes.")
        }
        return data
    }

    public static func load(_ data: Data) throws -> Recipe {
        guard !data.isEmpty, data.count <= Limits.fileBytes, String(data: data, encoding: .utf8) != nil else {
            throw CraftError("Recipe must be bounded UTF-8 JSON.")
        }
        try auditJSON(data)
        let root = try object(JSONSerialization.jsonObject(with: data), "recipe")
        let version = try integer(root["version"], 1...2, "version")
        switch version {
        case 1: return try migrate(root)
        default:
            try fields(root, required: ["version", "name", "entry", "nodes"], optional: ["variables"])
            let name = try title(root["name"])
            let entry = try identifier(root["entry"], "entry")
            let variables = try decodeVariables(root["variables"])
            let objects = try object(root["nodes"], "nodes")
            guard (1...Limits.nodes).contains(objects.count) else { throw CraftError("Invalid node count.") }
            var nodes: [String: Node] = [:]
            for key in objects.keys.sorted() {
                _ = try identifier(key, "node name")
                nodes[key] = try node(object(objects[key], key), variables)
            }
            return Recipe(name: name, entry: entry, nodes: nodes, variables: variables, sourceVersion: version)
        }
    }

    public static func upgrade(_ data: Data) throws -> Data {
        let recipe = try load(data)
        _ = try Planner.compile(recipe)
        if recipe.sourceVersion == 2 { return data }
        let raw = try object(JSONSerialization.jsonObject(with: data), "recipe")
        guard let steps = raw["steps"] as? [[String: Any]] else { throw CraftError("Invalid legacy steps.") }
        var nodes: [String: [String: Any]] = [:]
        let names = steps.indices.map { "step\($0)" }
        for (name, step) in zip(names, steps) { nodes[name] = step }
        nodes["main"] = ["op": "sequence", "steps": names]
        return try JSONSerialization.data(withJSONObject: [
            "version": 2, "name": recipe.name, "entry": "main", "nodes": nodes
        ], options: [.sortedKeys, .prettyPrinted])
    }

    private static func migrate(_ raw: [String: Any]) throws -> Recipe {
        try fields(raw, required: ["version", "name", "steps"])
        guard let steps = raw["steps"] as? [[String: Any]], (1..<Limits.nodes).contains(steps.count) else {
            throw CraftError("Version 1 requires 1 to \(Limits.nodes - 1) flat steps.")
        }
        var nodes: [String: Node] = [:]
        let names = steps.indices.map { "step\($0)" }
        for (name, step) in zip(names, steps) {
            let action = try node(step, [:])
            switch action {
            case .sequence, .repeatNode: throw CraftError("Version 1 does not support graph references.")
            default: nodes[name] = action
            }
        }
        nodes["main"] = .sequence(names)
        return Recipe(name: try title(raw["name"]), entry: "main", nodes: nodes, variables: [:], sourceVersion: 1)
    }

    private static func node(_ raw: [String: Any], _ variables: [String: Variable]) throws -> Node {
        func ms(_ key: String, _ range: ClosedRange<Int>) throws -> Int {
            if let reference = raw[key] as? String {
                guard case .milliseconds(let value) = try resolve(reference, variables), range.contains(value) else {
                    throw CraftError("Invalid milliseconds variable for \(key).")
                }
                return value
            }
            return try integer(raw[key], range, key)
        }

        func count(_ key: String, _ range: ClosedRange<Int>) throws -> Int {
            if let reference = raw[key] as? String {
                guard case .count(let value) = try resolve(reference, variables), range.contains(value) else {
                    throw CraftError("Invalid count variable for \(key).")
                }
                return value
            }
            return try integer(raw[key], range, key)
        }

        func at(_ key: String) throws -> Point {
            if let reference = raw[key] as? String {
                guard case .point(let value) = try resolve(reference, variables) else {
                    throw CraftError("Invalid point variable for \(key).")
                }
                return value
            }
            return try point(raw[key], key)
        }

        func button() throws -> Button {
            guard let value = raw["button"] else { return .left }
            guard let name = value as? String, let button = Button(rawValue: name) else {
                throw CraftError("Button must be left or right.")
            }
            return button
        }

        switch raw["op"] as? String {
        case "sequence":
            try fields(raw, required: ["op", "steps"])
            guard let steps = raw["steps"] as? [String], (1...Limits.nodes).contains(steps.count) else {
                throw CraftError("Invalid sequence.")
            }
            return .sequence(try steps.map { try identifier($0, "step") })
        case "repeat":
            try fields(raw, required: ["op", "step", "count"])
            return .repeatNode(try identifier(raw["step"], "step"), try count("count", 1...60_000))
        case "wait":
            try fields(raw, required: ["op", "ms"])
            return .wait(try ms("ms", 0...Limits.duration))
        case "wait-ready":
            try fields(raw, required: ["op", "timeoutMs"])
            return .waitForReady(try ms("timeoutMs", 5...10_000))
        case "wait-pixel":
            try fields(raw, required: ["op", "color", "timeoutMs"])
            guard let value = raw["color"] as? String, let color = SwatchColor(rawValue: value) else {
                throw CraftError("The canvas swatch color must be amber or teal.")
            }
            return .waitForPixel(color, try ms("timeoutMs", 5...10_000))
        case "click", "double", "down", "up":
            try fields(raw, required: ["op", "at"], optional: ["button"])
            let location = try at("at")
            let selectedButton = try button()
            switch raw["op"] as? String {
            case "down": return .down(location, selectedButton)
            case "up": return .up(location, selectedButton)
            default: return .click(location, selectedButton, raw["op"] as? String == "double")
            }
        case "drag":
            try fields(raw, required: ["op", "from", "to", "ms", "segments"], optional: ["button"])
            return .drag(try at("from"), try at("to"), try button(), try ms("ms", 10...Limits.hold),
                         try count("segments", 1...120))
        case "scroll":
            try fields(raw, required: ["op", "at", "lines"])
            let lines = try integer(raw["lines"], -12...12, "lines")
            guard lines != 0 else { throw CraftError("Scroll lines cannot be zero.") }
            return .scroll(try at("at"), lines)
        default: throw CraftError("Unknown action.")
        }
    }

    private static func decodeVariables(_ raw: Any?) throws -> [String: Variable] {
        guard let raw else { return [:] }
        let values = try object(raw, "variables")
        guard values.count <= 64 else { throw CraftError("Too many variables.") }
        var result: [String: Variable] = [:]
        for name in values.keys.sorted() {
            _ = try identifier(name, "variable name")
            let definition = try object(values[name], name)
            try fields(definition, required: ["type", "value"])
            switch definition["type"] as? String {
            case "point": result[name] = .point(try point(definition["value"], name))
            case "milliseconds": result[name] = .milliseconds(try integer(definition["value"], 0...Limits.duration, name))
            case "count": result[name] = .count(try integer(definition["value"], 1...60_000, name))
            default: throw CraftError("Unknown type for variable \(name).")
            }
        }
        return result
    }

    private static func resolve(_ reference: String, _ variables: [String: Variable]) throws -> Variable {
        guard reference.first == "$", let value = variables[String(reference.dropFirst())] else {
            throw CraftError("Unknown variable \(reference).")
        }
        return value
    }

    private static func fields(_ object: [String: Any], required: Set<String>, optional: Set<String> = []) throws {
        let keys = Set(object.keys)
        guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else {
            throw CraftError("Unexpected fields \(keys.subtracting(required.union(optional)).sorted()) or missing fields \(required.subtracting(keys).sorted()).")
        }
    }

    private static func object(_ raw: Any?, _ label: String) throws -> [String: Any] {
        guard let value = raw as? [String: Any] else { throw CraftError("\(label) must be an object.") }
        return value
    }

    private static func numeric(_ raw: Any?) -> Double? {
        guard let number = raw as? NSNumber else { return nil }
        #if canImport(CoreFoundation)
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        #else
        guard String(cString: number.objCType) != "c" else { return nil }
        #endif
        return number.doubleValue
    }

    private static func integer(_ raw: Any?, _ range: ClosedRange<Int>, _ label: String) throws -> Int {
        guard let number = numeric(raw), let value = Int(exactly: number), range.contains(value) else {
            throw CraftError("\(label) must be an integer in \(range).")
        }
        return value
    }

    private static func point(_ raw: Any?, _ label: String) throws -> Point {
        let value = try object(raw, label)
        try fields(value, required: ["x", "y"])
        func unit(_ key: String) throws -> Double {
            guard let number = numeric(value[key]), (0.001...0.999).contains(number) else {
                throw CraftError("\(label).\(key) must be in 0.001...0.999.")
            }
            return number
        }
        return Point(x: try unit("x"), y: try unit("y"))
    }

    private static func identifier(_ raw: Any?, _ label: String) throws -> String {
        guard let value = raw as? String, (1...40).contains(value.utf8.count),
              value.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                  || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw CraftError("Invalid \(label). Use 1 to 40 ASCII letters, digits, hyphens or underscores.")
        }
        return value
    }

    private static func title(_ raw: Any?) throws -> String {
        guard let value = raw as? String, (1...96).contains(value.utf8.count),
              !value.trimmingCharacters(in: .whitespaces).isEmpty,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw CraftError("Invalid recipe name.")
        }
        return value
    }

    // JSONSerialization handles syntax. This pass rejects ambiguous keys and bounds its parser depth.
    private static func auditJSON(_ data: Data) throws {
        let bytes = Array(data)
        var containers: [(UInt8, Set<String>)] = []
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case 123, 91:
                containers.append((byte, []))
                guard containers.count <= 24 else { throw CraftError("JSON exceeds the nesting limit.") }
            case 125, 93:
                guard let last = containers.popLast(), last.0 == (byte == 125 ? 123 : 91) else {
                    throw CraftError("Unbalanced JSON container.")
                }
            case 34:
                let start = index
                index += 1
                while index < bytes.count, bytes[index] != 34 {
                    if bytes[index] == 92 { index += 1 }
                    index += 1
                }
                guard index < bytes.count else { throw CraftError("Unterminated JSON string.") }
                var next = index + 1
                while next < bytes.count, [9, 10, 13, 32].contains(bytes[next]) { next += 1 }
                if next < bytes.count, bytes[next] == 58, containers.last?.0 == 123 {
                    let key = try JSONDecoder().decode(String.self, from: Data(bytes[start...index]))
                    guard containers[containers.count - 1].1.insert(key).inserted else {
                        throw CraftError("Duplicate JSON key \(key).")
                    }
                }
            default: break
            }
            index += 1
        }
        guard containers.isEmpty else { throw CraftError("Unclosed JSON container.") }
    }
}
