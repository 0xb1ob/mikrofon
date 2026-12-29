import AppKit

// Alternate test entry point for Mikrofon. The only allowed target is the
// temporary Electron fixture, with a fixed payload and its own foreground PID.
@main enum Check {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await check()
                exit(0)
            } catch {
                print("Error: \(error.localizedDescription)")
                exit(1)
            }
        }
        app.run()
    }

    @MainActor static func check() async throws {
        let args = CommandLine.arguments
        guard args.count >= 3, let pid = pid_t(args[1]), let fixture = NSWorkspace.shared.frontmostApplication,
              fixture.processIdentifier == pid, let bundle = fixture.bundleURL,
              bundle.resolvingSymlinksInPath() == Bundle.main.bundleURL.deletingLastPathComponent()
                .appendingPathComponent("node_modules/electron/dist/Electron.app").resolvingSymlinksInPath() else {
            print("Skipped: test editor not frontmost")
            exit(2)
        }
        guard AXIsProcessTrusted() else {
            print("Mikrofon needs Accessibility for this test.")
            exit(3)
        }
        let target = await Delivery.capture().value
        guard fixture.isActive else { exit(2) }
        if let field = target?.field {
            print("role=\(FocusTarget.attribute(field, kAXRoleAttribute) as? String ?? "none"), selectedTextWritable=\(FocusTarget.writable(field, kAXSelectedTextAttribute))")
            var samples = [Double]()
            for _ in 0..<11 {
                let start = ProcessInfo.processInfo.systemUptime
                guard let current = await Delivery.capture(enableEditorSupport: false).value,
                      current.pid == pid, CFEqual(field, current.field) else { exit(2) }
                samples.append(1000 * (ProcessInfo.processInfo.systemUptime - start))
            }
            print(String(format: "editor check median %.3f ms", samples.sorted()[5]))
        } else { print("no editable target") }

        let text: String
        switch args[2] {
        case "long": text = String(repeating: "Eighteen letters… 🌏 日曜日. ", count: 28).trimmed
        case "multiline", "richlines": text = "Send the draft.\n\nCheck the date.\nNext step."
        case "consecutive": text = "First.\nSecond.\nThird."
        case "nested-lines": text = "First.\nSecond."
        case "short": text = "Y"
        default: text = "Mikrofon \u{1f30d} — café"
        }
        let board = NSPasteboard.general
        let initial = board.changeCount
        guard fixture.isActive, initial == board.changeCount else { exit(2) }
        if ["changed", "moved"].contains(args[2]) {
            guard target != nil else { exit(2) }
            let root = Bundle.main.bundleURL.deletingLastPathComponent()
            try Data().write(to: root.appendingPathComponent("ready"))
            let signal = root.appendingPathComponent("moved")
            for _ in 0..<80 {
                if FileManager.default.fileExists(atPath: signal.path) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            guard FileManager.default.fileExists(atPath: signal.path), fixture.isActive else { exit(2) }
        }
        let start = ProcessInfo.processInfo.systemUptime
        let result = try await Delivery.send(text, to: target)
        print(String(format: "delivery including confirmation %.2f ms",
                     1000 * (ProcessInfo.processInfo.systemUptime - start)))
        try await Task.sleep(for: .milliseconds(80))
        print("outcome=\(result.rawValue), unchanged=\(initial == board.changeCount)")
    }
}
