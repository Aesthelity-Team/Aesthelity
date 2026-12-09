//
//  ProfileView.swift
//  Aesthelity
//
//  Skincare Profile Screen for Aesthelity Routine Optimizer.
//

import SwiftUI

public struct ProfileView: View {
    @State private var showSignOutAlert = false
    @EnvironmentObject private var profileStore: SkinProfileStore
    /// The routines the person actually saved, so the counts and cards below follow every change.
    @ObservedObject private var routineStore: RoutineStore = .shared
    // MARK: - Properties & Callbacks
    public var productsCount: Int
    public var routinesCount: Int
    public var score: Int
    public var amStepsCount: Int
    public var pmStepsCount: Int
    public var onOpenJournal: (() -> Void)?
    public var onOpenAnalysis: (() -> Void)?
    public var onSelectRoutine: ((RoutinePeriod) -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onOpenStartup: (() -> Void)?
    public var onEditSkinProfile: (() -> Void)?
    public var onSelectTab: ((Int) -> Void)?
    public var onSignOut: (() -> Void)?
    
    // MARK: - Local State
    @State public var showSettings: Bool = false
    @ObservedObject private var authService = FirebaseAuthService.shared
    private let syncService = FirestoreSyncService.shared
    
    public init(
        productsCount: Int = 24,
        routinesCount: Int = 2,
        score: Int = 82,
        amStepsCount: Int = 4,
        pmStepsCount: Int = 5,
        showSettings: Bool = false,
        onOpenJournal: (() -> Void)? = nil,
        onOpenAnalysis: (() -> Void)? = nil,
        onSelectRoutine: ((RoutinePeriod) -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onOpenStartup: (() -> Void)? = nil,
        onEditSkinProfile: (() -> Void)? = nil,
        onSelectTab: ((Int) -> Void)? = nil,
        onSignOut: (() -> Void)? = nil
    ) {
        self.productsCount = productsCount
        self.routinesCount = routinesCount
        self.score = score
        self.amStepsCount = amStepsCount
        self.pmStepsCount = pmStepsCount
        self._showSettings = State(initialValue: showSettings)
        self.onOpenJournal = onOpenJournal
        self.onOpenAnalysis = onOpenAnalysis
        self.onSelectRoutine = onSelectRoutine
        self.onOpenSettings = onOpenSettings
        self.onOpenStartup = onOpenStartup
        self.onEditSkinProfile = onEditSkinProfile
        self.onSelectTab = onSelectTab
        self.onSignOut = onSignOut
    }
    
    public var body: some View {
        if showSettings {
            SettingsView(
                skinType: profileStore.profile.skinType?.displayName ?? "Not provided",
                concerns: profileStore.profile.concernSummary,
                showsTabBar: false,
                onBack: {
                    showSettings = false
                },
                onSelectTab: onSelectTab,
                onSignOut: {
                    showSettings = false
                    if let onSignOut {
                        onSignOut()
                    } else {
                        onOpenStartup?()
                    }
                },
                onEditSkinProfile: onEditSkinProfile
            )
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    // 1. Screen Title
                    titleHeader
                    
                    // 2. Avatar & Skincare Profile Info
                    avatarSection
                    
                    // 4. Skin Type Section
                    skinTypeSection
                    
                    // 5. Skin Journal Section
                    skinJournalSection
                    
                    // 6. My Routines Section
                    myRoutinesSection
                    
                    // 7. Preferences Section
                    preferencesSection
                    
                    // 8. Sign Out Section
                    signOutSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 16)
                .padding(.bottom, 32)
                .padding(.horizontal, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Constants.semanticSurfaceBase)
            .accessibilityIdentifier("profile-summary-scroll")
        }
    }
    
    // MARK: - 1. Title Header
    private var titleHeader: some View {
        HStack(alignment: .center) {
            PrimaryTabTitle(title: "Profile")
            
            Spacer()
            
            Button(action: {
                showSettings = true
                onOpenSettings?()
            }) {
                Image(systemName: "gearshape")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Constants.semanticInkBrand)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    // MARK: - 2. Avatar & Profile Info
    private var avatarSection: some View {
        VStack(spacing: 14) {
            // Circular Avatar Photo
            Group {
                if let uiImage = UIImage(named: "profile_avatar") {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.78, green: 0.87, blue: 0.88),
                                        Color(red: 0.87, green: 0.85, blue: 0.96)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        Image(systemName: "person.crop.circle.fill")
                            .font(.system(size: 80))
                            .foregroundStyle(Constants.semanticInkBrand.opacity(0.8))
                    }
                }
            }
            .frame(width: 112, height: 112)
            .clipShape(Circle())
            .shadow(color: Color.black.opacity(0.12), radius: 8, x: 0, y: 4)
            .accessibilityHidden(true)
            
            // Name & Skin Type Subtitle
            VStack(spacing: 5) {
                Text("Your Skincare Profile")
                    .scaledFont(size: 21, weight: .bold)
                    .foregroundStyle(Constants.semanticInkBrand)
                
                Text(profileStore.profile.skinType.map { "\($0.displayName) skin" } ?? "Skin type not provided")
                    .scaledFont(size: 14, weight: .regular)
                    .foregroundStyle(Constants.semanticInkBrand.opacity(0.85))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }
    
    private let cardContentInset: CGFloat = 18
    private let sectionHeadingInset: CGFloat = 10

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .foregroundStyle(Constants.semanticInkBrand)
            .padding(.horizontal, sectionHeadingInset)
            .padding(.top, 8)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - 4. Skin Type Section
    private var skinTypeSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionHeading("Skin Profile")
            VStack(alignment: .leading, spacing: 16) {
                if let error = profileStore.loadError {
                    Text(error).font(.subheadline).foregroundStyle(Color(hex: "#B3302C"))
                }
                SkinProfileSummaryView(profile: profileStore.profile)
                Button("Edit skin profile") { onEditSkinProfile?() }
                    .tint(Constants.semanticInkAccent)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("edit-skin-profile")
            }
            .padding(cardContentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Constants.semanticSurfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 20))
        }
    }

