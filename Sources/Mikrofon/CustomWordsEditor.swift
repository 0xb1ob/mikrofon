import AppKit
import SwiftUI

struct CustomWordsEditor: View {
    @Binding var text: String
    private let source: NSString
    @State private var large: Bool

    init(text: Binding<String>, rows: Int) {
        _text = text
        // Swift String equality would hide canonically equivalent replacements.
        source = text.wrappedValue as NSString
        // At around 500 rows an end edit can already take a full frame.
        // Decide on entry only. Crossing the threshold while typing or pasting
        // must not replace the first responder, selection or undo stack.
        _large = State(initialValue: rows >= 500)
    }

    var body: some View {
        if large {
            LargeDictionaryEditor(text: $text, source: source)
                .padding(7).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.13)))
        } else {
            Editor(text: $text)
        }
    }
}

// End edits in SwiftUI's TextEditor get slower as the dictionary grows.
// Keep AppKit in charge of the viewport and selection between model updates.
private struct LargeDictionaryEditor: NSViewRepresentable {
    @Binding var text: String
    let source: NSString

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        let editor = scroll.documentView as! NSTextView
        editor.isRichText = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = .systemFont(ofSize: 12.5)
        editor.textColor = .textColor
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        editor.defaultParagraphStyle = paragraph
        editor.setAccessibilityLabel("Custom words")
        editor.delegate = context.coordinator
        context.coordinator.editor = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        context.coordinator.refresh(source)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        // Late text and undo notifications must not edit a reopened pane.
        coordinator.editor?.delegate = nil
        coordinator.editor = nil
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        weak var editor: NSTextView?
        var text: Binding<String>
        private var synced: NSString?
        private let undo = UndoManager()

        init(text: Binding<String>) {
            self.text = text
            super.init()
            // TextKit can restore a selection without sending textDidChange.
            for event in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(textDidChange(_:)), name: event, object: undo)
            }
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func refresh(_ source: NSString) {
            guard let editor, source != synced, !editor.hasMarkedText() else { return }
            replaceText(in: editor, with: source)
        }

        private func replaceText(in editor: NSTextView, with source: NSString) {
            let selection = editor.selectedRange()
            synced = source
            editor.breakUndoCoalescing()
            undo.removeAllActions()
            editor.string = source as String
            let start = min(selection.location, source.length)
            editor.setSelectedRange(NSRange(location: start, length: min(selection.length, source.length - start)))
        }

        func textDidChange(_ notification: Notification) { commit() }
        func textDidEndEditing(_ notification: Notification) { commit() }

        private func commit() {
            guard let editor, !editor.hasMarkedText() else { return }
            // An external replacement during composition or before SwiftUI's
            // next update takes precedence over an edit to the old document.
            let current = text.wrappedValue as NSString
            guard current == synced else { return refresh(current) }
            // NSTextStorage may vend a live NSString. Keep an independent snapshot.
            var value = editor.string
            value.makeContiguousUTF8()
            guard value as NSString != synced else { return }
            // The entire host can leave its window without being dismantled.
            // Roll back any input that finishes while detached.
            guard editor.window != nil else { return replaceText(in: editor, with: current) }
            synced = value as NSString
            text.wrappedValue = value
        }
    }
}
