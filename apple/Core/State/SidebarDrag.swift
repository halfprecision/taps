import CoreGraphics

/// Pure decisions for the phone sidebar's pan gesture.
public enum SidebarDrag: Sendable {
    public static func shouldBegin(isOpen: Bool, startX: CGFloat, velocity: CGSize) -> Bool {
        guard velocity.width != 0 || velocity.height != 0 else {
            return false
        }
        if isOpen {
            guard velocity.width < 0 else {
                return false
            }
        } else {
            guard velocity.width > 0 else {
                return false
            }
        }
        let ratio: CGFloat = !isOpen && startX <= 30 ? 1 : 1.5
        return abs(velocity.width) > abs(velocity.height) * ratio
    }

    public static func clamped(translation: CGFloat, width: CGFloat, isOpen: Bool) -> CGFloat {
        guard width > 0 else {
            return 0
        }
        if isOpen {
            return min(max(translation, -width), 0)
        }
        return min(max(translation, 0), width)
    }

    public static func endsOpen(
        isOpen: Bool,
        translation: CGFloat,
        velocity: CGFloat,
        width: CGFloat
    ) -> Bool {
        guard width > 0 else {
            return isOpen
        }
        let position = (isOpen ? width : 0)
            + clamped(translation: translation, width: width, isOpen: isOpen)
            + velocity * 0.15
        return position > width * (isOpen ? 0.6 : 0.4)
    }
}
