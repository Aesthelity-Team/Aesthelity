import SwiftUI

/// One "Save all to account" button for Manage Routines. It saves a private copy including the profile, routines and journal,
/// the same action as Settings and the sign-out dialog.
struct RoutineSaveAllRow: View {
    @ObservedObject var routines: RoutineStore
    @EnvironmentObject private var profile: SkinProfileStore
    @EnvironmentObject private var products: ManualProductStore
    @ObservedObject private var auth = FirebaseAuthService.shared
    @State private var busy = false
    @State private var message: String?
    @State private var messageIsError = false
    private let status = AccountBackupStatus()

    private var canSave: Bool {
        AccountBackup.isAvailable(profile: profile, products: products, routines: routines)
    }

    private var caption: String {
        if let message { return message }
        return canSave ? "Saves your profile, all your routines and journal entries." : "Sign in to an account to save."
    }

    var body: some View {
        HStack(spacing: 12) {
            if busy {
                ProgressView()
            } else {
                Button {
                    save()
                } label: {
                    Label("Save all to account", systemImage: "icloud.and.arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                }
                .disabled(!canSave)
                .accessibilityIdentifier("routines-save-all")
            }
            Text(caption)
                .font(.system(size: 12))
                .foregroundStyle(messageIsError ? Color(hex: "#842029") : Color(hex: "#625478"))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("routines-save-all-message")
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .onChange(of: auth.userId) { _, _ in message = nil }
    }

    private func save() {
        busy = true
        message = nil
        messageIsError = false
        Task { @MainActor in
            defer { busy = false }
            do {
                let api = try AccountDataAPI.configured()
                try await AccountBackup.saveAll(
                    profile: profile.profile,
                    routines: routines.routines,
                    products: products.products,
                    notifications: AccountBackup.localNotificationPreferences(),
                    journal: JournalStore.shared.entriesForAccountCopy,
                    using: api
                )
                status.markSaved(for: api.identity.uid)
                message = "Saved to your account."
            } catch {
                messageIsError = true
                message = "Could not save. " + error.localizedDescription
            }
        }
    }
}
