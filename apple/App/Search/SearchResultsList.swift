import SwiftUI
import TapsCore

struct SearchResultsList: View {
    let search: SearchModel
    let onSelect: (SearchResult) -> Void

    var body: some View {
        switch search.phase {
        case .idle:
            EmptyView()
        case .loading:
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(Palette.textSecondary.color)
                Text("Searching")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
        case .failed(let problem):
            VStack(spacing: 8) {
                Text(problem.title)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.center)
                Button {
                    search.retry()
                } label: {
                    Text("Try again")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.action.color)
                        .frame(minHeight: Metrics.roundButton)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
        case .loaded(let results):
            if results.isEmpty {
                Text("No results")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textHint.color)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(search.groups) { group in
                        Text(group.title)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, 12)
                            .padding(.top, 10)
                            .padding(.bottom, 2)
                        ForEach(group.items) { result in
                            resultRow(result)
                        }
                    }
                }
            }
        }
    }

    private func resultRow(_ result: SearchResult) -> some View {
        Button {
            onSelect(result)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbolName(for: result.type))
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(Palette.textSecondary.color)
                    .frame(width: 18, height: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.displayTitle)
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !result.snippet.isEmpty && result.snippet != result.title {
                        Text(result.snippet)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textSecondary.color)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func symbolName(for type: SearchResultType) -> String {
        switch type {
        case .chat:
            return "bubble.left"
        case .message:
            return "text.bubble"
        case .page:
            return "doc.text"
        case .task:
            return "checklist"
        case .memory:
            return "brain"
        }
    }
}
