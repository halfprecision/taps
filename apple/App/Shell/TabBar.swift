import TapsCore
import SwiftUI

struct TabBar: View {
    let navigation: NavigationModel
    let hasPendingDecision: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragX: CGFloat?
    @State private var lastDragX: CGFloat = 0
    @State private var isMovingRight = true

    var body: some View {
        ZStack(alignment: .top) {
            GeometryReader { geo in
                let barGeometry = TabBarGeometry(width: geo.size.width)
                let activeX = dragX ?? barGeometry.centerX(for: navigation.section)
                let leading = max(0, activeX - Metrics.tabPillWidth / 2)
                let trailing = max(0, geo.size.width - activeX - Metrics.tabPillWidth / 2)
                let leadingAnimation: Animation? = dragX != nil
                    ? nil
                    : (isMovingRight ? Motion.pillTrailingEdge : Motion.pillLeadingEdge)
                        .animation(reduceMotion: reduceMotion)
                let trailingAnimation: Animation? = dragX != nil
                    ? nil
                    : (isMovingRight ? Motion.pillLeadingEdge : Motion.pillTrailingEdge)
                        .animation(reduceMotion: reduceMotion)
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
                        tabButton(section, barGeometry: barGeometry)
                    }
                }
                .frame(width: geo.size.width, height: Metrics.tabPillHeight)
                .contentShape(Rectangle())
                .simultaneousGesture(
                    DragGesture(minimumDistance: 5, coordinateSpace: .local)
                        .onChanged { value in
                            let x = min(max(0, value.location.x), geo.size.width)
                            if dragX == nil {
                                lastDragX = barGeometry.centerX(for: navigation.section)
                            }
                            if x > lastDragX {
                                isMovingRight = true
                            } else if x < lastDragX {
                                isMovingRight = false
                            }
                            lastDragX = x
                            dragX = x
                        }
                        .onEnded { value in
                            let x = min(max(0, value.location.x), geo.size.width)
                            let target = barGeometry.nearestSection(to: x)
                            if target != navigation.section {
                                isMovingRight = index(of: target) > index(of: navigation.section)
                                navigation.select(target)
                            }
                            dragX = nil
                        }
                )
            }
            .frame(height: Metrics.tabPillHeight)
            if let shown = navigation.shownTabLabel {
                GeometryReader { geo in
                    let barGeometry = TabBarGeometry(width: geo.size.width)
                    TabLabel(title: shown.title)
                        .position(x: barGeometry.centerX(for: shown), y: -18)
                }
                .frame(height: Metrics.tabPillHeight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .frame(height: Metrics.tabPillHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }

    private func tabButton(_ section: AppSection, barGeometry: TabBarGeometry) -> some View {
        let selected = navigation.section == section
        let showsDot = section == .tasks && hasPendingDecision
        return Button {
            select(section)
        } label: {
            Image(systemName: sectionSymbolName(for: section, selected: selected))
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle((selected ? Palette.textPrimary : Palette.textSecondary).color)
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
        isMovingRight = index(of: section) > index(of: navigation.section)
        navigation.select(section)
    }

    private func index(of section: AppSection) -> Int {
        AppSection.allCases.firstIndex(of: section) ?? 0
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
