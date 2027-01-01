import AppKit
import XCTest
@testable import Mikrofon

@MainActor final class WidgetTests: XCTestCase {
    // Compare frames within one run, without ordering a window or reading widget preferences.
    private func pixels(_ face: WidgetFace, scale: Int = 1, appearance: NSAppearance = .currentDrawing()) throws -> Data {
        _ = NSApplication.shared
        let width = Int(face.bounds.width) * scale, height = Int(face.bounds.height) * scale
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                  colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32))
        bitmap.size = face.bounds.size
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }
        NSGraphicsContext.current = context
        context.cgContext.clear(face.bounds)
        appearance.performAsCurrentDrawingAppearance { face.draw(face.bounds) }
        return Data(bytes: try XCTUnwrap(bitmap.bitmapData), count: bitmap.bytesPerRow * height)
    }

    func testWaitingSymbolLastsOnlyForOneVisiblePhase() throws {
        weak var released: WidgetFace?
        try autoreleasepool {
            let face = WidgetFace(frame: NSRect(x: 0, y: 0, width: 88, height: 34))
            released = face
            defer { face.isPresented = false }
            face.isPresented = true
            for phase: Phase in [.transcribing, .cleaning] {
                face.phase = phase
                XCTAssertNil(face.waitingSymbol)
                let first = try pixels(face)
                let symbol = try XCTUnwrap(face.waitingSymbol)
                let ticker = try XCTUnwrap(face.ticker)
                ticker.fire()
                XCTAssertNotEqual(try pixels(face), first)
                XCTAssertTrue(face.waitingSymbol === symbol)

                NotificationCenter.default.post(name: NSColor.systemColorsDidChangeNotification, object: nil)
                XCTAssertNil(face.waitingSymbol)
                _ = try pixels(face)
                XCTAssertNotNil(face.waitingSymbol)
                XCTAssertTrue(face.ticker === ticker)
            }
            face.isPresented = false
            XCTAssertNil(face.waitingSymbol)
            XCTAssertTrue(try pixels(face).allSatisfy { $0 == 0 })
            XCTAssertNil(face.waitingSymbol)
            face.isPresented = true
            _ = try pixels(face)
            XCTAssertNotNil(face.waitingSymbol)
            face.phase = .cancelled
            _ = try pixels(face)
            XCTAssertNil(face.waitingSymbol)
        }
        XCTAssertNil(released)
    }

    func testWaitingFramesMatchFreshSymbolsAcrossDisplayChanges() throws {
        let face = WidgetFace(frame: NSRect(x: 0, y: 0, width: 88, height: 34))
        face.isPresented = true
        defer { face.isPresented = false }
        for phase: Phase in [.transcribing, .cleaning] {
            face.phase = phase
            let ticker = try XCTUnwrap(face.ticker)
            var step = 0
            for scale in [1, 2] {
                face.viewDidChangeBackingProperties()
                XCTAssertNil(face.waitingSymbol)
                for name in [NSAppearance.Name.aqua, .darkAqua,
                             .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
                    let appearance = try XCTUnwrap(NSAppearance(named: name))
                    face.viewDidChangeEffectiveAppearance()
                    XCTAssertNil(face.waitingSymbol)
                    _ = try pixels(face, scale: scale, appearance: appearance)
                    ticker.fire()
                    step += 1

                    let fresh = WidgetFace(frame: face.frame)
                    fresh.phase = phase
                    fresh.isPresented = true
                    defer { fresh.isPresented = false }
                    for _ in 0..<step { fresh.ticker?.fire() }
                    XCTAssertEqual(try pixels(face, scale: scale, appearance: appearance),
                                   try pixels(fresh, scale: scale, appearance: appearance))
                }
            }
        }
    }

    func testShowingMidTurnAnimatesOnlyTheCurrentPhase() throws {
        let face = WidgetFace(frame: NSRect(x: 0, y: 0, width: 88, height: 34))
        defer { face.isPresented = false }
        face.phase = .transcribing
        XCTAssertNil(face.ticker)
        XCTAssertTrue(try pixels(face).allSatisfy { $0 == 0 })

        face.isPresented = true
        let first = try XCTUnwrap(face.ticker)
        let start = try pixels(face)
        first.fire()
        XCTAssertNotEqual(try pixels(face), start)
        face.isPresented = true
        face.phase = .transcribing
        XCTAssertTrue(face.ticker === first)

        face.isPresented = false
        XCTAssertFalse(first.isValid)
        face.phase = .cleaning
        XCTAssertNil(face.ticker)
        XCTAssertTrue(try pixels(face).allSatisfy { $0 == 0 })

        face.isPresented = true
        let second = try XCTUnwrap(face.ticker)
        XCTAssertTrue(second.isValid)
        XCTAssertNotEqual(try pixels(face), start)
        face.phase = .idle
        XCTAssertFalse(second.isValid)
        XCTAssertNil(face.ticker)
    }

    func testRecordingAndCompletionWhileHidden() throws {
        let face = WidgetFace(frame: NSRect(x: 0, y: 0, width: 88, height: 34))
        defer { face.isPresented = false }
        face.phase = .recording
        face.isPresented = true
        XCTAssertNil(face.ticker)
        let quiet = try pixels(face)
        face.meter(0.1)
        XCTAssertNotEqual(try pixels(face), quiet)
        face.isPresented = false
        face.isPresented = true
        XCTAssertEqual(try pixels(face), quiet)

        face.phase = .transcribing
        let first = try XCTUnwrap(face.ticker)
        face.phase = .cleaning
        XCTAssertFalse(first.isValid)
        let second = try XCTUnwrap(face.ticker)
        face.isPresented = false
        XCTAssertFalse(second.isValid)
        face.phase = .inserted
        face.isPresented = true
        XCTAssertNil(face.ticker)
        XCTAssertTrue(try pixels(face).contains { $0 != 0 })
    }
}
