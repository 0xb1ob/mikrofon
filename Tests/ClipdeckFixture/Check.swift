import AppKit

/// The home override must work before the probe can send an invented turn.
@main enum Check {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { exit(2) }
        let home = URL(fileURLWithPath: args[2]).resolvingSymlinksInPath()
        let expected = home.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        guard URL.applicationSupportDirectory.resolvingSymlinksInPath().path == expected.path,
              home.lastPathComponent == "fixture-home" else {
            print("Refusing to test outside an isolated home.")
            exit(2)
        }
        let location = Clipdeck.locate([URL(fileURLWithPath: args[1])])
        guard case .found(let url) = location, Clipdeck.trusted(url) else {
            print("Use a compatible Clipdeck build with matching signing identity.")
            exit(2)
        }
        let original = NSPasteboard.general.changeCount
        let text = "Mikrofon sample 🌏\nOnly a test."
        let first = DictationRecord(text)
        for entry in [first, first, DictationRecord(text)] {
            let result = await Clipdeck.save(entry, to: location)
            guard result == .saved else { print(result.label); exit(3) }
        }
        guard original == NSPasteboard.general.changeCount else { print("Clipboard changed during the test."); exit(4) }
        print("Three local imports completed without clipboard changes.")
    }
}
