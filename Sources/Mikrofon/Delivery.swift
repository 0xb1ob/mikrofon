import AppKit
import ApplicationServices
import Carbon.HIToolbox

struct FocusTarget {
    let pid: pid_t
    let field: AXUIElement
    let capturedSelection: CFRange?

    init(pid: pid_t, field: AXUIElement, capturedSelection: CFRange? = nil) {
        self.pid = pid
        self.field = field
        self.capturedSelection = capturedSelection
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
                                     "AXEditable", kAXSelectedTextRangeAttribute]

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
        return FocusTarget(pid: pid, field: field, capturedSelection: caret)
    }
}

@MainActor
enum Delivery {
    enum Outcome: String {
        case pasted = "Pasted"
        case copied = "Copied"
        case unconfirmed = "Copied · Paste unconfirmed"
    }

    static func capture(enableEditorSupport: Bool = true) -> Task<FocusTarget?, Never> {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let pid = frontmost?.processIdentifier
        let bundle = frontmost?.bundleURL
        return Task.detached(priority: .userInitiated) {
            guard let pid else { return nil }
            if let target = FocusTarget.current(pid: pid) { return target }
            // Some Electron editors expose only the window until an assistive
            // client asks for their accessibility tree. Do this only at key-down
            // when the normal check found no editor, while the user is speaking.
            guard enableEditorSupport, AXIsProcessTrusted(), let bundle,
                  FileManager.default.fileExists(atPath: bundle.appendingPathComponent(
                    "Contents/Frameworks/Electron Framework.framework").path),
                  AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid),
                    "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success else { return nil }
            try? await Task.sleep(for: .milliseconds(60))
            return Task.isCancelled ? nil : FocusTarget.current(pid: pid)
        }
    }

    static func send(_ text: String, to original: FocusTarget?, board: NSPasteboard = .general) async throws -> Outcome {
        try Task.checkCancellation()
        // Electron may acknowledge AXSelectedText writes without editing the
        // document. Always publish the transcript and use a real paste command.
        board.clearContents()
        guard board.setString(text, forType: .string) else {
            throw AppError.message("Can’t write to the clipboard.")
        }
        let change = board.changeCount
        guard let original, NSWorkspace.shared.frontmostApplication?.processIdentifier == original.pid,
              let current = await capture(enableEditorSupport: false).value,
              current.pid == original.pid, CFEqual(original.field, current.field) else { return .copied }

        try Task.checkCancellation()
        let before = current.capturedSelection
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == current.pid else { return .copied }
        guard board.changeCount == change else {
            throw AppError.message("Clipboard changed before paste. Dictation was not inserted.")
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(current.pid)
        up.postToPid(current.pid)

        // Posting events does not mean an editor accepted the paste. Only
        // confirm when the caret lands where this insertion would end. Never
        // repeat a paste when the editor is slow or hides its selection.
        guard let before else { return .unconfirmed }
        let insertedLength = text.utf16.count
        // Use deadlines measured from the paste. Slow accessibility calls and
        // early polls must not delay the next check or extend the time budget.
        let clock = ContinuousClock()
        let posted = clock.now
        for milliseconds in [5, 12, 24, 48, 84, 164] {
            let check = posted + .milliseconds(milliseconds)
            if clock.now < check {
                try await clock.sleep(until: check, tolerance: .milliseconds(1))
            } else if milliseconds != 164 { continue }
            try Task.checkCancellation()
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == current.pid else { break }
            let selection = await Task.detached(priority: .userInitiated) { current.selection }.value
            if let after = selection, after.length == 0, after.location - before.location == insertedLength {
                return .pasted
            }
        }
        return .unconfirmed
    }
}
