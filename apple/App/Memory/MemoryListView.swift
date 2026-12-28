import Foundation
import SwiftUI
import TapsCore

enum MemoryListStyle: Equatable {
    case phone
    case wide
}

struct MemoryListView: View {
    let app: AppModel
    let session: SessionModel
    let style: MemoryListStyle
    let isMac: Bool
    let onOptions: () -> Void
    let onSelect: (String) -> Void
    let onSelectionRemoved: (String) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @State private var showsLoadingDelay = false
    @State private var deleteTarget: MemoryRecord?

    private var model: MemoryModel {
        session.memory
    }

    var body: some View {
        content
            .focusable(isMac)
            .focusEffectDisabled()
            .focused($listFocused)
            .background {
                if isMac {
                    Button("") {
                        searchFocused = true
                    }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                }
            }
            .onAppear {
                if isMac && model.activeForm == nil {
                    listFocused = true
                }
            }
            .onChange(of: model.activeForm != nil) { _, isEditing in
                if isMac && !isEditing {
                    listFocused = true
                }
            }
            .task(id: loadingTaskID) {
                await updateLoadingDelay()
            }
            .alert("Delete this memory?", isPresented: deleteBinding) {
                Button("Delete", role: .destructive) {
                    confirmDelete()
                }
                Button("Cancel", role: .cancel) {
                    deleteTarget = nil
                }
            } message: {
                Text("The memory and its archived versions are deleted from the server. Your chats stay as they are. This can't be undone.")
            }
            .onKeyPress(.downArrow, phases: .down) { _ in
                guard !searchFocused, model.activeForm == nil else {
                    return .ignored
                }
                moveSelection(1)
                return .handled
            }
            .onKeyPress(.upArrow, phases: .down) { _ in
                guard !searchFocused, model.activeForm == nil else {
                    return .ignored
                }
                moveSelection(-1)
                return .handled
            }
            .onKeyPress(.delete, phases: .down) { _ in
                guard !searchFocused, isMac, model.activeForm == nil else {
                    return .ignored
                }
                return archiveSelectedWithKeyboard() ? .handled : .ignored
            }
    }

    @ViewBuilder
    private var content: some View {
        if let problem = model.loadProblem {
            problemView(problem)
        } else if !model.hasLoaded {
            loadingView
        } else {
            loadedView
        }
    }

    private var loadingTaskID: String {
        "\(model.isLoading)-\(model.hasLoaded)"
    }

    private var deleteBinding: Binding<Bool> {
        Binding(
            get: { deleteTarget != nil },
            set: { isPresented in
                if !isPresented {
                    deleteTarget = nil
                }
            }
        )
    }

