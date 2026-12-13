import AppKit
import CraftCore

final class QuartzSink: RunSink {
    let locked: CanvasStatus
    let files: SessionFiles
    private let source: CGEventSource
    private let trace: Trace
    private let ack: FileHandle
    private var pending: (mark: UInt32, time: UInt64)?
    private var ackBytes: [UInt8] = []
    var acceptsInput: Bool { pending == nil }
    private(set) var current: CanvasStatus?
    private(set) var stopSignal: Control?
    var interrupted = false

    init(locked: CanvasStatus, files: SessionFiles, ack: FileHandle) throws {
        guard let source = CGEventSource(stateID: .privateState) else {
            throw CraftError("Quartz cannot create a private pointer event source.")
        }
        self.source = source
        self.locked = locked
        self.files = files
        self.ack = ack
        let descriptor = ack.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw CraftError("Cannot configure the canvas receipt pipe.")
        }
        trace = try Trace(files.url("requested.ndjson"))
    }

    func check() -> StopReason? {
        if interrupted { return .interrupted }
        if let signal = files.read(Control.self, "operator.json") {
            stopSignal = signal
            return .stopped
        }
        if files.read(Control.self, "canvas-error.json") != nil { return .auditFailure }
        guard CGPreflightPostEventAccess() else { return .permissionLost }
        guard let snapshot = files.read(CanvasStatus.self, "canvas.json"),
              snapshot.token == locked.token, snapshot.pid == locked.pid else { return .focusLost }
        current = snapshot
        guard !snapshot.modal else { return .interrupted }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == locked.pid,
              snapshot.focused else { return .focusLost }
        guard snapshot.epoch == locked.epoch, snapshot.bounds == locked.bounds,
              snapshot.displays == locked.displays, snapshot.displayIDs == locked.displayIDs else {
            try? files.write(snapshot, "guard.json")
            return .geometryChanged
        }
        if let pending {
            var buffer = [UInt8](repeating: 0, count: 8)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(ack.fileDescriptor, $0.baseAddress, $0.count) }
            if count > 0 { ackBytes.append(contentsOf: buffer.prefix(count)) }
            if ackBytes.count >= 4 {
                guard ackBytes.count == 4, ackBytes.reduce(UInt32(0), { $0 << 8 | UInt32($1) }) == pending.mark else {
                    return .auditFailure
                }
                ackBytes.removeAll(keepingCapacity: true)
                self.pending = nil
            } else if count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR)
                        || uptime() - pending.time > 180_000_000 {
                return .backendFailure
            }
        }
        return nil
    }

    func isReady() -> Bool { current?.ready == true }

    func matchesPixel(_ color: SwatchColor) -> Bool {
        current?.sampledRGB.map(color.matches) == true
    }

    func emit(_ request: Request) throws {
        let marker = UInt32(request.index + 1)
        guard pending == nil, let event = build(request.instruction, mark: marker) else {
            throw CraftError("Pointer event is outside the authorized canvas.")
        }
        try trace.append(request)
        let posted = uptime()
        pending = (marker, posted)
        event.timestamp = posted
        event.postToPid(locked.pid)
    }

    func release(_ owner: Request) -> Bool {
        // When focus has moved, the canvas clears its own latch. Never send a release across focus.
        guard CGPreflightPostEventAccess(), let live = files.read(CanvasStatus.self, "canvas.json"),
              live.focused, !live.modal, live.epoch == locked.epoch,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == locked.pid,
              let button = owner.instruction.button, let point = owner.instruction.point else { return false }
        let instruction = Instruction(offsetMs: 0, operation: .up, point: point, button: button, value: 1)
        guard let event = build(instruction, mark: Mark.cleanup) else { return false }
        event.postToPid(locked.pid)
        return true
    }

    func close() throws { try trace.close() }

    private func build(_ instruction: Instruction, mark: UInt32) -> CGEvent? {
        guard let normalized = instruction.point, let point = locked.bounds.map(normalized),
              locked.displays.contains(where: { $0.pixelOffset(for: point) != nil }) else { return nil }
        let location = CGPoint(x: point.x, y: point.y)
        let event: CGEvent?
        if instruction.operation == .scroll {
            event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1,
                            wheel1: Int32(instruction.value), wheel2: 0, wheel3: 0)
            event?.location = location
        } else {
            guard let button = instruction.button else { return nil }
            let type: CGEventType
            switch (instruction.operation, button) {
            case (.down, .left): type = .leftMouseDown
            case (.up, .left): type = .leftMouseUp
            case (.drag, .left): type = .leftMouseDragged
            case (.down, .right): type = .rightMouseDown
            case (.up, .right): type = .rightMouseUp
            case (.drag, .right): type = .rightMouseDragged
            default: return nil
            }
            event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location,
                            mouseButton: button == .left ? .left : .right)
            event?.setIntegerValueField(.mouseEventButtonNumber, value: button == .left ? 0 : 1)
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(instruction.value))
        }
        event?.flags = .maskNonCoalesced
        event?.setIntegerValueField(.eventSourceUserData, value: Mark.encode(token: locked.token, index: mark))
        return event
    }
}
