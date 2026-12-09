//
//  SettingsView.swift
//  Aesthelity
//
//  Settings screen for Aesthelity Routine Optimizer.
//

import SwiftUI

// MARK: - Custom Pill Toggle Style

/// Custom toggle style matching the Aesthelity design specification:
/// - ON state: Periwinkle background (#7C83BC) with smooth white thumb
/// - OFF state: Soft lavender background (#DFD8F5) with smooth white thumb
public struct AesthelityPillToggleStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Button(action: {
            configuration.isOn.toggle()
        }) {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(
                        configuration.isOn
                            ? Color(red: 0.49, green: 0.51, blue: 0.74)
                            : Color(red: 0.88, green: 0.86, blue: 0.95)
                    )
                    .frame(width: 52, height: 30)

                Circle()
                    .fill(Color.white)
                    .frame(width: 24, height: 24)
                    .padding(.horizontal, 3)
                    .shadow(color: Color.black.opacity(0.12), radius: 2, x: 0, y: 1)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.6)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel { _ in configuration.label }
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .animation(reduceMotionAnimation(.spring(response: 0.25, dampingFraction: 0.7), reduceMotion: reduceMotion), value: configuration.isOn)
    }
}

// MARK: - Privacy information

/// Plain-language description of how each kind of personal data is handled.
/// Kept as data so a test can check that every required topic is explained.
enum PrivacyInformation {
    struct Topic: Equatable {
        let title: String
        let body: String
    }

    static let topics: [Topic] = [
        Topic(
            title: "Profile",
            body: "Your skin type, concerns and recorded allergies are saved on this phone. They are not uploaded unless you choose Save to account in your profile."
        ),
        Topic(
            title: "Routines",
            body: "Your routines and the products in them are saved on this phone. A copy goes to your signed-in account only when you choose Save to account, and only you can open it. You can delete that copy at any time below."
        ),
        Topic(
            title: "Journal",
            body: "Your skin journal entries are stored on this phone. A private copy goes to your account when you choose to save to your account, including when you choose Save and sign out. Erasing this phone or deleting the account copy removes only the copy you select."
        ),
        Topic(
            title: "Reactions",
            body: "Reaction logging isn't available yet, so Aesthelity does not collect or store reaction data. Allergies and ingredients to avoid are kept only in your skin profile on this phone."
        ),
        Topic(
            title: "Analysis",
            body: "When you analyze a routine, its ingredient lists, your recorded allergies and your skin type are sent over a secure connection to Aesthelity's analysis service. It uses an AI service to read ingredient names and write plain-language results, and may keep a saved copy of ingredient explanations (without your account details) so repeat requests are faster. Your results are saved on this phone, and go to your account only when you choose Save to account."
        )
    ]
}

// MARK: - Accessibility information

/// Plain-language description of the accessibility support built into Aesthelity.
/// Kept as data so a test can check that every supported feature is explained.
enum AccessibilitySupportInfo {
    struct Topic: Equatable {
        /// Stable identifier used for accessibility identifiers in the Settings row.
        let id: String
        let title: String
        let body: String
        /// Whether this row is a real in-app switch, or always-on compliance work
        /// that's shown as a locked toggle because there's no reduced mode to fall back to.
        let isUserConfigurable: Bool
    }

    static let topics: [Topic] = [
        Topic(
            id: "voiceOver",
            title: "VoiceOver",
            body: "Buttons, tabs and controls have clear spoken labels, and purely decorative icons are hidden from VoiceOver. Always on — there's no reduced version of this to switch to.",
            isUserConfigurable: false
        ),
        Topic(
            id: "reduceMotion",
            title: "Reduce Motion",
            body: "Skip animations in Aesthelity. This is also turned on automatically when Reduce Motion is on system-wide.",
            isUserConfigurable: true
        ),
        Topic(
            id: "colorContrast",
            title: "Color contrast",
            body: "Text and icons are checked against WCAG 2.1 AA contrast guidelines so they stay readable against their backgrounds. Always on.",
            isUserConfigurable: false
        ),
        Topic(
            id: "touchTargets",
            title: "Touch targets",
            body: "Buttons and other controls keep at least a 44×44pt tap area, even when the icon itself is smaller. Always on.",
            isUserConfigurable: false
        )
    ]
}

