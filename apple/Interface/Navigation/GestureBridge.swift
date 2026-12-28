import CoreGraphics
import Foundation

enum GestureOwner: Equatable, Sendable {
    case presentation
    case tabSliding
    case textEditing
    case horizontalScroll
    case closeRow
    case back
    case drawer
    case rowReveal
    case verticalScroll
}

struct GestureContext: Equatable, Sendable {
    var hasPresentation: Bool
    var startsOnTabBar: Bool
    var startsInFocusedEditor: Bool
    var startsOnSelectedText: Bool
    var startsInHorizontalScroller: Bool
    var hasOpenRow: Bool
    var isInnerPage: Bool
    var isDrawerOpen: Bool
    var startsOnRow: Bool
    var startX: CGFloat
    var containerWidth: CGFloat
    var velocity: CGSize
    var isRightToLeft: Bool
    var isTap: Bool

    init(
        hasPresentation: Bool = false,
        startsOnTabBar: Bool = false,
        startsInFocusedEditor: Bool = false,
        startsOnSelectedText: Bool = false,
        startsInHorizontalScroller: Bool = false,
        hasOpenRow: Bool = false,
        isInnerPage: Bool = false,
        isDrawerOpen: Bool = false,
        startsOnRow: Bool = false,
        startX: CGFloat = 200,
        containerWidth: CGFloat = 393,
        velocity: CGSize = CGSize(width: 0, height: 0),
        isRightToLeft: Bool = false,
        isTap: Bool = false
    ) {
        self.hasPresentation = hasPresentation
        self.startsOnTabBar = startsOnTabBar
        self.startsInFocusedEditor = startsInFocusedEditor
        self.startsOnSelectedText = startsOnSelectedText
        self.startsInHorizontalScroller = startsInHorizontalScroller
        self.hasOpenRow = hasOpenRow
        self.isInnerPage = isInnerPage
        self.isDrawerOpen = isDrawerOpen
        self.startsOnRow = startsOnRow
        self.startX = startX
        self.containerWidth = containerWidth
        self.velocity = velocity
        self.isRightToLeft = isRightToLeft
        self.isTap = isTap
    }
}

enum GestureArbiter {
    static func owner(_ context: GestureContext) -> GestureOwner {
        if context.hasPresentation {
            return .presentation
        }
        let horizontal = context.isRightToLeft
            ? -context.velocity.width
            : context.velocity.width
        let vertical = context.velocity.height
        let mainlyHorizontal = abs(horizontal) > abs(vertical)
        if context.isDrawerOpen && horizontal < 0 && mainlyHorizontal {
            return .drawer
        }
        if context.startsOnTabBar {
            return .tabSliding
        }
        if context.startsInFocusedEditor || context.startsOnSelectedText {
            return .textEditing
        }
        if context.startsInHorizontalScroller {
            return .horizontalScroll
        }
        if context.hasOpenRow && (context.isTap || (horizontal > 0 && mainlyHorizontal)) {
            return .closeRow
        }
        if context.isInnerPage {
            if horizontal > 0 && mainlyHorizontal {
                return .back
            }
            return .verticalScroll
        }
        if context.isDrawerOpen {
            return .verticalScroll
        }
        if horizontal > 0 && sidewaysDominatesDrawer(context, horizontal: horizontal, vertical: vertical) {
            return .drawer
        }
        if context.startsOnRow && horizontal < 0 && mainlyHorizontal {
            return .rowReveal
        }
        return .verticalScroll
    }

    private static func sidewaysDominatesDrawer(
        _ context: GestureContext,
        horizontal: CGFloat,
        vertical: CGFloat
    ) -> Bool {
        let distanceFromLeading: CGFloat
        if context.isRightToLeft {
            distanceFromLeading = max(0, context.containerWidth - context.startX)
        } else {
            distanceFromLeading = context.startX
        }
        let ratio: CGFloat = distanceFromLeading <= GeometryTokens.sideEdgeGesture ? 1 : 1.5
        return abs(horizontal) > abs(vertical) * ratio
    }
}


