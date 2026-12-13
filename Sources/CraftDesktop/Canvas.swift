import AppKit
import CraftCore

final class CanvasView: NSView {
    var count = 0
    var last: NSPoint?
    var trail: [NSPoint] = []
    var held: Button?

    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.withAlphaComponent(0.6).setStroke()
        let grid = NSBezierPath()
        for x in stride(from: 24.0, to: bounds.width, by: 24.0) {
            grid.move(to: NSPoint(x: x, y: 0))
            grid.line(to: NSPoint(x: x, y: bounds.height))
        }
        for y in stride(from: 24.0, to: bounds.height, by: 24.0) {
            grid.move(to: NSPoint(x: 0, y: y))
            grid.line(to: NSPoint(x: bounds.width, y: y))
        }
        grid.stroke()
        if let first = trail.first {
            let line = NSBezierPath()
            line.move(to: first)
            for point in trail.dropFirst() { line.line(to: point) }
            line.lineWidth = 3
            NSColor.controlAccentColor.setStroke()
            line.stroke()
        }
        if let last {
            NSColor.controlAccentColor.setFill()
            let size: CGFloat = held == nil ? 10 : 16
            NSBezierPath(ovalIn: NSRect(x: last.x - size / 2, y: last.y - size / 2, width: size, height: size)).fill()
        }
    }
}

private final class SwatchView: NSView {
    var color = SwatchColor.amber

    override func draw(_ dirtyRect: NSRect) {
        let rgb = color.rgb
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1).setFill()
        bounds.fill()
    }

    func sample() -> Int? {
        guard bounds.width >= 4, bounds.height >= 4 else { return nil }
        let patch = NSRect(x: bounds.midX - 1, y: bounds.midY - 1, width: 2, height: 2)
        var pixels = [UInt8](repeating: 0, count: 16)
        return pixels.withUnsafeMutableBufferPointer { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: 2, height: 2, bitsPerComponent: 8,
                                          bytesPerRow: 8, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                              CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
            context.translateBy(x: -patch.minX, y: -patch.minY)
            displayIgnoringOpacity(patch, in: NSGraphicsContext(cgContext: context, flipped: false))
            guard buffer[3] == 255 else { return nil }
            return Int(buffer[0]) << 16 | Int(buffer[1]) << 8 | Int(buffer[2])
        }
    }
}

final class CanvasController: NSObject, NSWindowDelegate {
    private let files: SessionFiles
    private let token: UInt32
    private let controllerPID: Int32
    private let trace: Trace
    private let surface = CanvasView()
    private let swatch = SwatchView()
    private let swatchButton = NSButton(title: "Show Teal", target: nil, action: nil)
    private var sampledRGB: Int?
    private let tally = NSTextField(labelWithString: "Received 0 events")
    private var ready: Bool
    private let readyButton = NSButton(checkboxWithTitle: "Ready for recipes", target: nil, action: nil)
    private var epoch: UInt64 = 0
    private var lastStatus: CanvasStatus?
    private var armed: CanvasStatus?
    private var window: NSWindow!
    private var timer: Timer?
    private var monitor: Any?
    private var topologyObserver: NSObjectProtocol?
    private var command: Control?
    private var syntheticHeldAt: UInt64?
    private var lastIndex = 0
    private var lastOperation: CraftCore.Operation?
    private var lastButton: Button?
    private var duplicateCount = 0
    private var faulted = false
    private var inputRevoked = false
    private var closing = false
    private var rejectedCount = 0
    private var lastPainted = 0

    init(files: SessionFiles, token: UInt32, controllerPID: Int32, ready: Bool) throws {
        self.files = files
        self.token = token
        self.controllerPID = controllerPID
        self.ready = ready
        trace = try Trace(files.url("observed.ndjson"))
        super.init()
    }

