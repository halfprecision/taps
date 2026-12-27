#if os(iOS)
import Foundation
@preconcurrency import Photos
@preconcurrency import PhotosUI
import SwiftUI
import TapsCore
import UIKit

private struct PickerItemsBox: @unchecked Sendable {
    let items: [PhotosPickerItem]
}

struct PhotosPage: View {
    let isActive: Bool
    let onBack: () -> Void
    let onResults: ([Result<AttachmentDraft, AttachmentProblem>]) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(\.displayScale) private var displayScale
    @State private var model = PhotoGridModel()
    @State private var selection: OrderedSelection
    @State private var showsPicker = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var isLoading = false
    @State private var loadTask: Task<Void, Never>?
    @State private var limitMessage = false
    @State private var limitTask: Task<Void, Never>?

    init(
        isActive: Bool,
        attachmentLimit: Int,
        onBack: @escaping () -> Void,
        onResults: @escaping ([Result<AttachmentDraft, AttachmentProblem>]) -> Void
    ) {
        self.isActive = isActive
        self.onBack = onBack
        self.onResults = onResults
        _selection = State(
            initialValue: OrderedSelection(limit: max(0, attachmentLimit))
        )
    }

    var body: some View {
        ZStack {
            Palette.surface.color
            content
        }
        .clipped()
        .overlay(alignment: .bottomLeading) {
            backButton
        }
        .overlay(alignment: .bottomTrailing) {
            addPill
        }
        .task(id: isActive) {
            if isActive {
                await model.start()
            } else {
                cancelLoading()
            }
        }
        .onDisappear {
            cancelLoading()
            cancelLimitMessage()
            model.stop()
        }
        .photosPicker(
            isPresented: $showsPicker,
            selection: $pickerItems,
            maxSelectionCount: max(1, selection.limit - selection.ids.count),
            selectionBehavior: .ordered,
            matching: .images,
            preferredItemEncoding: .compatible
        )
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else {
                return
            }
            startLoadingPicker(items)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.access {
        case .notDetermined:
            Color.clear
        case .denied:
            deniedContent
        case .authorized, .limited:
            photoGrid
        }
    }

