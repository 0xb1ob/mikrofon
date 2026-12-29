import AppKit
import Carbon.HIToolbox

struct ActivationState {
    enum Action: Equatable { case start, stop, none }
    private var downTime: TimeInterval?
    private var started = false

    mutating func handle(down: Bool, recording: Bool, mode: Activation, now: TimeInterval) -> Action {
        if down {
            guard downTime == nil else { return .none }
            downTime = now
            started = !recording
            return recording ? .stop : .start
        }
        guard let time = downTime else { return .none }
        downTime = nil
        guard started, recording else { return .none }
        switch mode {
        case .hold: return .stop
        case .toggle: return .none
        case .adaptive: return now - time >= 0.32 ? .stop : .none
        }
    }
}

/// Register just the chosen key combination with macOS. No global keyboard
/// event monitor is needed for function keys or ordinary shortcuts.
@MainActor final class HotKey {
    var changed: (Bool) -> Void = { _ in }
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var monitors = [Any]()
    private static let signature: OSType = 0x4D494B52

    init() {
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr,
                  identifier.signature == 0x4D494B52 else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            MainActor.assumeIsolated { owner.changed(down) }
            return noErr
        }, 2, &specs, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func clear() {
        if let key { UnregisterEventHotKey(key) }
        key = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    func install(_ value: Shortcut) -> Bool {
        clear()
        if value.isRightModifier {
            guard AXIsProcessTrusted() else { return false }
            let observe: (NSEvent) -> Void = { [weak self] event in
                guard UInt32(event.keyCode) == value.key else { return }
                let mask: UInt = value.key == kVK_RightOption ? 0x40 : 0x10
                self?.changed(event.modifierFlags.rawValue & mask != 0)
            }
            guard let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: observe) else { return false }
            monitors.append(global)
            if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { observe($0); return $0 }) {
                monitors.append(local)
            }
            return true
        }
        let identifier = EventHotKeyID(signature: Self.signature, id: 1)
        return handler != nil && RegisterEventHotKey(value.key, value.modifiers, identifier,
                                                     GetApplicationEventTarget(), 0, &key) == noErr
    }

    deinit {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        monitors.forEach(NSEvent.removeMonitor)
    }
}

extension Shortcut {
    var isRightModifier: Bool { key == kVK_RightOption || key == kVK_RightCommand }

    static func capture(_ event: NSEvent) -> Shortcut? {
        let code = Int(event.keyCode)
        if event.type == .flagsChanged {
            if code == kVK_RightOption { return Shortcut(key: UInt32(code), modifiers: 0, label: "Right ⌥") }
            if code == kVK_RightCommand { return Shortcut(key: UInt32(code), modifiers: 0, label: "Right ⌘") }
            return nil
        }
        let functions = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8,
                         kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16,
                         kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        let flags = event.modifierFlags
        var carbon: UInt32 = 0
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        let label: String
        if let index = functions.firstIndex(of: code) { label = "F\(index + 1)" }
        else {
            guard carbon & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
            let special = [kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab",
                           kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
            guard let name = special[code] ?? event.charactersIgnoringModifiers?.uppercased(), !name.isEmpty else { return nil }
            label = name
        }
        return Shortcut(key: UInt32(code), modifiers: carbon, label: label)
    }
}
