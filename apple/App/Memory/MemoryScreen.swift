import Foundation
import SwiftUI
import TapsCore

enum MemoryRoute: Equatable {
    case list
    case options
    case archive
    case memory(String)
    case emptySelection
}

struct MemoryPhoneSheet: View {
    let app: AppModel
    let session: SessionModel

    var body: some View {
        MemorySheetContent(app: app, session: session)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Palette.surface.color.ignoresSafeArea())
            .preferredColorScheme(.dark)
            .presentationBackground(Palette.surface.color)
            .interactiveDismissDisabled(session.memory.hasUnsavedChanges)
    }
}

struct MemoryCardOverlay: View {
    let app: AppModel
    let session: SessionModel

    var body: some View {
        ZStack {
            Palette.background.color
                .opacity(0.6)
                .ignoresSafeArea()
                .onTapGesture {
                    app.navigation.closeMemory()
                }
                .accessibilityHidden(true)
            MemorySheetContent(app: app, session: session)
                .frame(maxWidth: 600, maxHeight: 680)
                .background(
                    Palette.surface.color,
                    in: RoundedRectangle(cornerRadius: 28, style: .continuous)
                )
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .onKeyPress(.escape) {
            if session.memory.activeForm != nil {
                return .ignored
            }
            app.navigation.closeMemory()
            return .handled
        }
    }
}

private struct MemorySheetContent: View {
    let app: AppModel
    let session: SessionModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var route: MemoryRoute = .list

    private var model: MemoryModel {
        session.memory
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Palette.surface.color.ignoresSafeArea()
            content
            if let banner = model.undoBanner {
                MemoryUndoBar(model: model, banner: banner, isMac: false)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }
        }
        .memoryNavigationLeaveAlert(app: app, session: session)
        .task {
            await prepare()
        }
        .onChange(of: app.navigation.openMemoryId) { _, newValue in
            if let newValue {
                setRoute(.memory(newValue))
            }
        }
        .onDisappear {
            if model.activeForm != nil && !model.hasUnsavedChanges {
                model.discardForm()
            }
        }
    }