    private var photoGrid: some View {
        GeometryReader { geometry in
            let gap = Metrics.photoGridGap
            let side = max(0, (geometry.size.width - gap * 2) / 3)
            let targetSize = CGSize(
                width: side * displayScale,
                height: side * displayScale
            )
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: gridColumns(gap: gap), spacing: gap) {
                    ForEach(model.assets) { item in
                        PhotoCell(
                            asset: item.asset,
                            model: model,
                            targetSize: targetSize,
                            isSelected: selection.contains(item.id),
                            number: selection.number(of: item.id),
                            onTap: {
                                toggleSelection(item.id)
                            }
                        )
                    }
                }
                .padding(.bottom, Metrics.photoGridBottomMargin)
            }
        }
    }

    private func gridColumns(gap: CGFloat) -> [GridItem] {
        [
            GridItem(.flexible(), spacing: gap),
            GridItem(.flexible(), spacing: gap),
            GridItem(.flexible(), spacing: gap),
        ]
    }

    private var deniedContent: some View {
        VStack(spacing: 12) {
            Text("Taps can't see your photos")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text("You can still pick them with All photos, or allow access in the Settings app.")
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            SettingsCapsuleButton {
                openSettings()
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controlBottomInset: CGFloat {
        Metrics.mediaControlBottom - Metrics.mediaControlSize / 2
    }

    private var backButton: some View {
        MediaButton(systemName: "chevron.left", label: "Back") {
            cancelLoading()
            onBack()
        }
        .padding(.leading, Metrics.mediaControlInset)
        .padding(.bottom, controlBottomInset)
    }

    private var hasSelection: Bool {
        !selection.ids.isEmpty
    }

    private var pillText: String {
        if limitMessage {
            return "Up to 10"
        }
        if hasSelection {
            return "Add \(selection.ids.count)"
        }
        return "All photos"
    }

    private var addPill: some View {
        Button {
            if hasSelection {
                startLoadingSelection()
            } else {
                showsPicker = true
            }
        } label: {
            HStack(spacing: 8) {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(pillTextColor)
                }
                Text(pillText)
                    .font(TypeToken.body.font.weight(.semibold))
                    .foregroundStyle(pillTextColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 22)
            .frame(height: Metrics.mediaControlSize)
            .background {
                pillBackground
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .accessibilityLabel(pillText)
        .animation(
            Motion.pillTrailingEdge.animation(reduceMotion: reduceMotion),
            value: selection.ids.count
        )
        .animation(
            Motion.pillTrailingEdge.animation(reduceMotion: reduceMotion),
            value: limitMessage
        )
        .animation(
            Motion.pillTrailingEdge.animation(reduceMotion: reduceMotion),
            value: isLoading
        )
        .padding(.trailing, Metrics.mediaControlInset)
        .padding(.bottom, controlBottomInset)
    }

    private var pillTextColor: Color {
        hasSelection ? Palette.primaryText.color : Palette.textPrimary.color
    }

    @ViewBuilder
    private var pillBackground: some View {
        if hasSelection {
            Capsule()
                .fill(Palette.primaryFill.color)
        } else {
            Capsule()
                .fill(Color.clear)
                .glassEffect(.regular, in: Capsule())
        }
    }

    private func toggleSelection(_ id: String) {
        if selection.contains(id) {
            selection.toggle(id: id)
            return
        }
        guard selection.ids.count < selection.limit else {
            showLimitWarning()
            return
        }
        selection.toggle(id: id)
    }

    private func showLimitWarning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        limitMessage = true
        limitTask?.cancel()
        limitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else {
                return
            }
            limitMessage = false
        }
    }

    private func cancelLimitMessage() {
        limitTask?.cancel()
        limitTask = nil
        limitMessage = false
    }

    private func startLoadingSelection() {
        guard !isLoading else {
            return
        }
        let ids = selection.ids
        guard !ids.isEmpty else {
            return
        }
        isLoading = true
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            var successes: [AttachmentDraft] = []
            var firstProblem: AttachmentProblem?
            for id in ids {
                if Task.isCancelled {
                    break
                }
                guard let asset = model.asset(withID: id) else {
                    if firstProblem == nil {
                        firstProblem = .unreadable
                    }
                    continue
                }
                let data = await model.loadOriginalData(for: asset)
                if Task.isCancelled {
                    break
                }
                guard let data else {
                    if firstProblem == nil {
                        firstProblem = .unreadable
                    }
                    continue
                }
                do {
                    let draft = try await Task.detached(priority: .userInitiated) {
                        try AttachmentDraft.picture(data: data)
                    }.value
                    if Task.isCancelled {
                        break
                    }
                    successes.append(draft)
                } catch {
                    if firstProblem == nil {
                        firstProblem = AttachmentProblem(error)
                    }
                }
            }
            guard !Task.isCancelled else {
                isLoading = false
                return
            }
            isLoading = false
            loadTask = nil
            deliver(successes: successes, problem: firstProblem)
        }
    }

    private func startLoadingPicker(_ items: [PhotosPickerItem]) {
        guard !isLoading else {
            return
        }
        pickerItems = []
        isLoading = true
        loadTask?.cancel()
        let box = PickerItemsBox(items: items)
        loadTask = Task { @MainActor in
            var successes: [AttachmentDraft] = []
            var firstProblem: AttachmentProblem?
            for item in box.items {
                if Task.isCancelled {
                    break
                }
                var data: Data?
                do {
                    data = try await item.loadTransferable(type: Data.self)
                } catch {
                    data = nil
                }
                if Task.isCancelled {
                    break
                }
                guard let data else {
                    if firstProblem == nil {
                        firstProblem = .unreadable
                    }
                    continue
                }
                do {
                    let draft = try await Task.detached(priority: .userInitiated) {
                        try AttachmentDraft.picture(data: data)
                    }.value
                    if Task.isCancelled {
                        break
                    }
                    successes.append(draft)
                } catch {
                    if firstProblem == nil {
                        firstProblem = AttachmentProblem(error)
                    }
                }
            }
            guard !Task.isCancelled else {
                isLoading = false
                return
            }
            isLoading = false
            loadTask = nil
            deliver(successes: successes, problem: firstProblem)
        }
    }

    private func deliver(
        successes: [AttachmentDraft],
        problem: AttachmentProblem?
    ) {
        var results: [Result<AttachmentDraft, AttachmentProblem>] = successes.map {
            .success($0)
        }
        if let problem {
            results.append(.failure(problem))
        }
        guard !results.isEmpty else {
            return
        }
        cancelLimitMessage()
        onResults(results)
    }

    private func cancelLoading() {
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
            return
        }
        openURL(url)
    }
}

private struct PhotoCell: View {
    let asset: PHAsset
    let model: PhotoGridModel
    let targetSize: CGSize
    let isSelected: Bool
    let number: Int?
    let onTap: () -> Void

    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID?

    var body: some View {
        Button(action: onTap) {
            GeometryReader { geometry in
                ZStack {
                    Palette.selection.color
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(
                                width: geometry.size.width,
                                height: geometry.size.height
                            )
                            .clipped()
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
                .overlay {
                    if isSelected {
                        Palette.background.color.opacity(0.35)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let number {
                        Text("\(number)")
                            .font(TypeToken.secondary.font.weight(.semibold))
                            .foregroundStyle(Palette.primaryText.color)
                            .frame(width: 28, height: 28)
                            .background(Palette.primaryFill.color, in: Circle())
                            .padding(8)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onAppear {
            guard image == nil else {
                return
            }
            model.startCaching(assets: [asset], targetSize: targetSize)
            requestID = model.requestImage(
                for: asset,
                targetSize: targetSize
            ) { loaded in
                if let loaded {
                    image = loaded
                }
            }
        }
        .onDisappear {
            model.cancelImageRequest(requestID)
            requestID = nil
            image = nil
            model.stopCaching(assets: [asset], targetSize: targetSize)
        }
    }

    private var accessibilityLabel: String {
        if let number {
            return "Photo \(number) selected"
        }
        return "Photo"
    }
}
#endif
