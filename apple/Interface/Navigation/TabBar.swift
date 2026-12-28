import SwiftUI

struct TabBar: View {
    let selected: RootTab
    let highlighted: RootTab
    let pendingQuestionCount: Int
    let barWidth: CGFloat
    let center: CGFloat
    let onTap: (RootTab) -> Void
    let onDragBegan: (CGFloat, Date) -> Void
    let onDragChanged: (CGFloat, CGFloat, Date) -> Void
    let onDragEnded: (CGFloat, CGFloat, Date) -> Void
    let onDragCancelled: () -> Void

    @Environment(\.style) private var style
    @Environment(\.layoutDirection) private var layoutDirection
    @GestureState private var isTouching = false
    @State private var isDragging = false
    @State private var lastSample: (x: CGFloat, time: Date)?

    init(
        selected: RootTab,
        highlighted: RootTab,
        pendingQuestionCount: Int,
        barWidth: CGFloat,
        center: CGFloat,
        onTap: @escaping (RootTab) -> Void,
        onDragBegan: @escaping (CGFloat, Date) -> Void,
        onDragChanged: @escaping (CGFloat, CGFloat, Date) -> Void,
        onDragEnded: @escaping (CGFloat, CGFloat, Date) -> Void,
        onDragCancelled: @escaping () -> Void
    ) {
        self.selected = selected
        self.highlighted = highlighted
        self.pendingQuestionCount = pendingQuestionCount
        self.barWidth = barWidth
        self.center = center
        self.onTap = onTap
        self.onDragBegan = onDragBegan
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        self.onDragCancelled = onDragCancelled
    }

    private var width: CGFloat {
        max(0, barWidth)
    }

    private var cellWidth: CGFloat {
        width / CGFloat(RootTab.allCases.count)
    }

    private var pillWidth: CGFloat {
        max(0, cellWidth - Insets.tabSelection * 2)
    }

    private var pillHeight: CGFloat {
        GeometryTokens.tabBarHeight - Insets.tabSelection * 2
    }

    private func label(for tab: RootTab) -> String {
        if tab == .tasks && pendingQuestionCount > 0 {
            let unit = pendingQuestionCount == 1 ? "question" : "questions"
            return "Tasks, \(pendingQuestionCount) \(unit)"
        }
        return tab.title
    }

    private var isRightToLeft: Bool {
        layoutDirection == .rightToLeft
    }

    private func logicalX(_ x: CGFloat) -> CGFloat {
        isRightToLeft ? width - x : x
    }

    private func velocity(at x: CGFloat, time: Date) -> CGFloat {
        guard let last = lastSample else {
            return 0
        }
        let dt = time.timeIntervalSince(last.time)
        guard dt > 0.001 else {
            return 0
        }
        return (x - last.x) / CGFloat(dt)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Capsule()
                .fill(style.field.color)
            Capsule()
                .fill(style.selected.color)
                .frame(width: pillWidth, height: pillHeight)
                .offset(
                    x: isRightToLeft
                        ? width - center - pillWidth / 2
                        : center - pillWidth / 2,
                    y: Insets.tabSelection
                )
                .allowsHitTesting(false)
            HStack(spacing: 0) {
                ForEach(RootTab.allCases) { tab in
                    tabButton(tab: tab)
                }
            }
        }
        .frame(width: width, height: GeometryTokens.tabBarHeight)
        .contentShape(Capsule())
        .highPriorityGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .local)
                .updating($isTouching) { _, touching, _ in
                    touching = true
                }
                .onChanged { value in
                    let x = logicalX(value.location.x)
                    let time = value.time
                    let currentVelocity = velocity(at: x, time: time)
                    if !isDragging {
                        isDragging = true
                        lastSample = (logicalX(value.startLocation.x), time)
                        onDragBegan(logicalX(value.startLocation.x), time)
                    }
                    lastSample = (x, time)
                    onDragChanged(x, currentVelocity, time)
                }
                .onEnded { value in
                    let x = logicalX(value.location.x)
                    let time = value.time
                    let currentVelocity = velocity(at: x, time: time)
                    if isDragging {
                        isDragging = false
                        lastSample = nil
                        onDragEnded(x, currentVelocity, time)
                    }
                }
        )
        .onChange(of: isTouching) { _, touching in
            if !touching && isDragging {
                isDragging = false
                lastSample = nil
                onDragCancelled()
            }
        }
        .onDisappear {
            if isDragging {
                isDragging = false
                lastSample = nil
                onDragCancelled()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabs")
        .accessibilityAddTraits(.isTabBar)
    }

    private func tabButton(tab: RootTab) -> some View {
        let isSelected = selected == tab
        let isHighlighted = highlighted == tab
        let index = TabSlide.index(of: tab)
        return Button {
            onTap(tab)
        } label: {
            HStack(spacing: GeometryTokens.tabIconGap) {
                ZStack(alignment: .topTrailing) {
                    Icon(
                        symbol: symbol(for: tab),
                        size: GeometryTokens.tabIcon,
                        weight: .semibold,
                        scalesWithText: false,
                        filled: isHighlighted
                    )
                    if tab == .tasks && pendingQuestionCount > 0 {
                        Circle()
                            .fill(style.waiting.color)
                            .frame(
                                width: GeometryTokens.tabDot,
                                height: GeometryTokens.tabDot
                            )
                            .offset(x: 4, y: -3)
                    }
                }
                Text(tab.title)
                    .font(TypeStyle.tab)
                    .foregroundStyle(
                        (isHighlighted ? style.ink : style.quiet).color
                    )
            }
            .frame(
                width: cellWidth,
                height: GeometryTokens.tabBarHeight
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .accessibilityLabel(label(for: tab))
        .accessibilityValue("\(index + 1) of \(RootTab.allCases.count)")
        .accessibilityAddTraits(
            isSelected ? [.isButton, .isSelected] : .isButton
        )
        .accessibilityShowsLargeContentViewer()
    }

    private func symbol(for tab: RootTab) -> IconSymbol {
        switch tab {
        case .chat:
            return .chat
        case .tasks:
            return .tasks
        case .pages:
            return .pages
        }
    }
}
