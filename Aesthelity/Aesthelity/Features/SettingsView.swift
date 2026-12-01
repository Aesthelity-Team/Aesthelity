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
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isOn)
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
            body: "Your routines and the products in them are saved on this phone. A copy goes to your signed-in account only when you choose Save to account, and only you can open it."
        ),
        Topic(
            title: "Reactions",
            body: "Skin reactions and notes you record follow the same rule: they stay on this phone unless you choose to save them to your account."
        ),
        Topic(
            title: "Analysis",
            body: "When you analyze a routine, its ingredient lists, your recorded allergies and your skin type are sent over a secure connection to Aesthelity's analysis service. It uses an AI service to read ingredient names and write plain-language results, and may keep a saved copy of ingredient explanations (without your account details) so repeat requests are faster."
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
    
    // MARK: - Local State
    @ObservedObject private var authService = FirebaseAuthService.shared
    @ObservedObject private var syncService = FirestoreSyncService.shared
    @State public var amRoutineReminder: Bool
    @State public var pmRoutineReminder: Bool
    @State public var scanAlertsEnabled: Bool
    @State public var weeklySkinReportEnabled: Bool
    @State private var showingDeleteAlert: Bool = false
    @State private var showingDeleteConfirmationToast: Bool = false
    @State private var showingSignOutAlert: Bool = false
    private let preferencesStore = NotificationPreferencesStore()
    
    // Design constants
    private let cardBorderColor = Color(red: 0.49, green: 0.52, blue: 0.72)
    
    public init(
        skinType: String = "Combination · Sensitive",
        concerns: String = "Acne, Redness, Dullness",
        amRoutineReminder: Bool = true,
        pmRoutineReminder: Bool = true,
        scanAlertsEnabled: Bool = false,
        weeklySkinReportEnabled: Bool = true,
        showsTabBar: Bool = false,
        selectedTab: Int = 4,
        onBack: (() -> Void)? = nil,
        onSelectTab: ((Int) -> Void)? = nil,
        onDeleteScanHistory: (() -> Void)? = nil,
        onSignOut: (() -> Void)? = nil
    ) {
        self.skinType = skinType
        self.concerns = concerns
        self._amRoutineReminder = State(initialValue: amRoutineReminder)
        self._pmRoutineReminder = State(initialValue: pmRoutineReminder)
        self._scanAlertsEnabled = State(initialValue: scanAlertsEnabled)
        self._weeklySkinReportEnabled = State(initialValue: weeklySkinReportEnabled)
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
        .onChange(of: currentPreferences) { _, newValue in
            preferencesStore.save(newValue, for: authService.userId)
        }
        .signOutDialog(isPresented: $showingSignOutAlert) { onSignOut?() }
        .alert("Delete scan history?", isPresented: $showingDeleteAlert) {
            Button("Delete", role: .destructive) {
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
            weeklySkinReportEnabled: weeklySkinReportEnabled
        )
    }

    /// Shows the preferences saved for the signed-in account, if there are any.
    private func loadSavedPreferences() {
        guard let saved = preferencesStore.load(for: authService.userId) else { return }
        amRoutineReminder = saved.amRoutineReminder
        pmRoutineReminder = saved.pmRoutineReminder
        scanAlertsEnabled = saved.scanAlertsEnabled
        weeklySkinReportEnabled = saved.weeklySkinReportEnabled
    }

    // MARK: - 1. Back Button
    private var backButtonSection: some View {
        Button(action: {
            onBack?()
        }) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                Text("Profile")
                    .font(.system(size: 16, weight: .medium))
            }
            .foregroundStyle(Constants.semanticInkBrand)
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - 2. Title Section
    private var titleSection: some View {
        Text("Settings")
            .font(.system(size: 34, weight: .bold))
            .foregroundStyle(Constants.semanticInkBrand)
            .frame(maxWidth: .infinity, alignment: .leading)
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
        }
    }
    
    // MARK: - 4. Notifications Section
    private var notificationsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Notifications")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Constants.semanticInkBrand)
            
            VStack(spacing: 10) {
                notificationCardRow(
                    title: "AM Routine Reminder",
                    subtitle: "7:00 AM daily",
                    isOn: $amRoutineReminder
                )
                
                notificationCardRow(
                    title: "PM Routine Reminder",
                    subtitle: "9:00 PM daily",
                    isOn: $pmRoutineReminder
                )
                
                notificationCardRow(
                    title: "Scan Alerts",
                    subtitle: "New ingredient conflicts",
                    isOn: $scanAlertsEnabled
                )
                
                notificationCardRow(
                    title: "Weekly Skin Report",
                    subtitle: "Every Sunday",
                    isOn: $weeklySkinReportEnabled
                )
            }
        }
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
            
            Toggle("", isOn: isOn)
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
                        
                        Text("Remove all saved product scans")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(Constants.semanticInkAccent)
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
                
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(selectedTab == tabIndex ? Constants.semanticInkAccent : Constants.semanticInkBrand)
                
                if selectedTab == tabIndex {
                    Capsule()
                        .fill(Constants.semanticInkAccent)
                        .frame(width: 16, height: 4)
                } else {
                    Color.clear
                        .frame(width: 16, height: 4)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .buttonStyle(.plain)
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
