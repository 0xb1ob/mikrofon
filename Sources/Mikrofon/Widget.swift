import AppKit

@MainActor final class Widget: NSPanel {
    private let face = WidgetFace(frame: NSRect(x: 0, y: 0, width: 88, height: 34))
    private let savedOrigin = "widgetOrigin"
    private var dragStart: NSPoint?
    private var windowStart = NSPoint.zero
    private var didDrag = false
    var clicked: (() -> Void)?
    var showMenu: ((NSEvent, NSView) -> Void)?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: face.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = face
        face.press = { [weak self] in self?.clicked?() }
        restore()
    }

    func restore() {
        if let stored = UserDefaults.standard.string(forKey: savedOrigin) {
            let point = NSPointFromString(stored)
            if NSScreen.screens.contains(where: { $0.visibleFrame.contains(NSRect(origin: point, size: self.frame.size)) }) {
                setFrameOrigin(point)
                return
            }
        }
        centerAtBottom()
    }

    func centerAtBottom() {
        guard let bounds = NSScreen.main?.visibleFrame else { return }
        setFrameOrigin(NSPoint(x: round(bounds.midX - frame.width / 2), y: bounds.minY + 20))
        UserDefaults.standard.set(NSStringFromPoint(frame.origin), forKey: savedOrigin)
    }

    override func orderFrontRegardless() {
        face.isPresented = true
        super.orderFrontRegardless()
    }

    override func orderOut(_ sender: Any?) {
        face.isPresented = false
        nextMeterUpdate = 0
        super.orderOut(sender)
    }

    func update(_ state: Phase, tooltip: String) {
        face.phase = state
        face.toolTip = tooltip
        face.setAccessibilityLabel("Mikrofon, \(state.label)")
    }

    private var nextMeterUpdate = 0.0

    func meter(_ value: Double) {
        guard isVisible else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Faster audio callbacks don't need to double the widget's redraw rate.
        guard now >= nextMeterUpdate else { return }
        nextMeterUpdate = now + 0.035
        face.meter(value)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .rightMouseDown: showMenu?(event, face)
        case .leftMouseDown:
            if event.modifierFlags.contains(.control) { showMenu?(event, face); return }
            dragStart = NSEvent.mouseLocation
            windowStart = frame.origin
            didDrag = false
        case .leftMouseDragged:
            guard let start = dragStart else { return }
            let mouse = NSEvent.mouseLocation
            let delta = NSPoint(x: mouse.x - start.x, y: mouse.y - start.y)
            if hypot(delta.x, delta.y) >= 3 { didDrag = true }
            guard didDrag, let bounds = NSScreen.screens.first(where: { $0.frame.contains(mouse) })?.visibleFrame else { return }
            setFrameOrigin(NSPoint(x: min(max(windowStart.x + delta.x, bounds.minX), bounds.maxX - frame.width),
                                   y: min(max(windowStart.y + delta.y, bounds.minY), bounds.maxY - frame.height)))
        case .leftMouseUp:
            guard dragStart != nil else { return }
            dragStart = nil
            if didDrag { UserDefaults.standard.set(NSStringFromPoint(frame.origin), forKey: savedOrigin) }
            else { clicked?() }
        default: super.sendEvent(event)
        }
    }
}

final class WidgetFace: NSView {
    var press: (() -> Void)?
    private var bars = Array(repeating: 0.0, count: 9)
    private(set) var ticker: Timer?
    private(set) var waitingSymbol: NSImage?
    private var step = 0
    private var hovering = false
    private let coral = NSColor(srgbRed: 1.0, green: 0.43, blue: 0.35, alpha: 1)
    private let mint = NSColor(srgbRed: 0.48, green: 0.94, blue: 0.75, alpha: 1)

    var isPresented = false {
        didSet { if isPresented != oldValue { resetAnimation() } }
    }

    var phase = Phase.idle {
        didSet { if phase != oldValue { resetAnimation() } }
    }

