import CraftCore
import CraftWindowsBridge
import Foundation

enum WindowsScenario: String {
    case complete, focus, stop, crash
    case readyTimeout = "ready-timeout"
    case readyRelease = "ready-release"

    var initiallyReady: Bool { self != .readyTimeout && self != .readyRelease }
}

struct WindowsDescriptor: Encodable {
    let handle: UInt64
    let controller: UInt32
    let canvas: UInt32
    let token: UInt32
    let generation: UInt32
    let origin: Point
    let width: Int32
    let height: Int32
    let dpi: UInt32
    let scenario: WindowsScenario.RawValue
    let source: String
    let initiallyReady: Bool
    let mode = "win32-canvas-window-message"
}

struct WindowsResult: Encodable {
    let result: RunResult
    let signalNs: UInt64?
    let childExit: Int32
}

final class WindowsSink: RunSink {
    var target: CCWinTarget
    private let handle: FileHandle
    private let fileEncoder = JSONEncoder()
    private(set) var lastError: Int32?

    init(_ target: CCWinTarget, trace: URL) throws {
        self.target = target
        guard FileManager.default.createFile(atPath: trace.path, contents: nil) else {
            throw CraftError("Cannot create the Windows request trace.")
        }
        handle = try FileHandle(forWritingTo: trace)
        fileEncoder.outputFormatting = [.sortedKeys]
    }

    func check() -> StopReason? {
        switch ccw_check(&target) {
        case Int32(CCW_OK): return nil
        case Int32(CCW_GEOMETRY): return .geometryChanged
        case Int32(CCW_ACCESS_DENIED): return .permissionLost
        default: return .focusLost
        }
    }

    func isReady() -> Bool { ccw_ready(&target) != 0 }

    func emit(_ request: Request) throws {
        let action = request.instruction
        guard let position = action.point else { throw CraftError("Missing canvas pointer position.") }
        let op: Int32
        switch action.operation {
        case .down: op = Int32(CCW_DOWN)
        case .up: op = Int32(CCW_UP)
        case .drag: op = Int32(CCW_DRAG)
        case .scroll: op = Int32(CCW_SCROLL)
        case .ready, .pixel: throw CraftError("A condition has no Win32 pointer message.")
        }
        try handle.write(contentsOf: fileEncoder.encode(request) + Data([10]))
        let button: Int32 = action.button == .right ? Int32(CCW_RIGHT) : Int32(CCW_LEFT)
        let reply = ccw_emit(&target, UInt32(request.index + 1), op, button, Int32(action.value), position.x, position.y)
        guard reply == Int32(CCW_OK) else {
            lastError = reply
            throw CraftError("The Windows canvas did not acknowledge event \(request.index), status \(reply).")
        }
    }

    func release(_ owner: Request) -> Bool {
        guard let position = owner.instruction.point, let button = owner.instruction.button else { return false }
        let nativeButton = Int32(button == .right ? CCW_RIGHT : CCW_LEFT)
        return ccw_emit(&target, UInt32.max, Int32(CCW_UP), nativeButton, 1, position.x, position.y) == Int32(CCW_OK)
    }

    func close() throws {
        defer { try? handle.close() }
        try handle.synchronize()
    }
}

func save(_ value: some Encodable, at path: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(value).write(to: path, options: .atomic)
}

func arm(_ process: Process, token: UInt32) throws -> CCWinTarget {
    guard let pid = UInt32(exactly: process.processIdentifier), pid > 0 else { throw CraftError("Invalid canvas PID.") }
    let limit = ccw_now() + 8_000_000_000
    var first: (UInt64, UInt32)?
    repeat {
        guard process.isRunning else { throw CraftError("The Windows canvas exited before arming.") }
        var canvas = CCWinTarget()
        if ccw_find(pid, token, &canvas) == Int32(CCW_OK) {
            if first?.1 != canvas.generation { first = (ccw_now(), canvas.generation) }
            if let first, ccw_now() - first.0 >= 350_000_000 { return canvas }
        } else {
            first = nil
        }
        ccw_sleep(15)
    } while ccw_now() < limit
    throw CraftError("The canvas did not receive foreground focus in eight seconds. Use an interactive Windows desktop.")
}

func sourceTag(executable: URL) -> String {
    let besideExecutable = executable.deletingLastPathComponent().appendingPathComponent("SOURCE")
    let file = try? RecipeLoader.read(besideExecutable)
    let stamp = file.flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
        ?? ProcessInfo.processInfo.environment["GITHUB_SHA"]
    guard let stamp, stamp.utf8.count == 40,
          stamp.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return "development" }
    return stamp
}

