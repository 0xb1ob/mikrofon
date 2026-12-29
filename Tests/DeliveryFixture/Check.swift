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

        let text = "Mikrofon \u{1f30d} — café"
        let board = NSPasteboard.general
        let initial = board.changeCount
        // Preserve existing clipboard items locally for the duration of the
        // fixture. Never send them to the fixture or print their contents.
        let old = board.pasteboardItems ?? []
        var backup: [NSPasteboardItem] = []
        for item in old {
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
                    print("Test cancelled to preserve the clipboard.")
                    exit(4)
                }
            }
            backup.append(copy)
        }
        guard fixture.isActive, initial == board.changeCount else { exit(2) }
        let start = ProcessInfo.processInfo.systemUptime
        let result = try await Delivery.send(text, to: target)
        print(String(format: "delivery including confirmation %.2f ms",
                     1000 * (ProcessInfo.processInfo.systemUptime - start)))
        let after = board.changeCount
        let placed = after != initial && board.string(forType: .string) == text
        print("outcome=\(result.rawValue), clipboard=\(placed)")
        try await Task.sleep(for: .milliseconds(300))
        if placed && board.changeCount == after {
            board.clearContents()
            if !backup.isEmpty && !board.writeObjects(backup) {
                print("Clipboard restore failed")
                exit(5)
            }
            let restored = board.pasteboardItems ?? []
            let matches = restored.count == backup.count && zip(restored, backup).allSatisfy { actual, saved in
                saved.types.allSatisfy { actual.data(forType: $0) == saved.data(forType: $0) }
            }
            print("restored=\(matches)")
            if !matches { exit(5) }
        } else {
            print("Clipboard changed during test, leaving newer contents in place")
        }
    }
}
