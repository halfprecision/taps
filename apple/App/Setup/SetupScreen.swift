import SwiftUI
import TapsCore

struct SetupScreen: View {
    @Bindable var model: SetupModel
    let manager: ProvidersModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pageID: String {
        if model.showsWelcome {
            return "welcome"
        }
        if model.step == .address {
            return "address"
        }
        if manager != nil {
            return "guided"
        }
        return "loading"
    }

    private var pageTransition: AnyTransition {
        if reduceMotion {
            return .identity
        }
        return .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity)
        )
    }

    var body: some View {
        page
            .id(pageID)
            .transition(pageTransition)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: pageID)
            .background(Palette.background.color.ignoresSafeArea())
    }

    @ViewBuilder
    private var page: some View {
        if model.showsWelcome {
            WelcomePage {
                model.begin()
            }
        } else if model.step == .address {
            AddressPage(model: model)
        } else if let manager {
            GuidedSetupView(setup: model, manager: manager)
                .id(ObjectIdentifier(manager))
        } else {
            ZStack {
                Palette.background.color.ignoresSafeArea()
                ProgressView()
                    .tint(Palette.textPrimary.color)
            }
        }
    }
}

private struct WelcomePage: View {
    let onBegin: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // A background, so the glow never makes the page wider than the screen.
                TapsMark(gaze: .idle, width: 260)
                    .frame(height: 320)
                    .background {
                        SetupGlow(size: 420)
                    }
                Text("One assistant,\non your own server")
                    .font(TypeToken.pageTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text("Setup takes about a minute.")
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 440)
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PillButton(title: "Set up Taps", action: onBegin)
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .background(Palette.background.color.ignoresSafeArea(edges: .bottom))
        }
        .background(Palette.background.color.ignoresSafeArea())
    }
}

private struct AddressPage: View {
    @Bindable var model: SetupModel
    @AccessibilityFocusState private var problemFocused: Bool

    private var addressBinding: Binding<String> {
        Binding(
            get: { model.addressText },
            set: { model.addressText = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            FlowHeader(onBack: {
                model.back()
            }) {
                SetupProgress(current: 1, total: 5)
            }
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.top, 12)
            .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Where is your server?")
                        .font(TypeToken.pageTitle.font)
                        .foregroundStyle(Palette.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                    Text("Taps runs on a server of your own. Enter its address.")
                        .font(TypeToken.body.font)
                        .foregroundStyle(Palette.textSecondary.color)
                    TextField(
                        "Address",
                        text: addressBinding,
                        prompt: Text(SetupModel.addressExample)
                            .foregroundStyle(Palette.textHint.color)
                    )
                    .font(TypeToken.code.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .tint(Palette.action.color)
                    .textFieldStyle(.plain)
                    .urlFieldInput()
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .background(
                        Palette.surface.color,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .disabled(model.isWorking)
                    .onSubmit {
                        submit()
                    }
                    if let problem = model.problem {
                        ProblemNote(problem: problem)
                            .accessibilityFocused($problemFocused)
                    }
                    Text("Taps has no sign-in yet, so keep the server on your own network.")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                }
                .frame(maxWidth: 440, alignment: .leading)
                .padding(.horizontal, Metrics.controlMargin)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PillButton(
                title: "Connect",
                isWorking: model.isWorking,
                isEnabled: model.canContinue,
                action: submit
            )
            .padding(.horizontal, Metrics.controlMargin)
            .padding(.top, 8)
            .padding(.bottom, 12)
            .background(Palette.background.color.ignoresSafeArea(edges: .bottom))
        }
        .background(Palette.background.color.ignoresSafeArea())
        .onChange(of: model.problem) { _, newValue in
            if newValue != nil {
                problemFocused = true
            }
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
}
