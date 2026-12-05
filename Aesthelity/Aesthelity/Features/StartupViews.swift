//
//  StartupViews.swift
//  Aesthelity
//
//  Startup, Onboarding, and Authentication screens for Aesthelity.
//  Includes Welcome, Skin Concerns selection, and Sign In flows
//  with support for Normal, Validation Error, and Network Failure states.
//

import SwiftUI
import UIKit

// MARK: - Startup Navigation State

public enum StartupScreen: String, CaseIterable, Identifiable {
    case welcome = "Welcome"
    case concerns = "Concerns"
    case register = "Create Account"
    case signInNormal = "Sign In"
    case signInInvalid = "Invalid Form"
    case signInFailed = "Network Error"
    
    public var id: String { rawValue }
}

// MARK: - Master Startup Container View

public struct StartupFlowView: View {
    @State public var currentScreen: StartupScreen
    @EnvironmentObject private var profileStore: SkinProfileStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft = SkinProfileDraft()
    @State private var loadedDraft = false
    @State private var attemptedSubmit = false
    @State private var saveError: String?
    private let ingredientLookup = Result { try IngredientNormalizer(catalog: .loadBundled()) }
    private var normalizer: IngredientNormalizer? { try? ingredientLookup.get() }
    private var ingredientLookupError: String? {
        if case .failure(let error) = ingredientLookup { return error.localizedDescription }
        return nil
    }
    public var onFinish: () -> Void
    public var onCancel: (() -> Void)?
    
    public init(
        initialScreen: StartupScreen = .welcome,
        onCancel: (() -> Void)? = nil,
        onFinish: @escaping () -> Void = {}
    ) {
        self._currentScreen = State(initialValue: initialScreen)
        self.onFinish = onFinish
        self.onCancel = onCancel
    }
    
