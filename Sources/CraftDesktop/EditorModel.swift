import AppKit
import Carbon.HIToolbox
import CraftCore
import SwiftUI
import UniformTypeIdentifiers

final class EditorModel: ObservableObject {
    @Published var text = Preset.first.content() {
        didSet {
            if text != oldValue {
                plan = nil
                previewed = nil
                if run == nil { status = "Edited. Preview to validate." }
                error = false
            }
        }
    }
    @Published private(set) var plan: Plan?
    @Published private(set) var status = "Ready to preview"
    @Published private(set) var error = false
    @Published private(set) var profiles: [StoredProfile] = []
    @Published private(set) var allowed = CGPreflightPostEventAccess()
    @Published private(set) var activeApp = "Click Craft"
    @Published private(set) var running = false
    @Published private(set) var latest: URL?
    @Published private(set) var lastCount: Int?
    @Published private(set) var hotkeyLabel = "Escape stops from the canvas"
    private let storage = Profiles()
    private var hotkeys: Hotkeys?
    private var previewed: String?
    private var run: LiveRun?
    private var observer: NSObjectProtocol?
    var onRunEnd: (() -> Void)?

    init() {
        profiles = storage.list()
        let hotkeys = Hotkeys { [weak self] id in self?.stop(id == 1 ? .stopped : .paused) }
        let stopRegistered = hotkeys.register(kVK_ANSI_Period, id: 1)
        let pauseRegistered = hotkeys.register(kVK_ANSI_P, id: 2)
        self.hotkeys = hotkeys
        if stopRegistered {
            hotkeyLabel = pauseRegistered ? "⌃⌥⌘. stops · ⌃⌥⌘P pauses · Esc in canvas" : "⌃⌥⌘. stops · Esc in canvas"
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                     object: nil, queue: .main) { [weak self] notice in
            self?.activeApp = (notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .localizedName ?? "Unknown"
            self?.allowed = CGPreflightPostEventAccess()
        }
        preview()
    }

    var canRun: Bool { !running && allowed && plan?.inputCount ?? 0 > 0 && previewed == text }

    func preview() {
        guard run == nil else { return }
        perform {
            let parsed = try Planner.compile(RecipeLoader.load(Data(text.utf8)))
            plan = parsed
            previewed = text
            status = "Preview ready. \(parsed.inputCount.formatted()) pointer events."
        }
    }

    func access() {
        allowed = CGPreflightPostEventAccess()
        if !allowed { _ = CGRequestPostEventAccess() }
        allowed = CGPreflightPostEventAccess()
        status = allowed ? "Event posting is available." : "Allow Click Craft in Privacy & Security → Accessibility, then check again."
        error = !allowed
    }

    func importFile() {
        guard run == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Import a local Click Craft recipe"
        panel.begin { [weak self] response in
            guard response == .OK, let path = panel.url else { return }
            self?.load { try RecipeLoader.read(path) }
        }
    }

    func loadProfile(_ id: UUID) { load { try storage.read(id) } }

    func setPreset(_ preset: Preset) {
        guard run == nil else { return }
        text = preset.content()
        preview()
    }

    private func load(_ bytes: () throws -> Data) {
        guard run == nil else { return }
        perform {
            let data = try bytes()
            _ = try Planner.compile(RecipeLoader.load(data))
            guard let content = String(data: data, encoding: .utf8) else { throw CraftError("Invalid recipe text.") }
            text = content
            preview()
        }
    }

    func exportFile() {
        guard run == nil else { return }
        perform {
            let upgraded = try RecipeLoader.upgrade(Data(text.utf8))
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "click-craft-recipe.json"
            panel.begin { [weak self] response in
                guard response == .OK, let path = panel.url else { return }
                self?.perform {
                    try upgraded.write(to: path, options: .atomic)
                    self?.status = "Recipe exported as version 2."
                }
            }
        }
    }

    func saveProfile() {
        guard run == nil else { return }
        perform {
            let profile = try storage.save(Data(text.utf8))
            profiles = storage.list()
            status = "Saved profile \(profile.name)."
        }
    }

    func arm() {
        guard canRun else { return }
        perform {
            let data = Data(text.utf8)
            let target = try storage.newRun()
            let job = try LiveRun(recipe: data, output: target, scenario: .interactive, phase: { [weak self] in
                self?.status = $0
            }) { [weak self] outcome in
                guard let self else { return }
                self.run = nil
                self.running = false
                self.latest = target
                self.allowed = CGPreflightPostEventAccess()
                switch outcome {
                case .success(let receipt):
                    self.lastCount = receipt.requestedCount
                    self.status = "Run \(self.label(receipt.reason)). \(receipt.requestedCount.formatted()) requests."
                case .failure(let error): self.report(error)
                }
                self.onRunEnd?()
            }
            lastCount = nil
            run = job
            running = true
            do { try job.start() }
            catch { run = nil; running = false; throw error }
        }
    }

    func stop(_ reason: StopReason = .stopped) { run?.stop(reason) }
    func showRuns() { NSWorkspace.shared.open(latest ?? storage.root) }

    private func label(_ reason: StopReason) -> String {
        switch reason {
        case .complete: return "complete"
        case .focusLost: return "paused after canvas focus changed"
        case .paused: return "paused"
        case .stopped: return "stopped"
        case .permissionLost: return "stopped because event permission changed"
        case .interrupted: return "stopped because the desktop or canvas was interrupted"
        case .geometryChanged: return "paused after canvas geometry changed"
        case .readyTimeout: return "stopped while waiting for Ready"
        case .pixelTimeout: return "stopped while waiting for the signal swatch"
        default: return "stopped (\(reason.rawValue))"
        }
    }

    private func perform(_ operation: () throws -> Void) {
        do { try operation(); error = false }
        catch { report(error) }
    }

    private func report(_ error: Error) {
        status = error.localizedDescription
        self.error = true
    }

    deinit {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}
