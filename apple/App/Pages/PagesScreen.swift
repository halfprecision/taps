import Foundation
import TapsCore
import SwiftUI

private enum PageFilter: Hashable, CaseIterable {
    case all
    case plan
    case report
    case tracker

    var title: String {
        switch self {
        case .all:
            return "All"
        case .plan:
            return "Plans"
        case .report:
            return "Reports"
        case .tracker:
            return "Trackers"
        }
    }

    func matches(_ kind: PageDocument.Kind?) -> Bool {
        guard let kind else {
            return self == .all
        }
        switch self {
        case .all:
            return true
        case .plan:
            return kind == .plan
        case .report:
            return kind == .report
        case .tracker:
            return kind == .tracker
        }
    }
}

struct PagesScreen: View {
    let app: AppModel
    let session: SessionModel
    let maxColumnWidth: CGFloat

    @State private var filter: PageFilter = .all

    private var library: PagesModel {
        session.pageLibrary
    }

    var body: some View {
        Group {
            if let openId = app.navigation.openPageId,
               let page = library.document(id: openId) {
                PageReaderView(
                    page: page,
                    problem: library.detail?.id == openId ? nil : library.detailProblem,
                    maxColumnWidth: maxColumnWidth
                ) {
                    app.navigation.openPageId = nil
                }
                .task(id: openId) {
                    await library.loadDetail(id: openId)
                    guard !Task.isCancelled else {
                        return
                    }
                    if library.document(id: openId) == nil,
                       app.navigation.openPageId == openId {
                        app.navigation.openPageId = nil
                    }
                }
            } else if library.items.isEmpty {
                if let problem = library.problem {
                    EmptyNote(title: problem.title, message: problem.advice)
                } else if !library.hasLoaded {
                    Color.clear
                } else {
                    EmptyNote(
                        title: "No pages yet",
                        message: "Plans, reports and trackers that Taps writes will show here."
                    )
                }
            } else {
                pageList
            }
        }
        .task(id: ObjectIdentifier(library)) {
            await library.load()
        }
    }

    private var pageList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let problem = library.problem {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(problem.title)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textPrimary.color)
                        Text(problem.advice)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                    }
                }
                FilterPills(options: PageFilter.allCases, selection: $filter) { option in
                    option.title
                }
                if let newest = filteredPages.first {
                    Button {
                        app.navigation.openPageId = newest.id
                    } label: {
                        PageCard(page: newest, large: true)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(filteredPages.dropFirst()) { page in
                    Button {
                        app.navigation.openPageId = page.id
                    } label: {
                        PageCard(page: page, large: false)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: maxColumnWidth, alignment: .leading)
            .padding(.horizontal, Metrics.textMargin)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .dismissesKeyboard()
    }

    private var filteredPages: [PageDocument] {
        library.documents
            .filter { filter.matches($0.kind) }
            .sorted { lhs, rhs in
                if lhs.edited != rhs.edited {
                    return lhs.edited > rhs.edited
                }
                return lhs.id < rhs.id
            }
    }
}

private struct PageCard: View {
    let page: PageDocument
    let large: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(page.title)
                .font((large ? TypeToken.sectionTitle : TypeToken.body).font)
                .foregroundStyle(Palette.textPrimary.color)
            if !page.summary.isEmpty {
                Text(page.summary)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            Text("Edited \(page.edited.formatted(date: .abbreviated, time: .omitted))")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textHint.color)
        }
        .padding(large ? 18 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (large ? Palette.surfaceRaised : Palette.surface).color,
            in: RoundedRectangle(cornerRadius: large ? 22 : 16, style: .continuous)
        )
        .contentShape(Rectangle())
    }
}
