import AppKit
import CraftCore
import SwiftUI

struct Editor: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                recipe
                    .frame(minWidth: 320, idealWidth: 450, maxWidth: .infinity, maxHeight: .infinity)
                preview
                    .frame(minWidth: 300, idealWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            controls
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "cursorarrow.rays")
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Click Craft").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text("Target: Click Craft Canvas").foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 5) {
                Text("Frontmost: \(model.activeApp)").lineLimit(1)
                Text(model.allowed ? "Event permission available" : "Event permission required")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            Button("Check Permission", action: model.access)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    private var recipe: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recipe").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Menu("Profiles") {
                    ForEach(Preset.allCases) { preset in Button(preset.rawValue) { model.setPreset(preset) } }
                    if !model.profiles.isEmpty {
                        Section("Saved") {
                            ForEach(model.profiles) { profile in Button(profile.name) { model.loadProfile(profile.id) } }
                        }
                    }
                }
                .fixedSize()
            }
            HStack {
                Button("Import", action: model.importFile)
                Button("Export", action: model.exportFile)
                Spacer()
                Button("Save Profile", action: model.saveProfile)
            }
            TextEditor(text: $model.text)
                .font(.system(.body, design: .monospaced))
                .accessibilityLabel("Recipe JSON")
                .accessibilityHint("Edit the recipe, then Preview to validate.")
                .padding(5)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
        }
        .disabled(model.running)
        .padding(16)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Preview").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Validate and Preview", action: model.preview)
                    .keyboardShortcut("r", modifiers: [.command])
                    .disabled(model.running)
            }
            if let plan = model.plan {
                Text(plan.name).font(.title3.weight(.medium)).lineLimit(1)
                Text("\(plan.inputCount.formatted()) events · \(duration(plan.durationMs)) planned · \(duration(plan.worstCaseMs)) bound")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                PathPreview(items: Array(plan.instructions.prefix(400)))
                    .frame(minHeight: 116, idealHeight: 150, maxHeight: 184)
                if plan.instructions.count > 400 {
                    Text("Map shows the first 400 steps.").font(.caption).foregroundStyle(.secondary)
                }
                List {
                    ForEach(Array(plan.instructions.prefix(200).enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 8) {
                            Text("\(item.offsetMs) ms").monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 82, alignment: .leading)
                            Text(operationLabel(item))
                            Spacer()
                            if let point = item.point {
                                Text("\(Int(point.x * 100))%, \(Int(point.y * 100))%")
                                    .foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .listStyle(.plain)
                .accessibilityLabel("Planned event timeline")
                if plan.instructions.count > 200 {
                    Text("Timeline shows the first 200 steps. The CLI prints the full plan.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Spacer()
                Text("Validate the recipe to inspect its path and timeline.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(16)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.status)
                    .font(.callout.weight(.medium))
                    .foregroundColor(model.error ? Color(nsColor: .systemRed) : .primary)
                    .accessibilityLabel("Run status. \(model.status)")
                    .textSelection(.enabled)
                Text(model.hotkeyLabel).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.latest != nil { Button("Open Run Log", action: model.showRuns) }
            Button("Pause") { model.stop(.paused) }.disabled(!model.running)
            Button("Stop") { model.stop() }.disabled(!model.running)
            Button("Arm and Run", action: model.arm)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(!model.canRun)
                .accessibilityHint("Open the separate canvas and run this exact preview.")
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    private func duration(_ ms: Int) -> String { (Double(ms) / 1000).formatted(.number.precision(.fractionLength(0...3))) + " s" }

    private func operationLabel(_ item: Instruction) -> String {
        switch item.operation {
        case .ready: return "Wait for Ready (\(item.value) ms)"
        case .pixel: return "Wait for \(item.color?.rawValue ?? "swatch") (\(item.value) ms)"
        case .scroll: return "Scroll \(item.value) lines"
        default: return "\(item.button?.rawValue.capitalized ?? "") \(item.operation.rawValue)"
        }
    }
}

struct PathPreview: View {
    let items: [Instruction]

    var body: some View {
        Canvas { context, size in
            let area = CGRect(origin: .zero, size: size).insetBy(dx: 12, dy: 12)
            var grid = Path()
            for index in 0...8 {
                let x = area.minX + area.width * Double(index) / 8
                let y = area.minY + area.height * Double(index) / 8
                grid.move(to: CGPoint(x: x, y: area.minY))
                grid.addLine(to: CGPoint(x: x, y: area.maxY))
                grid.move(to: CGPoint(x: area.minX, y: y))
                grid.addLine(to: CGPoint(x: area.maxX, y: y))
            }
            context.stroke(grid, with: .color(Color(nsColor: .separatorColor).opacity(0.6)), lineWidth: 0.75)
            var previous: CGPoint?
            for item in items {
                guard let point = item.point else { continue }
                let position = CGPoint(x: area.minX + area.width * point.x, y: area.minY + area.height * point.y)
                if item.operation == .drag, let previous {
                    var segment = Path()
                    segment.move(to: previous)
                    segment.addLine(to: position)
                    context.stroke(segment, with: .color(.accentColor), lineWidth: 2)
                } else if item.operation == .down || item.operation == .scroll {
                    let radius: CGFloat = item.operation == .scroll ? 4 : 3
                    let dot = Path(ellipseIn: CGRect(x: position.x - radius, y: position.y - radius,
                                                     width: 2 * radius, height: 2 * radius))
                    if item.button == .right || item.operation == .scroll {
                        context.stroke(dot, with: .color(.accentColor), lineWidth: 1.5)
                    } else {
                        context.fill(dot, with: .color(.accentColor))
                    }
                }
                previous = position
            }
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
        .accessibilityHidden(true)
    }
}

final class EditorShell: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = EditorModel()
    private var window: NSWindow?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 660),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Click Craft"
        window.contentView = NSHostingView(rootView: Editor(model: model))
        window.contentMinSize = NSSize(width: 710, height: 405)
        window.delegate = self
        self.window = window
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Click Craft", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        menu.addItem(editItem)
        NSApp.mainMenu = menu
        model.onRunEnd = { [weak self] in
            if self?.quitting == true { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.running else { return .terminateNow }
        quitting = true
        model.stop()
        return .terminateLater
    }
}
