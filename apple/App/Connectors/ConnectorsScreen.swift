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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ConnectorsModel.self) private var model: ConnectorsModel?
    @State private var selectedCategory: ConnectorInfo.Category?
    @State private var selectedEntryID: String?

    private var categoryOptions: [ConnectorInfo.Category?] {
        [nil] + ConnectorInfo.Category.allCases.map { Optional($0) }
    }

    private var serverEntries: [ConnectorEntry] {
        ConnectorDirectory.server(
            model?.connectors ?? [],
            search: searchText,
            category: selectedCategory
        )
    }

    private var plannedEntries: [ConnectorEntry] {
        ConnectorDirectory.planned(
            model?.connectors ?? [],
            search: searchText,
            category: selectedCategory
        )
    }

    private var showsPlannedPart: Bool {
        !plannedEntries.isEmpty || serverEntries.isEmpty
    }

    private var selectedEntry: ConnectorEntry? {
        guard let selectedEntryID else {
            return nil
        }
        return ConnectorDirectory.entry(
            id: selectedEntryID,
            connectors: model?.connectors ?? []
        )
    }

    var body: some View {
        ZStack {
            content
            if let entry = selectedEntry {
                cardOverlay(for: entry)
                    .transition(fromBottomCard ? AnyTransition.move(edge: .bottom) : AnyTransition.opacity)
            }
        }
        .onKeyPress(.escape) {
            if selectedEntry != nil {
                closeCard()
                return .handled
            }
            return .ignored
        }
        .onChange(of: selectedEntry == nil) { _, isGone in
            // A connector that left the list must not reopen its card when it returns.
            if isGone {
                selectedEntryID = nil
            }
        }
        .task(id: model.map { ObjectIdentifier($0) }) {
            await model?.load()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task {
                    await model?.load()
                }
            }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                FilterPills(options: categoryOptions, selection: $selectedCategory) { option in
                    option?.title ?? "All"
                }
                if !serverEntries.isEmpty {
                    Text("On your server")
                        .font(TypeToken.sectionTitle.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                    grid(serverEntries)
                }
                if let loadProblem = model?.loadProblem {
                    Text(loadProblem)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
                if showsPlannedPart {
                    Text("Planned")
                        .font(TypeToken.sectionTitle.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                    Text("You can't connect these from the app yet.")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                    if plannedEntries.isEmpty {
                        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("Nothing found for “\(searchText)”.")
                                .font(TypeToken.body.font)
                                .foregroundStyle(Palette.textSecondary.color)
                                .padding(.vertical, 16)
                        }
                    } else {
                        grid(plannedEntries)
                    }
                }
            }
            .frame(maxWidth: maxColumnWidth, alignment: .leading)
            .padding(.horizontal, Metrics.textMargin)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .dismissesKeyboard()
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
    private func grid(_ entries: [ConnectorEntry]) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(entries) { entry in
                Button {
                    dismissKeyboard()
                    withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                        selectedEntryID = entry.id
                    }
                } label: {
                    ConnectorRow(entry: entry)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func cardOverlay(for entry: ConnectorEntry) -> some View {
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
                    ConnectorCard(entry: entry, onClose: closeCard)
                        .padding(.horizontal, Metrics.cardInset)
                        .padding(.bottom, Metrics.cardInset)
                }
            } else {
                ConnectorCard(entry: entry, onClose: closeCard)
                    .frame(maxWidth: Metrics.connectCardWidth)
                    .padding(.horizontal, Metrics.textMargin)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
    }

    private func closeCard() {
        withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
            selectedEntryID = nil
        }
    }
}

private struct ConnectorRow: View {
    let entry: ConnectorEntry
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    ConnectorLogoTile(imageName: entry.imageName)
                    texts
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    ConnectorLogoTile(imageName: entry.imageName)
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
            Text(entry.name)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
            Text(entry.summary)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ConnectorCard: View {
    let entry: ConnectorEntry
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            ConnectorLogoTile(
                imageName: entry.imageName,
                size: 64,
                imageSize: 38,
                cornerRadius: 16
            )
            Text(entry.name)
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(entry.summary)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(entry.note)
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
