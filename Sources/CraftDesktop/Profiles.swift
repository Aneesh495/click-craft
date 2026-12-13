import CraftCore
import Foundation

struct StoredProfile: Identifiable, Equatable {
    let id: UUID
    let name: String
}

struct Profiles {
    let root: URL

    init() {
        if let redirected = ProcessInfo.processInfo.environment["CLICK_CRAFT_DATA"], !redirected.isEmpty {
            root = URL(fileURLWithPath: redirected, isDirectory: true)
        } else {
            root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Click Craft", isDirectory: true)
        }
    }

    private var directory: URL { root.appendingPathComponent("Profiles", isDirectory: true) }

    func list() -> [StoredProfile] {
        let filenames = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return filenames.prefix(64).compactMap { url in
            guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let recipe = try? RecipeLoader.load(RecipeLoader.read(url)) else { return nil }
            return StoredProfile(id: id, name: recipe.name)
        }.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
    }

    func read(_ id: UUID) throws -> Data { try RecipeLoader.read(file(id)) }

    func save(_ bytes: Data) throws -> StoredProfile {
        let data = try RecipeLoader.upgrade(bytes)
        let recipe = try RecipeLoader.load(data)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let matches = list().filter { $0.name == recipe.name }
        guard matches.count == 1 || list().count < 32 else {
            throw CraftError("The profile library is full. Export or move profiles in Finder.")
        }
        let profile = matches.first ?? StoredProfile(id: UUID(), name: recipe.name)
        try data.write(to: file(profile.id), options: .atomic)
        return profile
    }

    func newRun() throws -> URL {
        let runs = root.appendingPathComponent("Runs", isDirectory: true)
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let entries = try FileManager.default.contentsOfDirectory(at: runs, includingPropertiesForKeys: nil)
        guard entries.count < 24 else {
            throw CraftError("The run archive is full. Move completed runs out of the Runs folder using Finder.")
        }
        return runs.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func file(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }
}

enum Preset: String, CaseIterable, Identifiable {
    case first = "Click and drag"
    case right = "Right-button double click"
    case ready = "Wait for the canvas"
    case pixel = "Wait for the signal swatch"

    var id: String { rawValue }

    func content() -> String {
        let example: String
        switch self {
        case .first: example = "first-run"
        case .right: example = "legacy"
        case .ready: example = "wait-ready"
        case .pixel: example = "wait-pixel"
        }
        if let path = Bundle.main.url(forResource: example, withExtension: "json"),
           let text = try? String(contentsOf: path, encoding: .utf8) { return text }
        return """
        {
          "version": 2,
          "name": "Canvas tap",
          "entry": "tap",
          "nodes": {
            "tap": {"op": "click", "at": {"x": 0.4, "y": 0.5}}
          }
        }
        """
    }
}
