import AppKit
import SwiftUI
import XCTest
@testable import Mikrofon

@MainActor final class CustomWordsEditorTests: XCTestCase {
    private final class Model: ObservableObject {
        @Published var settings = Preferences() { didSet { writes += 1 } }
        @Published var showing = true
        var writes = 0
    }

    private struct Pane: View {
        @ObservedObject var model: Model

        var body: some View {
            if model.showing {
                CustomWordsEditor(text: $model.settings.dictionary,
                                  rows: SettingsView.dictionaryRowCount(model.settings.dictionary))
            }
        }
    }

    // Exercise the actual settings binding shape without saving preferences or
    // ordering a window. Use a private pasteboard for synthetic input.
    @MainActor private final class Fixture {
        let model = Model()
        let window: NSWindow
        let editor: NSTextView
        let initial = String(repeating: "name -> Name\n", count: 1000) + "Café"

        init() throws {
            _ = NSApplication.shared
            model.settings.dictionary = initial
            model.writes = 0
            let frame = NSRect(x: 0, y: 0, width: 450, height: 220)
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
            let host = NSHostingView(rootView: Pane(model: model))
            host.frame = frame
            window.contentView?.addSubview(host)
            host.layoutSubtreeIfNeeded()
            editor = try XCTUnwrap(Self.find(host))
            XCTAssertTrue(window.makeFirstResponder(editor))
            refresh()
        }

        static func find(_ view: NSView) -> NSTextView? {
            if let editor = view as? NSTextView { return editor }
            return view.subviews.lazy.compactMap(find).first
        }

        func settle() {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            XCTAssertFalse(window.isVisible)
        }

        func refresh() {
            settle()
            XCTAssertTrue(window.firstResponder === editor)
        }

        func check(_ expected: String, writes: Int, file: StaticString = #filePath, line: UInt = #line) {
            refresh()
            XCTAssertTrue(model.settings.dictionary.utf8.elementsEqual(expected.utf8), file: file, line: line)
            XCTAssertTrue(editor.string.utf8.elementsEqual(expected.utf8), file: file, line: line)
            XCTAssertEqual(model.writes, writes, file: file, line: line)
        }
    }

    private let selection = NSRange(location: NSNotFound, length: 0)