#if os(iOS)
import SwiftUI
import UIKit

struct GestureBridge: UIGestureRecognizerRepresentable {
    var isEnabled = true
    var hasPresentation = false
    var hasOpenRow = false
    var isInnerPage = false
    var isDrawerOpen = false
    var isRightToLeft = false
    var tabBarBlockedFrame: CGRect? = nil
    var onBegan: () -> Void = {}
    var onChanged: (CGFloat, CGFloat) -> Void = { _, _ in }
    var onEnded: (CGFloat, CGFloat) -> Bool = { _, _ in true }
    var onCancelled: () -> Bool = { true }
    var onKeyboardChange: (Bool, CGFloat) -> Void = { _, _ in }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = true
        var hasPresentation = false
        var hasOpenRow = false
        var isInnerPage = false
        var isDrawerOpen = false
        var isRightToLeft = false
        var tabBarBlockedFrame: CGRect?
        var onBegan: () -> Void = {}
        var onChanged: (CGFloat, CGFloat) -> Void = { _, _ in }
        var onEnded: (CGFloat, CGFloat) -> Bool = { _, _ in true }
        var onCancelled: () -> Bool = { true }
        var onKeyboardChange: (Bool, CGFloat) -> Void = { _, _ in }

        private weak var capturedResponder: UIResponder?
        private var capturedTextView: UITextView?
        private var capturedTextViewRange: NSRange?
        private var capturedTextField: UITextField?
        private var capturedTextFieldRange: UITextRange?
        private var keyboardObserver: NSObjectProtocol?
        private var hasStartedKeyboard = false

        func startKeyboardObserverIfNeeded() {
            guard !hasStartedKeyboard else {
                return
            }
            hasStartedKeyboard = true
            let frameKey = UIResponder.keyboardFrameEndUserInfoKey
            keyboardObserver = NotificationCenter.default.addObserver(
                forName: UIResponder.keyboardWillChangeFrameNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let frame = notification.userInfo?[frameKey] as? CGRect
                Task { @MainActor in
                    self?.handleKeyboardFrame(frame)
                }
            }
        }

        private func handleKeyboardFrame(_ frame: CGRect?) {
            guard let window = recognizer?.view?.window, let frame else {
                onKeyboardChange(false, 0)
                return
            }
            let converted = window.convert(frame, from: window.screen.coordinateSpace)
            let intersects = converted.minY < window.bounds.maxY
                && converted.maxY > window.bounds.minY
                && converted.width > 0
            let visible = intersects && converted.height > 0
            let docked = visible && converted.width >= window.bounds.width - 1
            let overlap = docked
                ? max(0, window.bounds.maxY - converted.minY)
                : 0
            onKeyboardChange(visible, overlap)
        }

        weak var recognizer: UIPanGestureRecognizer?

        func captureAndDismissKeyboard(pan: UIPanGestureRecognizer) {
            capturedResponder = nil
            capturedTextView = nil
            capturedTextViewRange = nil
            capturedTextField = nil
            capturedTextFieldRange = nil
            guard let view = pan.view else {
                return
            }
            guard let responder = Self.findFirstResponder(in: view) else {
                _ = view.endEditing(true)
                return
            }
            capturedResponder = responder
            if let textView = responder as? UITextView {
                capturedTextView = textView
                capturedTextViewRange = textView.selectedRange
            } else if let field = responder as? UITextField {
                capturedTextField = field
                capturedTextFieldRange = field.selectedTextRange
            }
            if !responder.resignFirstResponder() {
                pan.view?.endEditing(true)
            }
        }

        func restoreFocusIfNeeded(_ shouldRestore: Bool) {
            defer {
                capturedResponder = nil
                capturedTextView = nil
                capturedTextViewRange = nil
                capturedTextField = nil
                capturedTextFieldRange = nil
            }
            guard shouldRestore, let responder = capturedResponder else {
                return
            }
            _ = responder.becomeFirstResponder()
            if let textView = capturedTextView, let range = capturedTextViewRange {
                let length = (textView.text ?? "").utf16.count
                let location = min(max(0, range.location), length)
                let clampedLength = min(max(0, range.length), max(0, length - location))
                textView.selectedRange = NSRange(location: location, length: clampedLength)
            } else if let field = capturedTextField, let range = capturedTextFieldRange {
                field.selectedTextRange = range
            }
        }

