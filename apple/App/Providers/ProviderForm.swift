import SwiftUI
import TapsCore

struct ProviderForm: View {
    let manager: ProvidersModel
    let editing: Provider?
    let onSaved: (Provider) -> Void

    @State private var draft: ProviderDraft
    @State private var showsDeleteConfirmation = false
    @Environment(\.dismiss) private var dismiss

    init(manager: ProvidersModel, editing: Provider?, onSaved: @escaping (Provider) -> Void) {
        self.manager = manager
        self.editing = editing
        self.onSaved = onSaved
        _draft = State(initialValue: editing.map { ProviderDraft(provider: $0) } ?? ProviderDraft())
    }

    private var isNew: Bool {
        editing == nil
    }

    private var isAPI: Bool {
        draft.kind == "chat-completions"
    }

    private var savedKeyPreview: String? {
        guard let editing, editing.hasApiKey == true else {
            return nil
        }
        return editing.apiKeyPreview ?? "API key"
    }

    private var canSave: Bool {
        draft.canSave(isNew: isNew)
    }

    private var tokenBinding: Binding<String> {
        Binding(
            get: { manager.tokenText },
            set: { manager.tokenText = $0 }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                if let problem = manager.problem {
                    Section {
                        Text(problem)
                            .foregroundStyle(.red)
                    }
                }
                if isNew, !manager.addableCommandProviders.isEmpty {
                    Section {
                        Picker("Type", selection: $draft.kind) {
                            Text("API").tag("chat-completions")
                            ForEach(manager.addableCommandProviders) { provider in
                                Text(provider.name).tag(provider.kind)
                            }
                        }
                    }
                }
                if isAPI {
                    apiSection
                } else {
                    commandSection
                }
                if manager.needsAdminToken {
                    Section {
                        SecureField("Admin token", text: tokenBinding)
                            .plainFieldInput()
                    } footer: {
                        Text("This server asks for an admin token before providers can be changed. It is kept in the keychain on this device.")
                    }
                }
                if let editing {
                    Section {
                        Button("Delete provider", role: .destructive) {
                            showsDeleteConfirmation = true
                        }
                        .disabled(manager.isWorking)
                        .confirmationDialog(
                            "Delete this provider?",
                            isPresented: $showsDeleteConfirmation,
                            titleVisibility: .visible
                        ) {
                            Button("Delete provider", role: .destructive) {
                                Task {
                                    await delete(editing)
                                }
                            }
                            Button("Cancel", role: .cancel) {}
                        }
                    }
                }
            }
            .navigationTitle(editing?.displayName ?? "Add provider")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if manager.isWorking {
                        ProgressView()
                    } else {
                        Button("Save") {
                            Task {
                                await save()
                            }
                        }
                        .disabled(!canSave)
                    }
                }
            }
            .interactiveDismissDisabled(manager.isWorking)
            .onAppear {
                manager.clearProblem()
                manager.tokenText = ""
            }
            .onDisappear {
                manager.clearProblem()
                manager.tokenText = ""
            }
        }
    }

    private var apiSection: some View {
        Section {
            if !isNew {
                Toggle("Enabled", isOn: $draft.enabled)
            }
            TextField("Name", text: $draft.name)
            TextField(
                "Base URL",
                text: $draft.baseUrl,
                prompt: Text("https://api.example.com/v1")
            )
            .urlFieldInput()
            SecureField(
                "API key",
                text: $draft.apiKey,
                prompt: Text(savedKeyPreview ?? "API key")
            )
            .plainFieldInput()
            .disabled(draft.removesKey)
            if savedKeyPreview != nil {
                Toggle("Remove saved key", isOn: $draft.removesKey)
            }
            TextField("Default model", text: $draft.defaultModel)
                .plainFieldInput()
        } footer: {
            if savedKeyPreview != nil {
                Text("Leave empty to keep the saved key.")
            } else if isNew {
                Text("Works with servers that speak the chat completions API.")
            }
        }
    }

    private var commandSection: some View {
        Section {
            if !isNew {
                Toggle("Enabled", isOn: $draft.enabled)
            }
            TextField("Name", text: $draft.name)
            TextField("Default model", text: $draft.defaultModel)
                .plainFieldInput()
        } footer: {
            Text("This program runs on your server with its own sign-in.")
        }
    }

    private func save() async {
        guard canSave, !manager.isWorking else {
            return
        }
        if let saved = await manager.save(draft, editing: editing) {
            onSaved(saved)
            dismiss()
        }
    }

    private func delete(_ provider: Provider) async {
        guard !manager.isWorking else {
            return
        }
        if await manager.delete(provider) {
            dismiss()
        }
    }
}

private extension View {
    @ViewBuilder
    func urlFieldInput() -> some View {
        #if os(iOS)
        self
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        self
            .autocorrectionDisabled()
        #endif
    }

    @ViewBuilder
    func plainFieldInput() -> some View {
        #if os(iOS)
        self
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        self
            .autocorrectionDisabled()
        #endif
    }
}
