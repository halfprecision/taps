import Foundation
import SwiftUI
import TapsCore

private enum ProviderSheet: Identifiable {
    case add
    case edit(Provider)

    var id: String {
        switch self {
        case .add:
            return "add"
        case .edit(let provider):
            return "edit-\(provider.id)"
        }
    }
}

struct ProvidersScreen: View {
    let manager: ProvidersModel

    @Environment(\.dismiss) private var dismiss
    @State private var sheet: ProviderSheet?

    var body: some View {
        NavigationStack {
            Form {
                if let problem = manager.problem {
                    Section {
                        Text(problem)
                            .foregroundStyle(.red)
                    }
                }
                if manager.isLoading && manager.listing == nil {
                    Section {
                        ProgressView()
                    }
                }
                if let listing = manager.listing {
                    if listing.providers.isEmpty {
                        Section {
                            Text("No providers yet.")
                        }
                    }
                    if !manager.managed.isEmpty {
                        Section("Added in the app") {
                            ForEach(manager.managed) { provider in
                                managedRow(provider)
                            }
                        }
                    }
                    if !manager.configured.isEmpty {
                        Section {
                            ForEach(manager.configured) { provider in
                                rowContent(provider, isEditable: false)
                            }
                        } header: {
                            Text("Set on the server")
                        } footer: {
                            Text("These are set in the server's configuration and can only be changed there.")
                        }
                    }
                    if !manager.canManage {
                        Section {
                            Text("This server does not allow changes from the app.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Providers")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
                if manager.canManage {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            sheet = .add
                        } label: {
                            Label("Add provider", systemImage: "plus")
                        }
                    }
                }
            }
            .task {
                await manager.load()
            }
            .refreshable {
                await manager.load()
            }
            .sheet(item: $sheet) { target in
                switch target {
                case .add:
                    ProviderForm(manager: manager, editing: nil, onSaved: { _ in })
                        .preferredColorScheme(.dark)
                        .providerSheetChrome()
                case .edit(let provider):
                    ProviderForm(manager: manager, editing: provider, onSaved: { _ in })
                        .preferredColorScheme(.dark)
                        .providerSheetChrome()
                }
            }
        }
    }

    private func managedRow(_ provider: Provider) -> some View {
        Group {
            if manager.canManage {
                Button {
                    sheet = .edit(provider)
                } label: {
                    rowContent(provider, isEditable: true)
                }
                .buttonStyle(.plain)
            } else {
                rowContent(provider, isEditable: false)
            }
        }
    }

    private func rowContent(_ provider: Provider, isEditable: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.displayName)
                if let detail = secondaryText(for: provider) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if isEditable {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func secondaryText(for provider: Provider) -> String? {
        if provider.enabled == false {
            return "Off"
        }
        if provider.available == false {
            return "Unavailable"
        }
        if let model = provider.defaultModel,
           !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return model
        }
        return nil
    }
}

extension View {
    @ViewBuilder
    func providerSheetChrome() -> some View {
        #if os(macOS)
        self
            .frame(minWidth: 440, minHeight: 420)
            .formStyle(.grouped)
        #else
        self
        #endif
    }
}
