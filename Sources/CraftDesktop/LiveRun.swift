import AppKit
import CraftCore
import Darwin

enum Scenario: String, CaseIterable {
    case complete, focus, stop, modal, crash, interactive
    case focusHeld = "focus-held"
    case resize
    case readyTimeout = "ready-timeout"
    case readyRelease = "ready-release"
    case pixelTimeout = "pixel-timeout"
    case pixelRelease = "pixel-release"

    var canvasInitiallyReady: Bool { self != .readyTimeout && self != .readyRelease }
}

final class LiveRun {
    private let recipe: Data
    private let plan: Plan
    let files: SessionFiles
    private let token = UInt32.random(in: 1...0x7FFF_FFFF)
    private let scenario: Scenario
    private let phase: (String) -> Void
    private let done: (Result<RunResult, Error>) -> Void
    private let process = Process()
    private let ack = Pipe()
    private var timer: DispatchSourceTimer?
    private var runner: Runner?
    private var sink: QuartzSink?
    private var transition: UInt64 = 0
    private var candidateStatus: CanvasStatus?
    private var nextLease: UInt64 = 0
    private var launched: UInt64 = 0
    private var finished: UInt64?
    private var control: Control?
    private var delivered = false
    private var decoy: FocusDecoy?
    private var observers: [NSObjectProtocol] = []

    init(recipe: Data, output: URL, scenario: Scenario, phase: @escaping (String) -> Void,
         done: @escaping (Result<RunResult, Error>) -> Void) throws {
        guard CGPreflightPostEventAccess() else {
            throw CraftError("Event posting is denied. Use Check Permission in Click Craft.")
        }
        plan = try Planner.compile(RecipeLoader.load(recipe))
        guard plan.inputCount > 0 else { throw CraftError("Live runs require at least one pointer action.") }
        self.recipe = recipe
        self.scenario = scenario
        self.phase = phase
        self.done = done
        self.files = try SessionFiles.create(at: output)
    }

