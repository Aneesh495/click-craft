import AppKit
import CraftCore

func fail(_ error: Error) -> Never {
    FileHandle.standardError.write(Data("Click Craft: \(error.localizedDescription)\n".utf8))
    exit(2)
}

let args = Array(CommandLine.arguments.dropFirst())
let app = NSApplication.shared
app.setActivationPolicy(.regular)

do {
    switch args.first {
    case "--canvas":
        guard args.count == 5, let token = UInt32(args[2]), token > 0, token <= 0x7FFF_FFFF,
              let controller = Int32(args[3]), controller == getppid(), controller > 1,
              ["ready", "waiting"].contains(args[4]) else {
            throw CraftError("Canvas requires a live Click Craft controller.")
        }
        let files = SessionFiles(URL(fileURLWithPath: args[1], isDirectory: true))
        let canvas = try CanvasController(files: files, token: token, controllerPID: controller, ready: args[4] == "ready")
        app.finishLaunching()
        canvas.show()
        withExtendedLifetime(canvas) { app.run() }
    case "--fixture":
        guard args.count == 4, let scenario = Scenario(rawValue: args[3]), scenario != .interactive else {
            throw CraftError("Use --fixture RECIPE NEW_DIRECTORY complete|focus|focus-held|stop|modal|resize|crash|ready-timeout|ready-release|pixel-timeout|pixel-release.")
        }
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let data = try RecipeLoader.read(URL(fileURLWithPath: args[1]))
        let run = try LiveRun(recipe: data, output: URL(fileURLWithPath: args[2], isDirectory: true),
                              scenario: scenario, phase: { print($0) }) { result in
            switch result {
            case .success(let receipt):
                let expected: StopReason = switch scenario {
                case .complete, .readyRelease, .pixelRelease: .complete
                case .focus, .focusHeld: .focusLost
                case .stop: .stopped
                case .modal: .interrupted
                case .readyTimeout: .readyTimeout
                case .pixelTimeout: .pixelTimeout
                case .resize: .geometryChanged
                case .crash, .interactive: .backendFailure
                }
                exit(receipt.reason == expected ? 0 : 3)
            case .failure(let error): fail(error)
            }
        }
        try run.start()
        withExtendedLifetime(run) { app.run() }
    case "--probe":
        print("Quartz post permission: \(CGPreflightPostEventAccess())")
        print("Displays: \(screenDisplays().count)")
        print("Hardware: \(hardwareModel())")
    case nil:
        let editor = EditorShell()
        app.delegate = editor
        withExtendedLifetime(editor) { app.run() }
    default: throw CraftError("Unknown desktop option.")
    }
} catch { fail(error) }
