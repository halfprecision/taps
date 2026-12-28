import SwiftUI

struct DemoRoot: View {
    let runtime: DemoRuntime
    let chrome: WorkspaceChrome
    var isSettingsWindow = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase

    private var style: InterfaceStyle {
        InterfaceStyle(
            colorScheme: colorScheme,
            contrast: colorSchemeContrast,
            displayScale: displayScale
        )
    }

    var body: some View {
        Group {
            if isSettingsWindow {
                SettingsWindowHost(workspace: runtime.workspace)
                    .id(runtime.generation)
                    .frame(
                        minWidth: 420,
                        minHeight: 420
                    )
                    .background(style.plane.color.ignoresSafeArea())
            } else {
                WorkspaceView(
                    workspace: runtime.workspace,
                    chrome: chrome
                )
                .id(runtime.generation)
            }
        }
        .interfaceStyle(style)
        .frame(
            minWidth: isSettingsWindow
                ? 420
                : (isMac ? GeometryTokens.macMinimumWidth : nil),
            minHeight: isSettingsWindow
                ? 420
                : (isMac ? GeometryTokens.macMinimumHeight : nil)
        )
        .onAppear {
            Task { @MainActor in
                installDemoGroup()
            }
        }
        .task(id: runtime.generation) {
            await MainActor.run {
                chrome.resetNavigation(forGeneration: runtime.generation)
                installDemoGroup()
            }
            if !isSettingsWindow {
                await runtime.start()
            }
        }
        .modifier(LinkNote())
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, !isSettingsWindow {
                Task {
                    _ = await runtime.reconcileOnForeground()
                }
            }
        }
    }

    private var isMac: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    private func installDemoGroup() {
        let controls = runtime.controls
        let workspace = runtime.workspace
        workspace.demoGroup = {
            AnyView(
                DemoGroupView(controls: controls)
            )
        }
    }
}

private struct DemoGroupView: View {
    let controls: DemoControls

    @Environment(\.style) private var style

    private var resetPresented: Binding<Bool> {
        Binding(
            get: { controls.isConfirmingReset },
            set: { newValue in
                if !newValue {
                    controls.cancelStartAgain()
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(title: "Demo")
            SettingsGroup {
                SettingsRow(showsDivider: true) {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(controls.note)
                            .font(TypeStyle.body)
                            .foregroundStyle(style.ink.color)
                        Menu {
                            ForEach(controls.scenarioChoices) { scenario in
                                Button(scenario.title) {
                                    Task {
                                        await controls.selectScenario(scenario)
                                    }
                                }
                            }
                        } label: {
                            RowLabel(
                                title: "Scenario",
                                second: controls.scenario.title,
                                showsArrow: true
                            )
                            .padding(.vertical, Spacing.xs)
                        }
                    }
                    .padding(.vertical, Spacing.xs)
                }
                SettingsRow(showsDivider: true) {
                    Menu {
                        ForEach(DemoConnectivityOption.allCases) { option in
                            Button(option.title) {
                                Task {
                                    await controls.setConnectivity(option)
                                }
                            }
                        }
                    } label: {
                        RowLabel(
                            title: "Connection",
                            second: controls.connectivity.title,
                            showsArrow: true
                        )
                        .padding(.vertical, Spacing.xs)
                    }
                }
                SettingsRow(showsDivider: true) {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        ForEach(
                            Array(controls.disclosureLines.enumerated()),
                            id: \.offset
                        ) { _, line in
                            Text(line)
                                .font(TypeStyle.second)
                                .foregroundStyle(style.quiet.color)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .padding(.vertical, Spacing.sm)
                }
                SettingsRow {
                    HStack {
                        Text(controls.connectivityNote)
                            .font(TypeStyle.second)
                            .foregroundStyle(style.quiet.color)
                        Spacer(minLength: Spacing.sm)
                        TextAction(title: "Start again") {
                            Task {
                                await controls.startAgain()
                            }
                        }
                    }
                    .padding(.vertical, Spacing.xs)
                }
            }
        }
        .alert("Start again?", isPresented: resetPresented) {
            Button("Start again", role: .destructive) {
                Task {
                    await controls.confirmStartAgain()
                }
            }
            Button("Cancel", role: .cancel) {
                controls.cancelStartAgain()
            }
        } message: {
            Text(DemoControls.resetMessage)
        }
    }
}
