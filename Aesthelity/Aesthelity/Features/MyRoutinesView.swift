//
//  MyRoutinesView.swift
//  Aesthelity
//
//  My Routines screen featuring list and empty states.
//

import SwiftUI

public struct MyRoutinesView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject public var repository: RoutineRepository = .shared
    
    // State
    @State public var showEmptyStateDemo: Bool = false
    @State public var selectedRoutineToEdit: RoutineRecord? = nil
    @State public var showCreateRoutineSheet: Bool = false
    /// Card order captured when the screen opens, so choosing a routine for Home doesn't make cards jump.
    @State private var displayOrder: [UUID] = []
    @State private var undoNotice: HomeRoutineChange? = nil
    @State private var routinePendingDeletion: RoutineRecord? = nil
    @State private var showDeleteFailed = false

    /// The last change to which routine Home shows, kept so it can be undone.
    private struct HomeRoutineChange: Identifiable {
        let id = UUID()
        let message: String
        let period: RoutinePeriod
        let previousRoutineID: UUID?
    }

    public var onBack: () -> Void
    
    public init(
        repository: RoutineRepository = .shared,
        initialEmptyDemo: Bool = false,
        onBack: @escaping () -> Void = {}
    ) {
        self.repository = repository
        self._showEmptyStateDemo = State(wrappedValue: initialEmptyDemo)
        self.onBack = onBack
    }
    
    private var displayedRoutines: [RoutineRecord] {
        showEmptyStateDemo ? [] : repository.routines
    }

    /// One period's routines in the order captured on appear (current first); routines created
    /// since then go at the end.
    private func routines(for period: RoutinePeriod) -> [RoutineRecord] {
        let all = displayedRoutines.filter { $0.period == period }
        return all.sorted { lhs, rhs in
            (displayOrder.firstIndex(of: lhs.id) ?? .max) < (displayOrder.firstIndex(of: rhs.id) ?? .max)
        }
    }

    private func captureDisplayOrder() {
        displayOrder = [RoutinePeriod.am, .pm].flatMap { period -> [UUID] in
            let all = repository.routines.filter { $0.period == period }
            guard let current = repository.currentRoutine(for: period) else { return all.map(\.id) }
            return [current.id] + all.filter { $0.id != current.id }.map(\.id)
        }
    }

    private func periodWord(_ period: RoutinePeriod) -> String {
        period == .am ? "morning" : "evening"
    }

    // MARK: - Choosing what Home shows

    private func useOnHome(_ routine: RoutineRecord) {
        let previous = repository.currentRoutine(for: routine.period)?.id
        guard previous != routine.id else { return }
        do {
            try repository.makeCurrent(id: routine.id)
            showUndo(
                "Home now shows \(routine.name) each \(periodWord(routine.period)).",
                period: routine.period,
                previous: previous
            )
        } catch {}
    }

    private func showNoneOnHome(for period: RoutinePeriod) {
        guard let previous = repository.currentRoutine(for: period)?.id else { return }
        do {
            try repository.clearCurrent(for: period)
            showUndo(
                "Home won't show \(period == .am ? "a morning" : "an evening") routine.",
                period: period,
                previous: previous
            )
        } catch {}
    }

    private func showUndo(_ message: String, period: RoutinePeriod, previous: UUID?) {
        withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
            undoNotice = HomeRoutineChange(message: message, period: period, previousRoutineID: previous)
        }
    }

    private func undo(_ change: HomeRoutineChange) {
        if let previous = change.previousRoutineID,
           repository.routines.contains(where: { $0.id == previous }) {
            try? repository.makeCurrent(id: previous)
        } else {
            try? repository.clearCurrent(for: change.period)
        }
        withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) { undoNotice = nil }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            headerBar
            RoutineSaveAllRow(routines: repository)
            if let error = repository.loadError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color(hex: "#842029"))
                    Text(error)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(hex: "#842029"))
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(hex: "#F8D7DA"))
            }
            
            if displayedRoutines.isEmpty {
                // Empty state view
                emptyStateView
            } else {
                // Populated list view
                routineListView
            }
        }
        .background(Color(hex: "#F7F3ED"))
        .onAppear {
            repository.load()
            captureDisplayOrder()
        }
        .sheet(isPresented: $showCreateRoutineSheet) {
            CreateRoutineView(
                onCancel: { showCreateRoutineSheet = false },
                onSaveRoutine: { newRoutine in
                    do {
                        try repository.save(newRoutine)
                        showEmptyStateDemo = false
                        showCreateRoutineSheet = false
                        return true
                    } catch {
                        return false
                    }
                }
            )
        }
        .sheet(item: $selectedRoutineToEdit) { routine in
            EditRoutineView(
                routine: routine,
                onBack: { selectedRoutineToEdit = nil },
                onSave: { updatedRoutine in
                    do {
                        try repository.update(updatedRoutine)
                        selectedRoutineToEdit = nil
                        return true
                    } catch {
                        return false
                    }
                },
                onDelete: {
                    guard (try? repository.delete(id: routine.id)) != nil else { return false }
                    selectedRoutineToEdit = nil
                    return true
                }
            )
        }
        .confirmationDialog(
            "Delete \(routinePendingDeletion?.name ?? "routine")?",
            isPresented: Binding(get: { routinePendingDeletion != nil }, set: { if !$0 { routinePendingDeletion = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete routine", role: .destructive) {
                if let routine = routinePendingDeletion {
                    withAnimation {
                        if (try? repository.delete(id: routine.id)) == nil { showDeleteFailed = true }
                    }
                }
                routinePendingDeletion = nil
            }
            Button("Keep routine", role: .cancel) { routinePendingDeletion = nil }
        } message: {
            Text("This removes the routine, its reminders and its saved analysis from this phone. A copy you saved to your account stays there until you save again or delete it.")
        }
        .alert("Couldn't delete routine", isPresented: $showDeleteFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The routine is still here. Please try again.")
        }
    }
    
    // MARK: - Header Bar
    private var headerBar: some View {
        HStack {
            Button(action: onBack) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .accessibilityHidden(true)
                    Text("Home")
                        .font(.system(size: 15, weight: .medium))
                }
                .foregroundStyle(Color(hex: "#6F4E37"))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }

            Spacer()

            Text("My routines")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color(hex: "#1A1628"))
                .accessibilityAddTraits(.isHeader)
            
            Spacer()
            
            // Demo toggle for Empty vs Populated
            Button(action: {
                withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) {
                    showEmptyStateDemo.toggle()
                }
            }) {
                Text(showEmptyStateDemo ? "Show list" : "Empty")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(hex: "#50578F"))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color(hex: "#DFD8F5"))
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }
    
    // MARK: - Empty State View
    private var emptyStateView: some View {
        VStack(spacing: 0) {
            Spacer()
            
            VStack(spacing: 20) {
                RoutineEmptyIllustration(size: 96)
                
                VStack(spacing: 8) {
                    Text("No routines yet")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Color(hex: "#1A1628"))
                    
                    Text("Create an AM, PM, or weekly ritual to get started.")
                        .font(.system(size: 14))
                        .foregroundStyle(Color(hex: "#625478"))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                
                BrandPillButton("Create routine") {
                    showCreateRoutineSheet = true
                }
                .accessibilityIdentifier("routine-create")
                .padding(.top, 8)
            }
            .padding(32)
            .frame(maxWidth: .infinity)
            
            Spacer()
        }
    }
    
    // MARK: - Routine List View
    private var routineListView: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach([RoutinePeriod.am, .pm], id: \.self) { period in
                        let periodRoutines = routines(for: period)
                        if !periodRoutines.isEmpty {
                            Text(period == .am ? "MORNING ROUTINES" : "EVENING ROUTINES")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Color(hex: "#625478"))
                                .padding(.horizontal, 4)
                                .padding(.top, period == .pm && !routines(for: .am).isEmpty ? 6 : 0)

                            ForEach(periodRoutines) { routine in
                                routineCard(routine: routine)
                            }

                            homeFooter(for: period)
                        }
                    }
                }
                .padding(20)
                .padding(.bottom, 80) // bottom padding for sticky button
            }

            // Bottom Sticky Create routine button
            VStack(spacing: 0) {
                if let notice = undoNotice {
                    undoBanner(notice)
                }
                LabeledButton("Create routine", variant: .primary) {
                    showCreateRoutineSheet = true
                }
                .accessibilityIdentifier("routine-create")
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .background(Color(hex: "#F7F3ED"))
            .overlay(
                Rectangle()
                    .frame(height: 1)
                    .foregroundStyle(Color(hex: "#DFD8F5").opacity(0.5)),
                alignment: .top
            )
        }
    }
    
    /// Explains what the check marks mean for this time of day, with a way to show nothing on Home.
    private func homeFooter(for period: RoutinePeriod) -> some View {
        let hasCurrent = repository.currentRoutine(for: period) != nil
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(hasCurrent
                 ? "Home shows the checked routine each \(periodWord(period))."
                 : "Home shows no \(periodWord(period)) routine. Check one to add it.")
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: "#625478"))
                .frame(maxWidth: .infinity, alignment: .leading)

            if hasCurrent {
                Button("Show none") { showNoneOnHome(for: period) }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(hex: "#50578F"))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Show no \(periodWord(period)) routine on Home")
                    .accessibilityIdentifier("routine-show-none-\(period.rawValue)")
            }
        }
        .padding(.horizontal, 4)
    }

    private func undoBanner(_ notice: HomeRoutineChange) -> some View {
        HStack(spacing: 12) {
            Text(notice.message)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button("Undo") { undo(notice) }
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color(hex: "#DFD8F5"))
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("routine-home-undo")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .background(Color(hex: "#1A1628"))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .task(id: notice.id) {
            // Hide after a few seconds unless a newer change replaced this one.
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, undoNotice?.id == notice.id else { return }
            withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)) { undoNotice = nil }
        }
    }

    private func routineCard(routine: RoutineRecord) -> some View {
        let isCurrent = repository.isCurrent(routine)
        let edit = { selectedRoutineToEdit = routine }
        return HStack(spacing: 12) {
            // One check per time of day: picks the routine Home shows. Unchecking leaves Home with none.
            Button {
                withAnimation {
                    if isCurrent {
                        showNoneOnHome(for: routine.period)
                    } else {
                        useOnHome(routine)
                    }
                }
            } label: {
                Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 24))
                    .foregroundStyle(Color(hex: isCurrent ? "#2E5224" : "#B5ABC8"))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show \(routine.name) on Home each \(periodWord(routine.period))")
            .accessibilityHint(isCurrent ? "Double-tap to stop showing it on Home." : "")
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
            .accessibilityIdentifier("routine-make-current-\(routine.name)")

            // Period Icon container
            Button(action: edit) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(hex: "#DFD8F5"))
                        .frame(width: 48, height: 48)

                    Image(systemName: routine.period == .am ? "sun.max.fill" : "moon.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Color(hex: "#50578F"))
                }
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)

            // Routine Details
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Button(action: edit) {
                        Text(routine.name)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color(hex: "#1A1628"))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("routine-card-\(routine.name)")

                    if isCurrent {
                        // Status only; the check and the section footer change it.
                        Text("On Home")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(hex: "#2E5224"))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(hex: "#D4EDDA"))
                            .clipShape(Capsule())
                            .accessibilityHidden(true)
                    }
                }

                Button(action: edit) {
                    Text("\(routine.scheduleSummary) · \(routine.steps.count) steps")
                        .font(.system(size: 13))
                        .foregroundStyle(Color(hex: "#625478"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }

            Button(action: edit) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(hex: "#625478"))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .padding(16)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color(hex: "#DFD8F5"), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.03), radius: 3, x: 0, y: 2)
        .contextMenu {
            if isCurrent {
                Button("Stop showing on Home", systemImage: "minus.circle") {
                    withAnimation { showNoneOnHome(for: routine.period) }
                }
            } else {
                Button("Show on Home each \(periodWord(routine.period))", systemImage: "checkmark.circle") {
                    withAnimation { useOnHome(routine) }
                }
            }
            Button("Edit", systemImage: "pencil", action: edit)
            Button("Delete routine", systemImage: "trash", role: .destructive) {
                routinePendingDeletion = routine
            }
        }
    }
}
