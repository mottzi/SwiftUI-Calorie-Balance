import SwiftUI

/// The sender can withdraw invitations without managing individual iCloud links.
struct SharingCancelInvitationsButton: View {
    let runtime: SharingRuntime
    let coordinator: SharingCoordinator

    @State private var confirmation: SharingCoordinator.OutgoingInvitations?

    var body: some View {
        if let invitations = coordinator.outgoingInvitations {
            Divider().padding(.horizontal, 16)
            Button("Cancel pending invitations", systemImage: "trash", role: .destructive) {
                confirmation = invitations
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 16)
            .disabled(runtime.isManagingInvitations || !runtime.preparingInvitations.isEmpty)
            .onDisappear { confirmation = nil }
            .confirmationDialog(
                "Cancel all pending invitations?",
                isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                titleVisibility: .visible,
                presenting: confirmation
            ) { batch in
                Button("Cancel invitations", role: .destructive) {
                    _ = runtime.applyPermissionChange(on: coordinator) {
                        try coordinator.enqueueInvitationCancellations(batch)
                    }
                }
                Button("Keep invitations", role: .cancel) {}
            } message: { _ in
                Text("People you already share with won’t be affected.")
            }
        }
    }
}