    public var body: some View {
        ZStack(alignment: .top) {
            // Screen Content
            VStack(spacing: 0) {
                // Top Demo Switcher Toolbar for Quick State Inspection
                demoStateSwitcher
                    .padding(.top, 44)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                
                // Active Screen
                Group {
                    switch currentScreen {
                    case .welcome:
                        OnboardingWelcomeView(
                            onGetStarted: {
                                withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.25), reduceMotion: reduceMotion)) {
                                    currentScreen = .concerns
                                }
                            },
                            onSignIn: {
                                withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.25), reduceMotion: reduceMotion)) {
                                    currentScreen = .signInNormal
                                }
                            },
                            onSkip: skipProfile
                        )
                        
                    case .concerns:
                        OnboardingConcernsView(
                            draft: $draft,
                            errors: attemptedSubmit ? draft.validationErrors() : [],
                            saveError: saveError ?? ingredientLookupError ?? profileStore.loadError,
                            normalizer: normalizer,
                            onBack: {
                                if let onCancel {
                                    onCancel()
                                    return
                                }
                                withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.25), reduceMotion: reduceMotion)) {
                                    currentScreen = .welcome
                                }
                            },
                            onContinue: submitProfile,
                            onSkip: skipProfile,
                            onSignIn: {
                                withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.25), reduceMotion: reduceMotion)) {
                                    currentScreen = .signInNormal
                                }
                            }
                        )
                        
                    case .register:
                        AuthSignInView(
                            initialMode: .normal,
                            isRegistering: true,
                            onSuccess: finishSignIn,
                            onContinueWithoutAccount: finishSignIn,
                            onSwitchToSetup: {
                                withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.25), reduceMotion: reduceMotion)) {
                                    currentScreen = .welcome
                                }
                            }
                        )

                    case .signInNormal:
                        AuthSignInView(
                            initialMode: .normal,
                            onSuccess: finishSignIn,
                            onContinueWithoutAccount: finishSignIn,
                            onSwitchToSetup: {
                                withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.25), reduceMotion: reduceMotion)) {
                                    currentScreen = .welcome
                                }
                            }
                        )
                        
                    case .signInInvalid:
                        AuthSignInView(
                            initialMode: .invalid,
                            onSuccess: finishSignIn,
                            onContinueWithoutAccount: finishSignIn,
                            onSwitchToSetup: {
                                withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.25), reduceMotion: reduceMotion)) {
                                    currentScreen = .welcome
                                }
                            }
                        )
                        
                    case .signInFailed:
                        AuthSignInView(
                            initialMode: .failed,
                            onSuccess: finishSignIn,
                            onContinueWithoutAccount: finishSignIn,
                            onSwitchToSetup: {
                                withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.25), reduceMotion: reduceMotion)) {
                                    currentScreen = .welcome
                                }
                            }
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(startupBackground)
        .ignoresSafeArea(.container, edges: .all)
        .onAppear {
            guard !loadedDraft else { return }
            draft = SkinProfileDraft(skinType: profileStore.profile.skinType,
                                     concerns: profileStore.profile.concerns,
                                     allergenMode: profileStore.profile.ingredientAllergens.mode,
                                     allergenIDs: Set(profileStore.profile.ingredientAllergens.ingredientIDs),
                                     preservedAvoidedIngredients: profileStore.profile.avoidedIngredients)
            loadedDraft = true
        }
        .alert("Profile could not be saved", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button("OK") { saveError = nil }
        } message: {
            Text(saveError ?? "Please try again.")
        }
    }

    private func submitProfile() {
        attemptedSubmit = true
        guard let normalizer else {
            saveError = ingredientLookupError ?? "Ingredient reference data could not be loaded."
            return
        }
        if case .completed(let profile) = draft.submit(using: normalizer) {
            handleProfileCompleted(profile)
        }
    }

    private func skipProfile() {
        handleProfileCompleted(draft.skip())
    }

    private func handleProfileCompleted(_ profile: SkinProfile) {
        do {
            try profileStore.save(profile)
        } catch {
            saveError = "Your choices could not be saved. They are still here; please try again."
            return
        }

        let isUITesting = ProcessInfo.processInfo.arguments.contains("--pf01-ui-testing")
        let alreadyAuthenticated = FirebaseAuthService.shared.isAuthenticated && !FirebaseAuthService.shared.isAnonymous
        if onCancel != nil || isUITesting || alreadyAuthenticated {
            onFinish()
        } else {
            // Prompt user to create account AFTER questionnaire during getting started!
            withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.25), reduceMotion: reduceMotion)) {
                currentScreen = .register
            }
        }
    }

    private func finishSignIn() {
        onFinish()
    }
    
    // Shared Background Wallpaper
    private var startupBackground: some View {
        ZStack {
            // Primary Sky Image Asset
            Image("startup_sky_bg")
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            
            // Subtle gradient overlay for readability
            LinearGradient(
                colors: [
                    Color.white.opacity(0.15),
                    Color.clear,
                    Color(hex: "#1A1628").opacity(0.12)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }
    
    // Interactive Demo State Switcher Bar
    private var demoStateSwitcher: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("DEMO:")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color(hex: "#6F4E37"))
                    .padding(.trailing, 2)
                
                ForEach(StartupScreen.allCases) { screen in
                    Button(action: {
                        withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
                            currentScreen = screen
                        }
                    }) {
                        Text(screen.rawValue)
                            .font(.system(size: 12, weight: currentScreen == screen ? .bold : .medium))
                            .foregroundStyle(currentScreen == screen ? Color.white : Color(hex: "#1A1628"))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                currentScreen == screen
                                    ? Color(hex: "#7C83BC")
                                    : Color.white.opacity(0.85)
                            )
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(Color(hex: "#D8CFF0"), lineWidth: currentScreen == screen ? 0 : 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
                
                // Instant bypass button to enter app
                Button(action: finishSignIn) {
                    HStack(spacing: 4) {
                        Text("Enter App")
                        Image(systemName: "arrow.right")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(hex: "#6F4E37"))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.7).background(.ultraThinMaterial))
            .clipShape(Capsule())
            .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 2)
        }
    }
}

// MARK: - 1. Auth Sign In View (Supports Normal, Invalid Form, & Network Failure)

public enum AuthMode: Equatable {
    case normal
    case invalid
    case failed
}