    private var tokenBinding: Binding<String> {
        Binding(
            get: { model.tokenText },
            set: { model.tokenText = $0 }
        )
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: { model.searchQuery },
            set: { model.updateSearchQuery($0) }
        )
    }

    private var learningBinding: Binding<Bool> {
        Binding(
            get: { model.isLearningOn },
            set: { newValue in
                Task { @MainActor in
                    await model.setLearningEnabled(newValue)
                }
            }
        )
    }

    private var loadingView: some View {
        VStack {
            Spacer(minLength: 0)
            if showsLoadingDelay {
                ProgressView()
                    .tint(Palette.textPrimary.color)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 320)
    }

    private var loadedView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if style == .phone {
                    phoneTopCard
                    searchBar
                } else {
                    searchBar
                    wideTopRow
                }
                if let problem = model.inlineProblem {
                    inlineProblemView(problem)
                }
                if model.hasNoSearchResults {
                    Text("No results")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 32)
                } else if model.isEmpty && !model.hasSearchQuery {
                    emptyStateView
                } else {
                    if !model.filteredToCheck.isEmpty {
                        toCheckSection
                    }
                    ForEach(model.filteredGroups) { section in
                        groupSection(section)
                    }
                    if model.showsLimitNotice {
                        Text("Showing the newest 200. Search to find older ones.")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.textHint.color)
                            .padding(.top, 4)
                    }
                }
            }
            .frame(maxWidth: style == .phone ? 560 : .infinity, alignment: .leading)
            .padding(.horizontal, style == .phone ? Metrics.textMargin : 12)
            .padding(.vertical, style == .phone ? 16 : 12)
            .frame(maxWidth: .infinity, alignment: style == .phone ? .center : .leading)
        }
        .refreshable {
            await model.refresh()
        }
    }

    private var phoneTopCard: some View {
        CardGroup {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: learningBinding) {
                    Text("Learn from chats")
                        .font(TypeToken.body.font)
                }
                .toggleStyle(TapsToggleStyle())
                .disabled(model.isSavingSettings)
                Text(
                    model.isLearningOn
                        ? "Taps saves useful facts from your messages."
                        : "Off. Saved memories are still used in answers."
                )
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
                if let problem = model.settingsProblem {
                    Text(problem)
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.attention.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                CardSeparator()
                    .padding(.vertical, 4)
                Button(action: onOptions) {
                    HStack(spacing: 12) {
                        Text("Options and archive")
                            .font(TypeToken.body.font)
                            .foregroundStyle(Palette.textPrimary.color)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.textHint.color)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var wideTopRow: some View {
        Button(action: onOptions) {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(Palette.textSecondary.color)
                    .accessibilityHidden(true)
                Text("Learning and options")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(model.isLearningOn ? "On" : "Off")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: isMac ? 12 : 14, weight: .regular))
                .foregroundStyle(Palette.textHint.color)
                .accessibilityHidden(true)
            TextField(
                "Search memories",
                text: searchBinding,
                prompt: Text("Search memories").foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .focused($searchFocused)
            .accessibilityLabel("Search memories")
            if !model.searchQuery.isEmpty {
                Button {
                    model.updateSearchQuery("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: isMac ? 13 : 15, weight: .regular))
                        .foregroundStyle(Palette.textHint.color)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: style == .wide && isMac ? 34 : 40)
        .background(
            Palette.surfaceRaised.color,
            in: RoundedRectangle(
                cornerRadius: style == .wide && isMac ? 10 : 12,
                style: .continuous
            )
        )
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Text("Nothing saved yet")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
            Text(
                model.isLearningOn
                    ? "Taps saves useful facts as you chat. You can also add one yourself."
                    : "Learning is off. You can still add memories yourself."
            )
            .font(TypeToken.secondary.font)
            .foregroundStyle(Palette.textSecondary.color)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            Button {
                withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                    model.beginNewMemory()
                }
            } label: {
                Text("Add a memory")
                    .font(TypeToken.body.font.weight(.semibold))
                    .foregroundStyle(Palette.primaryText.color)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .background(Palette.primaryFill.color, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.vertical, 32)
    }

    private var toCheckSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("To check")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text("\(model.filteredToCheck.count)")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textSecondary.color)
            }
            VStack(spacing: style == .phone ? 8 : 2) {
                ForEach(model.filteredToCheck) { record in
                    activeRow(record, isReview: true)
                }
            }
        }
    }

    private func groupSection(_ section: MemorySection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(section.group.title)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: style == .phone ? 8 : 2) {
                ForEach(section.items) { record in
                    activeRow(record, isReview: false)
                }
            }
        }
    }

    private func activeRow(_ record: MemoryRecord, isReview: Bool) -> some View {
        let row = rowBody(record, isReview: isReview)
        return Group {
            if style == .phone {
                SwipeArchiveRow(onArchive: {
                    archive(record)
                }) {
                    row
                }
                .contextMenu {
                    rowContextMenu(record)
                }
                .accessibilityAction(named: Text("Archive")) {
                    archive(record)
                }
                .accessibilityAction(named: Text("Delete")) {
                    deleteTarget = record
                }
                .accessibilityAction(named: Text("Keep")) {
                    if isReview {
                        confirm(record)
                    }
                }
                .accessibilityAction(named: Text("Not right")) {
                    if isReview {
                        archive(record)
                    }
                }
            } else {
                row
                    .contextMenu {
                        rowContextMenu(record)
                    }
                    .accessibilityAction(named: Text("Archive")) {
                        archive(record)
                    }
                    .accessibilityAction(named: Text("Delete")) {
                        deleteTarget = record
                    }
                    .accessibilityAction(named: Text("Keep")) {
                        if isReview {
                            confirm(record)
                        }
                    }
                    .accessibilityAction(named: Text("Not right")) {
                        if isReview {
                            archive(record)
                        }
                    }
            }
        }
    }

    private func rowBody(_ record: MemoryRecord, isReview: Bool) -> some View {
        let isSelected = app.navigation.openMemoryId == record.id
        return VStack(alignment: .leading, spacing: 8) {
            if isReview && dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    rowTextButton(record)
                    HStack(spacing: 8) {
                        reviewButtons(record)
                    }
                }
            } else if isReview {
                HStack(alignment: .top, spacing: 12) {
                    rowTextButton(record)
                    reviewButtons(record)
                }
            } else if style == .phone {
                HStack(alignment: .center, spacing: 10) {
                    rowTextButton(record)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.textHint.color)
                        .accessibilityHidden(true)
                }
            } else {
                rowTextButton(record)
            }
        }
        .padding(.horizontal, style == .phone ? 12 : 8)
        .padding(.vertical, style == .phone ? 10 : 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            rowBackground(isSelected: isSelected),
            in: RoundedRectangle(
                cornerRadius: style == .phone ? 16 : 8,
                style: .continuous
            )
        )
        .contentShape(Rectangle())
    }

    private func rowTextButton(_ record: MemoryRecord) -> some View {
        Button {
            if isMac {
                searchFocused = false
                listFocused = true
            }
            onSelect(record.id)
        } label: {
            MemoryRowContent(record: record)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func reviewButtons(_ record: MemoryRecord) -> some View {
        let diameter: CGFloat = !isMac ? 36 : 26
        let hit: CGFloat = !isMac ? 44 : 32
        return HStack(spacing: !isMac ? 0 : 4) {
            circleButton(
                systemName: "xmark",
                label: "Not right",
                fill: Palette.selection.color,
                iconColor: Palette.textPrimary.color,
                diameter: diameter,
                hit: hit
            ) {
                archive(record)
            }
            circleButton(
                systemName: "checkmark",
                label: "Keep",
                fill: Palette.primaryFill.color,
                iconColor: Palette.primaryText.color,
                diameter: diameter,
                hit: hit
            ) {
                confirm(record)
            }
        }
    }

    private func circleButton(
        systemName: String,
        label: String,
        fill: Color,
        iconColor: Color,
        diameter: CGFloat,
        hit: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: diameter * 0.38, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: diameter, height: diameter)
                .background(fill, in: Circle())
                .frame(width: hit, height: hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func rowBackground(isSelected: Bool) -> Color {
        if style == .phone {
            return Palette.surfaceRaised.color
        }
        return isSelected ? Palette.selection.color : Color.clear
    }

    @ViewBuilder
    private func rowContextMenu(_ record: MemoryRecord) -> some View {
        Button {
            archive(record)
        } label: {
            Label("Archive", systemImage: "archivebox")
        }
        Button(role: .destructive) {
            deleteTarget = record
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func problemView(_ problem: MemoryLoadProblem) -> some View {
        switch problem {
        case .needsAdminToken(let wrongToken):
            lockedView(wrongToken: wrongToken)
        case .serverNeedsUpdate:
            Text("This server needs an update to show memories.")
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Metrics.textMargin)
                .padding(.vertical, 48)
        case .connection(let connectionProblem):
            VStack(spacing: 14) {
                ProblemNote(problem: connectionProblem)
                Button {
                    Task { @MainActor in
                        await model.load()
                    }
                } label: {
                    Text("Try again")
                        .font(TypeToken.body.font.weight(.semibold))
                        .foregroundStyle(Palette.action.color)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: 360)
            .padding(.horizontal, Metrics.textMargin)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        }
    }

    private func lockedView(wrongToken: Bool) -> some View {
        VStack(spacing: 14) {
            Text("Memory is locked")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text("This server asks for an admin token before it shows memories. It is kept in the keychain on this device.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            SecureField(
                "Admin token",
                text: tokenBinding,
                prompt: Text("Admin token").foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.body.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .plainFieldInput()
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(
                Palette.surfaceRaised.color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .onSubmit {
                unlockIfPossible()
            }
            if wrongToken {
                Text("That token didn't work.")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.attention.color)
                    .multilineTextAlignment(.center)
            }
            Button {
                unlockIfPossible()
            } label: {
                Text("Unlock")
                    .font(TypeToken.body.font.weight(.semibold))
                    .foregroundStyle(Palette.primaryText.color)
                    .padding(.horizontal, 22)
                    .frame(minHeight: 48)
                    .background(Palette.primaryFill.color, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(
                model.tokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || model.isLoading
            )
            .opacity(
                model.tokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || model.isLoading ? 0.35 : 1
            )
        }
        .frame(maxWidth: 360)
        .padding(.horizontal, Metrics.textMargin)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func inlineProblemView(_ problem: String) -> some View {
        Text(problem)
            .font(TypeToken.secondary.font)
            .foregroundStyle(Palette.textPrimary.color)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                Palette.surfaceRaised.color,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
    }

    private func unlockIfPossible() {
        let trimmed = model.tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !model.isLoading else {
            return
        }
        Task { @MainActor in
            await model.unlock()
        }
    }

    private func updateLoadingDelay() async {
        showsLoadingDelay = false
        guard model.isLoading, !model.hasLoaded else {
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(400))
        } catch {
            return
        }
        guard !Task.isCancelled else {
            return
        }
        if model.isLoading && !model.hasLoaded {
            showsLoadingDelay = true
        }
    }

    private func confirm(_ record: MemoryRecord) {
        Task { @MainActor in
            _ = await model.confirm(id: record.id)
        }
    }

    private func archive(_ record: MemoryRecord) {
        Task { @MainActor in
            let archived = await model.archive(id: record.id)
            if archived && app.navigation.openMemoryId == record.id {
                onSelectionRemoved(record.id)
            }
        }
    }

    private func confirmDelete() {
        guard let target = deleteTarget else {
            return
        }
        deleteTarget = nil
        Task { @MainActor in
            let deleted = await model.delete(id: target.id)
            if deleted && app.navigation.openMemoryId == target.id {
                onSelectionRemoved(target.id)
            }
        }
    }

    private func moveSelection(_ direction: Int) {
        let ids = model.orderedVisibleIds()
        guard !ids.isEmpty else {
            return
        }
        if let current = app.navigation.openMemoryId,
           let index = ids.firstIndex(of: current) {
            let next = min(max(index + direction, 0), ids.count - 1)
            if next != index {
                onSelect(ids[next])
            }
        } else {
            onSelect(direction > 0 ? ids[0] : ids[ids.count - 1])
        }
    }

    private func archiveSelectedWithKeyboard() -> Bool {
        guard let id = app.navigation.openMemoryId,
              let record = model.memory(id: id),
              record.status == .active else {
            return false
        }
        archive(record)
        return true
    }
}

struct MemoryRowContent: View {
    let record: MemoryRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.title)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(record.body)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let until = record.formattedUntil {
                Text(until)
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.textHint.color)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct SwipeArchiveRow<Content: View>: View {
    let onArchive: () -> Void
    private let content: Content

    @State private var offset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let revealWidth: CGFloat = 96

    init(
        onArchive: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.onArchive = onArchive
        self.content = content()
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if offset < -1 {
                Button(action: performArchive) {
                    HStack(spacing: 6) {
                        Image(systemName: "archivebox")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Archive")
                            .font(TypeToken.secondary.font.weight(.semibold))
                    }
                    .foregroundStyle(Palette.textPrimary.color)
                    .frame(width: revealWidth)
                    .frame(maxHeight: .infinity)
                    .background(Palette.selection.color)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Archive")
            }
            content
                .offset(x: offset)
                .simultaneousGesture(swipeGesture)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) else {
                    return
                }
                offset = min(0, max(-revealWidth - 12, value.translation.width))
            }
            .onEnded { value in
                if abs(value.translation.width) > abs(value.translation.height) {
                    let shouldOpen = value.translation.width < -revealWidth / 2
                        || value.predictedEndTranslation.width < -revealWidth
                    withAnimation(Motion.pillLeadingEdge.animation(reduceMotion: reduceMotion)) {
                        offset = shouldOpen ? -revealWidth : 0
                    }
                } else {
                    withAnimation(Motion.pillLeadingEdge.animation(reduceMotion: reduceMotion)) {
                        offset = 0
                    }
                }
            }
    }

    private func performArchive() {
        withAnimation(Motion.pillLeadingEdge.animation(reduceMotion: reduceMotion)) {
            offset = 0
        }
        onArchive()
    }
}

struct MemoryUndoBar: View {
    let model: MemoryModel
    let banner: MemoryUndoBanner
    let isMac: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("Archived")
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
            Spacer(minLength: 8)
            Button {
                Task { @MainActor in
                    _ = await model.undoArchive()
                }
            } label: {
                Text("Undo")
                    .font(TypeToken.secondary.font.weight(.semibold))
                    .foregroundStyle(Palette.primaryText.color)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(Palette.primaryFill.color, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: isMac ? 320 : .infinity, minHeight: 56, alignment: .leading)
        .background(Palette.surfaceRaised.color, in: Capsule())
        .task(id: banner.nonce) {
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                return
            }
            guard !Task.isCancelled else {
                return
            }
            if model.undoBanner?.nonce == banner.nonce {
                model.dismissUndoBanner()
            }
        }
    }
}
