import CraftCore
import Foundation

func printJSON(_ object: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(object)
    FileHandle.standardOutput.write(data + Data([10]))
}

func run(_ args: [String]) throws {
    switch args {
    case ["--version"]:
        print("click-craft 0.1.0-preview.5")
    case ["capabilities"]:
        #if os(macOS)
        try printJSON(["platform": "macOS", "offline": "available", "nativeInput": "check Click Craft.app permissions", "target": "Click Craft Canvas"])
        #elseif os(Windows)
        try printJSON(["platform": "Windows", "offline": "available", "nativeInput": "foreground-canvas", "target": "Click Craft Windows Canvas"])
        #elseif os(Linux)
        try printJSON(["platform": "Linux", "offline": "available", "nativeInput": "disabled", "target": "none"])
        #else
        try printJSON(["platform": "unknown", "offline": "available", "nativeInput": "disabled", "target": "none"])
        #endif
    case ["--help"], ["help"]:
        print("""
        click-craft dry-run RECIPE
        click-craft simulate RECIPE
        click-craft upgrade RECIPE OUTPUT
        click-craft capabilities
        click-craft --version
        """)
    default:
        guard args.count >= 2 else { throw CraftError("Use click-craft --help for commands.") }
        let source = URL(fileURLWithPath: args[1])
        switch (args[0], args.count) {
        case ("dry-run", 2):
            try printJSON(Planner.compile(RecipeLoader.load(RecipeLoader.read(source))))
        case ("simulate", 2):
            let plan = try Planner.compile(RecipeLoader.load(RecipeLoader.read(source)))
            try printJSON(Simulation.run(plan))
        case ("upgrade", 3):
            let destination = URL(fileURLWithPath: args[2]).standardizedFileURL
            guard !FileManager.default.fileExists(atPath: destination.path) else {
                throw CraftError("Upgrade requires a new output file.")
            }
            let upgraded = try RecipeLoader.upgrade(RecipeLoader.read(source))
            try upgraded.write(to: destination, options: [.atomic])
        default: throw CraftError("Use click-craft --help for commands.")
        }
    }
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("click-craft: \(error.localizedDescription)\n".utf8))
    exit(2)
}
