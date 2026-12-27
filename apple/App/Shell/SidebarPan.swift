#if os(iOS)
import SwiftUI
import TapsCore
import UIKit

struct SidebarPan: UIGestureRecognizerRepresentable {
    let isOpen: Bool
    let isEnabled: Bool
    let blockedFrame: CGRect?
    let onChanged: (CGFloat) -> Void
    let onEnded: (_ translation: CGFloat, _ velocity: CGFloat) -> Void
    let onCancelled: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(
        _ gestureRecognizer: UIPanGestureRecognizer,
        context: Context
    ) {
        let coordinator = context.coordinator
        coordinator.isOpen = isOpen
        coordinator.isEnabled = isEnabled
        coordinator.blockedFrame = blockedFrame
        coordinator.onChanged = onChanged
        coordinator.onEnded = onEnded
        coordinator.onCancelled = onCancelled
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func handleUIGestureRecognizerAction(
        _ gestureRecognizer: UIPanGestureRecognizer,
        context: Context
    ) {
        let coordinator = context.coordinator
        switch gestureRecognizer.state {
        case .began, .changed:
            coordinator.onChanged(gestureRecognizer.translation(in: nil).x)
        case .ended:
            let translation = gestureRecognizer.translation(in: nil).x
            let velocity = gestureRecognizer.velocity(in: nil).x
            coordinator.onEnded(translation, velocity)
        case .cancelled, .failed:
            coordinator.onCancelled()
        default:
            break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isOpen = false
        var isEnabled = true
        var blockedFrame: CGRect?
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: (_ translation: CGFloat, _ velocity: CGFloat) -> Void = { _, _ in }
        var onCancelled: () -> Void = {}

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                return false
            }
            let translation = pan.translation(in: nil)
            let location = pan.location(in: nil)
            let start = CGPoint(
                x: location.x - translation.x,
                y: location.y - translation.y
            )
            if let blockedFrame, blockedFrame.contains(start) {
                return false
            }
            let velocity = pan.velocity(in: nil)
            guard SidebarDrag.shouldBegin(
                isOpen: isOpen,
                startX: start.x,
                velocity: CGSize(width: velocity.x, height: velocity.y)
            ) else {
                return false
            }
            guard let view = pan.view else {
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
    }
}
#endif
