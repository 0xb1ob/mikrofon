import AppKit
import XCTest
@testable import Mikrofon

@MainActor final class WidgetTests: XCTestCase {
    // Compare frames within one run, without ordering a window or reading widget preferences.
    private func pixels(_ face: WidgetFace) throws -> Data {
        _ = NSApplication.shared
        let width = Int(face.bounds.width), height = Int(face.bounds.height)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                  colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }
        NSGraphicsContext.current = context
        context.cgContext.clear(face.bounds)
        face.draw(face.bounds)
        return Data(bytes: try XCTUnwrap(bitmap.bitmapData), count: bitmap.bytesPerRow * height)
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
