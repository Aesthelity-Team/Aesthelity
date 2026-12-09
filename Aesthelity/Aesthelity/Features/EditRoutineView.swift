//
//  EditRoutineView.swift
//  Aesthelity
//
//  Edit Routine screen with step management, step limit banner, swipe to remove,
//  and removal confirmation dialog.
//

import SwiftUI
import UIKit

public struct EditRoutineView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    @Environment(\.routineEditorNavigation) private var navigation
    @StateObject private var exitGuard = RoutineEditorExitGuard()
    @State private var exploreAfterPickerDismiss = false
    @State private var originalRoutine: RoutineRecord

    var draft: RoutineRecord { RoutineEditor.draft(routine, name: routineName, period: selectedPeriod, steps: steps) }
    var hasUnsavedChanges: Bool { draft != originalRoutine }

    // Core Routine State
    @State public var routine: RoutineRecord
    @State public var routineName: String
    @State public var selectedPeriod: RoutinePeriod
    @State public var steps: [RoutineStepItem]
    
    // States for Banners & Modals
    @State public var showStepLimitWarning: Bool = false
    @State public var showNetworkError: Bool = false
    @State private var hasAttemptedSave = false
    @State public var removedStepBannerText: String? = nil
    @State public var stepPendingRemoval: RoutineStepItem? = nil
    
    // Sub-screens & sheets
    @State public var showReorderSheet: Bool = false
    @State public var showAddProductSheet: Bool = false
    @State private var showScheduleSheet = false
    
    // Callbacks
    public var onBack: () -> Void
    /// Persist changes. Return `true` to dismiss; return `false` to keep the editor open and show an error.
    public var onSave: (RoutineRecord) -> Bool
    /// Deletes the routine (after the person confirms). Return `true` to dismiss. Nil hides the button.
    public var onDelete: (() -> Bool)?
    @State private var showDeleteConfirmation = false
    @State private var showDeleteFailed = false

    public init(
        routine: RoutineRecord,
        onBack: @escaping () -> Void = {},
        onSave: @escaping (RoutineRecord) -> Bool = { _ in true },
        onDelete: (() -> Bool)? = nil
    ) {
        self._originalRoutine = State(wrappedValue: routine)
        self._routine = State(wrappedValue: routine)
        self._routineName = State(wrappedValue: routine.name)
        self._selectedPeriod = State(wrappedValue: routine.period)
        self._steps = State(wrappedValue: routine.steps)
        self.onBack = onBack
        self.onSave = onSave
        self.onDelete = onDelete
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            // Header
            headerBar
            
            // Removal toast banner if active
            if let bannerText = removedStepBannerText {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color(hex: "#2E5224"))
                        .accessibilityHidden(true)
                    Text(bannerText)
                        .scaledFont(size: 13, weight: .medium)
                        .foregroundStyle(Color(hex: "#2E5224"))
                    Spacer()
                    Button(action: { removedStepBannerText = nil }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12))
                            .foregroundStyle(Color(hex: "#2E5224"))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(hex: "#D4EDDA"))
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 20) {
                    // Network / Save Error Banner
                    if showNetworkError {
                        networkErrorCard
                    }
                    
                    // Routine Name Input
                    nameInputSection
                    
                    // Period Selector
                    periodSelectorSection

                    // Schedule (how often, which day, what time)
                    scheduleRow

                    // Step Limit Banner (when steps >= 8 or triggered)
                    if showStepLimitWarning || steps.count >= 8 {
                        stepLimitWarningBanner
                    }
                    
                    // Steps List Section
                    stepsSection

                    if hasAttemptedSave && !RoutineEditor.validationErrors(name: routineName, steps: steps).isEmpty {
                        Text(RoutineEditor.validationErrors(name: routineName, steps: steps).joined(separator: " "))
                            .foregroundStyle(Color(hex: "#B3302C"))
                            .accessibilityIdentifier("routine-validation")
                    }
                    // Save Button
                    saveButton

                    // Reminders and alerts (Settings → Notifications)
                    NotificationSettingsLink()

                    if onDelete != nil {
                        LabeledButton("Delete routine", variant: .destructive) {
                            showDeleteConfirmation = true
                        }
                        .accessibilityIdentifier("routine-delete")
                    }
                }
                .padding(20)
            }
        }
        .background(Color(hex: "#F7F3ED"))
        .confirmationDialog("Delete \(routine.name)?", isPresented: $showDeleteConfirmation, titleVisibility: .visible) {
            Button("Delete routine", role: .destructive) {
                if onDelete?() == true {
                    dismiss()
                } else {
                    showDeleteFailed = true
                }
            }
            Button("Keep routine", role: .cancel) {}
        } message: {
            Text("This removes the routine, its reminders and its saved analysis from this phone. A copy you saved to your account stays there until you save again or delete it.")
        }
        .alert("Couldn't delete routine", isPresented: $showDeleteFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The routine is still here. Please try again.")
        }
        .confirmationDialog(
            "Remove \(stepPendingRemoval?.title ?? "Product")?",
            isPresented: Binding(
                get: { stepPendingRemoval != nil },
                set: { if !$0 { stepPendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove product", role: .destructive) {
                if let item = stepPendingRemoval {
                    steps = RoutineEditor.removing(item.id, from: steps)
                }
                stepPendingRemoval = nil
            }
            Button("Keep product", role: .cancel) {
                stepPendingRemoval = nil
            }
        } message: {
            Text("\(stepPendingRemoval?.title ?? "This product") will be removed from \(routineName). You can add it back from the product library anytime.")
        }
        .sheet(isPresented: $showReorderSheet) {
            ReorderStepsView(
                routineName: routineName,
                steps: steps,
                onBack: { showReorderSheet = false },
                onSaveOrder: { newSteps in
                    steps = newSteps
                    showReorderSheet = false
                }
            )
        }
        .sheet(isPresented: $showScheduleSheet) {
            RoutineScheduleView(
                frequency: $routine.frequency,
                reminderTime: $routine.reminderTime,
                activeDays: $routine.activeDays,
                monthDay: $routine.monthDay,
                onBack: { showScheduleSheet = false },
                onSave: { showScheduleSheet = false }
            )
        }
        .sheet(isPresented: $showAddProductSheet, onDismiss: {
            if exploreAfterPickerDismiss {
                exploreAfterPickerDismiss = false
                exitGuard.request(hasChanges: hasUnsavedChanges) {
                    onBack()
                    dismiss()
                    navigation?.openExplore?()
                }
            }
        }) {
            RoutineProductPicker(steps: steps, onSelect: { step in
                steps = RoutineEditor.adding(step, to: steps)
                showAddProductSheet = false
            }, onSeeMore: {
                exploreAfterPickerDismiss = true
                showAddProductSheet = false
            })
        }
        .modifier(RoutineEditorExitProtection(exitGuard: exitGuard, hasChanges: hasUnsavedChanges,
            save: saveChanges, close: onBack))
    }
    
    // MARK: - Header Bar
    private var headerBar: some View {
        HStack {
            Button(action: { exitGuard.request(hasChanges: hasUnsavedChanges, action: onBack) }) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .accessibilityHidden(true)
                    Text("Routines")
                        .scaledFont(size: 15, weight: .medium)
                }
                .foregroundStyle(Color(hex: "#6F4E37"))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }

            Spacer()
            
            Text("Edit \(routineName)")
                .scaledFont(size: 17, weight: .semibold)
                .foregroundStyle(Color(hex: "#1A1628"))
                .accessibilityAddTraits(.isHeader)

            Spacer()
            
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }
    
    // MARK: - Network Error Card
    private var networkErrorCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 20))
                .foregroundStyle(Color(hex: "#B3302C"))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Couldn't save routine")
                    .scaledFont(size: 15, weight: .bold)
                    .foregroundStyle(Color(hex: "#842029"))
                
                Text("Check your connection, then retry.")
                    .scaledFont(size: 13)
                    .foregroundStyle(Color(hex: "#842029").opacity(0.85))
            }
            
            Spacer()
            
            Button("Retry") {
                withAnimation { showNetworkError = false }
            }
            .scaledFont(size: 13, weight: .bold)
            .foregroundStyle(Color(hex: "#842029"))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.white)
            .clipShape(Capsule())
        }
        .padding(14)
        .background(Color(hex: "#F8D7DA"))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    
    // MARK: - Routine Name Input
    private var nameInputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ROUTINE NAME")
                .scaledFont(size: 12, weight: .bold)
                .foregroundStyle(Color(hex: "#625478"))
                .accessibilityAddTraits(.isHeader)
            
            HStack {
                TextField("Routine name", text: $routineName, prompt: Text("Routine name").foregroundStyle(Color(hex: "#625478")))
                    .accessibilityIdentifier("routine-name")
                    .submitLabel(.done)
                    .onSubmit { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                    .scaledFont(size: 16, weight: .medium)
                    .foregroundStyle(Color(hex: "#1A1628"))
                
                if !routineName.isEmpty {
                    Button(action: { routineName = "" }) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color(hex: "#625478"))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Clear routine name")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color(hex: "#DFD8F5"), lineWidth: 1)
            )
        }
    }
    
    // MARK: - Period Selector Section
    private var periodSelectorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("PERIOD")
                .scaledFont(size: 12, weight: .bold)
                .foregroundStyle(Color(hex: "#625478"))
            
            HStack(spacing: 12) {
                Button(action: { selectedPeriod = .am }) {
                    HStack(spacing: 6) {
                        Image(systemName: "sun.max.fill")
                        Text("AM")
                    }
                    .scaledFont(size: 15, weight: .semibold)
                    .foregroundStyle(selectedPeriod == .am ? Color.white : Color(hex: "#1A1628"))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(selectedPeriod == .am ? Color(hex: "#7C83BC") : Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                
                Button(action: { selectedPeriod = .pm }) {
                    HStack(spacing: 6) {
                        Image(systemName: "moon.fill")
                        Text("PM")
                    }
                    .scaledFont(size: 15, weight: .semibold)
                    .foregroundStyle(selectedPeriod == .pm ? Color.white : Color(hex: "#1A1628"))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(selectedPeriod == .pm ? Color(hex: "#7C83BC") : Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }
    
    // MARK: - Step Limit Warning Banner
    private var stepLimitWarningBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Color(hex: "#6F4E37"))
            
            VStack(alignment: .leading, spacing: 2) {
                Text("Steps · 8 · max")
                    .scaledFont(size: 14, weight: .bold)
                    .foregroundStyle(Color(hex: "#6F4E37"))
                
                Text("Step limit reached — \(routineName) can have up to 8 steps.")
                    .scaledFont(size: 12)
                    .foregroundStyle(Color(hex: "#6F4E37").opacity(0.9))
            }
            
            Spacer()
        }
        .padding(14)
        .background(Color(hex: "#FECA9B"))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    
    // MARK: - Steps List Section
    private var stepsSection: some View {
        VStack {
            Button("Reorder steps") { showReorderSheet = true }
            RoutineStepsEditor(steps: $steps, onAdd: { showAddProductSheet = true })
        }
    }

    // MARK: - Schedule Row
    private var scheduleRow: some View {
        Button(action: { showScheduleSheet = true }) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color(hex: "#DFD8F5"))
                        .frame(width: 36, height: 36)
                    Image(systemName: "calendar")
                        .font(.system(size: 16))
                        .foregroundStyle(Color(hex: "#50578F"))
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Schedule")
                        .scaledFont(size: 15, weight: .semibold)
                        .foregroundStyle(Color(hex: "#1A1628"))

                    Text(RoutineRecord.scheduleRowSummary(frequency: routine.frequency, reminderTime: routine.reminderTime,
                                                          monthDay: routine.monthDay))
                        .scaledFont(size: 13)
                        .foregroundStyle(Color(hex: "#625478"))
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(hex: "#625478"))
                    .accessibilityHidden(true)
            }
            .padding(14)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("routine-edit-schedule")
    }

    // MARK: - Save Button
    @discardableResult private func saveChanges() -> Bool {
        hasAttemptedSave = true
        guard RoutineEditor.validationErrors(name: routineName, steps: steps).isEmpty else { return false }
        var updated = draft
        // Keep reminder preferences changed from the separate notification settings screen.
        if let saved = RoutineStore.shared.routines.first(where: { $0.id == routine.id }) {
            updated = updated.restoringSnapshots(from: saved).routine
            updated.pushRemindersEnabled = saved.pushRemindersEnabled
            updated.leadTime = saved.leadTime
            updated.quietHoursEnabled = saved.quietHoursEnabled
        }
        if onSave(updated) { dismiss(); return true }
        withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
            showNetworkError = true
        }
        return false
    }

    private var saveButton: some View {
        LabeledButton("Save changes", variant: .primary) { _ = saveChanges() }
        .accessibilityIdentifier("routine-save")
        .padding(.top, 8)
    }
    
}

