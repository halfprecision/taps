import CoreGraphics

/// The measured frames for the attachment menu and media sheets.
public enum AttachPanelLayout {
    public static func menuRect(
        button: CGRect,
        contentHeight: CGFloat,
        container: CGSize
    ) -> CGRect {
        let width = Metrics.attachMenuWidth
        let bottom = button.maxY + 12
        let available = max(64, min(container.height - 8, bottom - 8))
        let height = min(max(contentHeight, 64), available)
        let x = max(8, button.minX - 8)
        return CGRect(x: x, y: bottom - height, width: width, height: height)
    }

    public static func mediaRect(container: CGSize) -> CGRect {
        let inset = Metrics.mediaPanelInset
        let availableWidth = max(0, container.width - inset * 2)
        let width: CGFloat
        if container.width > 600 {
            width = min(Metrics.mediaPanelMaxWidth, availableWidth)
        } else {
            width = availableWidth
        }
        let proportional = container.height * Metrics.mediaPanelHeight / 874
        let maxHeight = max(0, container.height - inset - 60)
        let height: CGFloat
        if container.width > 600 {
            height = min(proportional, Metrics.mediaPanelMaxHeight, maxHeight)
        } else {
            height = min(proportional, maxHeight)
        }
        let x = (container.width - width) / 2
        let y = container.height - inset - height
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