    // MARK: - 5. Skin Journal Section
    private var skinJournalSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionHeading("Skin Journal")
            
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Skin Journal")
                        .font(.headline)
                        .foregroundStyle(Constants.semanticInkPrimary)
                    
                    Text("Track how your skin feels over time.")
                        .font(.subheadline)
                        .foregroundStyle(Color(red: 0.28, green: 0.36, blue: 0.42))
                }
                
                LabeledButton("View journal", variant: .primary) {
                    onOpenJournal?()
                }
                .padding(.top, 2)
            }
            .padding(cardContentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.74, green: 0.82, blue: 0.67), // Soft matcha / sage green
                        Color(red: 0.83, green: 0.88, blue: 0.77)  // Light warm green
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: Color.black.opacity(0.06), radius: 6, x: 0, y: 3)
        }
    }
    
    // MARK: - 6. My Routines Section
    private var myRoutinesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionHeading("My Routines")
            
            VStack(spacing: 12) {
                if routineStore.currentRoutines.isEmpty {
                    Text("No routines yet. Create one in My Routines.")
                        .font(.subheadline)
                        .foregroundStyle(Constants.semanticInkSecondary)
                        .padding(.horizontal, cardContentInset)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("profile-no-routines")
                }
                ForEach(routineStore.currentRoutines) { routine in
                    routineCard(
                        period: routine.period,
                        title: routine.name,
                        stepsCount: routine.steps.count,
                        subtitle: Self.stepSummary(routine),
                        iconName: routine.period == .am ? "sun.max.fill" : "moon.stars.fill",
                        accentColor: routine.period == .am ? Constants.semanticInkBrand : Constants.semanticInkAccent
                    )
                }
            }
        }
    }

    /// "Cleanser · Serum · Moisturizer", or a hint when the routine has no steps yet.
    static func stepSummary(_ routine: RoutineRecord) -> String {
        let titles = routine.steps.map(\.title).filter { !$0.isEmpty }
        return titles.isEmpty ? "No steps yet" : titles.joined(separator: " · ")
    }

    private func routineCard(
        period: RoutinePeriod,
        title: String,
        stepsCount: Int,
        subtitle: String,
        iconName: String,
        accentColor: Color
    ) -> some View {
        Button(action: {
            onSelectRoutine?(period)
        }) {
            HStack(spacing: 14) {
                // Routine Period Badge
                ZStack {
                    Circle()
                        .fill(accentColor)
                        .frame(width: 44, height: 44)
                    
                    Image(systemName: iconName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Constants.semanticInkInverse)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(title)
                            .scaledFont(size: 15, weight: .semibold)
                            .foregroundStyle(Constants.semanticInkPrimary)
                        
                        Spacer()
                        
                        Text("\(stepsCount) steps")
                            .scaledFont(size: 12, weight: .medium)
                            .foregroundStyle(accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Constants.semanticSurfaceSubtle.opacity(0.6))
                            .clipShape(Capsule())
                    }
                    
                    Text(subtitle)
                        .scaledFont(size: 12, weight: .regular)
                        .foregroundStyle(Constants.semanticInkSecondary)
                        .adaptiveLineLimit(1)
                }
                
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Constants.semanticLineHairline)
                    .accessibilityHidden(true)
            }
            .padding(cardContentInset)
            .frame(maxWidth: .infinity)
            .background(Constants.semanticSurfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Constants.semanticLineHairline, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 2)
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - 7. Preferences Section
    private var preferencesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Preferences")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .foregroundStyle(Constants.semanticInkBrand)
                
                Spacer()
                
                Button(action: {
                    showSettings = true
                    onOpenSettings?()
                }) {
                    Text("All Settings")
                        .scaledFont(size: 13, weight: .semibold)
                        .foregroundStyle(Constants.semanticInkAccent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, sectionHeadingInset)
            .padding(.top, 8)
            
            VStack(spacing: 0) {
                // All reminder and alert choices live in Settings → Notifications
                preferenceLinkRow(
                    title: "Notifications",
                    subtitle: "Routine reminders, quiet hours & ingredient clash alerts",
                    icon: "bell.badge.fill"
                ) {
                    showSettings = true
                    onOpenSettings?()
                }
                .accessibilityIdentifier("profile.notifications")
                
            }
            .background(Constants.semanticSurfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Constants.semanticLineHairline, lineWidth: 1)
            )
        }
    }
    
    private func preferenceLinkRow(
        title: String,
        subtitle: String,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Constants.semanticSurfaceSubtle)
                        .frame(width: 36, height: 36)

                    Image(systemName: icon)
                        .font(.system(size: 15))
                        .foregroundStyle(Constants.semanticInkAccent)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .scaledFont(size: 14, weight: .semibold)
                        .foregroundStyle(Constants.semanticInkPrimary)

                    Text(subtitle)
                        .scaledFont(size: 12, weight: .regular)
                        .foregroundStyle(Constants.semanticInkSecondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Constants.semanticLineHairline)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, cardContentInset)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - 8. Sign Out Section
    private var signOutSection: some View {
        Button(role: .destructive, action: {
            showSignOutAlert = true
        }) {
            HStack(spacing: 10) {
                Spacer()
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Sign Out")
                    .scaledFont(size: 15, weight: .semibold)
                Spacer()
            }
            .foregroundStyle(Color(hex: "#DC3545"))
            .padding(.vertical, 14)
            .background(Color(hex: "#DC3545").opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color(hex: "#DC3545").opacity(0.2), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("profile.signOut")
        .signOutDialog(isPresented: $showSignOutAlert) {
            if let onSignOut {
                onSignOut()
            } else {
                onOpenStartup?()
            }
        }
    }
}

// MARK: - Previews

#Preview("Profile Screen") {
    ProfileView()
        .environmentObject(SkinProfileStore(fileURL: URL.temporaryDirectory.appendingPathComponent("pf01-preview/profile.json")))
}