/// Link at the bottom of each routine editor that opens the notification settings
/// (the same ones as Settings → Notifications) over the editor, so unsaved edits are kept.
struct NotificationSettingsLink: View {
    @State private var showingSettings = false

    var body: some View {
        Button(action: { showingSettings = true }) {
            HStack(spacing: 6) {
                Image(systemName: "bell")
                    .accessibilityHidden(true)
                Text("Notification settings")
                    .underline()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Color(hex: "#50578F"))
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("routine-notification-settings-link")
        .sheet(isPresented: $showingSettings) {
            NotificationSettingsSheet()
        }
    }
}

// Shared by embedded and sheet-based routine editors.
final class RoutineEditorExitGuard: ObservableObject {
    @Published var showingPrompt = false
    private var pending: (() -> Void)?

    func request(hasChanges: Bool, action: @escaping () -> Void) {
        guard hasChanges else { action(); return }
        pending = action
        showingPrompt = true
    }
    func keepEditing() { pending = nil; showingPrompt = false }
    func discard() {
        let action = pending
        keepEditing()
        action?()
    }
    func save(using save: () -> Bool) { if save() { discard() } else { keepEditing() } }
}

final class RoutineEditorNavigation: ObservableObject {
    typealias ExitRequest = (@escaping () -> Void) -> Void
    var owner: UUID?
    var exitRequest: ExitRequest?
    var openExplore: (() -> Void)?
    func request(_ action: @escaping () -> Void) {
        if let exitRequest { exitRequest(action) } else { action() }
    }
}

private struct RoutineEditorNavigationKey: EnvironmentKey {
    static let defaultValue: RoutineEditorNavigation? = nil
}
extension EnvironmentValues {
    var routineEditorNavigation: RoutineEditorNavigation? {
        get { self[RoutineEditorNavigationKey.self] }
        set { self[RoutineEditorNavigationKey.self] = newValue }
    }
}

struct RoutineEditorExitProtection: ViewModifier {
    @ObservedObject var exitGuard: RoutineEditorExitGuard
    let hasChanges: Bool
    let save: () -> Bool
    let close: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.routineEditorNavigation) private var navigation
    @State private var owner = UUID()
    @State private var isActive = false

