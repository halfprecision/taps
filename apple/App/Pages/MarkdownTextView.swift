import Foundation
import SwiftUI
import TapsCore
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

#if os(iOS)
struct MarkdownTextView: UIViewRepresentable {
    @Binding var text: String
    let controller: MarkdownEditorController

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView(usingTextLayoutManager: true)
        textView.isEditable = true
        textView.isSelectable = true
        textView.isScrollEnabled = true
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.tintColor = UIColor(Palette.action.color)
        textView.autocorrectionType = .yes
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.keyboardDismissMode = .interactive
        textView.adjustsFontForContentSizeCategory = true
        textView.accessibilityLabel = "Page text"
        textView.delegate = context.coordinator
        textView.text = text
        textView.typingAttributes = MarkdownStyler.baseAttributes()
        context.coordinator.style(textView, text: text)
        context.coordinator.textView = textView
        controller.textView = textView
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.parent = self
        if controller.textView !== textView {
            controller.textView = textView
        }
        let current = textView.text ?? ""
        if current != text {
            context.coordinator.cancelRestyle()
            textView.text = text
            textView.typingAttributes = MarkdownStyler.baseAttributes()
            context.coordinator.style(textView, text: text)
        }
    }

    static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
        coordinator.cancelRestyle()
        if coordinator.controller.textView === uiView {
            coordinator.controller.textView = nil
        }
        uiView.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MarkdownTextView
        let controller: MarkdownEditorController
        weak var textView: UITextView?
        private var restyleTask: Task<Void, Never>?
        private var isStyling = false

        init(_ parent: MarkdownTextView) {
            self.parent = parent
            self.controller = parent.controller
        }

        func cancelRestyle() {
            restyleTask?.cancel()
            restyleTask = nil
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isStyling else {
                return
            }
            parent.text = textView.text ?? ""
            scheduleRestyle(textView)
        }

        private func scheduleRestyle(_ textView: UITextView) {
            guard textView.markedTextRange == nil else {
                return
            }
            restyleTask?.cancel()
            let current = textView.text ?? ""
            let length = (current as NSString).length
            if length > 30000 {
                restyleTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(for: .milliseconds(300))
                    } catch {
                        return
                    }
                    guard let self, let textView = self.textView else {
                        return
                    }
                    self.style(textView, text: textView.text ?? "")
                }
            } else {
                style(textView, text: current)
            }
        }

        func style(_ textView: UITextView, text: String) {
            guard !isStyling else {
                return
            }
            guard textView.markedTextRange == nil else {
                return
            }
            isStyling = true
            defer {
                isStyling = false
            }
            let selection = textView.selectedRange
            let undo = textView.undoManager
            undo?.disableUndoRegistration()
            MarkdownStyler.apply(to: textView.textStorage, text: text)
            undo?.enableUndoRegistration()
            if textView.selectedRange != selection {
                textView.selectedRange = selection
            }
            textView.typingAttributes = MarkdownStyler.baseAttributes()
        }
    }
}
#elseif os(macOS)
struct MarkdownTextView: NSViewRepresentable {
    @Binding var text: String
    let controller: MarkdownEditorController

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = NSTextView(frame: .zero)
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = MarkdownColors.textPrimary
        textView.insertionPointColor = MarkdownColors.action
        textView.font = MarkdownFonts.body()
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = true
        textView.isContinuousSpellCheckingEnabled = true
        textView.textContainerInset = NSSize(width: 0, height: 0)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: scrollView.contentSize.width,
            height: CGFloat.greatestFiniteMagnitude
        )
        scrollView.documentView = textView
        textView.delegate = context.coordinator
        textView.setAccessibilityLabel("Page text")
        textView.string = text
        textView.typingAttributes = MarkdownStyler.baseAttributes()
        context.coordinator.textView = textView
        controller.textView = textView
        context.coordinator.style(textView, text: text)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else {
            return
        }
        context.coordinator.parent = self
        if controller.textView !== textView {
            controller.textView = textView
        }
        if textView.string != text {
            context.coordinator.cancelRestyle()
            textView.string = text
            textView.typingAttributes = MarkdownStyler.baseAttributes()
            context.coordinator.style(textView, text: text)
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.cancelRestyle()
        if let textView = nsView.documentView as? NSTextView,
           coordinator.controller.textView === textView {
            coordinator.controller.textView = nil
        }
        if let textView = nsView.documentView as? NSTextView {
            textView.delegate = nil
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownTextView
        let controller: MarkdownEditorController
        weak var textView: NSTextView?
        private var restyleTask: Task<Void, Never>?
        private var isStyling = false

        init(_ parent: MarkdownTextView) {
            self.parent = parent
            self.controller = parent.controller
        }

        func cancelRestyle() {
            restyleTask?.cancel()
            restyleTask = nil
        }

        func textDidChange(_ notification: Notification) {
            guard !isStyling else {
                return
            }
            guard let textView = notification.object as? NSTextView else {
                return
            }
            parent.text = textView.string
            scheduleRestyle(textView)
        }

        private func scheduleRestyle(_ textView: NSTextView) {
            guard !textView.hasMarkedText() else {
                return
            }
            restyleTask?.cancel()
            let current = textView.string
            let length = (current as NSString).length
            if length > 30000 {
                restyleTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(for: .milliseconds(300))
                    } catch {
                        return
                    }
                    guard let self, let textView = self.textView else {
                        return
                    }
                    self.style(textView, text: textView.string)
                }
            } else {
                style(textView, text: current)
            }
        }

        func style(_ textView: NSTextView, text: String) {
            guard !isStyling else {
                return
            }
            guard !textView.hasMarkedText() else {
                return
            }
            isStyling = true
            defer {
                isStyling = false
            }
            let selection = textView.selectedRange()
            let undo = textView.undoManager
            undo?.disableUndoRegistration()
            if let storage = textView.textStorage {
                MarkdownStyler.apply(to: storage, text: text)
            }
            undo?.enableUndoRegistration()
            if textView.selectedRange() != selection {
                textView.setSelectedRange(selection)
            }
            textView.typingAttributes = MarkdownStyler.baseAttributes()
        }
    }
}
#endif