    func testConsecutiveEditsKeepSelectionScrollAndUndoAcrossUpdates() throws {
        let f = try Fixture()
        let editor = f.editor
        let end = (f.initial as NSString).length
        let caret = NSRange(location: end, length: 0)
        editor.setSelectedRange(caret)
        editor.scrollRangeToVisible(caret)
        f.refresh()
        XCTAssertGreaterThan(editor.visibleRect.minY, 0)
        editor.insertText("1", replacementRange: selection)
        f.check(f.initial + "1", writes: 1)
        editor.breakUndoCoalescing()
        editor.insertText("2", replacementRange: selection)
        f.model.objectWillChange.send()
        f.check(f.initial + "12", writes: 2)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: end + 2, length: 0))
        XCTAssertGreaterThan(editor.visibleRect.minY, 0)
        let other = NSTextView()
        f.window.contentView?.addSubview(other)
        XCTAssertTrue(f.window.makeFirstResponder(other))
        XCTAssertTrue(f.window.makeFirstResponder(editor))
        XCTAssertTrue(NSApp.sendAction(Selector(("undo:")), to: f.window, from: nil))
        f.check(f.initial + "1", writes: 3)
        XCTAssertTrue(f.window.makeFirstResponder(other))
        XCTAssertTrue(f.window.makeFirstResponder(editor))
        XCTAssertTrue(NSApp.sendAction(Selector(("redo:")), to: f.window, from: nil))
        f.check(f.initial + "12", writes: 4)
        editor.insertNewline(nil)
        editor.insertText("3", replacementRange: selection)
        f.check(f.initial + "12\n3", writes: 6)
    }

    func testPlainTextPasteAcrossThresholdKeepsTheSameEditor() throws {
        let f = try Fixture()
        let editor = f.editor
        XCTAssertEqual(editor.accessibilityLabel(), "Custom words")
        XCTAssertEqual(editor.accessibilityRole(), .textArea)
        XCTAssertFalse(editor.isRichText)
        XCTAssertFalse(editor.isAutomaticSpellingCorrectionEnabled)
        XCTAssertEqual(editor.font?.pointSize, 12.5)
        XCTAssertEqual(editor.defaultParagraphStyle?.lineSpacing, 3)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let paste = "👩🏾‍💻 → dev\n東京\nCafe\u{301}"
        XCTAssertTrue(board.setString(paste, forType: .string))
        editor.selectAll(nil)
        XCTAssertTrue(editor.readSelection(from: board))
        f.check(paste, writes: 1)
        XCTAssertEqual(editor.accessibilityValue(), paste)
        let style = editor.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(style?.lineSpacing, 3)
        editor.undoManager?.undo()
        f.check(f.initial, writes: 2)
    }

    func testExternalReplacementsUseExactBytesAndRejectStaleEdits() throws {
        let f = try Fixture()
        let decomposed = String(f.initial.dropLast()) + "e\u{301}"
        f.model.settings.dictionary = decomposed
        f.check(decomposed, writes: 1)
        let range = NSRange(location: (decomposed as NSString).length - 2, length: 2)
        f.editor.insertText("é", replacementRange: range)
        f.check(f.initial, writes: 2)
        f.model.settings.dictionary = "新"
        f.editor.insertText("stale", replacementRange: selection)
        f.check("新", writes: 3)
        XCTAssertEqual(f.editor.selectedRange(), NSRange(location: 1, length: 0))
        XCTAssertEqual(f.editor.undoManager?.canUndo, false)
    }

    func testMarkedTextSurvivesRefreshAndDefersExternalReplacementUntilCommit() throws {
        let f = try Fixture()
        for external in [false, true] {
            f.editor.setSelectedRange(NSRange(location: 0, length: 0))
            f.editor.setMarkedText("ka", selectedRange: NSRange(location: 2, length: 0), replacementRange: selection)
            if external { f.model.settings.dictionary = "new" } else { f.model.objectWillChange.send() }
            f.refresh()
            XCTAssertTrue(f.editor.hasMarkedText())
            XCTAssertEqual(f.model.writes, external ? 2 : 0)
            f.editor.insertText("か", replacementRange: selection)
            f.check(external ? "new" : "か" + f.initial, writes: external ? 2 : 1)
        }
    }

    func testUnmarkCommitsOnceWithoutAnotherInsertion() throws {
        let f = try Fixture()
        f.editor.setSelectedRange(NSRange(location: 0, length: 0))
        f.editor.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0), replacementRange: selection)
        f.refresh()
        XCTAssertEqual(f.model.writes, 0)
        f.editor.unmarkText()
        f.check("かな" + f.initial, writes: 1)
        XCTAssertTrue(f.window.makeFirstResponder(nil))
        f.settle()
        XCTAssertEqual(f.model.writes, 1)
    }

    func testLateCompositionCannotWriteIntoRemountedEditor() throws {
        let f = try Fixture()
        let host = try XCTUnwrap(f.window.contentView)
        f.editor.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0), replacementRange: selection)
        f.model.showing = false
        f.settle()
        XCTAssertNil(f.editor.window)
        f.model.showing = true
        f.settle()
        let current = try XCTUnwrap(Fixture.find(host))
        XCTAssertFalse(current === f.editor)
        f.editor.unmarkText()
        f.settle()
        XCTAssertEqual(f.model.writes, 0)
        XCTAssertTrue(f.model.settings.dictionary.utf8.elementsEqual(f.initial.utf8))
        XCTAssertTrue(current.string.utf8.elementsEqual(f.initial.utf8))
    }

    func testLateUnmarkWhileHostIsDetachedRestoresReplacedSelection() throws {
        let f = try Fixture()
        let host = try XCTUnwrap(f.window.contentView)
        f.editor.setSelectedRange(NSRange(location: 0, length: 4))
        f.editor.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0), replacementRange: selection)
        f.window.contentView = nil
        f.editor.unmarkText()
        f.window.contentView = host
        XCTAssertTrue(f.window.makeFirstResponder(f.editor))
        f.check(f.initial, writes: 0)
    }
}
