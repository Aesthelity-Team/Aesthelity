import SwiftUI

/// Settings row: "Save" sends the profile and routines to the account together (the same action as the
/// sign-out dialog), and "Revert" puts this phone back to the last saved copy after a confirmation.
struct SaveToAccountRow: View {
    @EnvironmentObject private var profile: SkinProfileStore
    @EnvironmentObject private var products: ManualProductStore
    @ObservedObject private var routines: RoutineStore = .shared
    @ObservedObject private var auth = FirebaseAuthService.shared
    @State private var busy = false
    @State private var message: String?
    @State private var messageIsError = false
    @State private var lastSaved: Date?
    @State private var pendingCopy: AccountBackup.SavedCopy?
    @State private var pendingIdentity: AccountIdentity?
    @State private var showRevert = false
    private let status = AccountBackupStatus()

    private var canSave: Bool {
        AccountBackup.isAvailable(profile: profile, products: products, routines: routines)
    }

    private var caption: String {
        if let message { return message }
        if !canSave { return "Sign in to an account to save your profile and routines to it." }
        return "Saves your profile, routines and their latest analyses to your account. Only you can open them."
    }

    /// Always visible once signed in, so the time does not disappear when a message appears.
    private var lastSavedLine: String {
        guard let lastSaved else { return "Not saved to your account yet." }
        return "Last saved \(lastSaved.formatted(date: .abbreviated, time: .shortened))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Account copy")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Constants.semanticInkBrand)
                if canSave {
                    Text(lastSavedLine)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Constants.semanticInkBrand)
                        .accessibilityIdentifier("settings.lastSaved")
                }
                Text(caption)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(messageIsError ? Color(hex: "#842029") : Constants.semanticInkAccent)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.saveToAccountMessage")
            }
            if busy {
                ProgressView()
            } else {
                HStack(spacing: 18) {
                    Button("Revert to last saved") { revert() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("settings.revertToSaved")
                    Button("Save") { save() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("settings.saveToAccount")
                    Spacer(minLength: 0)
                }
                .font(.system(size: 14, weight: .semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Constants.semanticSurfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(red: 0.49, green: 0.52, blue: 0.72), lineWidth: 1.2)
        )
        .onAppear { lastSaved = status.lastSaved(for: auth.userId) }
        .onChange(of: auth.userId) { _, newValue in
            lastSaved = status.lastSaved(for: newValue)
            message = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .accountBackupStatusChanged)) { _ in
            lastSaved = status.lastSaved(for: auth.userId)
            if lastSaved == nil {
                message = nil
                messageIsError = false
            }
        }
        .confirmationDialog("Revert to last saved?", isPresented: $showRevert, titleVisibility: .visible) {
            Button("Revert to last saved", role: .destructive) { applyRevert() }
            Button("Cancel", role: .cancel) { clearPending() }
        } message: {
            Text(revertMessage)
        }
    }

    private var revertMessage: String {
        let when = lastSaved.map { " (" + $0.formatted(date: .abbreviated, time: .shortened) + ")" } ?? ""
        return "Your profile and routines on this phone will be replaced with the copy you last saved to your account\(when). Changes made since then will be lost."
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
                let now = Date()
                status.markSaved(at: now, for: api.identity.uid)
                lastSaved = now
                message = "Saved to your account."
            } catch {
                messageIsError = true
                message = "Could not save. " + error.localizedDescription
            }
        }
    }

    private func revert() {
        busy = true
        message = nil
        messageIsError = false
        clearPending()
        Task { @MainActor in
            defer { busy = false }
            do {
                let api = try AccountDataAPI.configured()
                let copy = try await AccountBackup.fetchSavedCopy(using: api, includeJournal: true)
                if copy.isEmpty {
                    message = "No saved copy found yet. Save first, then you can revert to it."
                    return
                }
                pendingCopy = copy
                pendingIdentity = api.identity
                showRevert = true
            } catch {
                messageIsError = true
                message = "Could not load your saved copy. " + error.localizedDescription
            }
        }
    }

    private func applyRevert() {
        guard let copy = pendingCopy, let identity = pendingIdentity else { return }
        do {
            try AccountBackup.apply(copy, profile: profile, routines: routines, journal: JournalStore.shared, expecting: identity)
            message = "Reverted to your last saved copy."
        } catch {
            messageIsError = true
            message = "Could not revert. " + error.localizedDescription
        }
        clearPending()
    }

    private func clearPending() {
        pendingCopy = nil
        pendingIdentity = nil
        showRevert = false
    }
}
