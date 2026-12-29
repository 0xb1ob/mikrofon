import AppKit
import Security

/// The only information crossing into Clipdeck is this final, plain-text turn.
/// The binary property list format is shared with Clipdeck's DictationImport.
struct DictationRecord: Codable, Equatable, Identifiable {
    let id: UUID
    let date: Date
    let text: String

    init(_ text: String, date: Date = Date(), id: UUID = UUID()) {
        self.id = id
        self.date = date
        self.text = text
    }
}

enum Clipdeck {
    static let bundleID = "app.clipdeck.mac"
    static let boardURL = URL(string: "clipdeck://pinboard/microphone")!

    enum Installation: Equatable {
        case missing, outdated, found(URL)

        var status: String {
            switch self {
            case .found: "Clipdeck detected"
            case .outdated: "Update Clipdeck to enable direct imports."
            case .missing: "Install Clipdeck in Applications to connect it."
            }
        }
    }

    enum Result: Equatable {
        case saved, missing, outdated, paused, failed, untrusted

        var label: String {
            switch self {
            case .saved: "Saved to Microphone"
            case .missing: "Clipdeck unavailable"
            case .outdated: "Update Clipdeck"
            case .paused: "Check Clipdeck recording or exclusions"
            case .failed: "Clipdeck save failed"
            case .untrusted: "Check Clipdeck’s signature"
            }
        }
    }

    @MainActor static func discover() -> Installation {
        let files = FileManager.default
        let standard = files.urls(for: .applicationDirectory, in: [.userDomainMask, .localDomainMask])
            .map { $0.appendingPathComponent("Clipdeck.app") }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).compactMap(\.bundleURL)
        let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        return locate(standard + running + [registered].compactMap { $0 })
    }

    static func locate(_ candidates: [URL]) -> Installation {
        for url in candidates {
            let infoURL = url.appendingPathComponent("Contents/Info.plist")
            guard let data = try? Data(contentsOf: infoURL),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  info["CFBundleIdentifier"] as? String == bundleID,
                  info["CFBundleExecutable"] as? String == "Clipdeck" else { continue }
            guard info["ClipdeckDictationImportVersion"] as? Int == 1 else { return .outdated }
            return .found(url)
        }
        return .missing
    }

    // A matching bundle name alone isn't enough to receive dictated text.
    // Locally built copies must share a signing team or both be ad hoc.
    static func trusted(_ bundle: URL) -> Bool {
        func signature(_ url: URL) -> [String: Any]? {
            var code: SecStaticCode?
            var info: CFDictionary?
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
                  let code, SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
            return info as? [String: Any]
        }
        guard let local = signature(Bundle.main.bundleURL), let remote = signature(bundle),
              remote[kSecCodeInfoIdentifier as String] as? String == bundleID else { return false }
        if let team = local[kSecCodeInfoTeamIdentifier as String] as? String {
            return remote[kSecCodeInfoTeamIdentifier as String] as? String == team
        }
        return [local, remote].allSatisfy { info in
            guard let flags = info[kSecCodeInfoFlags as String] as? UInt32 else { return false }
            return flags & SecCodeSignatureFlags.adhoc.rawValue != 0
        }
    }

    @MainActor static func openBoard() {
        guard case .found(let url) = discover(), trusted(url) else { return }
        NSWorkspace.shared.open([boardURL], withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Run the app's import-only entry point even when its UI is closed. The
    /// arguments and notification contain no text. Clipdeck owns all SQL.
    static func save(_ record: DictationRecord, to installation: Installation) async -> Result {
        switch installation {
        case .missing: return .missing
        case .outdated: return .outdated
        case .found(let bundle):
            return await withCheckedContinuation { reply in
                DispatchQueue.global(qos: .utility).async {
                    reply.resume(returning: send(record, to: bundle))
                }
            }
        }
    }

    private static func send(_ record: DictationRecord, to bundle: URL) -> Result {
        guard trusted(bundle) else { return .untrusted }
        let importer = Process()
        importer.executableURL = bundle.appendingPathComponent("Contents/MacOS/Clipdeck")
        importer.arguments = ["--import-mikrofon"]
        importer.standardOutput = FileHandle.nullDevice
        importer.standardError = FileHandle.nullDevice
        let input = Pipe()
        importer.standardInput = input
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let timeout = DispatchWorkItem { if importer.isRunning { importer.terminate() } }
        defer { timeout.cancel(); try? writer.close() }
        do {
            let bytes = try PropertyListEncoder().encode(record)
            guard bytes.count <= 1024 * 1024 else { return .failed }
            try importer.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
            try writer.write(contentsOf: bytes)
            try writer.close()
            importer.waitUntilExit()
            guard importer.terminationReason == .exit else { return .failed }
            switch importer.terminationStatus {
            case 0: return .saved
            case 2: return .paused
            default: return .failed
            }
        } catch {
            if importer.isRunning { importer.terminate() }
            return .failed
        }
    }
}