func fixture(_ recipe: URL, _ destination: URL, _ scenario: WindowsScenario) throws -> Bool {
    let bytes = try RecipeLoader.read(recipe)
    let plan = try Planner.compile(RecipeLoader.load(bytes))
    guard plan.inputCount > 0 else { throw CraftError("A fixture requires at least one pointer action.") }
    guard !plan.instructions.contains(where: { $0.operation == .pixel }) else {
        throw CraftError("The Windows canvas does not support pixel waits.")
    }
    guard !FileManager.default.fileExists(atPath: destination.path) else { throw CraftError("Use a new output directory.") }
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    try bytes.write(to: destination.appendingPathComponent("recipe.json"), options: .atomic)
    try save(plan, at: destination.appendingPathComponent("plan.json"))

    let token = UInt32.random(in: 1...0x7FFF_FFFF)
    let owner = ccw_pid()
    let process = Process()
    var executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    if executable.pathExtension.isEmpty { executable.appendPathExtension("exe") }
    process.executableURL = executable
    process.arguments = ["--canvas", destination.appendingPathComponent("observed.ndjson").path,
                         String(token), String(owner), scenario.initiallyReady ? "ready" : "waiting"]
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    let target = try arm(process, token: token)
    try save(WindowsDescriptor(handle: target.handle, controller: owner, canvas: target.pid, token: token,
                               generation: target.generation, origin: Point(x: Double(target.left), y: Double(target.top)),
                               width: target.width, height: target.height, dpi: target.dpi, scenario: scenario.rawValue,
                               source: sourceTag(executable: executable), initiallyReady: scenario.initiallyReady),
             at: destination.appendingPathComponent("run.json"))
    let sink = try WindowsSink(target, trace: destination.appendingPathComponent("requested.ndjson"))
    let start = ccw_now()
    let runner = Runner(plan: plan, start: start, sink: sink, now: ccw_now)
    var signal: UInt64?
    while runner.result == nil {
        let now = ccw_now()
        if scenario == .readyRelease, signal == nil, now - start >= 1_650_000_000 {
            signal = now
            guard ccw_enable_ready(&sink.target) == Int32(CCW_OK) else {
                throw CraftError("Windows denied the fixture Ready transition.")
            }
        }
        if signal == nil, runner.requestedCount > 0, now - start >= 140_000_000 {
            switch scenario {
            case .stop:
                signal = now
                runner.stop(.stopped, at: now)
            case .focus:
                signal = now
                guard ccw_switch_to_decoy(&sink.target) == Int32(CCW_OK) else {
                    throw CraftError("Windows denied the foreground test switch.")
                }
            case .crash:
                try save(["timeNs": now], at: destination.appendingPathComponent("crash.json"))
                ccw_terminate_fixture_controller()
                throw CraftError("Windows denied termination of the fixture controller.")
            case .complete, .readyTimeout, .readyRelease: break
            }
        }
        runner.tick(at: now)
        if runner.result == nil { ccw_sleep(1) }
    }
    guard let result = runner.result else { throw CraftError("Missing Windows run result.") }
    try sink.close()
    _ = ccw_finish(&sink.target)
    let limit = ccw_now() + 1_000_000_000
    while process.isRunning && ccw_now() < limit { ccw_sleep(10) }
    guard !process.isRunning else { throw CraftError("Canvas did not close with a native receipt.") }
    try save(WindowsResult(result: result, signalNs: signal, childExit: process.terminationStatus),
             at: destination.appendingPathComponent("result.json"))
    print("Windows canvas \(result.reason.rawValue), \(result.requestedCount) acknowledged requests")
    if let lastError = sink.lastError { print("Win32 backend status \(lastError)") }
    let expected: StopReason = switch scenario {
    case .complete, .readyRelease: .complete
    case .readyTimeout: .readyTimeout
    case .crash: .backendFailure
    case .stop: .stopped
    case .focus: .focusLost
    }
    return result.reason == expected && process.terminationStatus == 0
}

ccw_setup()
do {
    let args = Array(CommandLine.arguments.dropFirst())
    switch args.first {
    case "--canvas":
        guard args.count == 5, let token = UInt32(args[2]), token > 0, token <= 0x7FFF_FFFF,
              let owner = UInt32(args[3]), ["ready", "waiting"].contains(args[4]) else {
            throw CraftError("Invalid Windows canvas launch.")
        }
        exit(args[1].withCString { ccw_canvas($0, token, owner, args[4] == "ready" ? 1 : 0) })
    case "--fixture":
        guard args.count == 4, let scenario = WindowsScenario(rawValue: args[3]) else {
            throw CraftError("Use --fixture RECIPE NEW_DIRECTORY complete|focus|stop|ready-timeout|ready-release|crash.")
        }
        let recipe = URL(fileURLWithPath: args[1])
        let output = URL(fileURLWithPath: args[2], isDirectory: true)
        exit(try fixture(recipe, output, scenario) ? 0 : 3)
    default:
        print("click-craft-win --fixture RECIPE NEW_DIRECTORY complete|focus|stop|ready-timeout|ready-release|crash")
        print("The fixture can address its own foreground canvas using Win32 window messages.")
    }
} catch {
    FileHandle.standardError.write(Data("click-craft-win: \(error.localizedDescription)\n".utf8))
    exit(2)
}
