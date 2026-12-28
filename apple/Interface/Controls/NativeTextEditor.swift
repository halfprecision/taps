import SwiftUI

enum NativeEditorCommand: Equatable, Sendable {
    case undo
    case redo
    case bold
    case italic
    case heading
    case list
    case checklist
    case link
}

struct NativeTextEditor: View {
    @Binding var text: String
    @Binding var selection: NSRange
    @Binding var isFocused: Bool
    var measuredHeight: Binding<CGFloat>? = nil
    var maxHeight: CGFloat? = nil
    var isEditable = true
    var isCode = false
    var accessibilityLabel: String? = nil
    var onSubmit: (() -> Void)? = nil
    var onCommand: ((NativeEditorCommand) -> Void)? = nil

    @Environment(\.style) private var style

    var body: some View {
        #if os(iOS)
        IOSNativeTextEditor(
            text: $text,
            selection: $selection,
            isFocused: $isFocused,
            measuredHeight: measuredHeight,
            maxHeight: maxHeight,
            isEditable: isEditable,
            isCode: isCode,
            ink: style.ink.color,
            link: style.link.color,
            accessibilityLabel: accessibilityLabel,
            onSubmit: onSubmit,
            onCommand: onCommand
        )
        #elseif os(macOS)
        MacNativeTextEditor(
            text: $text,
            selection: $selection,
            isFocused: $isFocused,
            measuredHeight: measuredHeight,
            maxHeight: maxHeight,
            isEditable: isEditable,
            isCode: isCode,
            ink: style.ink.color,
            link: style.link.color,
            accessibilityLabel: accessibilityLabel,
            onSubmit: onSubmit,
            onCommand: onCommand
        )
        #endif
    }
}

#if os(iOS)
import UIKit

private final class CommandTextView: UITextView {
    var onSubmit: (() -> Void)?
    var onCommand: ((NativeEditorCommand) -> Void)?

    override func paste(_ sender: Any?) {
        guard let string = UIPasteboard.general.string else {
            return
        }
        insertText(string)
    }

