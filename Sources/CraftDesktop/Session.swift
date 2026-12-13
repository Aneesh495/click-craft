import AppKit
import CraftCore
import Foundation

func uptime() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

struct CanvasStatus: Codable, Equatable {
    let token: UInt32
    let pid: Int32
    let epoch: UInt64
    let focused: Bool
    let modal: Bool
    let ready: Bool
    let sampledRGB: Int?
    let bounds: Rect
    let displays: [Display]
    let displayIDs: [UInt32]
}

struct CanvasReceipt: Codable {
    let kind: String
    let index: Int?
    let token: UInt32
    let pid: Int32
    let receivedNs: UInt64
    let point: Point?
    let button: Button?
    let value: Int?
    let detail: String?
}

struct CanvasEnd: Codable {
    let observed: Int
    let rejected: Int
    let duplicates: Int
    let held: Button?
    let reason: String
}

struct RunMetadata: Codable {
    let mode: String
    let scenario: String
    let token: UInt32
    let controllerPID: Int32
    let canvas: CanvasStatus
    let system: String
    let hardware: String
    let source: String
    let stopSLAms: Int
    let startedAt: Date
}

struct Control: Codable {
    let command: String
    let timeNs: UInt64
}

struct RunReceipt: Codable {
    let result: RunResult
    let signal: Control?
    let finalTimeNs: UInt64
}

enum Mark {
    static let cleanup = UInt32.max

    static func encode(token: UInt32, index: UInt32) -> Int64 {
        Int64(token) << 32 | Int64(index)
    }

    static func decode(_ value: Int64) -> (UInt32, UInt32)? {
        guard value > 0 else { return nil }
        let bits = UInt64(value)
        let token = UInt32(bits >> 32)
        let index = UInt32(truncatingIfNeeded: bits)
        return index == 0 || token == 0 ? nil : (token, index)
    }
}

struct SessionFiles {
    let directory: URL

    init(_ root: URL) { directory = root.standardizedFileURL }

    static func create(at directory: URL) throws -> SessionFiles {
        let status = directory.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return mkdir(path, 0o700)
        }
        guard status == 0 else { throw CraftError("Cannot create a new private session directory: \(directory.path)") }
        return SessionFiles(directory)
    }

    func url(_ filename: String) -> URL { directory.appendingPathComponent(filename) }

    func write<Value: Encodable>(_ value: Value, _ filename: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(value).write(to: url(filename), options: .atomic)
    }

    func read<Value: Decodable>(_ type: Value.Type, _ filename: String) -> Value? {
        guard let input = try? FileHandle(forReadingFrom: url(filename)) else { return nil }
        defer { try? input.close() }
        guard let data = try? input.read(upToCount: 32_769), data.count <= 32_768 else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

final class Trace {
    private let handle: FileHandle
    private let encoder = JSONEncoder()
    private(set) var count = 0
    private var closed = false

    init(_ url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CraftError("Cannot create trace \(url.lastPathComponent).")
        }
        handle = try FileHandle(forWritingTo: url)
        encoder.outputFormatting = [.sortedKeys]
    }

    func append<Value: Encodable>(_ value: Value) throws {
        guard !closed, count < Limits.actions * 2 + 1_024 else { throw CraftError("Trace capacity exhausted.") }
        var line = try encoder.encode(value)
        line.append(10)
        try handle.write(contentsOf: line)
        count += 1
    }

    func close() throws {
        guard !closed else { return }
        closed = true
        defer { try? handle.close() }
        try handle.synchronize()
    }

    deinit { try? close() }
}

func screenDisplays() -> [Display] {
    NSScreen.screens.compactMap { screen in
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        let frame = CGDisplayBounds(number.uint32Value)
        return Display(bounds: Rect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height),
                       scale: screen.backingScaleFactor)
    }.sorted { ($0.bounds.x, $0.bounds.y, $0.scale) < ($1.bounds.x, $1.bounds.y, $1.scale) }
}

func screenBounds(_ view: NSView) -> Rect? {
    guard let window = view.window, let base = NSScreen.screens.first else { return nil }
    let position = window.convertToScreen(view.convert(view.bounds, to: nil))
    return Rect(x: position.minX, y: base.frame.maxY - position.maxY, width: position.width, height: position.height)
}
