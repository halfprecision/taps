import TapsCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct RootView: View {
    let app: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showStartingSpinner = false

    private var isStarting: Bool {
        if case .starting = app.phase {
            return true
        }
        return false
    }

    private var device: Device {
        #if os(macOS)
        return .mac
        #elseif os(iOS)
        return UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone
        #else
        return .phone
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch app.phase {
        case .starting:
            ZStack {
                Palette.background.color.ignoresSafeArea()
                if showStartingSpinner {
                    ProgressView()
                        .tint(Palette.textPrimary.color)
                }
            }
        case .setup:
            if let setup = app.setup {
                SetupScreen(model: setup, manager: app.providerManager)
            } else {
                ZStack {
                    Palette.background.color.ignoresSafeArea()
                }
            }
        case .unavailable(let problem):
            UnavailableView(app: app, problem: problem)
        case .ready:
            if let session = app.session {
                ReadyShell(app: app, session: session, device: device)
                    .environment(app.connectorManager)
            } else {
                ZStack {
                    Palette.background.color.ignoresSafeArea()
                }
            }
        }
    }

    @ViewBuilder
    private var sizedContent: some View {
        #if os(macOS)
        content.frame(minWidth: Metrics.windowMinWidth, minHeight: Metrics.windowMinHeight)
        #else
        content
        #endif
    }

    var body: some View {
        sizedContent
            .background(Palette.background.color.ignoresSafeArea())
            .preferredColorScheme(.dark)
            .task {
                await app.launch()
            }
            .task(id: isStarting) {
                await updateStartingSpinner(isStarting: isStarting)
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task {
                        await app.resume()
                    }
                }
            }
    }

    private func updateStartingSpinner(isStarting: Bool) async {
        showStartingSpinner = false
        guard isStarting else {
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(400))
        } catch {
            return
        }
        if self.isStarting {
            showStartingSpinner = true
        }
    }
}

private struct ReadyShell: View {
    let app: AppModel
    let session: SessionModel
    let device: Device

    var body: some View {
        GeometryReader { proxy in
            let layout = ShellLayout.resolve(device: device, size: proxy.size)
            switch layout {
            case .phone:
                PhoneShell(app: app, session: session, device: device)
            case .wide:
                WideShell(app: app, session: session, device: device)
            }
        }
    }
}

private struct UnavailableView: View {
    let app: AppModel
    let problem: ConnectionProblem

    var body: some View {
        ZStack {
            Palette.background.color.ignoresSafeArea()
            VStack(spacing: 14) {
                Text(problem.title)
                    .font(TypeToken.sectionTitle.font)
                    .foregroundStyle(Palette.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(problem.advice)
                    .font(TypeToken.body.font)
                    .foregroundStyle(Palette.textSecondary.color)
                    .multilineTextAlignment(.center)
                ActionButton(
                    title: "Try again",
                    isWorking: false,
                    isEnabled: true,
                    action: {
                        Task {
                            await app.retry()
                        }
                    }
                )
                Button {
                    app.changeServer()
                } label: {
                    Text("Change server")
                        .font(TypeToken.secondary.font)
                        .foregroundStyle(Palette.textSecondary.color)
                        .frame(minHeight: Metrics.roundButton)
                        .padding(.horizontal, 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: 360)
            .padding(.horizontal, Metrics.textMargin)
        }
    }
}
