import TapsCore
import SwiftUI

struct ProblemNote: View {
    let problem: ConnectionProblem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(problem.title)
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
            Text(problem.advice)
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct ActionButton: View {
    let title: String
    let isWorking: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isWorking {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Palette.userBubbleText.color)
                }
                Text(title)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.userBubbleText.color)
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 50)
            .frame(maxWidth: .infinity)
            .background(
                (isEnabled && !isWorking ? Palette.action : Palette.selection).color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled || isWorking)
    }
}

struct SetupScreen: View {
    @Bindable var model: SetupModel
    let manager: ProvidersModel?
    @AccessibilityFocusState private var problemFocused: Bool
    @State private var showsAddProvider = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if model.step == .address {
                    addressStep
                } else {
                    assistantStep
                }
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.horizontal, Metrics.textMargin)
            .padding(.vertical, 44)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(Palette.background.color.ignoresSafeArea())
        .onChange(of: model.problem) { _, newValue in
            if newValue != nil {
                problemFocused = true
            }
        }
        .task(id: manager.map { ObjectIdentifier($0) }) {
            if model.providers.isEmpty, let manager {
                await manager.load()
            }
        }
        .sheet(isPresented: $showsAddProvider) {
            if let manager {
                ProviderForm(manager: manager, editing: nil, onSaved: { provider in
                    Task {
                        await model.use(provider)
                    }
                })
                .preferredColorScheme(.dark)
                .providerSheetChrome()
            }
        }
    }

    private var addressStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect to your server")
                .font(TypeToken.pageTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Text("Taps runs on a server of your own. Enter its address.")
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
            TextField(
                "http://localhost:8787",
                text: $model.addressText,
                prompt: Text("http://localhost:8787")
                    .foregroundStyle(Palette.textHint.color)
            )
            .font(TypeToken.code.font)
            .foregroundStyle(Palette.textPrimary.color)
            .tint(Palette.action.color)
            .textFieldStyle(.plain)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(
                Palette.surface.color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .addressFieldInput()
            .onSubmit { submit() }
            if let problem = model.problem {
                ProblemNote(problem: problem)
                    .accessibilityFocused($problemFocused)
            }
            ActionButton(
                title: "Connect",
                isWorking: model.isWorking,
                isEnabled: model.canContinue,
                action: submit
            )
            Text("Taps has no sign-in yet, so keep the server on your own network.")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
        }
    }

    private var assistantStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Set up Taps")
                .font(TypeToken.pageTitle.font)
                .foregroundStyle(Palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Text("Choose the provider and model that Taps should use.")
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textSecondary.color)
            if model.providers.isEmpty {
                if let manager, manager.canManage {
                    Text("This server has no provider yet. Add one to get started.")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textSecondary.color)
                    if let problem = model.problem {
                        ProblemNote(problem: problem)
                            .accessibilityFocused($problemFocused)
                    }
                    ActionButton(
                        title: "Add provider",
                        isWorking: manager.isLoading,
                        isEnabled: !manager.isLoading,
                        action: {
                            showsAddProvider = true
                        }
                    )
                    Button {
                        retry()
                    } label: {
                        Text("Try again")
                            .font(TypeToken.secondary.font)
                            .foregroundStyle(Palette.action.color)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("This server has no provider yet. Add one in the server's settings, then try again.")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textSecondary.color)
                    if let problem = model.problem {
                        ProblemNote(problem: problem)
                            .accessibilityFocused($problemFocused)
                    }
                    ActionButton(
                        title: "Try again",
                        isWorking: model.isWorking,
                        isEnabled: !model.isWorking,
                        action: retry
                    )
                }
            } else {
                providerPicker
                TextField(
                    "Model name",
                    text: $model.modelText,
                    prompt: Text("Model name")
                        .foregroundStyle(Palette.textHint.color)
                )
                .font(TypeToken.body.font)
                .foregroundStyle(Palette.textPrimary.color)
                .tint(Palette.action.color)
                .textFieldStyle(.plain)
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .background(
                    Palette.surface.color,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .plainFieldInput()
                .onSubmit { submit() }
                if let problem = model.problem {
                    ProblemNote(problem: problem)
                        .accessibilityFocused($problemFocused)
                }
                ActionButton(
                    title: "Start",
                    isWorking: model.isWorking,
                    isEnabled: model.canContinue,
                    action: submit
                )
            }
            Button {
                model.back()
            } label: {
                Text("Use another server")
                    .font(TypeToken.secondary.font)
                    .foregroundStyle(Palette.action.color)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var providerPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Provider")
                .font(TypeToken.secondary.font)
                .foregroundStyle(Palette.textSecondary.color)
            Picker(
                "Provider",
                selection: Binding(
                    get: { model.selectedProvider ?? model.providers.first?.id ?? "" },
                    set: { newValue in
                        if !newValue.isEmpty {
                            model.chooseProvider(newValue)
                        }
                    }
                )
            ) {
                ForEach(model.providers) { provider in
                    Text(provider.pickerLabel).tag(provider.id)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(
                Palette.surface.color,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
    }

    private func submit() {
        guard model.canContinue, !model.isWorking else {
            return
        }
        Task {
            await model.submit()
        }
    }

    private func retry() {
        guard !model.isWorking else {
            return
        }
        Task {
            await model.retry()
        }
    }
}

private extension View {
    @ViewBuilder
    func addressFieldInput() -> some View {
        #if os(iOS)
        self
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        self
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
        #endif
    }
}
