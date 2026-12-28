import SwiftUI

enum BottomFieldVariant: Equatable, Sendable {
    case message
    case task
    case search(placeholder: String)
}

struct BottomField: View {
    @Binding var text: String
    var variant: BottomFieldVariant = .message
    @Binding var isFocused: Bool
    var surface: InterfaceSurface = .canvas
    var canSend = false
    var isBusy = false
    var isStopping = false
    var hasAttachments = false
    var availableHeight: CGFloat? = nil
    var onSend: () -> Void = {}
    var onStop: () -> Void = {}
    var onCreate: () -> Void = {}
    var onClear: () -> Void = {}
    var onAdd: (() -> Void)? = nil

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var lineHeight: CGFloat = 22
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var sizing = FieldSizingState()
    @State private var fieldWidth: CGFloat = 0
    @State private var compactTextHeight: CGFloat = 0
    @State private var editorHeight: CGFloat = 0
    @State private var latchedHeight: CGFloat = 0
    @State private var controlsHeight: CGFloat = 0

    init(
        text: Binding<String>,
        variant: BottomFieldVariant = .message,
        isFocused: Binding<Bool>,
        surface: InterfaceSurface = .canvas,
        canSend: Bool = false,
        isBusy: Bool = false,
        isStopping: Bool = false,
        hasAttachments: Bool = false,
        availableHeight: CGFloat? = nil,
        onSend: @escaping () -> Void = {},
        onStop: @escaping () -> Void = {},
        onCreate: @escaping () -> Void = {},
        onClear: @escaping () -> Void = {},
        onAdd: (() -> Void)? = nil
    ) {
        self._text = text
        self.variant = variant
        self._isFocused = isFocused
        self.surface = surface
        self.canSend = canSend
        self.isBusy = isBusy
        self.isStopping = isStopping
        self.hasAttachments = hasAttachments
        self.availableHeight = availableHeight
        self.onSend = onSend
        self.onStop = onStop
        self.onCreate = onCreate
        self.onClear = onClear
        self.onAdd = onAdd
    }

    private var placeholder: String {
        switch variant {
        case .message:
            return "Ask Taps"
        case .task:
            return "New task"
        case .search(let placeholder):
            return placeholder
        }
    }

    private var fieldFill: InterfaceSurface {
        surface == .plane ? .group : .field
    }

    private var showsEdge: Bool {
        surface == .plane || style.increasedContrast
    }

    private var actionSurface: ActionSurface {
        surface == .plane ? .plane : .canvas
    }

    private var leadingSlotWidth: CGFloat {
        switch variant {
        case .message:
            return onAdd == nil ? 0 : GeometryTokens.roundButtonTouch + Spacing.xs
        case .task:
            return 0
        case .search:
            return GeometryTokens.roundButtonVisible + Spacing.xs
        }
    }

    private var trailingSlotWidth: CGFloat {
        switch variant {
        case .message:
            return GeometryTokens.roundButtonTouch + Spacing.xs
        case .task:
            return 76
        case .search:
            return text.isEmpty ? 0 : 68
        }
    }

    private var compactLeadingInset: CGFloat {
        leadingSlotWidth == 0 ? Spacing.md : Insets.fieldButton + leadingSlotWidth
    }

    private var tallButtonRow: CGFloat {
        GeometryTokens.roundButtonTouch + Insets.fieldButton + Spacing.xxs
    }

    private var compactEditorWidth: CGFloat {
        guard fieldWidth > 0 else {
            return 220
        }
        let available = fieldWidth - compactLeadingInset - Insets.fieldButton - trailingSlotWidth
        return max(44, available)
    }

    private var fitsCompactWidth: Bool {
        guard !text.isEmpty, compactTextHeight > 0 else {
            return true
        }
        return compactTextHeight <= lineHeight * 1.4
    }

    private var maxContentHeight: CGFloat {
        let sixLines = lineHeight * 6
        guard let availableHeight else {
            return sixLines
        }
        let bounded = availableHeight - Spacing.md - tallButtonRow
        return max(lineHeight, min(sixLines, bounded))
    }

    private var contentHeight: CGFloat {
        guard sizing.isTall else {
            return lineHeight
        }
        let current = max(lineHeight, editorHeight)
        return min(max(current, latchedHeight), maxContentHeight)
    }

    private var trimmedIsEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var submitAction: (() -> Void)? {
        switch variant {
        case .message:
            return {
                guard canSend, !isBusy, !isStopping else {
                    return
                }
                onSend()
            }
        case .task:
            return {
                guard !trimmedIsEmpty else {
                    return
                }
                onCreate()
            }
        case .search:
            return nil
        }
    }