// MARK: - Main SettingsView

/// Dedicated Settings screen for Aesthelity managing skin profile details, notification preferences, and privacy controls.
public struct SettingsView: View {
    // MARK: - Properties & Callbacks
    public var skinType: String
    public var concerns: String
    public var showsTabBar: Bool
    public var selectedTab: Int
    public var onBack: (() -> Void)?
    public var onSelectTab: ((Int) -> Void)?
    public var onDeleteScanHistory: (() -> Void)?
    public var onSignOut: (() -> Void)?
    /// Opens the skin profile editor. Nil hides the Edit button.
    public var onEditSkinProfile: (() -> Void)?

    // MARK: - Local State
    @ObservedObject private var authService = FirebaseAuthService.shared
    @ObservedObject private var syncService = FirestoreSyncService.shared
    @State public var amRoutineReminder: Bool
    @State public var pmRoutineReminder: Bool
    @State public var scanAlertsEnabled: Bool
    @State private var quietHoursStart: Int = NotificationPreferences.defaultQuietHoursStart
    @State private var quietHoursEnd: Int = NotificationPreferences.defaultQuietHoursEnd
    @State private var showingDeleteAlert: Bool = false
    @State private var showingDeleteConfirmationToast: Bool = false
    @State private var showingSignOutAlert: Bool = false
    @AppStorage(ScanHistoryStore.clearedKey) private var scanHistoryCleared = false
    @AppStorage(prefersReducedMotionDefaultsKey) private var prefersReducedMotion = false
    @EnvironmentObject private var profileStore: SkinProfileStore
    @EnvironmentObject private var productStore: ManualProductStore
    @State private var showingErasePhoneAlert = false
    @State private var erasePhoneResult: AccountCopyResult?
    @State private var showingClearProfileAlert = false
    @State private var showingClearProfileFailed = false
    @State private var showingDeleteAccountCopyAlert = false
    @State private var deletingAccountCopy = false
    @State private var accountCopyResult: AccountCopyResult?