        private static func findFirstResponder(in view: UIView) -> UIResponder? {
            if view.isFirstResponder {
                return view
            }
            for subview in view.subviews {
                if let found = findFirstResponder(in: subview) {
                    return found
                }
            }
            return nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled,
                  !hasPresentation,
                  !hasOpenRow,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else {
                return false
            }
            let translation = pan.translation(in: nil)
            let location = pan.location(in: nil)
            let start = CGPoint(
                x: location.x - translation.x,
                y: location.y - translation.y
            )
            if let blocked = tabBarBlockedFrame, blocked.contains(start) {
                return false
            }
            let velocity = pan.velocity(in: nil)
            let context = GestureContext(
                hasPresentation: hasPresentation,
                startsOnTabBar: false,
                startsInFocusedEditor: false,
                startsOnSelectedText: false,
                startsInHorizontalScroller: false,
                hasOpenRow: hasOpenRow,
                isInnerPage: isInnerPage,
                isDrawerOpen: isDrawerOpen,
                startsOnRow: false,
                startX: start.x,
                containerWidth: view.bounds.width,
                velocity: CGSize(width: velocity.x, height: velocity.y),
                isRightToLeft: isRightToLeft,
                isTap: false
            )
            guard GestureArbiter.owner(context) == .drawer else {
                return false
            }
            var hit = view.hitTest(view.convert(start, from: nil), with: nil)
            while let current = hit {
                if let scrollView = current as? UIScrollView,
                   scrollView.contentSize.width > scrollView.bounds.width + 1 {
                    return false
                }
                if let textView = current as? UITextView, textView.isFirstResponder {
                    return false
                }
                if let textField = current as? UITextField, textField.isFirstResponder {
                    return false
                }
                hit = current.superview
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        context.coordinator.recognizer = recognizer
        return recognizer
    }

    func updateUIGestureRecognizer(
        _ gestureRecognizer: UIPanGestureRecognizer,
        context: Context
    ) {
        let coordinator = context.coordinator
        coordinator.isEnabled = isEnabled
        coordinator.hasPresentation = hasPresentation
        coordinator.hasOpenRow = hasOpenRow
        coordinator.isInnerPage = isInnerPage
        coordinator.isDrawerOpen = isDrawerOpen
        coordinator.isRightToLeft = isRightToLeft
        coordinator.tabBarBlockedFrame = tabBarBlockedFrame
        coordinator.onBegan = onBegan
        coordinator.onChanged = onChanged
        coordinator.onEnded = onEnded
        coordinator.onCancelled = onCancelled
        coordinator.onKeyboardChange = onKeyboardChange
        coordinator.startKeyboardObserverIfNeeded()
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func handleUIGestureRecognizerAction(
        _ gestureRecognizer: UIPanGestureRecognizer,
        context: Context
    ) {
        let coordinator = context.coordinator
        let sign: CGFloat = coordinator.isRightToLeft ? -1 : 1
        switch gestureRecognizer.state {
        case .began:
            coordinator.captureAndDismissKeyboard(pan: gestureRecognizer)
            coordinator.onBegan()
        case .changed:
            let translation = gestureRecognizer.translation(in: nil).x * sign
            let velocity = gestureRecognizer.velocity(in: nil).x * sign
            coordinator.onChanged(translation, velocity)
        case .ended:
            let translation = gestureRecognizer.translation(in: nil).x * sign
            let velocity = gestureRecognizer.velocity(in: nil).x * sign
            let restore = coordinator.onEnded(translation, velocity)
            coordinator.restoreFocusIfNeeded(restore)
        case .cancelled, .failed:
            let restore = coordinator.onCancelled()
            coordinator.restoreFocusIfNeeded(restore)
        default:
            break
        }
    }
}
#endif