    #if canImport(ObjectiveC)
    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        if onSubmit != nil {
            commands.append(
                UIKeyCommand(
                    input: "\r",
                    modifierFlags: .command,
                    action: #selector(handleSubmit)
                )
            )
        }
        if onCommand != nil {
            commands.append(
                contentsOf: [
                    UIKeyCommand(input: "b", modifierFlags: .command, action: #selector(handleBold)),
                    UIKeyCommand(input: "i", modifierFlags: .command, action: #selector(handleItalic)),
                    UIKeyCommand(input: "h", modifierFlags: [.command, .shift], action: #selector(handleHeading)),
                    UIKeyCommand(input: "l", modifierFlags: .command, action: #selector(handleList)),
                    UIKeyCommand(input: "l", modifierFlags: [.command, .shift], action: #selector(handleChecklist)),
                    UIKeyCommand(input: "k", modifierFlags: .command, action: #selector(handleLink)),
                ]
            )
        }
        return commands
    }

    @objc private func handleSubmit() {
        onSubmit?()
    }

    @objc private func handleBold() {
        onCommand?(.bold)
    }

    @objc private func handleItalic() {
        onCommand?(.italic)
    }

    @objc private func handleHeading() {
        onCommand?(.heading)
    }

    @objc private func handleList() {
        onCommand?(.list)
    }

    @objc private func handleChecklist() {
        onCommand?(.checklist)
    }

    @objc private func handleLink() {
        onCommand?(.link)
    }
    #endif
}

private struct IOSNativeTextEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    @Binding var isFocused: Bool
    let measuredHeight: Binding<CGFloat>?
    let maxHeight: CGFloat?
    let isEditable: Bool
    let isCode: Bool
    let ink: Color
    let link: Color
    let accessibilityLabel: String?
    let onSubmit: (() -> Void)?
    let onCommand: ((NativeEditorCommand) -> Void)?

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: IOSNativeTextEditor
        var isUpdating = false
        private var measureTask: Task<Void, Never>?

        init(_ parent: IOSNativeTextEditor) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isUpdating, textView.markedTextRange == nil else {
                return
            }
            if parent.text != textView.text {
                parent.text = textView.text
            }
            scheduleMeasure(textView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isUpdating, textView.markedTextRange == nil else {
                return
            }
            let range = Self.clamped(textView.selectedRange, length: (textView.text ?? "").utf16.count)
            if parent.selection != range {
                parent.selection = range
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            guard !isUpdating else {
                return
            }
            if !parent.isFocused {
                parent.isFocused = true
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            guard !isUpdating else {
                return
            }
            if parent.isFocused {
                parent.isFocused = false
            }
        }

        func scheduleMeasure(_ textView: UITextView) {
            guard let binding = parent.measuredHeight else {
                return
            }
            let width = textView.bounds.width > 0 ? textView.bounds.width : 320
            let contentHeight = textView.sizeThatFits(
                CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            ).height
            let reported: CGFloat
            if let maxHeight = parent.maxHeight {
                reported = min(contentHeight, maxHeight)
            } else {
                reported = contentHeight
            }
            guard abs(binding.wrappedValue - reported) > 0.5 else {
                return
            }
            measureTask?.cancel()
            measureTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled else {
                    return
                }
                if abs(binding.wrappedValue - reported) > 0.5 {
                    binding.wrappedValue = reported
                }
            }
        }

        static func clamped(_ range: NSRange, length: Int) -> NSRange {
            let location = min(max(0, range.location), length)
            let maxLength = max(0, length - location)
            return NSRange(location: location, length: min(max(0, range.length), maxLength))
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> CommandTextView {
        let view = CommandTextView()
        view.backgroundColor = UIColor.clear
        view.textContainerInset = UIEdgeInsets.zero
        view.textContainer.lineFragmentPadding = 0
        view.dataDetectorTypes = []
        view.textDragInteraction?.isEnabled = false
        view.pasteConfiguration = UIPasteConfiguration(
            acceptableTypeIdentifiers: ["public.plain-text"]
        )
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.isAccessibilityElement = true
        view.text = text
        view.selectedRange = Coordinator.clamped(
            selection,
            length: text.utf16.count
        )
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ uiView: CommandTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.isUpdating = true
        defer {
            coordinator.isUpdating = false
        }
        uiView.onSubmit = onSubmit
        uiView.onCommand = onCommand
        uiView.isEditable = isEditable
        let font: UIFont
        if isCode {
            let base = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
            font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: base)
        } else {
            font = UIFont.preferredFont(forTextStyle: .body)
        }
        if uiView.font != font {
            uiView.font = font
        }
        uiView.textColor = UIColor(ink)
        uiView.tintColor = UIColor(link)
        uiView.accessibilityLabel = accessibilityLabel
        uiView.isEditable = isEditable
        if uiView.markedTextRange == nil, uiView.text != text {
            uiView.text = text
        }
        let safeSelection = Coordinator.clamped(
            selection,
            length: (uiView.text ?? "").utf16.count
        )
        if uiView.markedTextRange == nil, uiView.selectedRange != safeSelection {
            uiView.selectedRange = safeSelection
        }
        let width = uiView.bounds.width > 0 ? uiView.bounds.width : 320
        let previousScroll = uiView.isScrollEnabled
        if previousScroll {
            uiView.isScrollEnabled = false
        }
        let contentHeight = uiView.sizeThatFits(
            CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        ).height
        let shouldScroll: Bool
        if let maxHeight {
            shouldScroll = contentHeight > maxHeight + 0.5
        } else {
            shouldScroll = uiView.bounds.height > 0
                && contentHeight > uiView.bounds.height + 0.5
        }
        if uiView.isScrollEnabled != shouldScroll {
            uiView.isScrollEnabled = shouldScroll
        }
        uiView.showsVerticalScrollIndicator = shouldScroll
        uiView.alwaysBounceVertical = false
        if isFocused, !uiView.isFirstResponder {
            _ = uiView.becomeFirstResponder()
        } else if !isFocused, uiView.isFirstResponder {
            _ = uiView.resignFirstResponder()
        }
        coordinator.scheduleMeasure(uiView)
    }
}
#endif

#if os(macOS)
import AppKit

private final class CommandNSTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCommand: ((NativeEditorCommand) -> Void)?

    override func paste(_ sender: Any?) {
        guard let string = NSPasteboard.general.string(forType: .string) else {
            return
        }
        insertText(string, replacementRange: selectedRange())
    }

    override func insertNewline(_ sender: Any?) {
        let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
        if shift || onSubmit == nil {
            super.insertNewline(sender)
        } else {
            onSubmit?()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let onCommand,
              let characters = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection([.command, .shift])
        if flags == [.command, .shift] {
            switch characters {
            case "z":
                onCommand(.redo)
                return true
            case "h":
                onCommand(.heading)
                return true
            case "l":
                onCommand(.checklist)
                return true
            default:
                break
            }
        }
        if flags == .command {
            switch characters {
            case "z":
                if let manager = undoManager, manager.canUndo {
                    manager.undo()
                } else {
                    onCommand(.undo)
                }
                return true
            case "b":
                onCommand(.bold)
                return true
            case "i":
                onCommand(.italic)
                return true
            case "l":
                onCommand(.list)
                return true
            case "k":
                onCommand(.link)
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct MacNativeTextEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    @Binding var isFocused: Bool
    let measuredHeight: Binding<CGFloat>?
    let maxHeight: CGFloat?
    let isEditable: Bool
    let isCode: Bool
    let ink: Color
    let link: Color
    let accessibilityLabel: String?
    let onSubmit: (() -> Void)?
    let onCommand: ((NativeEditorCommand) -> Void)?

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MacNativeTextEditor
        weak var textView: NSTextView?
        var isUpdating = false
        private var measureTask: Task<Void, Never>?

        init(_ parent: MacNativeTextEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !isUpdating,
                  let textView = notification.object as? NSTextView,
                  !textView.hasMarkedText() else {
                return
            }
            if parent.text != textView.string {
                parent.text = textView.string
            }
            arrange(textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isUpdating,
                  let textView = notification.object as? NSTextView,
                  !textView.hasMarkedText() else {
                return
            }
            let range = textView.selectedRange()
            if parent.selection != range {
                parent.selection = range
            }
        }

        func textDidBeginEditing(_ notification: Notification) {
            guard !isUpdating else {
                return
            }
            if !parent.isFocused {
                parent.isFocused = true
            }
        }

        func textDidEndEditing(_ notification: Notification) {
            guard !isUpdating else {
                return
            }
            if parent.isFocused {
                parent.isFocused = false
            }
        }

        func arrange(_ textView: NSTextView) {
            guard let scrollView = textView.enclosingScrollView,
                  let layoutManager = textView.layoutManager,
                  let container = textView.textContainer else {
                return
            }
            let width = max(1, scrollView.contentSize.width)
            if textView.frame.width != width {
                textView.frame.size.width = width
            }
            container.containerSize = NSSize(
                width: width,
                height: CGFloat.greatestFiniteMagnitude
            )
            layoutManager.ensureLayout(for: container)
            let contentHeight = layoutManager.usedRect(for: container).height
            let visibleHeight = max(contentHeight, scrollView.contentSize.height)
            if abs(textView.frame.height - visibleHeight) > 0.5 {
                textView.frame.size.height = visibleHeight
            }
            guard let binding = parent.measuredHeight else {
                return
            }
            let reported: CGFloat
            if let maxHeight = parent.maxHeight {
                reported = min(contentHeight, maxHeight)
            } else {
                reported = contentHeight
            }
            guard abs(binding.wrappedValue - reported) > 0.5 else {
                return
            }
            measureTask?.cancel()
            measureTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled else {
                    return
                }
                if abs(binding.wrappedValue - reported) > 0.5 {
                    binding.wrappedValue = reported
                }
            }
        }

        static func clamped(_ range: NSRange, length: Int) -> NSRange {
            let location = min(max(0, range.location), length)
            let maxLength = max(0, length - location)
            return NSRange(location: location, length: min(max(0, range.length), maxLength))
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = CommandNSTextView(frame: .zero)
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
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
        textView.string = text
        textView.setSelectedRange(
            Coordinator.clamped(selection, length: (text.utf16).count)
        )
        textView.delegate = context.coordinator
        context.coordinator.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? CommandNSTextView else {
            return
        }
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.textView = textView
        coordinator.isUpdating = true
        defer {
            coordinator.isUpdating = false
        }
        textView.onSubmit = onSubmit
        textView.onCommand = onCommand
        textView.isEditable = isEditable
        let font: NSFont
        if isCode {
            let size = NSFont.preferredFont(forTextStyle: .callout).pointSize
            font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        } else {
            font = NSFont.preferredFont(forTextStyle: .body)
        }
        textView.font = font
        textView.textColor = NSColor(ink)
        textView.insertionPointColor = NSColor(link)
        textView.setAccessibilityLabel(accessibilityLabel)
        if !textView.hasMarkedText(), textView.string != text {
            textView.string = text
        }
        let safeSelection = Coordinator.clamped(
            selection,
            length: (textView.string as NSString).length
        )
        if !textView.hasMarkedText(), textView.selectedRange() != safeSelection {
            textView.setSelectedRange(safeSelection)
        }
        if isFocused {
            if textView.window?.firstResponder !== textView {
                _ = textView.window?.makeFirstResponder(textView)
            }
        } else if textView.window?.firstResponder === textView {
            _ = textView.window?.makeFirstResponder(nil)
        }
        coordinator.arrange(textView)
    }
}
#endif