    func start() throws {
        try recipe.write(to: files.url("recipe.json"), options: .atomic)
        try files.write(plan, "plan.json")
        guard let executable = Bundle.main.executableURL else { throw CraftError("Cannot find canvas executable.") }
        process.executableURL = executable
        process.arguments = ["--canvas", files.directory.path, String(token), String(getpid()),
                             scenario.canvasInitiallyReady ? "ready" : "waiting"]
        // Prevent a killed controller from leaving a child holding the caller's pipes open.
        process.standardOutput = ack
        process.standardError = FileHandle.nullDevice
        try process.run()
        try? ack.fileHandleForWriting.close()
        launched = uptime()
        try heartbeat(launched)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.stop(.interrupted)
            })
        }
        phase("Arming canvas")
        let timer = DispatchSource.makeTimerSource(queue: .main)
        self.timer = timer
        timer.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .microseconds(350))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
    }

    func stop(_ reason: StopReason = .stopped) {
        let now = uptime()
        if let runner, runner.result == nil {
            control = Control(command: reason.rawValue, timeNs: now)
            runner.stop(reason, at: now)
        } else if runner == nil && timer != nil {
            fail(CraftError("Run canceled before the canvas armed."))
        }
    }

    private func heartbeat(_ now: UInt64) throws {
        try files.write(Control(command: "lease", timeNs: now), "lease.json")
        nextLease = now + 125_000_000
    }

    private func tick() {
        let now = uptime()
        do {
            if let finished {
                try settle(now, since: finished)
                return
            }
            if now >= nextLease { try heartbeat(now) }
            if let runner {
                try active(runner, now)
            } else {
                try arm(now)
            }
        } catch { fail(error) }
    }

    private func arm(_ now: UInt64) throws {
        if now - launched > 8_000_000_000 || !process.isRunning {
            throw CraftError("The separate canvas did not become ready in eight seconds.")
        }
        guard let candidate = files.read(CanvasStatus.self, "canvas.json"),
              candidate.pid == process.processIdentifier, candidate.token == token, candidate.focused,
              !candidate.modal, NSWorkspace.shared.frontmostApplication?.processIdentifier == candidate.pid else {
            transition = 0
            candidateStatus = nil
            return
        }
        if candidate != candidateStatus {
            candidateStatus = candidate
            transition = now
        }
        let lead: UInt64 = scenario == .interactive ? 1_250_000_000 : 400_000_000
        guard now - transition >= lead else { return }
        guard !candidate.displays.isEmpty else { throw CraftError("No active display for the canvas.") }
        for instruction in plan.instructions {
            guard let point = instruction.point else { continue }
            guard let mapped = candidate.bounds.map(point),
                  candidate.displays.contains(where: { $0.pixelOffset(for: mapped) != nil }) else {
                throw CraftError("Move the canvas fully onto an active display and start again.")
            }
        }
        let sink = try QuartzSink(locked: candidate, files: files, ack: ack.fileHandleForReading)
        self.sink = sink
        try files.write(RunMetadata(mode: "quartz-process-targeted", scenario: scenario.rawValue, token: token,
                                    controllerPID: getpid(), canvas: candidate,
                                    system: ProcessInfo.processInfo.operatingSystemVersionString,
                                    hardware: hardwareModel(),
                                    source: Bundle.main.object(forInfoDictionaryKey: "CraftSourceSHA") as? String ?? "development",
                                    stopSLAms: Runner.stopSLAms, startedAt: Date()), "run.json")
        try files.write(candidate, "armed.json")
        let start = uptime()
        runner = Runner(plan: plan, start: start, sink: sink, now: uptime)
        phase("Running")
    }

    private func active(_ runner: Runner, _ now: UInt64) throws {
        if let result = runner.result {
            try sink?.close()
            try files.write(RunReceipt(result: result, signal: sink?.stopSignal ?? control, finalTimeNs: now),
                            "result.json")
            finished = uptime()
            phase(result.reason == .complete ? "Checking canvas receipts" : "Stopped: \(result.reason.rawValue)")
            return
        }
        if (scenario == .readyRelease || scenario == .pixelRelease), control == nil,
           now - runner.startedNs >= (scenario == .pixelRelease ? 180_000_000 : 2_200_000_000) {
            let signal = Control(command: scenario == .readyRelease ? "ready" : "teal", timeNs: now)
            control = signal
            try files.write(signal, "canvas-control.json")
        }
        if control == nil, runner.requestedCount >= (scenario == .focus ? 16 : 1), now - runner.startedNs >= 140_000_000, scenario != .interactive {
            let signal = Control(command: scenario.rawValue, timeNs: now)
            switch scenario {
            case .focus, .focusHeld:
                control = signal
                if let bounds = sink?.locked.bounds {
                    let next = runner.plan.instructions.dropFirst(runner.processedCount).first { $0.point != nil }
                    if let point = next?.point.flatMap(bounds.map) {
                        let decoy = FocusDecoy(at: point)
                        self.decoy = decoy
                        decoy.show()
                    }
                }
            case .stop:
                control = signal
                try files.write(Control(command: "stop-test", timeNs: now), "canvas-control.json")
            case .modal, .resize:
                control = signal
                try files.write(signal, "canvas-control.json")
            case .crash:
                try files.write(signal, "crash.json")
                kill(getpid(), SIGKILL)
            case .complete, .interactive, .readyTimeout, .readyRelease, .pixelTimeout, .pixelRelease: break
            }
        }
        runner.tick(at: now)
    }

    private func settle(_ now: UInt64, since: UInt64) throws {
        guard let result = runner?.result else { return }
        if !process.isRunning {
            if let decoy {
                try files.write(DecoyReceipt(pid: getpid(), hitCount: decoy.hits), "decoy.json")
                decoy.window.orderOut(nil)
            }
            guard let end = files.read(CanvasEnd.self, "canvas-end.json"), end.held == nil,
                  end.rejected == 0 else { throw CraftError("The canvas did not close with a clean receipt.") }
            if result.reason == .complete, end.observed != result.requestedCount {
                throw CraftError("The canvas received \(end.observed) of \(result.requestedCount) events.")
            }
            complete(.success(result))
            return
        }
        if now - since >= 160_000_000, !FileManager.default.fileExists(atPath: files.url("finish-sent.json").path) {
            let signal = Control(command: "finish", timeNs: now)
            try files.write(signal, "canvas-control.json")
            try files.write(signal, "finish-sent.json")
        }
        if now - since >= 2_000_000_000 {
            throw CraftError("Canvas did not write a timely closing observation.")
        }
    }

    private func fail(_ error: Error) {
        stopOnFailure()
        try? files.write(Control(command: error.localizedDescription, timeNs: uptime()), "error.json")
        complete(.failure(error))
    }

    private func stopOnFailure() {
        if let runner, runner.result == nil { runner.stop(.auditFailure, at: uptime()) }
        try? sink?.close()
        try? files.write(Control(command: "finish", timeNs: uptime()), "canvas-control.json")
    }

    private func complete(_ result: Result<RunResult, Error>) {
        guard !delivered else { return }
        delivered = true
        timer?.cancel()
        timer = nil
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        done(result)
    }

    deinit {
        timer?.cancel()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}

func hardwareModel() -> String {
    var size = 0
    guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, (1...240).contains(size) else { return "unknown" }
    var buffer = [CChar](repeating: 0, count: size)
    guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "unknown" }
    return String(cString: buffer)
}

private struct DecoyReceipt: Codable {
    let pid: Int32
    let hitCount: Int
}

private final class FocusDecoy: NSObject {
    let window: NSWindow
    private(set) var hits = 0

    init(at point: Point) {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        window = NSWindow(contentRect: NSRect(x: point.x - 150, y: top - point.y - 55, width: 300, height: 110),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        let button = NSButton(title: "Decoy Action", target: self, action: #selector(clicked))
        button.frame = NSRect(x: 74, y: 28, width: 152, height: 54)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 110))
        content.addSubview(button)
        window.title = "Click Craft Focus Test"
        window.contentView = content
        window.isReleasedWhenClosed = false
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func clicked() { hits += 1 }
}
