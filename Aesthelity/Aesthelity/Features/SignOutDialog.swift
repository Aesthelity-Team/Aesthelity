import SwiftUI

/// The sign-out choices, shared by Settings and Profile.
///
/// - Save to account & sign out: saves the profile and routines, and signs out only if that worked.
/// - Sign out & erase this phone: signs out and removes the personal data kept on this phone.
struct SignOutDialog: ViewModifier {
    @Binding var isPresented: Bool
    let onSignedOut: () -> Void

    @EnvironmentObject private var profile: SkinProfileStore
    @EnvironmentObject private var products: ManualProductStore
    @ObservedObject private var routines: RoutineStore = .shared
    @ObservedObject private var auth = FirebaseAuthService.shared
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var task: Task<Void, Never>?

    private var canSaveToAccount: Bool {
        AccountBackup.isAvailable(profile: profile, products: products, routines: routines)
    }

    private var message: String {
        let base = "Signing out erases your profile, routines and products from this phone so the next person who uses it cannot see them."
        return canSaveToAccount
            ? base + " Save to your account first to keep them."
            : base + " Saving to an account is not available right now, so they will be lost."
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    func body(content: Content) -> some View {
        content
            .disabled(busy)
            .overlay {
                if busy {
                    ProgressView("Saving to your account…")
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .confirmationDialog("Sign out?", isPresented: $isPresented, titleVisibility: .visible) {
                if canSaveToAccount {
                    Button("Save to account & sign out") { saveThenSignOut() }
                        .accessibilityIdentifier("signOut.saveFirst")
                }
                Button("Sign out & erase this phone", role: .destructive) { eraseAndSignOut() }
                    .accessibilityIdentifier("signOut.erase")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(message)
            }
            .alert("Could not finish signing out", isPresented: errorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text((errorMessage ?? "") + " You are still signed in and nothing on this phone was erased.")
            }
            .onDisappear { task?.cancel() }
    }

    private func saveThenSignOut() {
        busy = true
        task = Task { @MainActor in
            defer { busy = false }
            do {
                let api = try AccountDataAPI.configured()
                try await AccountBackup.saveAll(
                    profile: profile.profile,
                    routines: routines.routines,
                    products: products.products,
                    notifications: AccountBackup.localNotificationPreferences(),
                    using: api
                )
                AccountBackupStatus().markSaved(for: api.identity.uid)
                finishSignOut()
            } catch is CancellationError {
                // Leaving the screen cancels the save; the user stays signed in.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func eraseAndSignOut() {
        finishSignOut()
    }

    /// Erases first. If erasing fails the user stays signed in, so nothing is left behind unnoticed.
    private func finishSignOut() {
        let userId = auth.userId
        do {
            try PersonalDataEraser.eraseAll(profile: profile, products: products, routines: routines, userId: userId)
        } catch {
            errorMessage = "Your data on this phone could not be erased."
            return
        }
        FirestoreSyncService.shared.stopRoutineListener()
        try? auth.signOut()
        onSignedOut()
    }
}

extension View {
    func signOutDialog(isPresented: Binding<Bool>, onSignedOut: @escaping () -> Void) -> some View {
        modifier(SignOutDialog(isPresented: isPresented, onSignedOut: onSignedOut))
    }
}