    func body(content: Content) -> some View {
        content
            .alert("Save your routine changes?", isPresented: $exitGuard.showingPrompt) {
                Button("Save changes") { exitGuard.save(using: save) }
                Button("Exit without saving", role: .destructive) { exitGuard.discard() }
                Button("Keep editing", role: .cancel) { exitGuard.keepEditing() }
            } message: {
                Text("You have unsaved changes. Save them before leaving or exit without saving.")
            }
            .background(RoutineDismissObserver(hasChanges: hasChanges) {
                exitGuard.request(hasChanges: hasChanges) { close(); dismiss() }
            }.frame(width: 0, height: 0))
            .onAppear { isActive = true; register() }
            .onChange(of: hasChanges) { _, _ in register() }
            .onDisappear {
                isActive = false
                if navigation?.owner == owner { navigation?.exitRequest = nil; navigation?.owner = nil }
            }
    }
    private func register() {
        guard isActive else { return }
        navigation?.owner = owner
        navigation?.exitRequest = { action in exitGuard.request(hasChanges: hasChanges, action: action) }
    }
}

/// SwiftUI has no dismissal-attempt callback. Preserve its delegate callbacks while intercepting dirty swipes.
private struct RoutineDismissObserver: UIViewControllerRepresentable {
    let hasChanges: Bool
    let attempted: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }
    func updateUIViewController(_ controller: UIViewController, context: Context) {
        context.coordinator.hasChanges = hasChanges
        context.coordinator.attempted = attempted
        DispatchQueue.main.async {
            var ancestor: UIViewController? = controller.parent
            while let current = ancestor {
                if let presentation = current.presentationController {
                    if presentation.delegate !== context.coordinator {
                        context.coordinator.previous = presentation.delegate
                        presentation.delegate = context.coordinator
                    }
                    break
                }
                ancestor = current.parent
            }
        }
    }
    final class Coordinator: NSObject, UIAdaptivePresentationControllerDelegate {
        var hasChanges = false
        var attempted: (() -> Void)?
        weak var previous: UIAdaptivePresentationControllerDelegate?
        func presentationControllerShouldDismiss(_ controller: UIPresentationController) -> Bool {
            !hasChanges && (previous?.presentationControllerShouldDismiss?(controller) ?? true)
        }
        func presentationControllerDidAttemptToDismiss(_ controller: UIPresentationController) {
            if hasChanges { attempted?() } else { previous?.presentationControllerDidAttemptToDismiss?(controller) }
        }
        func presentationControllerWillDismiss(_ controller: UIPresentationController) { previous?.presentationControllerWillDismiss?(controller) }
        func presentationControllerDidDismiss(_ controller: UIPresentationController) { previous?.presentationControllerDidDismiss?(controller) }
    }
}
