import Foundation
import SwiftUI
import TapsCore

private enum ConflictAction: Equatable {
    case keepMine
    case useTheirs
}

private struct ConflictDiff: Sendable {
    let title: [PageDiff.Chunk]
    let content: [PageDiff.Chunk]
}

struct PageConflictSheet: View {
    let editor: PageEditor

    @State private var showsBoth = false
    @State private var activeAction: ConflictAction?
    @State private var titleDiffChunks: [PageDiff.Chunk] = []
    @State private var contentDiffChunks: [PageDiff.Chunk] = []
    @State private var isComputingDiff = false
    #if os(iOS)
    @State private var selectedDetent: PresentationDetent = .fraction(0.62)
    #endif

    var body: some View {
        #if os(iOS)
        content
            .background(Palette.surface.color.ignoresSafeArea())
            .presentationDetents([.fraction(0.62), .large], selection: $selectedDetent)
            .presentationBackground(Palette.surface.color)
        #else
        content
            .background(Palette.surface.color.ignoresSafeArea())
            .frame(minWidth: 420, minHeight: 520)
        #endif
    }

    private var content: some View {
        Group {
            if let conflict = editor.conflict {
                if showsBoth {
                    bothView(conflict)
                } else {
                    conflictView(conflict)
                }
            } else {
                Color.clear
            }
        }
        .onChange(of: conflictVersion) { _, _ in
            showsBoth = false
            activeAction = nil
            titleDiffChunks = []
            contentDiffChunks = []
            isComputingDiff = false
            #if os(iOS)
            selectedDetent = .fraction(0.62)
            #endif
        }
    }

    private var conflictVersion: Int? {
        editor.conflict?.latest.item.version
    }

    private func isFromTaps(_ conflict: PageEditor.Conflict) -> Bool {
        if case .some(.assistant) = conflict.author {
            return true
        }
        return false
    }

    private func conflictTitle(_ conflict: PageEditor.Conflict) -> String {
        isFromTaps(conflict)
            ? "Taps changed this page too"
            : "This page changed somewhere else"
    }

    private func conflictMessage(_ conflict: PageEditor.Conflict) -> String {
        let version = conflict.latest.item.version
        if isFromTaps(conflict) {
            return "It saved version \(version) while you were writing. Your text is safe. Whichever you pick, the other stays in the history."
        }
        return "Version \(version) was saved while you were writing. Your text is safe. Whichever you pick, the other stays in the history."
    }

    private func useTheirsTitle(_ conflict: PageEditor.Conflict) -> String {
        isFromTaps(conflict) ? "Use the version from Taps" : "Use the other version"
    }

    private func conflictView(_ conflict: PageEditor.Conflict) -> some View {
        VStack(spacing: 16) {
            ScrollView {
                VStack(spacing: 12) {
                    Text(conflictTitle(conflict))
                        .font(TypeToken.sectionTitle.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text(conflictMessage(conflict))
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .multilineTextAlignment(.center)
                    if let problem = editor.problem {
                        Text(problem)
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textPrimary.color)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
                .padding(.horizontal, Metrics.textMargin)
            }
            VStack(spacing: 10) {
                PillButton(
                    title: "See both",
                    style: .primary,
                    isEnabled: activeAction == nil,
                    action: showBoth
                )
                PillButton(
                    title: "Keep mine",
                    style: .secondary,
                    isWorking: activeAction == .keepMine,
                    isEnabled: activeAction == nil,
                    action: keepMine
                )
                PillButton(
                    title: useTheirsTitle(conflict),
                    style: .secondary,
                    isWorking: activeAction == .useTheirs,
                    isEnabled: activeAction == nil,
                    action: useTheirs
                )
            }
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.bottom, 16)
        }
    }

    private func bothView(_ conflict: PageEditor.Conflict) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                RoundButton(
                    systemName: "chevron.left",
                    label: "Back",
                    fill: Palette.surfaceRaised.color,
                    action: backFromBoth
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.top, 14)
            .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Bright lines are yours, crossed out lines are the other version.")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                    if isComputingDiff {
                        HStack {
                            Spacer(minLength: 0)
                            ProgressView()
                                .tint(Palette.textPrimary.color)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 30)
                    } else {
                        if !titleDiffChunks.isEmpty {
                            PageDiffView(
                                chunks: titleDiffChunks,
                                isMarkdown: conflict.latest.item.contentType == .markdown,
                                returnsLabel: "Yours",
                                goesLabel: "Other version"
                            )
                            .accessibilityAddTraits(.isHeader)
                        }
                        PageDiffView(
                            chunks: contentDiffChunks,
                            isMarkdown: conflict.latest.item.contentType == .markdown,
                            returnsLabel: "Yours",
                            goesLabel: "Other version"
                        )
                    }
                }
                .padding(.horizontal, Metrics.textMargin)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task(id: bothDiffKey) {
                await computeDiff()
            }
            VStack(spacing: 10) {
                PillButton(
                    title: "Keep mine",
                    style: .secondary,
                    isWorking: activeAction == .keepMine,
                    isEnabled: activeAction == nil,
                    action: keepMine
                )
                PillButton(
                    title: useTheirsTitle(conflict),
                    style: .secondary,
                    isWorking: activeAction == .useTheirs,
                    isEnabled: activeAction == nil,
                    action: useTheirs
                )
            }
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.top, 10)
            .padding(.bottom, 16)
            .background(Palette.surface.color)
        }
    }

    private var bothDiffKey: String {
        let version = conflictVersion ?? -1
        return "\(version)-\(showsBoth ? 1 : 0)"
    }

    private func showBoth() {
        titleDiffChunks = []
        contentDiffChunks = []
        isComputingDiff = true
        showsBoth = true
        #if os(iOS)
        selectedDetent = .large
        #endif
    }

    private func backFromBoth() {
        showsBoth = false
        isComputingDiff = false
        #if os(iOS)
        selectedDetent = .fraction(0.62)
        #endif
    }

    private func keepMine() {
        guard activeAction == nil else {
            return
        }
        activeAction = .keepMine
        Task { @MainActor in
            _ = await editor.keepMine()
            activeAction = nil
        }
    }

    private func useTheirs() {
        guard activeAction == nil else {
            return
        }
        activeAction = .useTheirs
        Task { @MainActor in
            _ = await editor.useTheirs()
            activeAction = nil
        }
    }

    private func computeDiff() async {
        guard showsBoth, let conflict = editor.conflict else {
            isComputingDiff = false
            return
        }
        let theirs = conflict.latest
        let mineTitle = editor.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let mineContent = editor.content
        let expectedVersion = theirs.item.version
        isComputingDiff = true
        let result = await Task.detached(priority: .userInitiated) { () -> ConflictDiff in
            let titleChunks = theirs.item.title == mineTitle
                ? []
                : PageDiff.chunks(from: theirs.item.title, to: mineTitle)
            let contentChunks = PageDiff.chunks(from: theirs.content, to: mineContent)
            return ConflictDiff(title: titleChunks, content: contentChunks)
        }.value
        guard !Task.isCancelled else {
            return
        }
        guard editor.conflict?.latest.item.version == expectedVersion else {
            return
        }
        titleDiffChunks = result.title
        contentDiffChunks = result.content
        isComputingDiff = false
    }
}
