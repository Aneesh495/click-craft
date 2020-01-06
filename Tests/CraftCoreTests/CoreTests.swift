import CraftCore
import Foundation

final class TestSink: RunSink {
    var failure: StopReason?
    var ready = true
    var sampledRGB: Int?
    var emitError = false
    var cleanupWorks = true
    var sent: [Request] = []
    var released: [Request] = []

    func check() -> StopReason? { failure }
    func isReady() -> Bool { ready }
    func matchesPixel(_ color: SwatchColor) -> Bool { sampledRGB.map(color.matches) == true }
    func emit(_ request: Request) throws {
        if emitError { throw CraftError("Test sink is unavailable.") }
        sent.append(request)
    }
    func release(_ owner: Request) -> Bool {
        released.append(owner)
        return cleanupWorks
    }
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw CraftError(message) }
}

func compile(_ source: String) throws -> Plan {
    try Planner.compile(RecipeLoader.load(Data(source.utf8)))
}

func reject(_ source: String, _ message: String) throws {
    do { _ = try compile(source) }
    catch {
        try expect(error.localizedDescription.contains(message), "Expected \(message); got \(error.localizedDescription)")
        return
    }
    throw CraftError("Unsafe recipe unexpectedly compiled: \(message)")
}

func versionTwo(_ nodes: String) -> String {
    "{\"version\":2,\"name\":\"checks\",\"entry\":\"main\",\"nodes\":{\(nodes)}}"
}

