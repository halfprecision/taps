import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct ConnectorMark: View {
    let id: String
    var size: CGFloat = GeometryTokens.rowLogoSize

    @Environment(\.style) private var style

    private var variant: Int {
        let total = id.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return abs(total) % 4
    }

    private var strokeWidth: CGFloat {
        max(1, size * 0.055)
    }

    private var markSize: CGFloat {
        size * 0.5
    }

    var body: some View {
        ZStack {
            TokenShape(spec: .logo())
                .fill(style.logoBackground.color)
            TokenShape(spec: .logo())
                .stroke(style.line.color, lineWidth: style.hairlineWidth)
            mark
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var mark: some View {
        switch variant {
        case 0:
            ZStack {
                Circle()
                    .stroke(style.logoInk.color, lineWidth: strokeWidth)
                Circle()
                    .fill(style.logoQuiet.color)
                    .frame(width: markSize * 0.36, height: markSize * 0.36)
            }
            .frame(width: markSize, height: markSize)
        case 1:
            VStack(spacing: markSize * 0.16) {
                TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
                    .fill(style.logoInk.color)
                    .frame(width: markSize, height: markSize * 0.26)
                TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
                    .fill(style.logoQuiet.color)
                    .frame(width: markSize * 0.66, height: markSize * 0.26)
            }
        case 2:
            ZStack {
                TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
                    .stroke(style.logoInk.color, lineWidth: strokeWidth)
                    .frame(width: markSize * 0.72, height: markSize * 0.72)
                    .rotationEffect(.degrees(45))
                Circle()
                    .fill(style.logoQuiet.color)
                    .frame(width: markSize * 0.3, height: markSize * 0.3)
            }
            .frame(width: markSize, height: markSize)
        default:
            HStack(spacing: markSize * 0.12) {
                Circle()
                    .fill(style.logoInk.color)
                    .frame(width: markSize * 0.42, height: markSize * 0.42)
                TokenShape(spec: ContinuousShapeSpec(radius: Radius.row))
                    .stroke(style.logoQuiet.color, lineWidth: strokeWidth)
                    .frame(width: markSize * 0.42, height: markSize * 0.7)
            }
        }
    }
}

struct ConnectorsScreen: View {
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var searchText = ""
    @State private var isSearchFocused = false
    @State private var isNotPossibleExpanded = false
    @State private var localProblem: String?
    @State private var lastLoadedAt: Date?

    private var model: ConnectorsModel {
        workspace.connectors
    }

    private var library: ConnectorLibrary {
        ConnectorRules.organize(
            connectors: model.connectors,
            offers: workspace.connectorOffers(),
            query: searchText
        )
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var surface: InterfaceSurface {
        placeNavigation.surface
    }

    private var background: InterfaceSurface {
        surface == .plane ? .plane : .canvas
    }

    var body: some View {
        GeometryReader { proxy in
            ScreenFrame(
                title: "Connectors",
                surface: surface,
                leading: AnyView(leadingControl),
                trailing: AnyView(addButton)
            ) {
                VStack(spacing: 0) {
                    content
                    bottomSearch(availableHeight: max(160, proxy.size.height - 160))
                }
                .background(style.surface(background).color)
            }
        }
        .task(id: "connectors-load") {
            await loadIfNeeded()
        }
    }

    @MainActor
    private func loadIfNeeded() async {
        if model.listing == nil && !model.isLoading {
            await model.load()
            if model.listing != nil, model.loadProblem == nil {
                lastLoadedAt = Date()
            }
        }
    }

    @ViewBuilder
    private var leadingControl: some View {
        if placeNavigation.canPop {
            RoundAction(
                symbol: .back,
                label: "Back",
                surface: placeNavigation.actionSurface
            ) {
                placeNavigation.pop()
            }
        } else if placeNavigation.presentation == .sheet {
            RoundAction(
                symbol: .close,
                label: "Close",
                surface: placeNavigation.actionSurface
            ) {
                placeNavigation.close()
            }
        }
    }

    private var addButton: some View {
        RoundAction(
            symbol: .create,
            label: "Add connector",
            surface: placeNavigation.actionSurface
        ) {
            localProblem = nil
            model.clearProblem()
            placeNavigation.push(.connectorAdd(presetId: nil))
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.listing == nil && model.loadProblem == nil {
            VStack {
                DelayedWorkRing()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 80)
        } else if model.listing == nil, let problem = model.loadProblem {
            VStack(spacing: 0) {
                loadNotice(problem)
                if !library.isEmpty {
                    connectorList
                } else if !trimmedSearch.isEmpty {
                    noResultsView
                }
            }
        } else {
            VStack(spacing: 0) {
                if let problem = model.loadProblem {
                    loadNotice(problem)
                }
                if let problem = localProblem ?? model.problem {
                    Text(ConnectionCopy.message(text: problem))
                        .font(TypeStyle.second)
                        .foregroundStyle(style.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Error: \(ConnectionCopy.message(text: problem))")
                        .padding(.horizontal, GeometryTokens.textEdge)
                        .padding(.vertical, Spacing.xs)
                        .readingColumn()
                }
                if library.isEmpty {
                    noResultsView
                } else {
                    connectorList
                }
            }
        }
    }

    @ViewBuilder
    private func loadNotice(_ problem: String) -> some View {
        if ConnectionCopy.isUnreachable(text: problem) {
            StateNote(kind: .offline, retry: reload)
        } else if model.listing != nil {
            StateNote(
                kind: .inline(
                    message: "Can't update.",
                    lastChecked: lastLoadedAt.map(ConnectionCopy.timeText)
                ),
                retry: reload
            )
        } else {
            StateNote(
                kind: .inline(
                    message: ConnectionCopy.message(text: problem),
                    lastChecked: nil
                ),
                retry: reload
            )
        }
    }

    private var noResultsView: some View {
        Text("Nothing found for “\(trimmedSearch)”.")
            .font(TypeStyle.heading)
            .foregroundStyle(style.ink.color)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: GeometryTokens.readingMaxWidth)
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.top, 80)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var connectorList: some View {
        List {
            if !library.attention.isEmpty {
                waitingHeader
                ForEach(library.attention) { connector in
                    connectorRow(connector, attention: true)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(rowBackground)
                }
            }
            if !library.connected.isEmpty {
                groupHeader("Connected")
                ForEach(library.connected) { connector in
                    connectorRow(connector, attention: false)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(rowBackground)
                }
            }
            if !library.available.isEmpty {
                groupHeader("Available")
                ForEach(library.available) { offer in
                    offerRow(offer)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(rowBackground)
                }
            }
            if !library.notPossible.isEmpty {
                notPossibleRow
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(rowBackground)
                if isNotPossibleExpanded {
                    ForEach(library.notPossible) { offer in
                        notPossibleDetailRow(offer)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(rowBackground)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(style.surface(background).color)
    }

    private var rowBackground: Color {
        style.surface(background).color
    }

    private var waitingHeader: some View {
        Text("Needs attention")
            .font(TypeStyle.label)
            .foregroundStyle(style.waiting.color)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, GeometryTokens.groupLabelTop)
            .padding(.bottom, GeometryTokens.groupLabelBottom)
            .padding(.horizontal, GeometryTokens.textEdge)
            .accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(rowBackground)
    }

    private func groupHeader(_ title: String) -> some View {
        GroupLabel(title: title)
            .padding(.horizontal, GeometryTokens.textEdge)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(rowBackground)
    }

    private func connectorRow(
        _ connector: Connector,
        attention: Bool
    ) -> some View {
        let problem = connector.status == .error
        return BrowseRow(
            twoLines: true,
            action: {
                localProblem = nil
                model.clearProblem()
                placeNavigation.push(.connector(id: connector.id))
            }
        ) {
            HStack(alignment: .center, spacing: GeometryTokens.iconToText) {
                ConnectorMark(id: connector.id)
                VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                    Text(connector.displayName)
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                    Text(ConnectorRules.statusText(for: connector))
                        .font(TypeStyle.second)
                        .foregroundStyle(problem ? style.danger.color : style.quiet.color)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: Spacing.xs)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.xs)
            .frame(
                maxWidth: .infinity,
                minHeight: GeometryTokens.rowTwoLines,
                alignment: .center
            )
            .readingColumn()
        }
        .accessibilityElement(children: .combine)
    }

    private func offerRow(_ offer: ConnectorOffer) -> some View {
        BrowseRow(
            twoLines: true,
            action: {
                localProblem = nil
                model.clearProblem()
                placeNavigation.push(.connectorAdd(presetId: offer.id))
            }
        ) {
            HStack(alignment: .center, spacing: GeometryTokens.iconToText) {
                ConnectorMark(id: offer.id)
                VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                    Text(offer.name)
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                    Text(offer.summary)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: Spacing.xs)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.xs)
            .frame(
                maxWidth: .infinity,
                minHeight: GeometryTokens.rowTwoLines,
                alignment: .center
            )
            .readingColumn()
        }
        .accessibilityElement(children: .combine)
    }

    private var notPossibleRow: some View {
        Button {
            isNotPossibleExpanded.toggle()
        } label: {
            HStack(alignment: .center, spacing: GeometryTokens.iconToText) {
                VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                    Text("Not possible yet")
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                    Text(notPossibleSummary)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: Spacing.xs)
                DisclosureChevron(isExpanded: isNotPossibleExpanded)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.xs)
            .frame(
                maxWidth: .infinity,
                minHeight: GeometryTokens.rowTwoLines,
                alignment: .center
            )
            .contentShape(Rectangle())
            .readingColumn()
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .accessibilityLabel("Not possible yet, \(notPossibleSummary)")
        .accessibilityValue(isNotPossibleExpanded ? "Expanded" : "Collapsed")
    }

    private var notPossibleSummary: String {
        let count = library.notPossible.count
        let noun = count == 1 ? "service needs" : "services need"
        return "\(count) \(noun) a sign-in page"
    }

    private func notPossibleDetailRow(_ offer: ConnectorOffer) -> some View {
        Button {
            localProblem = nil
            placeNavigation.push(.connectorAdd(presetId: offer.id))
        } label: {
            HStack(alignment: .top, spacing: GeometryTokens.iconToText) {
                ConnectorMark(id: offer.id)
                    .opacity(0.65)
                VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                    Text(offer.name)
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                    Text(offer.summary)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(offer.note)
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Spacing.xs)
            }
            .padding(.horizontal, GeometryTokens.textEdge)
            .padding(.vertical, Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .readingColumn()
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .accessibilityElement(children: .combine)
    }

    private func bottomSearch(availableHeight: CGFloat) -> some View {
        BottomField(
            text: $searchText,
            variant: .search(placeholder: "Search connectors"),
            isFocused: $isSearchFocused,
            surface: surface,
            availableHeight: availableHeight,
            onClear: {
                searchText = ""
            }
        )
        .padding(.horizontal, GeometryTokens.containerEdge)
        .padding(.bottom, Spacing.xs)
        .padding(.top, Spacing.xs)
    }

    private func reload() {
        localProblem = nil
        model.clearProblem()
        Task { @MainActor in
            await model.load()
            if model.listing != nil, model.loadProblem == nil {
                lastLoadedAt = Date()
            }
        }
    }
}