    /// What happened when the person asked to delete their account copy.
    private struct AccountCopyResult: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }
    private let preferencesStore = NotificationPreferencesStore()
    
    // Design constants
    private let cardBorderColor = Color(red: 0.49, green: 0.52, blue: 0.72)
    
    public init(
        skinType: String = "Combination · Sensitive",
        concerns: String = "Acne, Redness, Dullness",
        amRoutineReminder: Bool = true,
        pmRoutineReminder: Bool = true,
        scanAlertsEnabled: Bool = true,
        showsTabBar: Bool = false,
        selectedTab: Int = 4,
        onBack: (() -> Void)? = nil,
        onSelectTab: ((Int) -> Void)? = nil,
        onDeleteScanHistory: (() -> Void)? = nil,
        onSignOut: (() -> Void)? = nil,
        onEditSkinProfile: (() -> Void)? = nil
    ) {
        self.onEditSkinProfile = onEditSkinProfile
        self.skinType = skinType
        self.concerns = concerns
        self._amRoutineReminder = State(initialValue: amRoutineReminder)
        self._pmRoutineReminder = State(initialValue: pmRoutineReminder)
        self._scanAlertsEnabled = State(initialValue: scanAlertsEnabled)
        self.showsTabBar = showsTabBar
        self.selectedTab = selectedTab
        self.onBack = onBack
        self.onSelectTab = onSelectTab
        self.onDeleteScanHistory = onDeleteScanHistory
        self.onSignOut = onSignOut
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    // Top Navigation Bar (< Profile)
                    backButtonSection
                        .padding(.top, 16)
                        .padding(.bottom, 16)
                    
                    // Screen Title: Settings
                    titleSection
                        .padding(.bottom, 24)
                    
                    // Section 1: Skin Profile
                    skinProfileSection
                        .padding(.bottom, 24)
                    
                    // Section 2: Notifications
                    notificationsSection
                        .padding(.bottom, 24)

                    // Section 2.5: Accessibility
                    accessibilitySection
                        .padding(.bottom, 24)

                    // Section 3: Privacy & Data
                    privacySection
                        .padding(.bottom, 24)
                    
                    // Section 4: Cloud Sync & Account
                    accountSection
                        .padding(.bottom, 24)
                    
                    // Section 5: Sign Out Button
                    signOutButtonSection
                        .padding(.bottom, showsTabBar ? 24 : 36)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            // Bottom Tab Bar (if displayed standalone)
            if showsTabBar {
                settingsTabBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Constants.semanticSurfaceBase)
        .onAppear { loadSavedPreferences() }
        .onReceive(NotificationCenter.default.publisher(for: .notificationPreferencesRestored)) { _ in
            loadSavedPreferences()
        }
        .signOutDialog(isPresented: $showingSignOutAlert) { onSignOut?() }
        .alert("Erase data on this phone?", isPresented: $showingErasePhoneAlert) {
            Button("Erase", role: .destructive) { erasePhone() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes your skin profile, routines, products you added, saved analyses, journal entries and reminder settings from this phone. You stay signed in. Anything saved to your account stays there and won't come back on its own; use Revert to last saved to bring it back. This can't be undone.")
        }
        .alert(item: $erasePhoneResult) { result in
            Alert(title: Text(result.title), message: Text(result.message), dismissButton: .default(Text("OK")))
        }
        .alert("Clear your skin profile?", isPresented: $showingClearProfileAlert) {
            Button("Clear", role: .destructive) { clearSkinProfile() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes your skin type, concerns, ingredients to avoid and allergies from this phone. Your routines and products stay. Analyses run without them until you add them again.")
        }
        .alert("Couldn't clear your skin profile", isPresented: $showingClearProfileFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your skin profile is unchanged. Please try again.")
        }
        .alert("Delete your account copy?", isPresented: $showingDeleteAccountCopyAlert) {
            Button("Delete", role: .destructive) { deleteAccountCopy() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes your skin profile, routines, products, reminder settings, saved analyses and journal entries from your account. Everything on this phone stays. This can't be undone.")
        }
        .alert(item: $accountCopyResult) { result in
            Alert(title: Text(result.title), message: Text(result.message), dismissButton: .default(Text("OK")))
        }
        .alert("Delete scan history?", isPresented: $showingDeleteAlert) {
            Button("Delete", role: .destructive) {
                ScanHistoryStore().clear()
                onDeleteScanHistory?()
                showingDeleteConfirmationToast = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Are you sure you want to remove all saved product scans? This action cannot be undone.")
        }
        .overlay(alignment: .bottom) {
            if showingDeleteConfirmationToast {
                Text("Scan history deleted")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Constants.semanticInkPrimary.opacity(0.85))
                    .clipShape(Capsule())
                    .padding(.bottom, showsTabBar ? 120 : 40)
                    .transition(.opacity.combined(with: .scale))
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            withAnimation {
                                showingDeleteConfirmationToast = false
                            }
                        }
                    }
            }
        }
    }
    
    // MARK: - Preferences & sign-out helpers
    private var currentPreferences: NotificationPreferences {
        NotificationPreferences(
            amRoutineReminder: amRoutineReminder,
            pmRoutineReminder: pmRoutineReminder,
            scanAlertsEnabled: scanAlertsEnabled,
            quietHoursStart: quietHoursStart,
            quietHoursEnd: quietHoursEnd
        )
    }

    /// Shows the preferences saved for the signed-in account, if there are any.
    private func loadSavedPreferences() {
        guard let saved = preferencesStore.load(for: authService.userId) else { return }
        applyPreferences(saved)
    }

    private func applyPreferences(_ preferences: NotificationPreferences) {
        amRoutineReminder = preferences.amRoutineReminder
        pmRoutineReminder = preferences.pmRoutineReminder
        scanAlertsEnabled = preferences.scanAlertsEnabled
        quietHoursStart = preferences.quietHoursStart
        quietHoursEnd = preferences.quietHoursEnd
    }

    // MARK: - 1. Back Button
    private var backButtonSection: some View {
        Button(action: {
            onBack?()
        }) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Profile")
                    .font(.system(size: 16, weight: .medium))
            }
            .foregroundStyle(Constants.semanticInkBrand)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - 2. Title Section
    private var titleSection: some View {
        Text("Settings")
            .font(.system(size: 34, weight: .bold))
            .foregroundStyle(Constants.semanticInkBrand)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
    
    // MARK: - 3. Skin Profile Section
    private var skinProfileSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Skin Profile")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Constants.semanticInkBrand)
            
            VStack(alignment: .leading, spacing: 12) {
                // Skin Type Row
                VStack(alignment: .leading, spacing: 4) {
                    Text("Skin Type")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Constants.semanticInkBrand)
                    
                    Text(skinType)
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(Constants.semanticInkAccent)
                }
                
                // Thin Divider
                Rectangle()
                    .fill(cardBorderColor.opacity(0.4))
                    .frame(height: 1)
                
                // Concerns Row
                VStack(alignment: .leading, spacing: 4) {
                    Text("Concerns")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Constants.semanticInkBrand)
                    
                    Text(concerns)
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(Constants.semanticInkAccent)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Constants.semanticSurfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(cardBorderColor, lineWidth: 1.2)
            )

            HStack(spacing: 16) {
                if let onEditSkinProfile {
                    Button("Edit skin profile", action: onEditSkinProfile)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Constants.semanticInkBrand)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("settings.editSkinProfile")
                }
                Spacer()
                Button("Clear skin profile", role: .destructive) { showingClearProfileAlert = true }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(hex: "#DC3545"))
                    .frame(minHeight: 44)
                    .disabled(profileStore.profile == .skipped)
                    .accessibilityIdentifier("settings.clearSkinProfile")
            }
        }
    }

    private func clearSkinProfile() {
        do {
            try profileStore.clear()
        } catch {
            showingClearProfileFailed = true
        }
    }

    // MARK: - 4. Notifications Section
    private var notificationsSection: some View {
        NotificationSettingsSection(preferences: Binding(
            get: { currentPreferences },
            set: { newValue in
                applyPreferences(newValue)
                preferencesStore.save(newValue, for: authService.userId)
            }
        ))
    }
    
    // MARK: - 4.5. Accessibility Section
    private var accessibilitySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Accessibility")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Constants.semanticInkBrand)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 0) {
                Text("What Aesthelity supports")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Constants.semanticInkBrand)
                    .padding(.bottom, 12)
                ForEach(Array(AccessibilitySupportInfo.topics.enumerated()), id: \.element.id) { index, topic in
                    accessibilityToggleRow(topic)
                    if index < AccessibilitySupportInfo.topics.count - 1 {
                        Rectangle()
                            .fill(cardBorderColor.opacity(0.4))
                            .frame(height: 1)
                            .padding(.vertical, 12)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Constants.semanticSurfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(cardBorderColor, lineWidth: 1.2)
            )
            .accessibilityIdentifier("settings.accessibilityInfo")

            Button(action: openSystemSettings) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Constants.semanticInkAccent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Open Settings")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Constants.semanticInkBrand)
                        Text("Then go to Accessibility to adjust VoiceOver, text size and Reduce Motion.")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Constants.semanticInkAccent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Constants.semanticLineHairline)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(Constants.semanticSurfaceRaised)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(cardBorderColor, lineWidth: 1.2)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.openSystemSettings")
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    /// One row per supported accessibility feature. Reduce Motion is a real switch;
    /// the rest are shown locked on since they're always-on compliance work, not an
    /// optional mode a person would turn off.
    private func accessibilityToggleRow(_ topic: AccessibilitySupportInfo.Topic) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(topic.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Constants.semanticInkBrand)
                Text(topic.body)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Constants.semanticInkAccent)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            if topic.isUserConfigurable {
                Toggle(topic.title, isOn: $prefersReducedMotion)
                    .labelsHidden()
                    .toggleStyle(AesthelityPillToggleStyle())
                    .accessibilityIdentifier("settings.accessibility.\(topic.id)")
            } else {
                Toggle(topic.title, isOn: .constant(true))
                    .labelsHidden()
                    .toggleStyle(AesthelityPillToggleStyle())
                    .disabled(true)
                    .accessibilityIdentifier("settings.accessibility.\(topic.id)")
                    .accessibilityHint("Always on in Aesthelity")
            }
        }
    }

    // MARK: - 5. Privacy & Data Section
    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Privacy & Data")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Constants.semanticInkBrand)
            
            VStack(alignment: .leading, spacing: 12) {
                Text("How your data is used")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Constants.semanticInkBrand)
                ForEach(PrivacyInformation.topics, id: \.title) { topic in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(topic.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Constants.semanticInkBrand)
                        Text(topic.body)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Constants.semanticInkAccent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Constants.semanticSurfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(cardBorderColor, lineWidth: 1.2)
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings.privacyInfo")
            Button(action: {
                showingDeleteAlert = true
            }) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Delete all scan history")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Constants.semanticInkBrand)
                        
                        Text(scanHistoryCleared ? "No scans saved" : "Remove all saved product scans")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Constants.semanticInkAccent)
                    }

                    Spacer()
                }
                .opacity(scanHistoryCleared ? 0.5 : 1)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(Constants.semanticSurfaceRaised)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(cardBorderColor, lineWidth: 1.2)
                )
            }
            .buttonStyle(.plain)
            .disabled(scanHistoryCleared)
            .accessibilityIdentifier("settings.deleteScanHistory")

            Button(action: { showingErasePhoneAlert = true }) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Erase data on this phone")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(hex: "#DC3545"))

                        Text("Remove your profile, routines, products, analyses and journal entries from this phone without signing out")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Constants.semanticInkAccent)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(Constants.semanticSurfaceRaised)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(cardBorderColor, lineWidth: 1.2)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.erasePhone")
        }
    }

    /// Erases everything personal on this phone; the person stays signed in and the account copy
    /// stays put (and isn't brought back automatically).
    private func erasePhone() {
        let userId = authService.userId
        do {
            try PersonalDataEraser.eraseAll(profile: profileStore, products: productStore,
                                            routines: RoutineStore.shared, userId: userId,
                                            journal: JournalStore.shared)
            applyPreferences(NotificationPreferences())
            AccountBackupStatus().markErasedOnPhone(for: userId)
            erasePhoneResult = AccountCopyResult(
                title: "This phone is erased",
                message: "Your profile, routines, products, analyses, journal entries and reminder settings are gone from this phone. You're still signed in.")
        } catch {
            erasePhoneResult = AccountCopyResult(
                title: "Couldn't erase everything",
                message: "Some of your data may still be on this phone. Please try again.")
        }
    }
    
    // MARK: - 5.5. Cloud Sync & Account Section
    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cloud Sync & Account")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Constants.semanticInkBrand)
            
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(authService.isAuthenticated && !authService.isAnonymous ? (authService.userEmail ?? "Signed in") : "Using this device")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Constants.semanticInkBrand)
                    
                    Text(CloudSyncConfiguration.isEnabled
                         ? "Cloud sync is enabled"
                         : "Automatic cloud sync is off. Use account storage in Profile or My Routines to transfer a copy when a secure backend is configured.")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Constants.semanticInkAccent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                
                Spacer(minLength: 8)
                
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(Constants.semanticSurfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(cardBorderColor, lineWidth: 1.2)
            )
            SaveToAccountRow()

            if authService.isAuthenticated && !authService.isAnonymous {
                deleteAccountCopyRow
            }
        }
    }

    /// Removes what's saved to the account (after confirming). The phone keeps its own copy.
    private var deleteAccountCopyRow: some View {
        Button(action: { showingDeleteAccountCopyAlert = true }) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(deletingAccountCopy ? "Deleting account copy…" : "Delete my account copy")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(hex: "#DC3545"))

                    Text("Remove everything saved to your account. This phone keeps its copy.")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Constants.semanticInkAccent)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                if deletingAccountCopy {
                    ProgressView()
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(Constants.semanticSurfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(cardBorderColor, lineWidth: 1.2)
            )
        }
        .buttonStyle(.plain)
        .disabled(deletingAccountCopy)
        .accessibilityIdentifier("settings.deleteAccountCopy")
    }

    private func deleteAccountCopy() {
        deletingAccountCopy = true
        Task { @MainActor in
            defer { deletingAccountCopy = false }
            do {
                let api = try AccountDataAPI.configured()
                try await AccountBackup.deleteSavedCopy(using: api)
                accountCopyResult = AccountCopyResult(
                    title: "Account copy deleted",
                    message: "Nothing is saved to your account now. Everything on this phone is still here.")
            } catch {
                accountCopyResult = AccountCopyResult(
                    title: "Couldn't delete everything",
                    message: error.localizedDescription + " Some items may already be gone. Try again to finish.")
            }
        }
    }
    
    // MARK: - 5.6. Sign Out Button Section
    private var signOutButtonSection: some View {
        Button(role: .destructive, action: {
            showingSignOutAlert = true
        }) {
            HStack(spacing: 10) {
                Spacer()
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Sign Out")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(Color(hex: "#DC3545"))
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(Color(hex: "#DC3545").opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color(hex: "#DC3545").opacity(0.2), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.signOut")
    }
    
    // MARK: - 6. Bottom Tab Bar
    private var settingsTabBar: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 0) {
                // Tab 0: Home
                tabButton(title: "Home", systemImage: "house", tabIndex: 0)
                
                // Tab 1: Library
                tabButton(title: "Library", systemImage: "books.vertical", tabIndex: 1)
                
                // Tab 2: Scan (Elevated Center Button)
                Button(action: {
                    onSelectTab?(2)
                }) {
                    VStack(spacing: 4) {
                        ZStack {
                            Circle()
                                .fill(Constants.semanticSurfaceAccent.opacity(0.3))
                                .frame(width: 56, height: 56)
                            
                            Image(systemName: "viewfinder")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(Constants.semanticInkPrimary)
                        }
                        .accessibilityHidden(true)

                        Text("Scan")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Constants.semanticInkBrand)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 88)
                    .padding(.bottom, 4)
                }
                .buttonStyle(.plain)
                
                // Tab 3: Explore
                tabButton(title: "Explore", systemImage: "magnifyingglass", tabIndex: 3)
                
                // Tab 4: Profile (Active)
                tabButton(title: "Profile", systemImage: "person", tabIndex: 4)
            }
            .frame(height: 72)
            
            // Safe Area bottom spacer
            Color.clear
                .frame(height: 34)
        }
        .frame(height: 106)
        .frame(maxWidth: .infinity)
        .background(Constants.semanticSurfaceBase)
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundStyle(Constants.semanticLineHairline),
            alignment: .top
        )
    }
    
    private func tabButton(title: String, systemImage: String, tabIndex: Int) -> some View {
        Button(action: {
            onSelectTab?(tabIndex)
        }) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 20))
                    .foregroundStyle(selectedTab == tabIndex ? Constants.semanticInkAccent : Constants.semanticInkBrand)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(selectedTab == tabIndex ? Constants.semanticInkAccent : Constants.semanticInkBrand)

                if selectedTab == tabIndex {
                    Capsule()
                        .fill(Constants.semanticInkAccent)
                        .frame(width: 16, height: 4)
                        .accessibilityHidden(true)
                } else {
                    Color.clear
                        .frame(width: 16, height: 4)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedTab == tabIndex ? .isSelected : [])
    }
}

