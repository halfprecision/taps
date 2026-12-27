import TapsCore
import SwiftUI

struct TabBar: View {
    let navigation: NavigationModel
    let hasPendingDecision: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag: TabBarDrag?
    @GestureState private var isTouching = false
    @State private var isMovingRight = true
    @State private var selectionHapticCount = 0

    var body: some View {
        let currentSection = navigation.section
        ZStack(alignment: .top) {
            GeometryReader { geo in
                let barGeometry = TabBarGeometry(width: geo.size.width)
                let activeX = drag?.center ?? barGeometry.centerX(for: currentSection)
                let leading = activeX - Metrics.tabPillWidth / 2
                let trailing = geo.size.width - activeX - Metrics.tabPillWidth / 2
                let leadingAnimation: Animation? = drag != nil
                    ? Motion.pillFollow.animation(reduceMotion: reduceMotion)
                    : (isMovingRight ? Motion.pillTrailingEdge : Motion.pillLeadingEdge)
                        .animation(reduceMotion: reduceMotion)
                let trailingAnimation: Animation? = drag != nil
                    ? Motion.pillFollow.animation(reduceMotion: reduceMotion)
                    : (isMovingRight ? Motion.pillLeadingEdge : Motion.pillTrailingEdge)
                        .animation(reduceMotion: reduceMotion)
                let highlighted = drag?.hovered ?? navigation.section
                ZStack(alignment: .topLeading) {
                    Capsule()
                        .fill(Palette.selection.color)
                        .frame(height: Metrics.tabPillHeight)
                        .padding(.leading, leading)
                        .animation(leadingAnimation, value: leading)
                        .padding(.trailing, trailing)
                        .animation(trailingAnimation, value: trailing)
                        .frame(
                            width: geo.size.width,
                            height: Metrics.tabPillHeight,
                            alignment: .topLeading
                        )
                        .allowsHitTesting(false)
                    ForEach(AppSection.allCases) { section in
                        tabButton(
                            section,
                            barGeometry: barGeometry,
                            highlighted: highlighted == section
                        )
                    }
                }
                .frame(width: geo.size.width, height: Metrics.tabPillHeight)
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 5, coordinateSpace: .local)
                        .updating($isTouching) { _, touching, _ in
                            touching = true
                        }
                        .onChanged { value in
                            if drag == nil {
                                drag = TabBarDrag(
                                    geometry: barGeometry,
                                    section: navigation.section,
                                    startX: value.startLocation.x
                                )
                            }
                            drag?.move(to: value.location.x)
                            if let currentDrag = drag {
                                navigation.scrubTab(
                                    progress: currentDrag.progress,
                                    hovered: currentDrag.hovered
                                )
                            }
                        }
                        .onEnded { value in
                            var finished = drag ?? TabBarDrag(
                                geometry: barGeometry,
                                section: navigation.section,
                                startX: value.startLocation.x
                            )
                            finished.move(to: value.location.x)
                            let target = finished.hovered
                            if drag?.hovered != target && target != navigation.section {
                                selectionHapticCount += 1
                            }
                            isMovingRight = barGeometry.centerX(for: target) > finished.center
                            drag = nil
                            navigation.endTabScrub(target: target)
                        }
                )
            }
            .frame(height: Metrics.tabPillHeight)
            if let shown = navigation.visibleTabLabel {
                GeometryReader { geo in
                    let barGeometry = TabBarGeometry(width: geo.size.width)
                    let labelX = drag?.center ?? barGeometry.centerX(for: shown)
                    TabLabel(title: shown.title)
                        .position(x: labelX, y: -18)
                }
                .frame(height: Metrics.tabPillHeight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .frame(height: Metrics.tabPillHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
        .onChange(of: isTouching) { _, touching in
            if !touching, drag != nil {
                drag = nil
                navigation.endTabScrub(target: nil)
            }
        }
        .onDisappear {
            if drag != nil || navigation.isScrubbingTabs {
                drag = nil
                navigation.endTabScrub(target: nil)
            }
        }
        .sensoryFeedback(trigger: drag?.hovered) { old, new in
            guard let new, (old ?? currentSection) != new else {
                return nil
            }
            return .selection
        }
        .sensoryFeedback(.selection, trigger: selectionHapticCount)
    }

    private func tabButton(
        _ section: AppSection,
        barGeometry: TabBarGeometry,
        highlighted: Bool
    ) -> some View {
        let selected = navigation.section == section
        let showsDot = section == .tasks && hasPendingDecision
        return Button {
            select(section)
        } label: {
            Image(systemName: sectionSymbolName(for: section, selected: highlighted))
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle((highlighted ? Palette.textPrimary : Palette.textSecondary).color)
                .frame(width: Metrics.tabPillWidth, height: Metrics.tabPillHeight)
                .overlay(alignment: .topTrailing) {
                    if showsDot {
                        Circle()
                            .fill(Palette.attention.color)
                            .frame(width: 7, height: 7)
                            .padding(.top, 10)
                            .padding(.trailing, 24)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: Metrics.tabPillWidth, height: Metrics.tabPillHeight)
        .position(x: barGeometry.centerX(for: section), y: Metrics.tabPillHeight / 2)
        .accessibilityLabel(section.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(showsDot ? "Something needs you" : "")
        .accessibilityShowsLargeContentViewer()
    }

    private func select(_ section: AppSection) {
        if section != navigation.section {
            selectionHapticCount += 1
        }
        isMovingRight = section.index > navigation.section.index
        navigation.select(section)
    }
}

private struct TabLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(TypeToken.tabLabel.font)
            .foregroundStyle(Palette.tabLabelText.color)
            .padding(.horizontal, 14)
            .frame(minHeight: Metrics.tabLabelHeight)
            .background(Palette.tabLabelFill.color, in: Capsule())
    }
}

func sectionSymbolName(for section: AppSection, selected: Bool) -> String {
    let base: String
    switch section {
    case .chat:
        base = "bubble.left"
    case .tasks:
        base = "checkmark.circle"
    case .pages:
        base = "doc.text"
    case .connectors:
        base = "powerplug"
    }
    return selected ? base + ".fill" : base
}