    private func updateSizing() {
        var next = sizing
        next.update(
            text: text,
            fitsCompactWidth: fitsCompactWidth,
            hasAttachments: hasAttachments,
            accessibilityTextSize: dynamicTypeSize.isAccessibilitySize
        )
        if next != sizing {
            sizing = next
        }
        if !sizing.isTall {
            latchedHeight = 0
        } else {
            let current = min(max(lineHeight, editorHeight), maxContentHeight)
            if current > latchedHeight {
                latchedHeight = current
            }
        }
    }

    private var compactMeasurementWidth: CGFloat {
        compactEditorWidth
    }

    var body: some View {
        ZStack(alignment: sizing.isTall ? .bottom : .center) {
            editor
                .padding(.leading, sizing.isTall ? Spacing.md : compactLeadingInset)
                .padding(.trailing, sizing.isTall ? Spacing.md : Insets.fieldButton + trailingSlotWidth)
                .padding(.top, sizing.isTall ? Spacing.md : Insets.fieldButton)
                .padding(
                    .bottom,
                    sizing.isTall
                        ? max(tallButtonRow, controlsHeight + Spacing.xxs)
                        : Insets.fieldButton
                )
            HStack(spacing: Spacing.xs) {
                leading
                Spacer(minLength: 0)
                trailing
            }
            .padding(.horizontal, Insets.fieldButton)
            .padding(.vertical, sizing.isTall ? Insets.fieldButton : 0)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                if newHeight > 0, abs(controlsHeight - newHeight) > 0.2 {
                    controlsHeight = newHeight
                }
            }
        }
        .frame(minHeight: GeometryTokens.bottomFieldHeight)
        .background(style.surface(fieldFill).color, in: TokenShape(spec: .field()))
        .overlay {
            if showsEdge {
                TokenShape(spec: .field())
                    .stroke(style.line.color, lineWidth: style.hairlineWidth)
            }
        }
        .appFieldFocusRing(isFocused: isFocused, shape: .field)
        .contentShape(TokenShape(spec: .field()))
        .background {
            VStack(spacing: 0) {
                Text("Ag")
                    .font(TypeStyle.body)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { newHeight in
                        if newHeight > 0, abs(lineHeight - newHeight) > 0.2 {
                            lineHeight = newHeight
                            updateSizing()
                        }
                    }
                Text(text)
                    .font(TypeStyle.body)
                    .frame(width: compactMeasurementWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { newHeight in
                        if abs(compactTextHeight - newHeight) > 0.2 {
                            compactTextHeight = newHeight
                            updateSizing()
                        }
                    }
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            fieldWidth = newWidth
            updateSizing()
        }
        .onAppear {
            updateSizing()
        }
        .onChange(of: text) { _, _ in
            updateSizing()
        }
        .onChange(of: hasAttachments) { _, _ in
            updateSizing()
        }
        .onChange(of: dynamicTypeSize) { _, _ in
            updateSizing()
        }
        .onChange(of: lineHeight) { _, _ in
            updateSizing()
        }
        .onChange(of: editorHeight) { _, _ in
            updateSizing()
        }
    }

    @ViewBuilder
    private var leading: some View {
        switch variant {
        case .message:
            if let onAdd {
                RoundAction(
                    symbol: .create,
                    label: "Add",
                    surface: actionSurface,
                    action: onAdd
                )
            }
        case .task:
            EmptyView()
        case .search:
            Icon(
                symbol: .search,
                size: GeometryTokens.roundIcon,
                scalesWithText: false
            )
            .foregroundStyle(style.quiet.color)
                .frame(
                    width: GeometryTokens.roundButtonVisible,
                    height: GeometryTokens.roundButtonVisible
                )
        }
    }

    private var editor: some View {
        ZStack(alignment: dynamicTypeSize.isAccessibilitySize ? .topLeading : .leading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.quiet.color)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            NativeTextEditor(
                text: $text,
                selection: $selection,
                isFocused: $isFocused,
                measuredHeight: $editorHeight,
                maxHeight: maxContentHeight,
                accessibilityLabel: placeholder,
                onSubmit: submitAction
            )
            .frame(height: contentHeight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var trailing: some View {
        switch variant {
        case .message:
            if isStopping {
                WorkRing()
                    .frame(
                        width: GeometryTokens.roundButtonTouch,
                        height: GeometryTokens.roundButtonTouch
                    )
                    .accessibilityLabel("Stopping")
            } else if isBusy {
                FieldAction(
                    symbol: .stop,
                    label: "Stop answer",
                    action: onStop
                )
            } else {
                FieldAction(
                    symbol: .send,
                    label: "Send",
                    isEnabled: canSend,
                    action: onSend
                )
            }
        case .task:
            TextAction(
                title: "Create",
                isEnabled: !trimmedIsEmpty,
                action: onCreate
            )
        case .search:
            if !text.isEmpty {
                TextAction(
                    title: "Clear",
                    action: onClear
                )
            }
        }
    }
}
