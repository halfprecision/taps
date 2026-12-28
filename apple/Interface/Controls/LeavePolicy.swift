import SwiftUI

struct LeavePolicy: Equatable, Sendable {
    static func unsavedTitle(for name: String?) -> String {
        if let name, !name.isEmpty {
            return "Save changes to “\(name)”?"
        }
        return "Save changes?"
    }

    static func deleteTitle(name: String) -> String {
        "Delete “\(name)”?"
    }

    static func deleteMessage(whatIsLost: String) -> String {
        "\(whatIsLost) This can't be undone."
    }
}

extension View {
    func deleteConfirmation(
        isPresented: Binding<Bool>,
        name: String,
        whatIsLost: String,
        onDelete: @escaping () -> Void
    ) -> some View {
        alert(
            LeavePolicy.deleteTitle(name: name),
            isPresented: isPresented
        ) {
            Button("Delete", role: .destructive) {
                onDelete()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(LeavePolicy.deleteMessage(whatIsLost: whatIsLost))
        }
    }
}

struct LeaveGuardAlert: ViewModifier {
    let workspace: Workspace
    let scope: LeaveScope
    var isActive = true

    private var request: PendingLeaveRequest? {
        guard isActive else {
            return nil
        }
        return workspace.pendingLeave(scope: scope)
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { request != nil },
            set: { _ in }
        )
    }

    func body(content: Content) -> some View {
        content.alert(
            LeavePolicy.unsavedTitle(for: request?.registration.name),
            isPresented: isPresented
        ) {
            Button("Save") {
                workspace.beginSavingPendingLeave(scope)
            }
            Button("Discard", role: .destructive) {
                workspace.discardPendingLeave(scope)
            }
            Button("Keep editing", role: .cancel) {
                workspace.cancelPendingLeave(scope)
            }
        }
    }
}

extension View {
    func leaveGuardAlert(
        workspace: Workspace,
        scope: LeaveScope,
        isActive: Bool = true
    ) -> some View {
        modifier(
            LeaveGuardAlert(
                workspace: workspace,
                scope: scope,
                isActive: isActive
            )
        )
    }
}
