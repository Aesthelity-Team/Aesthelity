import SwiftUI

/// The sign-out choices, shared by Settings and Profile.
///
/// - Save to account & sign out: saves a private copy including the journal, and signs out only if that worked.
/// - Sign out & erase this phone: signs out and removes the personal data kept on this phone.
struct SignOutDialog: ViewModifier {
    @Binding var isPresented: Bool
    let onSignedOut: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                SignOutSheet(onSignedOut: onSignedOut)
            }
    }
}

/// Bottom sheet that explains what signing out does and lets the person choose to save first.
private struct SignOutSheet: View {
    let onSignedOut: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var profile: SkinProfileStore
    @EnvironmentObject private var products: ManualProductStore
    @ObservedObject private var routines: RoutineStore = .shared
    @ObservedObject private var journal: JournalStore = .shared
    @ObservedObject private var auth = FirebaseAuthService.shared
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var task: Task<Void, Never>?
    @State private var contentHeight: CGFloat = 0

    private var canSaveToAccount: Bool {
        AccountBackup.isAvailable(profile: profile, products: products, routines: routines)
    }

    private var lastSaved: Date? {
        AccountBackupStatus().lastSaved(for: auth.userId)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                header
                onThisPhoneCard
                if let errorMessage {
                    errorBanner(errorMessage)
                }
                actions
            }
            .padding(AppTheme.Spacing.xl)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .background(AppTheme.Semantic.surfaceBase)
        // Fits the sheet to its content so every choice is visible without scrolling.
        .presentationDetents(contentHeight > 0 ? [.height(contentHeight)] : [.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(saving)
        .onDisappear { task?.cancel() }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Image(systemName: "rectangle.portrait.and.arrow.right")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(AppTheme.Semantic.inkAccent)
                .accessibilityHidden(true)
            Text("Sign out?")
                .font(AppTheme.Typography.title)
                .foregroundStyle(AppTheme.Semantic.inkPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("To keep your skin details private, signing out removes them from this phone.")
                .font(AppTheme.Typography.body)
                .foregroundStyle(AppTheme.Semantic.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var onThisPhoneCard: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text("ON THIS PHONE")
                .font(AppTheme.Typography.captionBold)
                .foregroundStyle(AppTheme.Semantic.inkSecondary)
            summaryRow("person.crop.circle", profile.profile.isComplete ? "Your skin profile" : "Your skin profile (not finished)")
            summaryRow("list.bullet.rectangle", countText(routines.routines.count, one: "routine", many: "routines"))
            summaryRow("drop", countText(products.products.count, one: "product you added", many: "products you added"))
            summaryRow("book", countText(journal.entries.count, one: "journal entry", many: "journal entries"))
            Divider().overlay(AppTheme.Semantic.lineHairline)
            savedStatusRow
        }
        .padding(AppTheme.Spacing.screenPadding)
        .background(AppTheme.Semantic.surfaceRaised, in: RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                .stroke(AppTheme.Semantic.lineHairline, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var savedStatusRow: some View {
        if !canSaveToAccount {
            summaryRow("exclamationmark.triangle", "Saving to your account isn't available right now, so these will be lost when you sign out.")
        } else if let lastSaved {
            summaryRow("checkmark.icloud", "Last saved from this phone \(lastSaved.formatted(.relative(presentation: .named))). Save again to include recent changes.")
        } else {
            summaryRow("icloud.slash", "No record of a save from this phone.")
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Color(hex: "#842029"))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text("Couldn't finish signing out")
                    .font(AppTheme.Typography.rowSemibold)
                Text(message + " You're still signed in and nothing on this phone was erased.")
                    .font(AppTheme.Typography.caption13)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Color(hex: "#842029"))
        }
        .padding(AppTheme.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: "#F8D7DA"), in: RoundedRectangle(cornerRadius: AppTheme.Radius.standard, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("signOut.error")
    }

    private var actions: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            if canSaveToAccount {
                BrandPillButton(saving ? "Saving…" : "Save & sign out", systemImage: "icloud.and.arrow.up", isLoading: saving) {
                    saveThenSignOut()
                }
                .disabled(saving)
                .accessibilityIdentifier("signOut.saveFirst")
            }

            LabeledButton(canSaveToAccount ? "Sign out without saving" : "Erase & sign out", variant: .destructive) {
                finishSignOut()
            }
            .disabled(saving)
            .accessibilityIdentifier("signOut.erase")

            LabeledButton(saving ? "Stop saving" : "Cancel", variant: .tertiary) {
                if saving {
                    // Stopping the save keeps the person signed in with everything still on this phone.
                    task?.cancel()
                } else {
                    dismiss()
                }
            }
            .accessibilityIdentifier("signOut.cancel")
        }
    }

    // MARK: - Helpers

    private func summaryRow(_ systemImage: String, _ text: String) -> some View {
        Label {
            Text(text)
                .font(AppTheme.Typography.rowRegular)
                .foregroundStyle(AppTheme.Semantic.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(AppTheme.Semantic.inkAccent)
                .frame(width: 24)
        }
    }

    private func countText(_ count: Int, one: String, many: String) -> String {
        count == 0 ? "No \(many)" : "\(count) \(count == 1 ? one : many)"
    }

    // MARK: - Actions

    private func saveThenSignOut() {
        errorMessage = nil
        saving = true
        task = Task { @MainActor in
            defer { saving = false }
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
                try Task.checkCancellation()
                AccountBackupStatus().markSaved(for: api.identity.uid)
                finishSignOut()
            } catch is CancellationError {
                // Stopping or leaving cancels the save; the user stays signed in.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Erases first. If erasing fails the user stays signed in, so nothing is left behind unnoticed.
    private func finishSignOut() {
        errorMessage = nil
        let userId = auth.userId
        do {
            try PersonalDataEraser.eraseAll(profile: profile, products: products, routines: routines, userId: userId,
                                            journal: JournalStore.shared)
        } catch {
            errorMessage = "Your data on this phone could not be erased."
            return
        }
        FirestoreSyncService.shared.stopRoutineListener()
        AccountBackupStatus().clearErasedOnPhone(for: userId)
        try? auth.signOut()
        dismiss()
        onSignedOut()
    }
}

extension View {
    func signOutDialog(isPresented: Binding<Bool>, onSignedOut: @escaping () -> Void) -> some View {
        modifier(SignOutDialog(isPresented: isPresented, onSignedOut: onSignedOut))
    }
}

#Preview("Sign out content") {
    SignOutSheet {}
        .environmentObject(SkinProfileStore())
        .environmentObject(ManualProductStore())
}

#Preview("Sign out sheet") {
    Color.clear
        .signOutDialog(isPresented: .constant(true)) {}
        .environmentObject(SkinProfileStore())
        .environmentObject(ManualProductStore())
}
