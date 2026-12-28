import SwiftUI
import TapsCore

private struct LeaveScopeFocusKey: FocusedValueKey {
    typealias Value = LeaveScope
}

extension FocusedValues {
    var leaveScope: LeaveScope? {
        get { self[LeaveScopeFocusKey.self] }
        set { self[LeaveScopeFocusKey.self] = newValue }
    }
}

struct WorkspaceCommands: Commands {
    let workspace: Workspace
    let chrome: WorkspaceChrome

    @FocusedValue(\.leaveScope) private var focusedScope

    private var isSettingsWindow: Bool {
        focusedScope == .settings
    }

    private var isModal: Bool {
        workspace.router.hasSheet || chrome.hasModalOverlay
    }

    private var canNavigate: Bool {
        !isModal
    }

    private var activeForm: DirtyFormRegistration? {
        workspace.dirtyForms.activeDirty(scope: focusedScope ?? .main)
    }

    private var hasActiveAnswer: Bool {
        if [ChatModel.Activity.sending, ChatModel.Activity.answering]
            .contains(workspace.session.mainChat.activity) {
            return true
        }
        if let draft = workspace.session.draftChat,
           [ChatModel.Activity.sending, ChatModel.Activity.answering]
            .contains(draft.activity) {
            return true
        }
        for chat in workspace.session.sideChats {
            if let model = workspace.session.chatModel(forChatId: chat.id),
               [ChatModel.Activity.sending, ChatModel.Activity.answering]
                .contains(model.activity) {
                return true
            }
        }
        return false
    }

    private var canSave: Bool {
        guard let activeForm else {
            return false
        }
        return activeForm.canSave()
    }

    private var canEscape: Bool {
        if isSettingsWindow {
            return false
        }
        if workspace.router.hasSheet {
            return true
        }
        if chrome.hasModalOverlay {
            return chrome.modalOverlayClose != nil
        }
        return chrome.isDrawerOpen
            || chrome.widePlaceCanPop
            || chrome.wideDestination != nil
            || workspace.router.isInnerPage
    }

    private func selectDestination(_ destination: Destination) {
        guard canNavigate else {
            return
        }
        workspace.leave(.main) {
            chrome.isDrawerOpen = false
            if let tab = destination.rootTab {
                chrome.wideDestination = nil
                workspace.router.selectTab(tab)
            } else if workspace.router.layout.kind == .wide {
                chrome.wideDestination = destination
            } else {
                workspace.router.open(destination)
            }
        }
    }

    private func newChat() {
        guard canNavigate else {
            return
        }
        workspace.leave(.main) {
            chrome.isDrawerOpen = false
            chrome.wideDestination = nil
            _ = workspace.router.startDraft()
            _ = workspace.session.startDraft()
        }
    }

    private func openSearch() {
        guard canNavigate else {
            return
        }
        workspace.leave(.main) {
            chrome.isDrawerOpen = false
            workspace.router.presentSheet(.search)
        }
    }

    private func stopAnswer() {
        guard !isModal, hasActiveAnswer else {
            return
        }
        workspace.session.stopAll()
    }

    private func saveCurrent() {
        guard let dirty = activeForm, dirty.canSave() else {
            return
        }
        Task { @MainActor in
            let saved = await dirty.save()
            if saved {
                workspace.dirtyForms.unregister(id: dirty.id)
                dirty.finish()
            } else {
                workspace.dirtyForms.refresh()
            }
        }
    }

    private func escape() {
        if workspace.router.hasSheet {
            workspace.requestSheetClose()
            return
        }
        if chrome.hasModalOverlay {
            chrome.modalOverlayClose?()
            return
        }
        if chrome.isDrawerOpen {
            chrome.isDrawerOpen = false
            return
        }
        if chrome.widePlaceCanPop {
            workspace.leave(.main) {
                chrome.widePlacePop?()
            }
            return
        }
        if chrome.wideDestination != nil {
            workspace.leave(.main) {
                chrome.wideDestination = nil
            }
            return
        }
        if workspace.router.isInnerPage {
            workspace.leave(.main) {
                _ = workspace.router.pop()
            }
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New chat") {
                newChat()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!canNavigate)
        }
        CommandMenu("Go") {
            Button("Chat") {
                selectDestination(.chat)
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(!canNavigate)
            Button("Tasks") {
                selectDestination(.tasks)
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(!canNavigate)
            Button("Pages") {
                selectDestination(.pages)
            }
            .keyboardShortcut("3", modifiers: .command)
            .disabled(!canNavigate)
            Button("Connectors") {
                selectDestination(.connectors)
            }
            .keyboardShortcut("4", modifiers: .command)
            .disabled(!canNavigate)
            Button("Memory") {
                selectDestination(.memory)
            }
            .keyboardShortcut("5", modifiers: .command)
            .disabled(!canNavigate)
        }
        CommandMenu("Workspace") {
            Button("Search") {
                openSearch()
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(!canNavigate)
            Button("Stop answer") {
                stopAnswer()
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(isModal || !hasActiveAnswer)
            Button("Save") {
                saveCurrent()
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!canSave)
            Button("Close") {
                escape()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(!canEscape)
            #if os(iOS)
            Divider()
            Button("Settings") {
                guard !isModal else {
                    return
                }
                workspace.leave(.main) {
                    chrome.isDrawerOpen = false
                    workspace.router.presentSheet(.settings)
                }
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(isModal)
            #endif
        }
        #if os(macOS)
        CommandGroup(replacing: .appSettings) {
            SettingsLink {
                Text("Settings…")
            }
            .keyboardShortcut(",", modifiers: .command)
        }
        #endif
    }
}
