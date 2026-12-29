import AppKit
import SwiftUI

@main
enum MikrofonApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let controller = Dictation()
    private var status: NSStatusItem!
    private let widget = Widget()
    private var settingsWindow: NSWindow?
    private let menu = NSMenu()

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.imagePosition = .imageOnly
        status.menu = menu
        menu.delegate = self
        controller.showUndelivered = { [weak self] text in self?.showUndelivered(text) }
        controller.onPhase = { [weak self] state in self?.refresh(state) }
        controller.onLevel = { [weak self] value in self?.widget.meter(value) }
        controller.showSettings = { [weak self] section in self?.show(section) }
        controller.onWidgetVisibility = { [weak self] visible in self?.displayWidget(visible) }
        controller.resetWidget = { [weak self] in self?.widget.centerAtBottom() }
        widget.clicked = { [weak self] in self?.toggle() }
        widget.showMenu = { [weak self] event, view in
            guard let self else { return }
            NSMenu.popUpContextMenu(self.menu, with: event, for: view)
        }
        controller.startApp()
        refresh(.idle)
        displayWidget(controller.settings.showWidget)
        let workspace = NSWorkspace.shared.notificationCenter
        for message in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                        NSWorkspace.screensDidSleepNotification] {
            workspace.addObserver(self, selector: #selector(suspend), name: message, object: nil)
        }
        for message in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(resume), name: message, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                              name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if !controller.configured { show(.connection) }
        else if controller.needsCleanupKey { show(.cleanup) }
        else if controller.micAccess != .authorized || !controller.shortcutIssue.isEmpty { show(.general) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show(.general)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { controller.suspend() }

    @objc private func suspend() { controller.suspend() }
    @objc private func resume() {
        controller.prepare()
    }
    @objc private func screensChanged() { widget.restore() }

    private func displayWidget(_ show: Bool) {
        if show { widget.orderFrontRegardless() } else { widget.orderOut(nil) }
    }

    private func refresh(_ state: Phase) {
        let symbol: String
        switch state {
        case .idle: symbol = "waveform"
        case .recording: symbol = "record.circle.fill"
        case .cleaning: symbol = "wand.and.stars"
        case .transcribing: symbol = "ellipsis.circle"
        case .inserted: symbol = "checkmark.circle"
        case .saved: symbol = "tray.and.arrow.down"
        case .issue: symbol = "exclamationmark.triangle"
        case .empty, .cancelled: symbol = "mic.slash"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: state.label)
        image?.isTemplate = true
        status.button?.image = image
        status.button?.contentTintColor = state == .recording ? .systemRed : nil
        let tip = state == .issue ? controller.detail : "Mikrofon · \(state.label) · \(controller.settings.shortcut.title)"
        status.button?.toolTip = tip
        widget.update(state, tooltip: tip)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        func item(_ title: String, _ action: Selector?, key: String = "") -> NSMenuItem {
            let row = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            row.target = self
            row.isEnabled = action != nil
            return row
        }
        let phase = controller.phase
        let title = phase.busy ? phase.label : controller.status
        _ = item("Mikrofon · \(title)", nil)
        if !controller.detail.isEmpty && !phase.busy { _ = item(controller.detail, nil) }
        menu.addItem(.separator())
        let toggle = phase == .recording ? "Finish dictation" : "Start dictation"
        let shortcut = controller.settings.shortcut.title
        _ = item("\(toggle)    \(shortcut)", phase.busy && phase != .recording ? nil : #selector(self.toggle))
        if phase.busy { _ = item("Cancel dictation", #selector(cancelDictation)) }
        if controller.settings.useClipdeck {
            _ = item("Open Microphone in Clipdeck", #selector(openMicrophone))
        }
        let cleanup = item("Cleanup", nil)
        cleanup.isEnabled = true
        let choices = NSMenu()
        for option in CleanupMode.allCases {
            let row = choices.addItem(withTitle: option.rawValue, action: #selector(selectCleanup(_:)), keyEquivalent: "")
            row.target = self
            row.state = controller.settings.cleanup == option ? .on : .off
            row.toolTip = option.help
        }
        cleanup.submenu = choices
        _ = item(controller.settings.showWidget ? "Hide widget" : "Show widget", #selector(toggleWidget))
        menu.addItem(.separator())
        _ = item("Dictionary…", #selector(dictionary))
        _ = item("Settings…", #selector(settings), key: ",")
        _ = item("Quit Mikrofon", #selector(quit), key: "q")
    }

    /// Last resort for a closed field and an unavailable or disabled pinboard.
    /// The text exists only in this one-off view and is never saved by Mikrofon.
    private func showUndelivered(_ text: String) {
        let viewer = NSAlert()
        viewer.messageText = "Dictation wasn’t saved"
        viewer.informativeText = "Insertion couldn’t be confirmed. Select the text you need before closing this window."
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 440, height: 180)
        if let editor = scroll.documentView as? NSTextView {
            editor.isEditable = false
            editor.isSelectable = true
            editor.font = .systemFont(ofSize: 14)
            editor.textContainerInset = NSSize(width: 10, height: 10)
            editor.string = text
        }
        viewer.accessoryView = scroll
        viewer.addButton(withTitle: "Done")
        NSApp.activate(ignoringOtherApps: true)
        viewer.runModal()
    }

    @objc private func selectCleanup(_ sender: NSMenuItem) {
        if let mode = CleanupMode(rawValue: sender.title) {
            controller.settings.cleanup = mode
            if controller.needsCleanupKey { show(.cleanup) }
        }
    }
    @objc private func openMicrophone() {
        if case .found = Clipdeck.discover() { Clipdeck.openBoard() }
        else { show(.delivery) }
    }
    @objc private func toggleWidget() { controller.settings.showWidget.toggle() }
    @objc private func toggle() { controller.toggle() }
    @objc private func cancelDictation() { controller.cancel() }
    @objc private func dictionary() { show(.dictionary) }
    @objc private func settings() { show(.general) }
    @objc private func quit() { NSApp.terminate(nil) }

    private func show(_ section: SectionID) {
        controller.reloadPermissions()
        controller.section = section
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 684, height: 505),
                                  styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Mikrofon Settings"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            let host = NSHostingView(rootView: SettingsView(app: controller).ignoresSafeArea())
            host.sizingOptions = []
            window.contentView = host
            window.setFrame(NSRect(x: 0, y: 0, width: 684, height: 505), display: false)
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) { controller.reloadPermissions() }
    func windowWillClose(_ notification: Notification) {
        if controller.recordingShortcut { controller.setRecordingShortcut(false) }
        settingsWindow = nil
        controller.prepare()
        refresh(controller.phase)
    }

    // Menu-bar-only apps still need these responder-chain actions for text
    // editors, including Command-V in the secure key field.
    private func installEditMenu() {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            main.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
            return menu
        }
        let app = submenu("Mikrofon")
        app.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: "Quit Mikrofon", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = submenu("Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = main
    }
}