// MARK: - Notifications (shared by Settings and the routine editors)

/// Every reminder and alert switch in one place. Shown inside Settings, and in a sheet
/// opened from the bottom of each routine editor.
struct NotificationSettingsSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var preferences: NotificationPreferences
    @ObservedObject private var routineStore = RoutineStore.shared
    @State private var routineBeingEdited: RoutineRecord?
    @State private var showingReminderSaveError = false
    
    private let cardBorderColor = Color(red: 0.49, green: 0.52, blue: 0.72)
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Notifications")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Constants.semanticInkBrand)
            
            VStack(spacing: 10) {
                routineRemindersCard(
                    period: .am,
                    title: "Morning Routine Reminders",
                    isOn: $preferences.amRoutineReminder
                )
                
                routineRemindersCard(
                    period: .pm,
                    title: "Evening Routine Reminders",
                    isOn: $preferences.pmRoutineReminder
                )

                quietHoursCard

                notificationCardRow(
                    title: "Ingredient Clash Alerts",
                    subtitle: "Pop-up when a routine analysis finds conflicting ingredients. Clashes always stay listed in the results.",
                    isOn: $preferences.scanAlertsEnabled
                )
                
                comingSoonRow(
                    title: "Weekly Skin Report",
                    subtitle: "A Sunday summary of your routines and skin"
                )
            }
        }
        .sheet(item: $routineBeingEdited) { routine in
            RoutineReminderSheet(routine: routine) { updated in
                routineBeingEdited = nil
                guard let updated else { return }
                do {
                    try routineStore.update(updated)
                } catch {
                    showingReminderSaveError = true
                }
            }
        }
        .alert("Couldn't save reminder", isPresented: $showingReminderSaveError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your reminder change for this routine wasn't saved. Please try again.")
        }
    }
    
    /// The morning or evening switch, with that time of day's routines listed underneath while it is on.
    /// Each routine row opens that routine's own reminder choices.
    private func routineRemindersCard(
        period: RoutinePeriod,
        title: String,
        isOn: Binding<Bool>
    ) -> some View {
        let routines = routineStore.routines.filter { $0.period == period }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Constants.semanticInkBrand)
                    
                    Text(isOn.wrappedValue ? "Choose which routines remind you" : "No \(period == .am ? "morning" : "evening") routine will remind you")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Constants.semanticInkAccent)
                }
                
                Spacer()
                
                Toggle(title, isOn: isOn)
                    .labelsHidden()
                    .toggleStyle(AesthelityPillToggleStyle())
            }
            
            if isOn.wrappedValue {
                if routines.isEmpty {
                    Text("You don't have any \(period == .am ? "morning" : "evening") routines yet.")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Constants.semanticInkAccent)
                } else {
                    ForEach(routines) { routine in
                        Rectangle()
                            .fill(cardBorderColor.opacity(0.4))
                            .frame(height: 1)
                        routineReminderRow(routine)
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Constants.semanticSurfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(cardBorderColor, lineWidth: 1.2)
        )
        .animation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion), value: isOn.wrappedValue)
    }
    
    private func routineReminderRow(_ routine: RoutineRecord) -> some View {
        Button(action: { routineBeingEdited = routine }) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(routine.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Constants.semanticInkBrand)
                    
                    Text(reminderSummary(routine))
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Constants.semanticInkAccent)
                }
                
                Spacer()
                
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Constants.semanticInkAccent)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.routineReminder.\(routine.name)")
    }
    
    /// When routines that respect quiet hours stay silent. Each routine turns this on or off for itself.
    private var quietHoursCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Quiet Hours")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Constants.semanticInkBrand)

                Text("Routines with quiet hours on won't remind you during this time. A reminder that falls inside moves to just before it starts or to when it ends.")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Constants.semanticInkAccent)
                    .fixedSize(horizontal: false, vertical: true)
            }

            DatePicker("From", selection: timeOfDay($preferences.quietHoursStart), displayedComponents: .hourAndMinute)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Constants.semanticInkBrand)
                .accessibilityIdentifier("settings.quietHours.start")

            DatePicker("To", selection: timeOfDay($preferences.quietHoursEnd), displayedComponents: .hourAndMinute)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Constants.semanticInkBrand)
                .accessibilityIdentifier("settings.quietHours.end")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Constants.semanticSurfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(cardBorderColor, lineWidth: 1.2)
        )
    }

    /// Shows minutes after midnight as a time a DatePicker can edit.
    private func timeOfDay(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60,
                                      second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }

    private func reminderSummary(_ routine: RoutineRecord) -> String {
        routine.pushRemindersEnabled ? "\(routine.leadTime.rawValue) · \(routine.reminderTime)" : "Off"
    }

    /// A planned notification with nothing behind it yet: no switch, nothing saved.
    private func comingSoonRow(title: String, subtitle: String) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Constants.semanticInkBrand)

                Text(subtitle)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Constants.semanticInkAccent)
            }

            Spacer()

            Text("Coming soon")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Constants.semanticInkAccent)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color(red: 0.88, green: 0.86, blue: 0.95))
                .clipShape(Capsule())
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Constants.semanticSurfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(cardBorderColor, lineWidth: 1.2)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.weeklySkinReport")
    }

    private func notificationCardRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Constants.semanticInkBrand)
                
                Text(subtitle)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Constants.semanticInkAccent)
            }
            
            Spacer()
            
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(AesthelityPillToggleStyle())
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Constants.semanticSurfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(cardBorderColor, lineWidth: 1.2)
        )
    }
}

