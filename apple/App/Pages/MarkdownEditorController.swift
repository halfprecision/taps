import Foundation
import Observation
import TapsCore
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
@Observable
final class MarkdownEditorController {
    #if os(iOS)
    @ObservationIgnored weak var textView: UITextView?
    #elseif os(macOS)
    @ObservationIgnored weak var textView: NSTextView?
    #endif

    func heading() {
        apply { text, selection in
            MarkdownEdit.heading(text: text, selection: selection)
        }
    }

    func bold() {
        apply { text, selection in
            MarkdownEdit.bold(text: text, selection: selection)
        }
    }

    func list() {
        apply { text, selection in
            MarkdownEdit.bulletList(text: text, selection: selection)
        }
    }

    func checklist() {
        apply { text, selection in
            MarkdownEdit.checklist(text: text, selection: selection)
        }
    }

    func link() {
        apply { text, selection in
            MarkdownEdit.link(text: text, selection: selection)
        }
    }

    func undo() {
        #if os(iOS)
        textView?.undoManager?.undo()
        #elseif os(macOS)
        textView?.undoManager?.undo()
        #endif
    }

    private func apply(
        _ edit: (String, NSRange) -> MarkdownEditResult
    ) {
        guard let textView else {
            return
        }
        #if os(iOS)
        let current = textView.text ?? ""
        let result = edit(current, textView.selectedRange)
        textView.selectedRange = result.replacedRange
        if result.replacedRange.length == 0 {
            textView.insertText(result.replacement)
        } else if let start = textView.position(
            from: textView.beginningOfDocument,
            offset: result.replacedRange.location
        ), let end = textView.position(
            from: start,
            offset: result.replacedRange.length
        ), let range = textView.textRange(from: start, to: end) {
            textView.replace(range, withText: result.replacement)
        } else {
            textView.text = result.text
        }
        textView.selectedRange = result.selection
        textView.delegate?.textViewDidChange?(textView)
        #elseif os(macOS)
        let result = edit(textView.string, textView.selectedRange())
        textView.insertText(result.replacement, replacementRange: result.replacedRange)
        textView.setSelectedRange(result.selection)
        textView.didChangeText()
        #endif
    }
}
