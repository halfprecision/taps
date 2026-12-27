import Foundation
import TapsCore
import SwiftUI

struct ConnectorsScreen: View {
    @Binding var searchText: String
    let maxColumnWidth: CGFloat
    let twoColumns: Bool
    let showsSearchField: Bool
    @Binding var isAddingConnector: Bool

    @Environment(\.scenePhase) private var scenePhase
    @Environment(ConnectorsModel.self) private var model: ConnectorsModel?
    @State private var selectedCategory: ConnectorInfo.Category?
    @State private var sheet: ConnectorsSheet?
    @State private var addTarget: ConnectorAddModel.Target?

    private enum SectionKind {
        case connected
        case connectable
        case signIn
    }

    private struct ConnectorSection: Identifiable {
        let id: String
        let title: String
        let entries: [ConnectorEntry]
        let kind: SectionKind
    }

    private enum ConnectorsSheet: Identifiable {
        case detail(String)
        case add(ConnectorAddModel.Target?)
        case signIn(ConnectorInfo)

        var id: String {
            switch self {
            case .detail(let id):
                return "detail:" + id
            case .add(let target):
                return "add:" + (target?.identifier ?? "choose")
            case .signIn(let info):
                return "sign-in:" + info.id
            }
        }
    }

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

    private var connectableEntries: [ConnectorEntry] {
        ConnectorDirectory.connectable(
            model?.connectors ?? [],
            search: searchText,
            category: selectedCategory
        )
    }

    private var signInEntries: [ConnectorEntry] {
        ConnectorDirectory.needsSignIn(
            model?.connectors ?? [],
            search: searchText,
            category: selectedCategory
        )
    }

    private var sections: [ConnectorSection] {
        var result: [ConnectorSection] = []
        if !serverEntries.isEmpty {
            result.append(ConnectorSection(
                id: "connected",
                title: "Connected",
                entries: serverEntries,
                kind: .connected
            ))
        }
        if (model?.canManage ?? false) && !connectableEntries.isEmpty {
            result.append(ConnectorSection(
                id: "not-connected",
                title: "Not connected",
                entries: connectableEntries,
                kind: .connectable
            ))
        }
        if !signInEntries.isEmpty {
            result.append(ConnectorSection(
                id: "not-possible",
                title: "Not possible yet",
                entries: signInEntries,
                kind: .signIn
            ))
        }
        return result
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        content
            .onChange(of: isAddingConnector) { _, wantsAdd in
                if wantsAdd {
                    sheet = .add(addTarget)
                } else if case .add = sheet {
                    sheet = nil
                }
            }
            .onAppear {
                if isAddingConnector && sheet == nil {
                    sheet = .add(addTarget)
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
            .sheet(item: $sheet, onDismiss: handleSheetDismiss) { item in
                sheetContent(item)
            }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                FilterPills(options: categoryOptions, selection: $selectedCategory) { option in
                    option?.title ?? "All"
                }
                if let loadProblem = model?.loadProblem {
                    Text(loadProblem)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
                if let problem = model?.problem {
                    Text(problem)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if sections.isEmpty {
                    if !trimmedSearch.isEmpty {
                        Text("Nothing found for “\(searchText)”.")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .padding(.vertical, 16)
                    }
                } else {
                    sectionList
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

    @ViewBuilder
    private var sectionList: some View {
        if twoColumns {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 16, alignment: .top),
                    GridItem(.flexible(), spacing: 16, alignment: .top),
                ],
                alignment: .leading,
                spacing: 18
            ) {
                ForEach(sections) { section in
                    sectionView(section)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(sections) { section in
                    sectionView(section)
                }
            }
        }
    }

    private func sectionView(_ section: ConnectorSection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(section.title)
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                SeparatedRows(section.entries) { entry in
                    row(entry, kind: section.kind)
                }
            }
            .padding(.horizontal, 16)
            .background(
                Palette.surface.color,
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
        }
    }

    private func row(_ entry: ConnectorEntry, kind: SectionKind) -> some View {
        Button {
            dismissKeyboard()
            open(entry, kind: kind)
        } label: {
            HStack(spacing: 12) {
                ConnectorLogoTile(
                    imageName: entry.imageName,
                    name: entry.name,
                    size: 44,
                    imageSize: 26,
                    cornerRadius: 12
                )
                .opacity(entry.isDimmed ? 0.45 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .multilineTextAlignment(.leading)
                    Text(entry.summary)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(
                            (entry.isAttention ? Palette.attention : Palette.textSecondary).color
                        )
                        .lineLimit(1)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.textHint.color)
            }
            .padding(.vertical, 8)
            .frame(minHeight: 64, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func open(_ entry: ConnectorEntry, kind: SectionKind) {
        switch kind {
        case .connected:
            guard entry.id.hasPrefix("server:") else {
                return
            }
            let connectorID = String(entry.id.dropFirst("server:".count))
            sheet = .detail(connectorID)
        case .connectable:
            guard entry.id.hasPrefix("planned:") else {
                return
            }
            let infoID = String(entry.id.dropFirst("planned:".count))
            guard let preset = ConnectorService.preset(id: infoID) else {
                return
            }
            addTarget = .preset(preset)
            sheet = .add(.preset(preset))
        case .signIn:
            guard entry.id.hasPrefix("planned:") else {
                return
            }
            let infoID = String(entry.id.dropFirst("planned:".count))
            guard let info = ConnectorCatalog.all.first(where: { $0.id == infoID }) else {
                return
            }
            sheet = .signIn(info)
        }
    }

    @ViewBuilder
    private func sheetContent(_ item: ConnectorsSheet) -> some View {
        switch item {
        case .detail(let connectorID):
            if let model {
                ConnectorDetailView(
                    manager: model,
                    connectorID: connectorID,
                    onClose: {
                        sheet = nil
                    }
                )
            } else {
                Color.clear
            }
        case .add(let target):
            if let model {
                ConnectorAddFlow(
                    manager: model,
                    initialTarget: target,
                    onClose: {
                        sheet = nil
                    }
                )
            } else {
                Color.clear
            }
        case .signIn(let info):
            SignInNeededSheet(
                info: info,
                onClose: {
                    sheet = nil
                }
            )
        }
    }

    private func handleSheetDismiss() {
        addTarget = nil
        model?.clearProblem()
        if isAddingConnector {
            isAddingConnector = false
        }
    }
}