/// Notification settings opened from a routine editor. Changes are saved straight away,
/// the same as in Settings, and closing the sheet returns to the unsaved routine edits.
struct NotificationSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var preferences = RoutineReminderPolicy.currentPreferences()
    
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(action: { dismiss() }) {
                    Text("Done")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Constants.semanticInkBrand)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("notification-settings-done")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            
            ScrollView(.vertical, showsIndicators: false) {
                NotificationSettingsSection(preferences: $preferences)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
            }
        }
        .background(Constants.semanticSurfaceBase)
        .onChange(of: preferences) { _, newValue in
            NotificationPreferencesStore().save(newValue, for: FirebaseAuthService.shared.userId)
        }
    }
}

// MARK: - Routine Reminder Sheet

/// Edits one routine's own reminder choices from Settings. Hands back the changed routine
/// on save, or nil when the person goes back without saving.
private struct RoutineReminderSheet: View {
    @State private var routine: RoutineRecord
    @State private var showPreview = false
    let onDone: (RoutineRecord?) -> Void
    
    init(routine: RoutineRecord, onDone: @escaping (RoutineRecord?) -> Void) {
        self._routine = State(initialValue: routine)
        self.onDone = onDone
    }
    
    var body: some View {
        RoutineNotificationSettingsView(
            title: routine.name,
            pushRemindersEnabled: $routine.pushRemindersEnabled,
            leadTime: $routine.leadTime,
            quietHoursEnabled: $routine.quietHoursEnabled,
            onBack: { onDone(nil) },
            onPreview: { showPreview = true },
            onSave: { onDone(routine) }
        )
        .fullScreenCover(isPresented: $showPreview) {
            RoutineNotificationPreviewView(
                routineName: routine.name,
                reminderTime: routine.reminderTime,
                onDismiss: { showPreview = false }
            )
        }
    }
}

// MARK: - Previews

#Preview("Settings - With Tab Bar") {
    SettingsView(showsTabBar: true)
        .environmentObject(SkinProfileStore(fileURL: URL.temporaryDirectory.appendingPathComponent("settings-preview/profile.json")))
        .environmentObject(ManualProductStore(fileURL: URL.temporaryDirectory.appendingPathComponent("settings-preview/products.json")))
}

#Preview("Settings - Standalone") {
    SettingsView(showsTabBar: false)
        .environmentObject(SkinProfileStore(fileURL: URL.temporaryDirectory.appendingPathComponent("settings-preview/profile.json")))
        .environmentObject(ManualProductStore(fileURL: URL.temporaryDirectory.appendingPathComponent("settings-preview/products.json")))
}
