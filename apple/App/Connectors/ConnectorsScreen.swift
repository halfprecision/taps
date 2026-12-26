import Foundation
import TapsCore
import SwiftUI

struct ConnectorsScreen: View {
    @Binding var searchText: String
    let maxColumnWidth: CGFloat
    let twoColumns: Bool
    let fromBottomCard: Bool
    let showsSearchField: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedCategory: ConnectorInfo.Category?
    @State private var selectedConnector: ConnectorInfo?

    private var categoryOptions: [ConnectorInfo.Category?] {
        [nil] + ConnectorInfo.Category.allCases.map { Optional($0) }
    }

    private var results: [ConnectorInfo] {
        ConnectorCatalog.search(searchText, category: selectedCategory)
    }

    var body: some View {
        ZStack {
            content
            if let connector = selectedConnector {
                cardOverlay(for: connector)
                    .transition(fromBottomCard ? AnyTransition.move(edge: .bottom) : AnyTransition.opacity)
            }
        }
        .onKeyPress(.escape) {
            if selectedConnector != nil {
                closeCard()
                return .handled
            }
            return .ignored
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                FilterPills(options: categoryOptions, selection: $selectedCategory) { option in
                    option?.title ?? "All"
                }
                Text("Planned")
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text("Taps can't connect to these services yet.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                if results.isEmpty {
                    if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Nothing found for “\(searchText)”.")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .padding(.vertical, 16)
                    }
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                        ForEach(results) { info in
                            Button {
                                withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                                    selectedConnector = info
                                }
                            } label: {
                                ConnectorRow(info: info)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(maxWidth: maxColumnWidth, alignment: .leading)
            .padding(.horizontal, Metrics.textMargin)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 8) {
            if showsSearchField {
                ConnectorSearchField(text: $searchText)
                    .padding(.horizontal, Metrics.controlMargin)
                    .padding(.bottom, 8)
            }
        }
    }

    private var columns: [GridItem] {
        if twoColumns {
            return [
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12),
            ]
        }
        return [GridItem(.flexible())]
    }

    @ViewBuilder
    private func cardOverlay(for info: ConnectorInfo) -> some View {
        ZStack {
            Palette.background.color
                .opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture {
                    closeCard()
                }
                .accessibilityHidden(true)
            if fromBottomCard {
                VStack {
                    Spacer(minLength: 0)
                    ConnectorCard(info: info, onClose: closeCard)
                        .padding(.horizontal, Metrics.cardInset)
                        .padding(.bottom, Metrics.cardInset)
                }
            } else {
                ConnectorCard(info: info, onClose: closeCard)
                    .frame(maxWidth: Metrics.connectCardWidth)
                    .padding(.horizontal, Metrics.textMargin)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
    }

    private func closeCard() {
        withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
            selectedConnector = nil
        }
    }
}

private struct ConnectorRow: View {
    let info: ConnectorInfo
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    ConnectorLogoTile(imageName: info.imageName)
                    texts
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    ConnectorLogoTile(imageName: info.imageName)
                    texts
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Palette.surface.color,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .contentShape(Rectangle())
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(info.name)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
            Text(info.summary)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ConnectorCard: View {
    let info: ConnectorInfo
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            ConnectorLogoTile(
                imageName: info.imageName,
                size: 64,
                imageSize: 38,
                cornerRadius: 16
            )
            Text(info.name)
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(info.summary)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("Connecting isn't available yet.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textHint.color)
                .multilineTextAlignment(.center)
            Button(action: onClose) {
                Text("Close")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(minWidth: 128, minHeight: Metrics.roundButton)
                    .background(Palette.selection.color, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: Metrics.cardHeight, alignment: .center)
        .background(
            Palette.surfaceRaised.color,
            in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
        )
        .contentShape(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
        )
    }
}