    private func setRoute(_ newRoute: MemoryRoute) {
        withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
            route = newRoute
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.activeForm != nil {
            MemoryFormView(app: app, session: session, isMac: false)
                .transition(.move(edge: .trailing).combined(with: .opacity))
        } else {
            switch route {
            case .list, .emptySelection:
                listPage
                    .transition(.move(edge: .leading).combined(with: .opacity))
            case .options:
                MemoryOptionsView(
                    app: app,
                    session: session,
                    isWide: false,
                    onBack: {
                        setRoute(.list)
                    },
                    onOpenArchive: {
                        setRoute(.archive)
                    }
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            case .archive:
                MemoryArchiveView(
                    app: app,
                    session: session,
                    isWide: false,
                    onBack: {
                        setRoute(.options)
                    }
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            case .memory(let id):
                MemoryDetailView(
                    app: app,
                    session: session,
                    memoryId: id,
                    isMac: false,
                    onBack: {
                        if app.navigation.openMemoryId == id {
                            app.navigation.openMemoryId = nil
                        }
                        setRoute(.list)
                    },
                    onRemoved: {
                        if app.navigation.openMemoryId == id {
                            app.navigation.openMemoryId = nil
                        }
                        setRoute(.list)
                    }
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    private var listPage: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Memory")
                    .font(TypeToken.pageTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                RoundButton(
                    systemName: "plus",
                    label: "New memory",
                    fill: Palette.surfaceRaised.color,
                    action: {
                        withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                            model.beginNewMemory()
                        }
                    }
                )
                RoundButton(
                    systemName: "xmark",
                    label: "Close",
                    fill: Palette.surfaceRaised.color,
                    action: {
                        app.navigation.closeMemory()
                    }
                )
            }
            .padding(.horizontal, Metrics.textMargin)
            .padding(.top, 18)
            .padding(.bottom, 8)
            MemoryListView(
                app: app,
                session: session,
                style: .phone,
                isMac: false,
                onOptions: {
                    setRoute(.options)
                },
                onSelect: { id in
                    setRoute(.memory(id))
                    app.navigation.openMemoryId = id
                },
                onSelectionRemoved: { id in
                    if app.navigation.openMemoryId == id {
                        app.navigation.openMemoryId = nil
                    }
                    setRoute(.list)
                }
            )
        }
    }

    private func prepare() async {
        if let id = app.navigation.openMemoryId {
            route = .memory(id)
        }
        await model.load()
    }
}

struct MemoryWideScreen: View {
    let app: AppModel
    let session: SessionModel
    let twoColumns: Bool
    let isMac: Bool
    @Binding var route: MemoryRoute

    private var model: MemoryModel {
        session.memory
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Palette.background.color.ignoresSafeArea()
            if twoColumns {
                twoColumnLayout
            } else {
                singleColumnLayout
            }
            if let banner = model.undoBanner {
                MemoryUndoBar(model: model, banner: banner, isMac: isMac)
                    .padding(.horizontal, isMac ? 24 : 16)
                    .padding(.bottom, 16)
            }
        }
        .memoryNavigationLeaveAlert(app: app, session: session)
        .task {
            await prepare()
        }
        .onChange(of: app.navigation.openMemoryId) { _, newValue in
            if let newValue {
                route = .memory(newValue)
            }
        }
        .onDisappear {
            if model.activeForm != nil && !model.hasUnsavedChanges {
                model.discardForm()
            }
        }
    }

    private var twoColumnLayout: some View {
        HStack(spacing: 0) {
            MemoryListView(
                app: app,
                session: session,
                style: .wide,
                isMac: isMac,
                onOptions: {
                    if app.navigation.openMemoryId != nil {
                        app.navigation.openMemoryId = nil
                    }
                    route = .options
                },
                onSelect: { id in
                    route = .memory(id)
                    app.navigation.openMemoryId = id
                },
                onSelectionRemoved: { id in
                    if app.navigation.openMemoryId == id {
                        app.navigation.openMemoryId = nil
                    }
                    route = .emptySelection
                }
            )
            .frame(width: isMac ? 280 : 320)
            .frame(maxHeight: .infinity, alignment: .top)
            Rectangle()
                .fill(Palette.selection.color)
                .frame(width: 1)
                .ignoresSafeArea()
            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if model.loadProblem != nil {
            Color.clear
        } else if model.activeForm != nil {
            MemoryFormView(app: app, session: session, isMac: isMac)
        } else {
            switch route {
            case .list, .options:
                MemoryOptionsView(
                    app: app,
                    session: session,
                    isWide: true,
                    onBack: nil,
                    onOpenArchive: {
                        route = .archive
                    }
                )
            case .archive:
                MemoryArchiveView(
                    app: app,
                    session: session,
                    isWide: true,
                    onBack: {
                        route = .options
                    }
                )
            case .memory(let id):
                MemoryDetailView(
                    app: app,
                    session: session,
                    memoryId: id,
                    isMac: isMac,
                    onBack: nil,
                    onRemoved: {
                        if app.navigation.openMemoryId == id {
                            app.navigation.openMemoryId = nil
                        }
                        route = .emptySelection
                    }
                )
            case .emptySelection:
                emptySelectionView
            }
        }
    }

    @ViewBuilder
    private var singleColumnLayout: some View {
        if model.activeForm != nil {
            MemoryFormView(app: app, session: session, isMac: isMac)
        } else {
            switch route {
            case .list:
                MemoryListView(
                    app: app,
                    session: session,
                    style: .wide,
                    isMac: isMac,
                    onOptions: {
                        route = .options
                    },
                    onSelect: { id in
                        route = .memory(id)
                        app.navigation.openMemoryId = id
                    },
                    onSelectionRemoved: { id in
                        if app.navigation.openMemoryId == id {
                            app.navigation.openMemoryId = nil
                        }
                        route = .list
                    }
                )
            case .options:
                MemoryOptionsView(
                    app: app,
                    session: session,
                    isWide: true,
                    onBack: nil,
                    onOpenArchive: {
                        route = .archive
                    }
                )
            case .archive:
                MemoryArchiveView(
                    app: app,
                    session: session,
                    isWide: true,
                    onBack: nil
                )
            case .memory(let id):
                MemoryDetailView(
                    app: app,
                    session: session,
                    memoryId: id,
                    isMac: isMac,
                    onBack: nil,
                    onRemoved: {
                        if app.navigation.openMemoryId == id {
                            app.navigation.openMemoryId = nil
                        }
                        route = .list
                    }
                )
            case .emptySelection:
                emptySelectionView
            }
        }
    }

    private var emptySelectionView: some View {
        VStack(spacing: 8) {
            Text("No memory selected")
                .font(TypeToken.sectionTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .multilineTextAlignment(.center)
            Text("Pick one from the list to read or change it.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }

    private func prepare() async {
        if let id = app.navigation.openMemoryId {
            route = .memory(id)
        } else if twoColumns {
            route = .options
        } else {
            route = .list
        }
        await model.load()
    }
}

private struct MemoryNavigationLeaveAlert: ViewModifier {
    let app: AppModel
    let session: SessionModel

    func body(content: Content) -> some View {
        content.alert(
            "Save your changes?",
            isPresented: Binding(
                get: { app.navigation.isConfirmingLeave },
                set: { _ in }
            )
        ) {
            Button("Save") {
                saveAndLeave()
            }
            Button("Discard", role: .destructive) {
                session.memory.discardForm()
                app.navigation.hideLeavePrompt()
                app.navigation.confirmLeave()
            }
            Button("Keep editing", role: .cancel) {
                app.navigation.cancelLeave()
            }
        } message: {
            Text("You changed this memory and have not saved it.")
        }
    }

    private func saveAndLeave() {
        app.navigation.hideLeavePrompt()
        Task { @MainActor in
            let saved = await session.memory.saveForm()
            if saved != nil {
                app.navigation.confirmLeave()
            } else {
                app.navigation.cancelLeave()
            }
        }
    }
}

private extension View {
    func memoryNavigationLeaveAlert(app: AppModel, session: SessionModel) -> some View {
        modifier(MemoryNavigationLeaveAlert(app: app, session: session))
    }
}
