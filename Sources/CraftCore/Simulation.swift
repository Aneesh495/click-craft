public struct SimulationResult: Codable, Equatable, Sendable {
    public let mode: String
    public let plannedCount: Int
    public let result: RunResult
}

public enum Simulation {
    public static func run(_ plan: Plan) -> SimulationResult {
        final class Sink: RunSink {
            func check() -> StopReason? { nil }
            func isReady() -> Bool { true }
            func matchesPixel(_ color: SwatchColor) -> Bool { true }
            func emit(_ request: Request) throws {}
            func release(_ owner: Request) -> Bool { true }
        }

        var time: UInt64 = 0
        let runner = Runner(plan: plan, start: time, sink: Sink(), now: { time })
        while runner.result == nil {
            let next = runner.processedCount < plan.instructions.count
                ? UInt64(plan.instructions[runner.processedCount].offsetMs) * 1_000_000
                : UInt64(plan.durationMs) * 1_000_000
            time = max(time, next)
            let previous = runner.processedCount
            runner.tick(at: time)
            if runner.processedCount == previous { time += UInt64(Limits.gap) * 1_000_000 }
        }
        guard let result = runner.result else { preconditionFailure("Finished simulation has no result.") }
        return SimulationResult(mode: "simulated", plannedCount: plan.inputCount, result: result)
    }
}
