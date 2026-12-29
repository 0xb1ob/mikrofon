import AppKit
import ApplicationServices

struct FocusTarget {
    let pid: pid_t
    let field: AXUIElement
    let capturedSelection: CFRange?
    let characterCount: Int?

    init(pid: pid_t, field: AXUIElement, capturedSelection: CFRange? = nil, characterCount: Int? = nil) {
        self.pid = pid
        self.field = field
        self.capturedSelection = capturedSelection
        self.characterCount = characterCount
    }

    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    /// Selection coordinates only. Do not fetch the document or selected text.
    var selection: CFRange? {
        Self.selectionRange(Self.attribute(field, kAXSelectedTextRangeAttribute))
    }

    private static func selectionRange(_ raw: CFTypeRef?) -> CFRange? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        var range = CFRange()
        guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range),
              range.location >= 0, range.location != NSNotFound, range.length >= 0 else { return nil }
        return range
    }

    static func writable(_ element: AXUIElement, _ name: String) -> Bool {
        var canSet = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &canSet) == .success && canSet.boolValue
    }

    static func editable(role: String, subrole: String?, enabled: Bool, isEditable: Bool?,
                         selectedTextWritable: @autoclosure () -> Bool,
                         valueWritable: @autoclosure () -> Bool, hasCaret: Bool) -> Bool {
        guard enabled, subrole != "AXSecureTextField", role != "AXSecureTextField",
              role != "AXStaticText", isEditable != false else { return false }
        if isEditable == true { return true }
        switch role {
        case "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField":
            return hasCaret || selectedTextWritable() || valueWritable()
        default: return selectedTextWritable() || (hasCaret && valueWritable())
        }
    }

    private static let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXEnabledAttribute,
                                     "AXEditable", kAXSelectedTextRangeAttribute, kAXNumberOfCharactersAttribute]

    private static func metadata(_ field: AXUIElement) -> [CFTypeRef?] {
        // Batch queries across the process boundary. Missing attributes can be
        // AX error values, so only a decoded range counts as a caret below.
        var result: CFArray?
        if AXUIElementCopyMultipleAttributeValues(field, attributes as CFArray, [], &result) == .success,
           let values = result as? [CFTypeRef], values.count == attributes.count,
           values[0] is String {
            return values
        }
        return attributes.map { attribute(field, $0) }
    }

    /// Ask only about the focused control. Never read its value, selected text,
    /// or any surrounding document content.
    static func current(pid: pid_t) -> FocusTarget? {
        guard AXIsProcessTrusted(), pid != getpid() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let item = attribute(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        let field = item as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.12)
        let values = metadata(field)
        guard let role = values[0] as? String else { return nil }
        let subrole = values[1] as? String
        let enabled = (values[2] as? Bool) ?? true
        let editableFlag = values[3] as? Bool
        let caret = selectionRange(values[4])
        guard editable(role: role, subrole: subrole, enabled: enabled, isEditable: editableFlag,
                       selectedTextWritable: writable(field, kAXSelectedTextAttribute),
                       valueWritable: writable(field, kAXValueAttribute),
                       hasCaret: caret != nil) else { return nil }
        return FocusTarget(pid: pid, field: field, capturedSelection: caret, characterCount: values[5] as? Int)
    }
}

@MainActor
enum Delivery {
    enum Outcome: String {
        case inserted = "Inserted"
        case skipped = "No active field"
        case unconfirmed = "Insertion unconfirmed"
    }

    // Codex ships Codex Framework.framework. Checking only for the stock
    // Electron framework would miss its editor at both capture and insertion.
    nonisolated static func isChromium(identifier: String?, bundle: URL?) -> Bool {
        if let identifier {
            if identifier == "com.openai.codex" || identifier.hasPrefix("com.openai.codex.") { return true }
            let browsers = ["com.google.Chrome", "com.microsoft.edgemac", "company.thebrowser.Browser",
                            "com.brave.Browser", "org.chromium.Chromium"]
            if browsers.contains(where: { identifier.hasPrefix($0) }) { return true }
        }
        guard let bundle else { return false }
        return FileManager.default.fileExists(atPath: bundle.appendingPathComponent(
            "Contents/Frameworks/Electron Framework.framework").path)
    }

