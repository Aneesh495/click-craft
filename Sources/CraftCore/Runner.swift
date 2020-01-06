import Foundation

public struct Request: Codable, Equatable, Sendable {
    public let index: Int
    public let instruction: Instruction
    public let deadlineNs: UInt64
    public let requestedNs: UInt64
}

public enum StopReason: String, Codable, Equatable, Sendable {
    case complete, stopped, paused, focusLost, geometryChanged, permissionLost, deadlineMiss,
         readyTimeout, pixelTimeout, backendFailure, auditFailure, heldTooLong, clockReset, sessionExpired, interrupted
}

public struct RunResult: Codable, Equatable, Sendable {
    public let reason: StopReason
    public let requestedCount: Int
    public let processedCount: Int
    public let startedNs: UInt64
    public let endedNs: UInt64
    public let cleanupRequired: Bool
    public let cleanupDispatched: Bool
}

public protocol RunSink: AnyObject {
    func check() -> StopReason?
    var acceptsInput: Bool { get }
    func isReady() -> Bool
    func matchesPixel(_ color: SwatchColor) -> Bool
    func emit(_ request: Request) throws
    func release(_ owner: Request) -> Bool
}

public extension RunSink {
    var acceptsInput: Bool { true }
    func matchesPixel(_ color: SwatchColor) -> Bool { false }
}

public final class Runner {
    public static let stopSLAms = 100
    public static let deadlineToleranceNs: UInt64 = 250_000_000

    public let plan: Plan
    public private(set) var result: RunResult?
    public private(set) var processedCount = 0
    public private(set) var requestedCount = 0
    public let startedNs: UInt64

    private let sink: RunSink
    private var held: (since: UInt64, latest: Request)?
    private var previous: UInt64
    private var lastPost: UInt64?
    private var conditionalStart: UInt64?
    private var delay: UInt64 = 0
    private let now: () -> UInt64

    public init(plan: Plan, start: UInt64, sink: RunSink, now: @escaping () -> UInt64) {
        self.plan = plan
        self.sink = sink
        self.startedNs = start
        self.previous = start
        self.now = now
    }

    // Invoke on one serial executor. A tick submits at most one event and never retries a submission.
    public func tick(at time: UInt64) {
        guard result == nil else { return }
        guard time >= previous else { finish(.clockReset, at: previous); return }
        previous = time
        guard time - startedNs <= UInt64(Limits.duration + 1_000) * 1_000_000 else {
            finish(.sessionExpired, at: time)
            return
        }
        if let failure = sink.check() { finish(failure, at: time); return }
        if let held, time - held.since > UInt64(Limits.hold + 30) * 1_000_000 {
            finish(.heldTooLong, at: time)
            return
        }
        guard sink.acceptsInput else { return }
        guard processedCount < plan.instructions.count else {
            if time - startedNs >= UInt64(plan.durationMs) * 1_000_000 + delay { finish(.complete, at: time) }
            return
        }

        let instruction = plan.instructions[processedCount]
        let nominal = startedNs + UInt64(instruction.offsetMs) * 1_000_000 + delay
        let due = max(nominal, lastPost.map { $0 + UInt64(Limits.gap) * 1_000_000 } ?? nominal)
        guard time >= due else { return }
        guard time - nominal <= Self.deadlineToleranceNs || conditionalStart != nil else {
            finish(.deadlineMiss, at: time)
            return
        }
        if instruction.operation.isCondition {
            let began = conditionalStart ?? time
            conditionalStart = began
            if time - began >= UInt64(instruction.value) * 1_000_000 {
                finish(instruction.operation == .pixel ? .pixelTimeout : .readyTimeout, at: time)
                return
            }
            if instruction.color.map(sink.matchesPixel) ?? (instruction.operation == .ready && sink.isReady()) {
                delay += time - began
                conditionalStart = nil
                processedCount += 1
            }
            return
        }

        let requested = max(time, now())
        guard requested - nominal <= Self.deadlineToleranceNs else {
            finish(.deadlineMiss, at: requested)
            return
        }
        let request = Request(index: processedCount, instruction: instruction, deadlineNs: nominal, requestedNs: requested)
        do {
            try sink.emit(request)
            requestedCount += 1
            processedCount += 1
            lastPost = max(requested, now())
            switch instruction.operation {
            case .down: held = (requested, request)
            case .drag: if let owned = held { held = (owned.since, request) }
            case .up: held = nil
            case .scroll, .ready, .pixel: break
            }
        } catch {
            finish(.backendFailure, at: max(time, now()))
        }
    }

    public func stop(_ reason: StopReason, at time: UInt64) {
        guard reason != .complete else { return }
        finish(reason, at: max(time, previous))
    }

    private func finish(_ reason: StopReason, at time: UInt64) {
        guard result == nil else { return }
        let owned = held
        held = nil
        let released = owned.map { sink.release($0.latest) } ?? false
        result = RunResult(reason: reason, requestedCount: requestedCount, processedCount: processedCount,
                           startedNs: startedNs, endedNs: max(time, now()),
                           cleanupRequired: owned != nil, cleanupDispatched: released)
    }
}
