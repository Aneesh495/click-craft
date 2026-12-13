import Foundation

public enum Operation: String, Codable, Sendable {
    case down, up, drag, scroll, ready, pixel

    public var isCondition: Bool { self == .ready || self == .pixel }
}

public struct Instruction: Codable, Equatable, Sendable {
    public let offsetMs: Int
    public let operation: Operation
    public let point: Point?
    public let button: Button?
    public let value: Int
    public let color: SwatchColor?

    public init(offsetMs: Int, operation: Operation, point: Point? = nil, button: Button? = nil, value: Int = 0,
                color: SwatchColor? = nil) {
        self.offsetMs = offsetMs
        self.operation = operation
        self.point = point
        self.button = button
        self.value = value
        self.color = color
    }
}

public struct Plan: Codable, Equatable, Sendable {
    public let name: String
    public let sourceVersion: Int
    public let durationMs: Int
    public let worstCaseMs: Int
    public let inputCount: Int
    public let instructions: [Instruction]
}

public enum Planner {
    private struct Size {
        let depth: Int
        let visits: Int
    }

    public static func compile(_ recipe: Recipe) throws -> Plan {
        var active: Set<String> = []
        var sizes: [String: Size] = [:]

        func measure(_ name: String, depth: Int) throws -> Size {
            guard depth <= Limits.graphDepth else { throw CraftError("Graph depth exceeds the limit.") }
            if let size = sizes[name] {
                guard depth + size.depth - 1 <= Limits.graphDepth else {
                    throw CraftError("Graph depth exceeds the limit.")
                }
                return size
            }
            guard let node = recipe.nodes[name] else { throw CraftError("Missing step \(name).") }
            guard active.insert(name).inserted else { throw CraftError("Graph cycle at \(name).") }
            let children: [String]
            let count: Int
            switch node {
            case .sequence(let steps): children = steps; count = 1
            case .repeatNode(let step, let repeats): children = [step]; count = repeats
            default: children = []; count = 1
            }
            var visits = 1
            var height = 1
            for child in children {
                let size = try measure(child, depth: depth + 1)
                guard size.visits <= (240_001 - visits) / count else {
                    throw CraftError("Expanded graph exceeds the visit limit.")
                }
                visits += size.visits * count
                height = max(height, size.depth + 1)
            }
            active.remove(name)
            let size = Size(depth: height, visits: visits)
            sizes[name] = size
            return size
        }

        _ = try measure(recipe.entry, depth: 1)
        if sizes.count != recipe.nodes.count {
            let unused = Set(recipe.nodes.keys).subtracting(sizes.keys).sorted()
            throw CraftError("Unreachable steps \(unused).")
        }
        var builder = Builder()
        try builder.expand(recipe.entry, nodes: recipe.nodes)
        guard builder.held == nil else { throw CraftError("A button remains held at the end of the graph.") }
        return Plan(name: recipe.name, sourceVersion: recipe.sourceVersion, durationMs: builder.time,
                    worstCaseMs: builder.time + builder.reserve, inputCount: builder.inputCount,
                    instructions: builder.instructions)
    }

    private struct Builder {
        var time = 0
        var reserve = 0
        var inputCount = 0
        var held: (Button, Int)?
        var instructions: [Instruction] = []

        mutating func expand(_ name: String, nodes: [String: Node]) throws {
            guard let node = nodes[name] else { throw CraftError("Missing step \(name).") }
            switch node {
            case .sequence(let names):
                for child in names { try expand(child, nodes: nodes) }
            case .repeatNode(let child, let count):
                for _ in 0..<count { try expand(child, nodes: nodes) }
            case .wait(let duration):
                try advance(duration)
            case .waitForReady(let timeout):
                try condition(.ready, timeout)
            case .waitForPixel(let color, let timeout):
                try condition(.pixel, timeout, color: color)
            case .click(let point, let button, let twice):
                for click in 1...(twice ? 2 : 1) {
                    try append(.down, point, button, value: click)
                    try append(.up, point, button, value: click)
                    if twice && click == 1 { try advance(45) }
                }
            case .down(let point, let button):
                try append(.down, point, button, value: 1)
            case .up(let point, let button):
                try append(.up, point, button, value: 1)
            case .drag(let start, let end, let button, let duration, let segments):
                guard duration >= (segments + 1) * Limits.gap else {
                    throw CraftError("Drag duration cannot fit \(segments) segments at the rate limit.")
                }
                let base = time
                try append(.down, start, button, value: 1)
                for segment in 1...segments {
                    try advance(base + duration * segment / (segments + 1) - time)
                    let progress = Double(segment) / Double(segments)
                    let location = Point(x: start.x + (end.x - start.x) * progress,
                                         y: start.y + (end.y - start.y) * progress)
                    try append(.drag, location, button)
                }
                try advance(base + duration - time)
                try append(.up, end, button, value: 1)
            case .scroll(let point, let lines):
                guard held == nil else { throw CraftError("Release the button before scrolling.") }
                try append(.scroll, point, value: lines)
            }
        }

        mutating func condition(_ operation: Operation, _ timeout: Int, color: SwatchColor? = nil) throws {
            guard held == nil else { throw CraftError("Release the button before waiting for the canvas.") }
            reserve += timeout
            try append(operation, value: timeout, gap: 0, color: color)
        }

        mutating func append(_ operation: Operation, _ point: Point? = nil, _ button: Button? = nil,
                             value: Int = 0, gap: Int = Limits.gap, color: SwatchColor? = nil) throws {
            switch operation {
            case .down:
                guard held == nil, let button else { throw CraftError("Only one button can be held at a time.") }
                held = (button, time)
            case .up, .drag:
                guard let previous = held, previous.0 == button else { throw CraftError("No matching held button.") }
                if operation == .up { held = nil }
            case .scroll, .ready, .pixel: break
            }
            guard instructions.count < Limits.actions else { throw CraftError("Instruction count exceeds the limit.") }
            if !operation.isCondition { inputCount += 1 }
            instructions.append(Instruction(offsetMs: time, operation: operation, point: point, button: button,
                                            value: value, color: color))
            try advance(gap)
        }

        mutating func advance(_ value: Int) throws {
            time += value
            guard time + reserve <= Limits.duration else { throw CraftError("Worst-case duration exceeds the limit.") }
            if let held, time - held.1 > Limits.hold { throw CraftError("Button hold exceeds \(Limits.hold) ms.") }
        }
    }
}