    static func capture(enableEditorSupport: Bool = true) -> Task<FocusTarget?, Never> {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let pid = frontmost?.processIdentifier
        let bundle = frontmost?.bundleURL
        let identifier = frontmost?.bundleIdentifier
        return Task.detached(priority: .userInitiated) {
            guard let pid else { return nil }
            if let target = FocusTarget.current(pid: pid) { return target }
            // Some Electron editors expose only the window until an assistive
            // client asks for their accessibility tree. Do this only at key-down
            // when the normal check found no editor, while the user is speaking.
            guard enableEditorSupport, AXIsProcessTrusted(),
                  isChromium(identifier: identifier, bundle: bundle),
                  AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid),
                    "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success else { return nil }
            try? await Task.sleep(for: .milliseconds(60))
            return Task.isCancelled ? nil : FocusTarget.current(pid: pid)
        }
    }

    // Use short Unicode events for Chromium. Prefer whole graphemes and never
    // split a surrogate pair.
    nonisolated static func chunks(_ text: String) -> [[UInt16]] {
        var parts: [[UInt16]] = []
        var current: [UInt16] = []
        for character in text {
            let value = String(character)
            if current.count + value.utf16.count > 20, !current.isEmpty {
                parts.append(current)
                current = []
            }
            for scalar in value.unicodeScalars {
                if current.count + scalar.utf16.count > 20 {
                    parts.append(current)
                    current = []
                }
                current.append(contentsOf: scalar.utf16)
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    private static func matches(_ original: FocusTarget) async -> FocusTarget? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == original.pid,
              let current = await capture(enableEditorSupport: false).value,
              current.pid == original.pid, CFEqual(original.field, current.field),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == original.pid else { return nil }
        return current
    }

    private static func needsKeyboard(_ target: FocusTarget) -> Bool {
        // Chromium reports a successful selected-text write without editing
        // contenteditable fields. Deliver Unicode directly to its process.
        let app = NSRunningApplication(processIdentifier: target.pid)
        return isChromium(identifier: app?.bundleIdentifier, bundle: app?.bundleURL)
    }

    private static func type(_ text: String, in target: FocusTarget) async throws -> Outcome? {
        guard let source = CGEventSource(stateID: .privateState) else { return .skipped }
        let parts = chunks(text)
        for (index, part) in parts.enumerated() {
            // Bound the amount posted between focus checks for long dictations.
            if index > 0 && index.isMultiple(of: 4), await matches(target) == nil { return .unconfirmed }
            try Task.checkCancellation()
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
                  let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            else { return index == 0 ? .skipped : .unconfirmed }
            // Never simulate Return or Tab, even for multiline dictation.
            for event in [down, up] {
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: part.count, unicodeString: part)
                event.postToPid(target.pid)
            }
        }
        return nil
    }

    static func send(_ text: String, to original: FocusTarget?) async throws -> Outcome {
        try Task.checkCancellation()
        guard !text.isEmpty, let original, let current = await matches(original) else { return .skipped }
        try Task.checkCancellation()
        let before = current.capturedSelection
        if let start = original.capturedSelection {
            guard let before, before.location == start.location, before.length == start.length else { return .skipped }
        }

        // Replace only the selection. Never fetch or replace the document's
        // value, use the pasteboard, or replay an ambiguous insertion.
        let chromium = needsKeyboard(current)
        if !chromium, FocusTarget.writable(current.field, kAXSelectedTextAttribute) {
            try Task.checkCancellation()
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == current.pid else { return .skipped }
            let status = AXUIElementSetAttributeValue(current.field, kAXSelectedTextAttribute as CFString, text as CFString)
            if status == .attributeUnsupported || status == .notImplemented {
                guard await matches(current) != nil else { return .skipped }
                if let outcome = try await type(text, in: current) { return outcome }
            } else if status != .success { return .unconfirmed }
        } else if let outcome = try await type(text, in: current) { return outcome }

        guard let before else { return .unconfirmed }
        let insertedLength = text.utf16.count
        // Chromium can represent newlines as block boundaries that move the
        // caret by fewer units. Require matching length growth as well in that case.
        let multiline = chromium && text.contains("\n")
        let clock = ContinuousClock()
        let posted = clock.now
        for milliseconds in [5, 12, 24, 48, 84, 164] {
            let check = posted + .milliseconds(milliseconds)
            if clock.now < check {
                try await clock.sleep(until: check, tolerance: .milliseconds(1))
            } else if milliseconds != 164 { continue }
            try Task.checkCancellation()
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == current.pid else { break }
            let (selection, count) = await Task.detached(priority: .userInitiated) {
                (current.selection, multiline ? FocusTarget.attribute(current.field, kAXNumberOfCharactersAttribute) as? Int : nil)
            }.value
            guard let after = selection, after.length == 0 else { continue }
            if after.location - before.location == insertedLength { return .inserted }
            if multiline, let initial = current.characterCount, let count,
               confirmedBlocks(text, before: before, after: after, initial: initial, count: count) {
                return .inserted
            }
        }
        return .unconfirmed
    }

    nonisolated static func confirmedBlocks(_ text: String, before: CFRange, after: CFRange,
                                            initial: Int, count: Int) -> Bool {
        guard after.length == 0, after.location > before.location, count != initial else { return false }
        let lines = text.split(separator: "\n")
        guard lines.count > 1 else { return false }
        let breaks = lines.count - 1
        let characters = lines.reduce(0) { $0 + $1.utf16.count }
        let growth = count - initial + before.length
        let movement = after.location - before.location
        // Empty blocks contribute a placeholder to the caret, but Chromium's
        // reported length collapses adjacent line breaks.
        if growth == characters + breaks && movement == text.utf16.count - breaks { return true }
        // A paragraph-backed field can start with one empty <br> placeholder.
        let placeholder = initial == 1 && before.location == 0 && before.length == 0 ? 1 : 0
        return growth + placeholder == text.utf16.count && movement == text.utf16.count - 2 * breaks
    }
}