    private func resetAnimation() {
        ticker?.invalidate()
        ticker = nil
        waitingSymbol = nil
        guard isPresented else { return }
        bars = Array(repeating: 0, count: 9)
        step = 0
        needsDisplay = true
        guard phase == .transcribing || phase == .cleaning else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.step += 1
                self?.needsDisplay = true
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
        NotificationCenter.default.addObserver(self, selector: #selector(systemColorsChanged),
                                               name: NSColor.systemColorsDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func systemColorsChanged(_ notification: Notification) { waitingSymbol = nil }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        waitingSymbol = nil
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        waitingSymbol = nil
    }
    override func accessibilityPerformPress() -> Bool { press?(); return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    func meter(_ rms: Double) {
        guard phase == .recording else { return }
        bars.removeFirst()
        bars.append(min(1, sqrt(rms * 6)))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // AppKit can still deliver a redraw queued just before orderOut.
        guard isPresented else { return }
        let capsule = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 17, yRadius: 17)
        let shade: CGFloat = hovering ? 0.20 : 0.115
        NSColor(srgbRed: shade, green: shade + 0.006, blue: shade + 0.025, alpha: 0.97).setFill()
        capsule.fill()
        (phase == .recording ? coral.withAlphaComponent(0.8) : NSColor.white.withAlphaComponent(0.18)).setStroke()
        capsule.stroke()

        switch phase {
        case .idle, .recording:
            if phase == .recording {
                coral.setFill()
                NSBezierPath(ovalIn: NSRect(x: 7, y: 6, width: 22, height: 22)).fill()
                NSColor.white.setFill()
                NSBezierPath(roundedRect: NSRect(x: 14, y: 13, width: 8, height: 8), xRadius: 1.8, yRadius: 1.8).fill()
            } else { drawSymbol(symbol("mic.fill", color: .white), x: 18) }
            let rest: [Double] = [4, 7, 12, 8, 18, 13, 6, 10, 4]
            for i in bars.indices {
                let h = phase == .recording ? 3 + bars[i] * 19 : rest[i]
                (phase == .recording ? coral : NSColor.white.withAlphaComponent(hovering ? 0.9 : 0.56)).setFill()
                NSBezierPath(roundedRect: NSRect(x: Double(35 + 5 * i), y: 17 - h / 2, width: 2.8, height: h),
                             xRadius: 1.4, yRadius: 1.4).fill()
            }
        case .transcribing, .cleaning:
            let tint = phase == .cleaning ? NSColor.systemYellow : NSColor.systemTeal
            // Only the dots animate. Keep the native symbol for this visible wait.
            if waitingSymbol == nil {
                waitingSymbol = symbol(phase == .cleaning ? "wand.and.stars" : "text.alignleft", color: tint)
            }
            drawSymbol(waitingSymbol, x: 19)
            for i in 0..<5 {
                let a = 0.55 + 0.45 * cos(Double(step - i) * .pi / 4)
                tint.withAlphaComponent(a).setFill()
                NSBezierPath(ovalIn: NSRect(x: Double(36 + i * 9), y: 14.5, width: 5, height: 5)).fill()
            }
        case .saved: badge("tray.and.arrow.down.fill", "Saved", mint)
        case .inserted: badge("checkmark", "Inserted", mint)
        case .issue: badge("exclamationmark.triangle.fill", "Error", coral)
        case .cancelled: badge("xmark", "Cancel", .white)
        case .empty: badge("mic.slash.fill", "Quiet", .white)
        }
    }

    private func badge(_ name: String, _ text: String, _ color: NSColor) {
        drawSymbol(symbol(name, color: color), x: 17)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: 54 - size.width / 2, y: 17 - size.height / 2), withAttributes: attributes)
    }

    private func symbol(_ name: String, color: NSColor) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            .applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }

    private func drawSymbol(_ image: NSImage?, x: CGFloat) {
        guard let image else { return }
        image.draw(at: NSPoint(x: x - image.size.width / 2, y: 17 - image.size.height / 2),
                   from: .zero, operation: .sourceOver, fraction: 1)
    }
}