    func show() {
        signal(SIGPIPE, SIG_IGN)
        NSEvent.isMouseCoalescingEnabled = false
        readyButton.target = self
        readyButton.action = #selector(changeReady(_:))
        readyButton.state = ready ? .on : .off
        let stop = NSButton(title: "Stop Recipe", target: self, action: #selector(stopRecipe))
        stop.keyEquivalent = "\u{1b}"
        swatchButton.target = self
        swatchButton.action = #selector(changeSwatch)
        swatchButton.setAccessibilityHelp("The signal swatch is currently amber.")
        swatch.setAccessibilityElement(false)
        let controls = NSStackView(views: [readyButton, swatch, swatchButton, tally, stop])
        swatch.widthAnchor.constraint(equalToConstant: 22).isActive = true
        swatch.heightAnchor.constraint(equalToConstant: 18).isActive = true
        controls.orientation = .horizontal
        controls.spacing = 18
        surface.setAccessibilityRole(.group)
        surface.setAccessibilityLabel("Independent input test surface")
        tally.setAccessibilityLabel("Independent received event count")
        let stack = NSStackView(views: [surface, controls])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        surface.heightAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 470),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Click Craft Canvas"
        window.contentView = stack
        window.contentMinSize = NSSize(width: 590, height: 280)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        if let visible = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: visible.maxX - window.frame.width - 28,
                                          y: visible.midY - window.frame.height / 2))
        }
        self.window = window
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                                             .rightMouseDown, .rightMouseUp, .rightMouseDragged, .scrollWheel]) {
            [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { self.stopRecipe(); return nil }
                return event
            }
            return self.receive(event) ? nil : event
        }
        topologyObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                   object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.lastStatus?.displays != screenDisplays() || self.lastStatus?.displayIDs != self.displayIDs() {
                self.invalidate("display-change")
            }
        }
        timer = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in self?.poll() }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        publish()
    }

    @objc private func changeReady(_ sender: NSButton) {
        ready = sender.state == .on
        record(CanvasReceipt(kind: "ready", index: nil, token: token, pid: getpid(), receivedNs: uptime(),
                             point: nil, button: nil, value: ready ? 1 : 0, detail: nil))
        publish()
    }

    @objc private func changeSwatch() {
        swatch.color = swatch.color == .amber ? .teal : .amber
        swatchButton.title = swatch.color == .amber ? "Show Teal" : "Show Amber"
        swatchButton.setAccessibilityHelp("The signal swatch is currently \(swatch.color.rawValue).")
        swatch.needsDisplay = true
        sampledRGB = nil
        publish()
    }

    @objc private func stopRecipe() {
        let signal = Control(command: "stop", timeNs: uptime())
        do {
            try files.write(signal, "operator.json")
            inputRevoked = true
            publish()
        } catch { revoke("canvas-control-write-failed") }
    }

    private func publish() {
        guard let bounds = screenBounds(surface), let window else { return }
        if sampledRGB == nil, let rgb = swatch.sample() {
            record(CanvasReceipt(kind: "pixel", index: nil, token: token, pid: getpid(), receivedNs: uptime(),
                                 point: nil, button: nil, value: rgb, detail: "signal-swatch"))
            sampledRGB = rgb
        }
        let snapshot = CanvasStatus(token: token, pid: getpid(), epoch: epoch,
                                    focused: window.isKeyWindow && window.isVisible && !faulted,
                                    modal: window.attachedSheet != nil,
                                    ready: ready && !inputRevoked && !faulted,
                                    sampledRGB: sampledRGB, bounds: bounds, displays: screenDisplays(), displayIDs: displayIDs())
        guard snapshot != lastStatus else { return }
        do {
            try files.write(snapshot, "canvas.json")
            lastStatus = snapshot
        } catch { revoke("canvas-status-write-failed") }
    }

    private func displayIDs() -> [UInt32] {
        NSScreen.screens.compactMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }.sorted()
    }

    private func poll() {
        if let control = files.read(Control.self, "canvas-control.json"), control.timeNs != command?.timeNs {
            command = control
            switch control.command {
            case "stop-test": stopRecipe()
            case "ready":
                if !ready { readyButton.performClick(nil) }
            case "teal":
                if swatch.color == .amber { swatchButton.performClick(nil) }
            case "resize":
                window.setContentSize(NSSize(width: 590, height: 390))
            case "modal":
                let alert = NSAlert()
                alert.messageText = "Canvas test sheet"
                alert.informativeText = "The input target is unavailable while this sheet is open."
                alert.addButton(withTitle: "Dismiss")
                alert.beginSheetModal(for: window)
                invalidate("modal")
            case "finish":
                reset("finish")
                finish("finished")
                return
            default: break
            }
        }
        if let lease = files.read(Control.self, "lease.json") {
            let now = uptime()
            if now >= lease.timeNs, now - lease.timeNs > 700_000_000 {
                reset("lease-expired")
                finish("lease-expired")
                return
            }
        } else if kill(controllerPID, 0) != 0, errno == ESRCH {
            reset("controller-exited")
            finish("controller-exited")
            return
        }
        if let heldAt = syntheticHeldAt, uptime() - heldAt > UInt64(Limits.hold + 100) * 1_000_000 {
            reset("hold-watchdog")
            inputRevoked = true
        }
        if lastPainted != surface.count {
            lastPainted = surface.count
            tally.stringValue = "Received \(surface.count) events"
            surface.needsDisplay = true
        }
        publish()
    }

    private func receive(_ event: NSEvent) -> Bool {
        guard let quartz = event.cgEvent,
              let (receivedToken, marker) = Mark.decode(quartz.getIntegerValueField(.eventSourceUserData)),
              receivedToken == token else { return false }
        let operation: CraftCore.Operation
        let button: Button?
        switch event.type {
        case .leftMouseDown: (operation, button) = (.down, .left)
        case .leftMouseUp: (operation, button) = (.up, .left)
        case .leftMouseDragged: (operation, button) = (.drag, .left)
        case .rightMouseDown: (operation, button) = (.down, .right)
        case .rightMouseUp: (operation, button) = (.up, .right)
        case .rightMouseDragged: (operation, button) = (.drag, .right)
        case .scrollWheel: (operation, button) = (.scroll, nil)
        default: return true
        }
        let received = uptime()
        if marker == Mark.cleanup {
            guard operation == .up, button == surface.held else { return true }
            record(CanvasReceipt(kind: "cleanup", index: nil, token: token, pid: getpid(), receivedNs: received,
                                 point: nil, button: button, value: nil, detail: nil))
            reset("backend-release")
            return true
        }
        guard let frame = screenBounds(surface) else { return true }
        let box = surface.bounds
        // Process-targeted Quartz events can arrive without an AppKit window number.
        // Only the marked events are consumed, and only this window's inert view receives them.
        let location = NSPoint(x: quartz.location.x - frame.x, y: quartz.location.y - frame.y)
        let index = Int(marker) - 1
        if Int(marker) == lastIndex, operation == lastOperation, button == lastButton {
            duplicateCount += 1
            record(CanvasReceipt(kind: "duplicate", index: index, token: token, pid: getpid(), receivedNs: received,
                                 point: nil, button: button, value: nil, detail: operation.rawValue))
            return true
        }
        if armed == nil { armed = files.read(CanvasStatus.self, "armed.json") }
        var rejection: String?
        if armed?.epoch != epoch || armed?.bounds != frame {
            rejection = "generation-changed"
        } else if !window.isKeyWindow || window.attachedSheet != nil || inputRevoked || faulted {
            rejection = "unavailable"
        } else if !box.contains(location) {
            rejection = "outside-canvas"
        } else if Int(marker) <= lastIndex {
            rejection = "out-of-order"
        } else if operation == .down && surface.held != nil {
            rejection = "button-already-held"
        } else if (operation == .up || operation == .drag) && (button == nil || surface.held != button) {
            rejection = "button-not-held"
        }
        if let rejection {
            rejectedCount += 1
            record(CanvasReceipt(kind: "rejected", index: index, token: token, pid: getpid(), receivedNs: received,
                                 point: nil, button: button, value: nil, detail: rejection))
            return true
        }
        lastIndex = Int(marker)
        lastOperation = operation
        lastButton = button
        switch operation {
        case .down:
            surface.held = button
            surface.trail = [location]
            syntheticHeldAt = received
        case .up:
            surface.held = nil
            syntheticHeldAt = nil
        case .drag:
            surface.trail.append(location)
        case .scroll, .ready, .pixel: break
        }
        surface.last = location
        surface.count += 1
        let value: Int
        switch operation {
        case .down, .up: value = event.clickCount
        case .scroll: value = Int(event.cgEvent?.getIntegerValueField(.scrollWheelEventDeltaAxis1) ?? 0)
        default: value = 0
        }
        record(CanvasReceipt(kind: operation.rawValue, index: index, token: token, pid: getpid(), receivedNs: received,
                             point: Point(x: location.x / box.width, y: location.y / box.height),
                             button: button, value: value, detail: nil))
        if !faulted {
            var ack = marker.bigEndian
            let written = withUnsafeBytes(of: &ack) { Darwin.write(STDOUT_FILENO, $0.baseAddress, $0.count) }
            if written != MemoryLayout<UInt32>.size && errno != EPIPE { revoke("ack-write-failed") }
        }
        return true
    }

    private func finish(_ detail: String) {
        guard !closing else { return }
        closing = true
        record(CanvasReceipt(kind: "closed", index: nil, token: token, pid: getpid(), receivedNs: uptime(),
                             point: nil, button: nil, value: surface.count, detail: detail))
        do {
            try trace.close()
            try files.write(CanvasEnd(observed: surface.count, rejected: rejectedCount, duplicates: duplicateCount,
                                      held: surface.held, reason: detail), "canvas-end.json")
        } catch { revoke("canvas-close-write-failed") }
        exit(faulted ? 2 : 0)
    }

    private func record(_ receipt: CanvasReceipt) {
        do { try trace.append(receipt) }
        catch { revoke("canvas-trace-write-failed") }
    }

    private func revoke(_ reason: String) {
        faulted = true
        surface.held = nil
        syntheticHeldAt = nil
        try? files.write(Control(command: reason, timeNs: uptime()), "canvas-error.json")
    }

    private func reset(_ reason: String) {
        guard let button = surface.held else { return }
        surface.held = nil
        syntheticHeldAt = nil
        surface.needsDisplay = true
        record(CanvasReceipt(kind: "reset", index: nil, token: token, pid: getpid(), receivedNs: uptime(),
                             point: nil, button: button, value: nil, detail: reason))
    }

    private func invalidate(_ reason: String) {
        guard !closing else { return }
        epoch += 1
        record(CanvasReceipt(kind: "guard", index: nil, token: token, pid: getpid(), receivedNs: uptime(),
                             point: nil, button: nil, value: Int(epoch), detail: reason))
        reset(reason)
        publish()
    }

    func windowDidBecomeKey(_ notification: Notification) { publish() }
    func windowDidResignKey(_ notification: Notification) { invalidate("focus-loss") }
    func windowDidMove(_ notification: Notification) {
        if lastStatus?.bounds != screenBounds(surface) { invalidate("window-move") }
    }
    func windowDidResize(_ notification: Notification) {
        if lastStatus?.bounds != screenBounds(surface) { invalidate("window-resize") }
    }
    func windowDidMiniaturize(_ notification: Notification) { invalidate("window-minimize") }
    func windowWillClose(_ notification: Notification) {
        guard !closing else { return }
        stopRecipe()
        finish("window-closed")
    }

    deinit {
        timer?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let topologyObserver { NotificationCenter.default.removeObserver(topologyObserver) }
    }
}