public struct AuthSignInView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State public var mode: AuthMode
    @State public var isRegistering: Bool
    @State public var username: String = ""
    @State public var email: String
    @State public var password: String
    @State public var isRetrying: Bool = false
    @State public var showForgotPasswordAlert: Bool = false
    @State public var authStatusMessage: String? = nil
    @State public var isAuthenticating: Bool = false
    
    public var onSuccess: () -> Void
    public var onContinueWithoutAccount: () -> Void
    public var onSwitchToSetup: () -> Void
    /// Injectable email sign-in for tests. Defaults to Firebase email/password sign-in.
    public var performEmailSignIn: (String, String) async throws -> Void
    /// Injectable email sign-up for tests. Defaults to Firebase email/password registration.
    public var performEmailSignUp: (String, String, String?) async throws -> UserAccount
    public var performGoogleSignIn: (UIViewController) async throws -> UserAccount
    
    public init(
        initialMode: AuthMode = .normal,
        isRegistering: Bool = false,
        initialEmail: String = "",
        initialPassword: String = "",
        onSuccess: @escaping () -> Void = {},
        onContinueWithoutAccount: @escaping () -> Void = {},
        onSwitchToSetup: @escaping () -> Void = {},
        performEmailSignIn: @escaping (String, String) async throws -> Void = { email, password in
            try await FirebaseAuthService.shared.signIn(email: email, password: password)
        },
        performEmailSignUp: @escaping (String, String, String?) async throws -> UserAccount = { email, password, username in
            try await FirebaseAuthService.shared.signUp(email: email, password: password, username: username)
        },
        performGoogleSignIn: @escaping (UIViewController) async throws -> UserAccount = { presenter in
            try await FirebaseAuthService.shared.signInWithGoogle(presenting: presenter)
        }
    ) {
        self._mode = State(initialValue: initialMode)
        self._isRegistering = State(initialValue: isRegistering)
        switch initialMode {
        case .invalid:
            self._email = State(initialValue: initialEmail.isEmpty ? "maya" : initialEmail)
            self._password = State(initialValue: initialPassword)
        case .failed:
            self._email = State(initialValue: initialEmail.isEmpty ? "maya@aesthelity.app" : initialEmail)
            self._password = State(initialValue: initialPassword)
        case .normal:
            self._email = State(initialValue: initialEmail)
            self._password = State(initialValue: initialPassword)
        }
        self.onSuccess = onSuccess
        self.onContinueWithoutAccount = onContinueWithoutAccount
        self.onSwitchToSetup = onSwitchToSetup
        self.performEmailSignIn = performEmailSignIn
        self.performEmailSignUp = performEmailSignUp
        self.performGoogleSignIn = performGoogleSignIn
    }

    public init(
        initialMode: AuthMode = .normal,
        isRegistering: Bool = false,
        initialEmail: String = "",
        initialPassword: String = "",
        onSuccess: @escaping () -> Void = {},
        onContinueWithoutAccount: @escaping () -> Void = {},
        onSwitchToSetup: @escaping () -> Void = {},
        performEmailSignIn: @escaping (String, String) async throws -> Void,
        performEmailSignUp: @escaping (String, String) async throws -> UserAccount
    ) {
        self.init(
            initialMode: initialMode,
            isRegistering: isRegistering,
            initialEmail: initialEmail,
            initialPassword: initialPassword,
            onSuccess: onSuccess,
            onContinueWithoutAccount: onContinueWithoutAccount,
            onSwitchToSetup: onSwitchToSetup,
            performEmailSignIn: performEmailSignIn,
            performEmailSignUp: { email, password, _ in
                try await performEmailSignUp(email, password)
            }
        )
    }
    
    public var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 20) {
                // Top Navigation Bar
                HStack {
                    Button(action: onSwitchToSetup) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .accessibilityHidden(true)
                            Text("Back")
                        }
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color(hex: "#1A1628"))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    
                    Spacer()
                    
                    Button(action: onContinueWithoutAccount) {
                        Text("Skip")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Color(hex: "#625478"))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("auth.skipRegistration")
                }
                .padding(.horizontal, 4)
                .padding(.top, 4)

                // Top Logo & Dynamic Header
                headerSection
                
                // Network Error Card (Visible in Failed mode)
                if mode == .failed {
                    networkErrorCard
                        .transition(.asymmetric(insertion: .scale.combined(with: .opacity), removal: .opacity))
                }
                
                // Credentials Input Fields
                credentialsSection

                if let authStatusMessage {
                    Text(authStatusMessage)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(hex: "#8A1538"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("auth.statusMessage")
                }
                
                // Primary Action Button
                primaryActionButton
                
                // Secondary Button (Back to sign in when failed)
                if mode == .failed {
                    Button(action: {
                        withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
                            mode = .normal
                            authStatusMessage = nil
                        }
                    }) {
                        Text("Back to sign in")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color(hex: "#1A1628"))
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .background(Color.white)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(Color(hex: "#D8CFF0"), lineWidth: 1)
                            )
                            .shadow(color: Color.black.opacity(0.06), radius: 6, x: 0, y: 2)
                    }
                    .buttonStyle(.plain)
                }
                
                // "or continue with" Divider
                orDivider
                    .padding(.vertical, 4)
                
                // Social Sign In Buttons (Google & Apple) — not implemented
                socialButtonsSection

                Button(action: onContinueWithoutAccount) {
                    Text("Continue without signing in")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(hex: "#625478"))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("auth.continueWithoutAccount")
                
                // Footer Links
                footerLinksSection
                    .padding(.top, 8)
                    .padding(.bottom, 36)
            }
            .padding(.horizontal, 24)
        }
        .alert("Reset Password", isPresented: $showForgotPasswordAlert) {
            Button("Send Reset Link") {
                let resetEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)

                guard !resetEmail.isEmpty else {
                    authStatusMessage = "Enter your account email first."
                    return
                }

                Task { @MainActor in
                    do {
                        try await FirebaseAuthService.shared.sendPasswordReset(email: resetEmail)
                        authStatusMessage = "Reset email requested. Check your inbox and spam folder."
                    } catch {
                        authStatusMessage = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("We will send a password reset link to \(email.isEmpty ? "your email" : email).")
        }
    }
    
    // MARK: - Header
    
    private var headerSection: some View {
        VStack(spacing: 12) {
            // Floral Logo Mark
            logoMarkView
                .frame(width: 58, height: 58)
                .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 3)
            
            // Dynamic Title
            Text(mode == .invalid ? "Check your details" : (isRegistering ? "Create account" : "Sign in"))
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Color(hex: "#1A1628"))
                .multilineTextAlignment(.center)
            
            // Dynamic Subtitle
            Group {
                switch mode {
                case .invalid:
                    Text(isRegistering ? "Fix the highlighted fields, then try creating your account again." : "Fix the highlighted fields, then try signing in again.")
                case .failed:
                    Text("We couldn't reach Aesthelity. Nothing was lost.")
                case .normal:
                    Text(isRegistering ? "Enter your email and password to secure your skincare routines." : "Welcome back. Enter your details to continue.")
                }
            }
            .font(.system(size: 14, weight: .regular))
            .foregroundStyle(Color(hex: "#625478"))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
        }
    }
    
    // Logo Mark Display
    private var logoMarkView: some View {
        Image("logo_mark")
            .resizable()
            .scaledToFit()
    }
    
    // MARK: - Network Error Card
    
    private var networkErrorCard: some View {
        VStack(spacing: 14) {
            // Circular Badge with Wi-Fi Slash Icon
            ZStack {
                Circle()
                    .fill(Color(hex: "#FAD2DC"))
                    .frame(width: 48, height: 48)
                
                Image(systemName: "wifi.slash")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color(hex: "#6D122B"))
            }
            
            // Error Title
            Text("Couldn't sign in")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color(hex: "#1A1628"))
            
            // Explanation
            Text("Check your connection, then try again. Your email is still here.")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color(hex: "#625478"))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
            
            // Retry Pill Button
            Button(action: handleRetry) {
                HStack(spacing: 8) {
                    if isRetrying {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(0.85)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .bold))
                    }
                    
                    Text("Retry")
                        .font(.system(size: 14, weight: .bold))
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
                .background(Color(hex: "#7C83BC"))
                .clipShape(Capsule())
                .shadow(color: Color(hex: "#7C83BC").opacity(0.3), radius: 4, x: 0, y: 2)
            }
            .buttonStyle(.plain)
            .disabled(isRetrying)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color(hex: "#FAD2DC"), lineWidth: 1.5)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
    
    private func handleRetry() {
        isRetrying = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            isRetrying = false
            withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
                mode = .normal
            }
        }
    }
    
    // MARK: - Credentials Section
    
    private var credentialsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Username Field (Visible when Registering)
            if isRegistering {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Username")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(hex: "#1A1628"))
                    
                    HStack(spacing: 12) {
                        Image(systemName: "person")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color(hex: "#625478"))
                        
                        TextField("Choose a username", text: $username)
                            .font(.system(size: 15))
                            .foregroundStyle(Color(hex: "#1A1628"))
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .accessibilityIdentifier("auth.usernameField")
                        
                        if !username.isEmpty {
                            Button(action: { username = "" }) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(Color(hex: "#A096AF"))
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear username")
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 50)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color(hex: "#D8CFF0"), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 2)
                    
                    Text("Choose a handle with at least 3 characters.")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(Color(hex: "#625478"))
                }
            }

            // Email Field
            VStack(alignment: .leading, spacing: 6) {
                Text("Email")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(hex: "#1A1628"))
                
                HStack(spacing: 12) {
                    Image(systemName: "envelope")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color(hex: "#625478"))
                    
                    TextField("Enter email", text: $email)
                        .font(.system(size: 15))
                        .foregroundStyle(Color(hex: "#1A1628"))
                        .autocapitalization(.none)
                        .keyboardType(.emailAddress)
                        .disableAutocorrection(true)
                    
                    if !email.isEmpty {
                        Button(action: { email = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(Color(hex: "#A096AF"))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear email")
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 50)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            mode == .invalid ? Color(hex: "#8A1538") : Color(hex: "#D8CFF0"),
                            lineWidth: mode == .invalid ? 2 : 1
                        )
                )
                .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 2)
                
                // Helper / Error Text
                if mode == .invalid {
                    Text("Enter a valid email address.")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(hex: "#8A1538"))
                } else if isRegistering {
                    Text("We'll use this email for account access and recovery.")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(Color(hex: "#625478"))
                } else {
                    Text("Enter the email associated with your account.")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(Color(hex: "#625478"))
                }
            }
            
            // Password Field
            VStack(alignment: .leading, spacing: 6) {
                Text("Password")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(hex: "#1A1628"))
                
                HStack(spacing: 12) {
                    Image(systemName: "lock")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color(hex: "#625478"))
                    
                    SecureField("Enter password", text: $password)
                        .font(.system(size: 15))
                        .foregroundStyle(Color(hex: "#1A1628"))
                    
                    if !password.isEmpty {
                        Button(action: { password = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(Color(hex: "#A096AF"))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear password")
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 50)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            mode == .invalid ? Color(hex: "#8A1538") : Color(hex: "#D8CFF0"),
                            lineWidth: mode == .invalid ? 2 : 1
                        )
                )
                .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 2)
                
                // Helper / Error Text
                if mode == .invalid {
                    Text("Password is required.")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(hex: "#8A1538"))
                } else if isRegistering {
                    HStack(spacing: 14) {
                        HStack(spacing: 4) {
                            Image(systemName: password.count >= 8 ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 11))
                                .foregroundStyle(password.count >= 8 ? Color.green : Color(hex: "#A096AF"))
                            Text("8+ characters")
                                .font(.system(size: 11))
                                .foregroundStyle(Color(hex: "#625478"))
                        }
                        HStack(spacing: 4) {
                            Image(systemName: password.contains(where: { $0.isNumber }) ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 11))
                                .foregroundStyle(password.contains(where: { $0.isNumber }) ? Color.green : Color(hex: "#A096AF"))
                            Text("1+ number")
                                .font(.system(size: 11))
                                .foregroundStyle(Color(hex: "#625478"))
                        }
                        Spacer()
                    }
                    .padding(.top, 2)
                } else {
                    Text("At least 8 characters.")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(Color(hex: "#625478"))
                }
            }
        }
    }
    
    // MARK: - Primary Action Button
    
    private var primaryActionButton: some View {
        Button(action: handlePrimaryAction) {
            HStack(spacing: 8) {
                if isAuthenticating {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(0.85)
                }
                Text(mode == .invalid ? "Try again" : (isRegistering ? "Create account" : "Sign in"))
                    .font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(mode == .invalid ? Color(hex: "#1A1628") : Color.white)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Color(hex: "#7C83BC"))
            .clipShape(Capsule())
            .shadow(color: Color(hex: "#7C83BC").opacity(0.35), radius: 6, x: 0, y: 3)
        }
        .buttonStyle(.plain)
        .disabled(isAuthenticating)
        .accessibilityIdentifier("auth.signInButton")
    }
    
    private func handlePrimaryAction() {
        // Leaving invalid mode must keep the user's typed email/password so they can correct it.
        if mode == .invalid {
            authStatusMessage = nil
            withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
                mode = .normal
            }
        }

        isAuthenticating = true
        authStatusMessage = nil
        let capturedEmail = email
        let capturedPassword = password
        let capturedUsername = username
        let registering = isRegistering
        let signIn = performEmailSignIn
        let signUp = performEmailSignUp
        Task { @MainActor in
            defer { isAuthenticating = false }
            if registering {
                let outcome = await AuthEmailRegistration.attempt(
                    email: capturedEmail,
                    password: capturedPassword,
                    username: capturedUsername.isEmpty ? nil : capturedUsername,
                    signUp: signUp
                )
                switch outcome {
                case .succeeded:
                    onSuccess()
                case .invalidForm(let message):
                    authStatusMessage = message
                    withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
                        mode = .invalid
                    }
                case .failed(let message):
                    authStatusMessage = message
                    withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
                        mode = .normal
                    }
                }
            } else {
                let outcome = await AuthEmailSignIn.attempt(
                    email: capturedEmail,
                    password: capturedPassword,
                    signIn: signIn
                )
                switch outcome {
                case .succeeded:
                    onSuccess()
                case .continuedWithoutAccount:
                    onContinueWithoutAccount()
                case .invalidForm(let message):
                    authStatusMessage = message
                    withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
                        mode = .invalid
                    }
                case .failed(let message):
                    authStatusMessage = message
                    withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
                        mode = .normal
                    }
                }
            }
        }
    }
    
    @MainActor
    private func handleGoogleSignIn() {
        let presenter = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow })?
            .rootViewController

        guard let presenter else {
            authStatusMessage = "Google sign-in couldn't start. Please try again."
            return
        }

        isAuthenticating = true
        authStatusMessage = nil

        Task { @MainActor in
            defer { isAuthenticating = false }

            do {
                _ = try await performGoogleSignIn(presenter)
                onSuccess()
            } catch {
                authStatusMessage = error.localizedDescription
                withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
                    mode = .normal
                }
            }
        }
    }

    // MARK: - Or Divider
    
    private var orDivider: some View {
        HStack(spacing: 16) {
            Rectangle()
                .fill(Color(hex: "#D8CFF0"))
                .frame(height: 1)
            
            Text("or continue with")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(hex: "#625478"))
            
            Rectangle()
                .fill(Color(hex: "#D8CFF0"))
                .frame(height: 1)
        }
    }
    
    // MARK: - Social Sign In
    
    private var socialButtonsSection: some View {
        VStack(spacing: 12) {
            Text("Continue with Google, Apple sign-in are not available yet.")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(hex: "#625478"))
                .frame(maxWidth: .infinity, alignment: .leading)

            // Google Button — intentionally disabled until social auth is implemented
            Button(action: handleGoogleSignIn) {
                HStack(spacing: 12) {
                    googleLogo
                        .frame(width: 20, height: 20)
                    
                    Text("Continue with Google")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(hex: "#1A1628"))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(Color.white)
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color(hex: "#D8CFF0"), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(isAuthenticating)
            .accessibilityIdentifier("auth.googleSignIn")
            
            // Apple Button — intentionally disabled until social auth is implemented
            Button(action: {}) {
                HStack(spacing: 12) {
                    Image(systemName: "apple.logo")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(Color(hex: "#1A1628"))
                    
                    Text("Continue with Apple (coming soon)")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(hex: "#1A1628"))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(Color.white.opacity(0.7))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color(hex: "#D8CFF0"), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(true)
            .accessibilityIdentifier("auth.appleComingSoon")
        }
    }
    
    // Google Logo Vector Drawing
    private var googleLogo: some View {
        ZStack {
            Text("G")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(
                    LinearGradient(
                        colors: [.red, .yellow, .green, .blue],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
    }
    
    // MARK: - Footer Links
    
    private var footerLinksSection: some View {
        VStack(spacing: 12) {
            if !isRegistering {
                Button(action: { showForgotPasswordAlert = true }) {
                    Text("Forgot password?")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(hex: "#625478"))
                }
                .buttonStyle(.plain)
            }
            
            Button(action: {
                withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
                    isRegistering.toggle()
                    authStatusMessage = nil
                    if mode == .invalid || mode == .failed {
                        mode = .normal
                    }
                }
            }) {
                HStack(spacing: 4) {
                    Text(isRegistering ? "Already have an account?" : "New to Aesthelity?")
                        .foregroundStyle(Color(hex: "#625478"))
                    Text(isRegistering ? "Sign in" : "Create account")
                        .foregroundStyle(Color(hex: "#1A1628"))
                        .fontWeight(.semibold)
                }
                .font(.system(size: 14))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("auth.toggleRegister")

            Button(action: onSwitchToSetup) {
                HStack(spacing: 4) {
                    Text("Want to set up first?")
                        .foregroundStyle(Color(hex: "#625478"))
                    Text("Continue setup")
                        .foregroundStyle(Color(hex: "#1A1628"))
                        .fontWeight(.semibold)
                }
                .font(.system(size: 14))
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 2. Onboarding Welcome Screen

public struct OnboardingWelcomeView: View {
    public var onGetStarted: () -> Void
    public var onSignIn: () -> Void
    public var onSkip: () -> Void
    
    public init(
        onGetStarted: @escaping () -> Void = {},
        onSignIn: @escaping () -> Void = {},
        onSkip: @escaping () -> Void = {}
    ) {
        self.onGetStarted = onGetStarted
        self.onSignIn = onSignIn
        self.onSkip = onSkip
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            Spacer()
            
            // Center Brand Hero
            VStack(spacing: 16) {
                Image("logo_mark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 88, height: 88)
                    .shadow(color: Color.black.opacity(0.12), radius: 10, x: 0, y: 5)
                
                VStack(spacing: 6) {
                    Text("Aesthelity")
                        .font(.system(size: 36, weight: .bold, design: .serif))
                        .foregroundStyle(Color(hex: "#1A1628"))
                    
                    Text("Your routine, clearly explained")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color(hex: "#6F4E37"))
                }
                
                Text("Understand ingredient interactions, discover safe layering combinations, and optimize your routine with evidence-based skincare guidance.")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(Color(hex: "#625478"))
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
                    .padding(.horizontal, 28)
                    .padding(.top, 4)
            }
            
            Spacer()
            
            // Bottom Action Area
            VStack(spacing: 12) {
                // Primary: Get Started
                Button(action: onGetStarted) {
                    Text("Get Started")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(Color(hex: "#7C83BC"))
                        .clipShape(Capsule())
                        .shadow(color: Color(hex: "#7C83BC").opacity(0.35), radius: 8, x: 0, y: 4)
                }
                .buttonStyle(.plain)
                
                .accessibilityIdentifier("profile-get-started")

                // Secondary: I already have an account
                Button(action: onSignIn) {
                    Text("I already have an account")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(hex: "#1A1628"))
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(Color.white.opacity(0.9))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(Color(hex: "#D8CFF0"), lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 2)
                }
                .buttonStyle(.plain)
                
                // Tertiary: Skip to app
                Button(action: onSkip) {
                    Text("Explore without an account")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(hex: "#625478"))
                        .padding(.top, 6)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 48)
        }
    }
}

// MARK: - 3. Onboarding Concerns Selection Screen

struct OnboardingConcernsView: View {
    @Binding var draft: SkinProfileDraft
    var errors: [SkinProfileDraft.IngredientInputError]
    var saveError: String?
    var normalizer: IngredientNormalizer?
    var onBack: () -> Void
    var onContinue: () -> Void
    var onSkip: () -> Void
    var onSignIn: (() -> Void)? = nil
    @FocusState private var focusedEntry: Int?
    @State private var allergenChoices: [CanonicalIngredient] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Back", systemImage: "chevron.left", action: onBack)
                Spacer()
                Button("Skip", action: onSkip).accessibilityIdentifier("profile-skip")
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 24)
            .padding(.vertical, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Your skin profile").font(.title.bold())
                    Text("Choose what you want to share. You can leave any section empty or skip setup.")
                        .font(.subheadline).foregroundStyle(Color(hex: "#625478"))
                    if let saveError {
                        Text(saveError).font(.subheadline).foregroundStyle(.red)
                    }
                    Text("Skin type").font(.headline)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(SkinProfile.SkinType.allCases, id: \.self) { type in
                            choice(type.displayName, selected: draft.skinType == type, id: "skin-type-\(type.rawValue)") {
                                draft.skinType = draft.skinType == type ? nil : type
                            }
                        }
                    }
                    Text("Concerns").font(.headline)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(SkinProfile.Concern.allCases, id: \.self) { concern in
                            choice(concern.displayName, selected: draft.concerns.contains(concern), id: "concern-\(concern.rawValue)") {
                                if draft.concerns.contains(concern) {
                                    draft.concerns.remove(concern)
                                } else {
                                    draft.concerns.insert(concern)
                                }
                            }
                        }
                    }
                    Text("Ingredient allergens").font(.headline)
                    Text("Only ingredients you choose here are treated as recorded allergies. If you are unsure, leave this as Not recorded: an unanswered question keeps an analysis incomplete instead of showing a clear result.")
                        .font(.caption).foregroundStyle(Color(hex: "#625478"))
                    AllergenSelectionView(mode: $draft.allergenMode, ingredientIDs: $draft.allergenIDs,
                                          choices: allergenChoices)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("profile-setup-scroll")

            Button(action: { focusedEntry = nil; onContinue() }) {
                Text("Continue").font(.headline).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(Color(hex: "#7C83BC")).clipShape(Capsule())
            }
            .accessibilityIdentifier("profile-continue")
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 36)
        }
        .foregroundStyle(Color(hex: "#1A1628"))
        .buttonStyle(.plain)
        .onAppear {
            if allergenChoices.isEmpty {
                allergenChoices = ((try? IngredientAliasCatalog.loadBundled())?.ingredients ?? [])
                    .sorted { $0.name < $1.name }
            }
        }
    }

    private func choice(_ title: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .background(Color.white.opacity(0.9))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Color(hex: "#7C83BC") : Color(hex: "#D8CFF0"), lineWidth: selected ? 2 : 1))
        }
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func ingredientEntry(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Ingredient name", text: Binding(
                    get: { draft.avoidedIngredientInputs.indices.contains(index) ? draft.avoidedIngredientInputs[index] : "" },
                    set: { value in
                        guard draft.avoidedIngredientInputs.indices.contains(index) else { return }
                        draft.avoidedIngredientInputs[index] = value
                    }
                ))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($focusedEntry, equals: index)
                    .onSubmit { focusedEntry = nil }
                    .accessibilityIdentifier("ingredient-input-\(index)")
                Button {
                    focusedEntry = nil
                    guard draft.avoidedIngredientInputs.indices.contains(index) else { return }
                    draft.avoidedIngredientInputs.remove(at: index)
                } label: {
                    Image(systemName: "minus.circle").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Remove ingredient \(index + 1)")
            }
            .padding(.leading, 12)
            .background(.white.opacity(0.9))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            if let error = errors.first(where: { $0.entryIndex == index }) {
                Text(error.message).font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("ingredient-error-\(index)")
            }
            if let ingredient = previewIngredient(index) {
                if let warning = ingredient.warning {
                    Text(warning.message).font(.caption).foregroundStyle(Color(hex: "#625478"))
                        .accessibilityIdentifier("ingredient-warning-\(index)")
                    ForEach(suggestionIDs(ingredient), id: \.self) { id in
                        if let name = normalizer?.ingredient(withID: id)?.name {
                            Button("Use \(name)") { draft.avoidedIngredientInputs[index] = name }
                                .font(.subheadline.weight(.medium))
                                .accessibilityIdentifier("ingredient-suggestion-\(index)-\(id)")
                        }
                    }
                } else if let id = ingredient.ingredientID, let name = normalizer?.ingredient(withID: id)?.name {
                    Text("Recognized as \(name)").font(.caption).foregroundStyle(Color(hex: "#625478"))
                        .accessibilityIdentifier("ingredient-match-\(index)")
                }
            }
        }
    }

    private func previewIngredient(_ index: Int) -> NormalizedIngredient? {
        guard let normalizer else { return nil }
        let entry = SkinProfileDraft(avoidedIngredientInputs: [draft.avoidedIngredientInputs[index]])
        if case .completed(let profile) = entry.submit(using: normalizer) {
            return profile.avoidedIngredients.first
        }
        return nil
    }

    private func suggestionIDs(_ ingredient: NormalizedIngredient) -> [String] {
        switch ingredient.status {
        case .uncertain(let id): return [id]
        case .ambiguous(let ids): return ids
        default: return []
        }
    }
}