let checks: [(String, () throws -> Void)] = [
    ("example expands to 27 events and replays once", {
        let source = try RecipeLoader.read(URL(fileURLWithPath: "examples/first-run.json"))
        let plan = try Planner.compile(RecipeLoader.load(source))
        try expect(plan.inputCount == 27, "First-run expansion count")
        let result = Simulation.run(plan)
        try expect(result.result.reason == .complete && result.result.requestedCount == plan.inputCount,
                   "First-run complete simulation")
        try expect(plan.instructions.filter { $0.operation == .drag }.count == 10, "Ten drag samples")
    }),
    ("migration preserves ops, right-button click state and delays", {
        let source = try RecipeLoader.read(URL(fileURLWithPath: "examples/legacy.json"))
        let first = try Planner.compile(RecipeLoader.load(source))
        let second = try Planner.compile(RecipeLoader.load(RecipeLoader.upgrade(source)))
        try expect(first.instructions == second.instructions && first.durationMs == second.durationMs, "Upgrade changed actions")
        try expect(second.sourceVersion == 2, "Upgrade did not change version")
        try expect(second.instructions.last?.button == .right && second.instructions.last?.value == 2,
                   "Right double-click state changed")
    }),
    ("cycle and missing and unreachable steps fail", {
        try reject(versionTwo(#""main":{"op":"sequence","steps":["nested"]},"nested":{"op":"repeat","step":"main","count":2}"#), "cycle")
        try reject(versionTwo(#""main":{"op":"sequence","steps":["absent"]}"#), "Missing step")
        try reject(versionTwo(#""main":{"op":"wait","ms":0},"orphan":{"op":"wait","ms":0}"#), "Unreachable")
    }),
    ("duplicate and escaped duplicate keys fail", {
        try reject(#"{"version":2,"version":1,"name":"d","steps":[]}"#, "Duplicate")
        try reject(#"{"version":2,"versi\u006fn":1,"name":"d","steps":[]}"#, "Duplicate")
    }),
    ("bounds, strict fields and numeric types fail", {
        try reject(versionTwo(#""main":{"op":"wait","ms":true}"#), "integer")
        try reject(versionTwo(#""main":{"op":"wait","ms":1.5}"#), "integer")
        try reject(versionTwo(#""main":{"op":"wait","ms":40,"script":"touch /tmp/no"}"#), "Unexpected fields")
        try reject(versionTwo(#""main":{"op":"click","at":{"x":1,"y":0.5}}"#), "0.001")
        try reject(versionTwo(#""main":{"op":"scroll","lines":0,"at":{"x":0.5,"y":0.5}}"#), "cannot be zero")
        try reject(versionTwo(#""main":{"op":"drag","from":{"x":0.5,"y":0.5},"to":{"x":0.8,"y":0.8},"ms":40,"segments":8}"#), "rate limit")
    }),
    ("graph fanout and ready timeout reserve are bounded", {
        try reject(versionTwo(#""main":{"op":"repeat","step":"fan","count":60000},"fan":{"op":"repeat","step":"zero","count":60000},"zero":{"op":"wait","ms":0}"#), "visit limit")
        try reject(versionTwo(#""main":{"op":"repeat","step":"ready","count":600},"ready":{"op":"wait-ready","timeoutMs":10000}"#), "Worst-case")
    }),
    ("unbalanced and mismatched ownership fail before runtime", {
        try reject(versionTwo(#""main":{"op":"down","at":{"x":0.5,"y":0.5}}"#), "remains held")
        try reject(versionTwo(#""main":{"op":"up","at":{"x":0.5,"y":0.5}}"#), "No matching")
        try reject(versionTwo(#""main":{"op":"sequence","steps":["down","wait","up"]},"down":{"op":"down","at":{"x":0.5,"y":0.5}},"up":{"op":"up","at":{"x":0.6,"y":0.6}},"wait":{"op":"wait","ms":1996}"#), "hold exceeds")
    }),
    ("monotonic scheduling has no catch-up burst", {
        let plan = try compile(versionTwo(#""main":{"op":"click","at":{"x":0.5,"y":0.5}}"#))
        let sink = TestSink()
        var now: UInt64 = 23_000_000
        let runner = Runner(plan: plan, start: 0, sink: sink, now: { now })
        runner.tick(at: now)
        now += 1_000_000
        runner.tick(at: now)
        try expect(sink.sent.count == 1, "Did not respect minimum wall-clock spacing")
        now = 28_000_000
        runner.tick(at: now)
        runner.tick(at: now)
        try expect(sink.sent.map(\.index) == [0, 1] && runner.result?.reason == .complete, "Replay is not exact")
    }),
    ("focus and permission stop an owned press once", {
        let plan = try compile(versionTwo(#""main":{"op":"click","at":{"x":0.5,"y":0.5}}"#))
        for reason in [StopReason.focusLost, .permissionLost, .geometryChanged, .interrupted] {
            let sink = TestSink()
            sink.cleanupWorks = reason != .permissionLost
            let runner = Runner(plan: plan, start: 0, sink: sink, now: { 0 })
            runner.tick(at: 0)
            sink.failure = reason
            runner.tick(at: 2_000_000)
            runner.tick(at: 7_000_000)
            runner.stop(.stopped, at: 10_000_000)
            try expect(sink.sent.count == 1 && sink.released.count == 1, "Cancellation emitted or cleaned up twice")
            try expect(runner.result?.reason == reason &&
                       runner.result?.cleanupDispatched == sink.cleanupWorks, "Cleanup receipt mismatch")
        }
    }),
    ("cancellation before the first tick cannot post", {
        let plan = try compile(versionTwo(#""main":{"op":"click","at":{"x":0.5,"y":0.5}}"#))
        let sink = TestSink()
        let runner = Runner(plan: plan, start: 0, sink: sink, now: { 0 })
        runner.stop(.paused, at: 0)
        runner.tick(at: 1_000_000)
        try expect(sink.sent.isEmpty && runner.result?.reason == .paused, "Cancellation posted input")
    }),
    ("backward time and a missed deadline are terminal", {
        let plan = try compile(versionTwo(#""main":{"op":"click","at":{"x":0.5,"y":0.5}}"#))
        let sink = TestSink()
        let runner = Runner(plan: plan, start: 10, sink: sink, now: { 0 })
        runner.tick(at: 1)
        try expect(runner.result?.reason == .clockReset && sink.sent.isEmpty, "Clock reset posted input")
        let other = Runner(plan: plan, start: 0, sink: sink, now: { 0 })
        other.tick(at: 251_000_000)
        try expect(other.result?.reason == .deadlineMiss && sink.sent.isEmpty, "Missed deadline posted input")
    }),
    ("condition timeout suppresses downstream input", {
        let plan = try compile(versionTwo(#""main":{"op":"sequence","steps":["ready","click"]},"ready":{"op":"wait-ready","timeoutMs":15},"click":{"op":"click","at":{"x":0.5,"y":0.5}}"#))
        let sink = TestSink()
        sink.ready = false
        let runner = Runner(plan: plan, start: 0, sink: sink, now: { 0 })
        for step in 0...8 { runner.tick(at: UInt64(step) * 2_000_000) }
        try expect(runner.result?.reason == .readyTimeout && sink.sent.isEmpty, "False ready condition posted")
    }),
    ("pixel conditions require a matching sample or expire without input", {
        let plan = try compile(versionTwo(#""main":{"op":"sequence","steps":["pixel","click"]},"pixel":{"op":"wait-pixel","color":"teal","timeoutMs":15},"click":{"op":"click","at":{"x":0.5,"y":0.5}}"#))
        try expect(plan.inputCount == 2 && plan.worstCaseMs == plan.durationMs + 15, "Incorrect pixel condition bounds")
        let sink = TestSink()
        sink.sampledRGB = SwatchColor.amber.rgb
        let stalled = Runner(plan: plan, start: 0, sink: sink, now: { 0 })
        stalled.tick(at: 0)
        stalled.tick(at: 15_000_000)
        try expect(stalled.result?.reason == .pixelTimeout && sink.sent.isEmpty, "Wrong color released pointer input")
        let live = Runner(plan: plan, start: 0, sink: sink, now: { 0 })
        live.tick(at: 0)
        sink.sampledRGB = SwatchColor.teal.rgb
        live.tick(at: 5_000_000)
        live.tick(at: 5_000_000)
        try expect(sink.sent.count == 1 && sink.sent[0].deadlineNs == 5_000_000, "Pixel release lost its deadline")
        try reject(versionTwo(#""main":{"op":"wait-pixel","color":"purple","timeoutMs":5}"#), "swatch color")
    }),
    ("backend failure finishes without retries", {
        let plan = try compile(versionTwo(#""main":{"op":"click","at":{"x":0.5,"y":0.5}}"#))
        let sink = TestSink()
        let runner = Runner(plan: plan, start: 0, sink: sink, now: { 0 })
        runner.tick(at: 0)
        sink.emitError = true
        runner.tick(at: 5_000_000)
        sink.emitError = false
        runner.tick(at: 10_000_000)
        try expect(runner.result?.reason == .backendFailure && sink.sent.count == 1 &&
                   sink.released.count == 1, "Backend failure retried or leaked ownership")
    }),
    ("normalized negative-origin and mixed-scale coordinates", {
        let logical = Rect(x: -800, y: -200, width: 800, height: 900)
        let left = Display(bounds: logical, scale: 2)
        let desktop = Display(bounds: Rect(x: 0, y: 0, width: 1920, height: 1080), scale: 1)
        let middle = logical.map(Point(x: 0.5, y: 0.5))
        try expect(middle == Point(x: -400, y: 250), "Negative origin coordinate mapping")
        try expect(middle.flatMap(left.pixelOffset) == Point(x: 800, y: 900), "Retina pixel offset")
        try expect(middle.flatMap(desktop.pixelOffset) == nil, "Pointer mapped to wrong display")
        try expect(logical.map(Point(x: 1, y: 0.5)) == nil, "Right endpoint must be excluded")
    }),
]

do {
    for (name, check) in checks {
        do { try check() }
        catch { throw CraftError("\(name): \(error.localizedDescription)") }
        print("PASS \(name)")
    }
    print("\(checks.count) portable checks passed")
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
