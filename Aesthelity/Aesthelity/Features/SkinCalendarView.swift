//
//  SkinCalendarView.swift
//  Aesthelity
//
//  Skin Calendar, Journal, and Daily Log Views for Aesthelity Skincare Routine Optimizer.
//  The three screens read and write the real journal (`JournalStore`, #43).
//

import SwiftUI

// MARK: - Skin Mood Model

public enum SkinMood: String, CaseIterable, Identifiable, Codable {
    case calm = "Calm"
    case dry = "Dry"
    case redness = "Redness"
    case breakout = "Breakout"
    case irritated = "Irritated"
    case glowy = "Glowy"
    
    public var id: String { rawValue }
    public var displayName: String { rawValue }
}

// MARK: - Journal wording shared by the three screens

extension JournalDay: Identifiable {
    var id: String { key }
}

extension JournalDay {
    /// "December 3"
    var displayText: String {
        guard let date = date() else { return key }
        return date.formatted(.dateTime.month(.wide).day())
    }
}

extension JournalEntry {
    /// The moods in the order of the pills, then the person's own "Other" words.
    var moodLabels: [String] {
        SkinMood.allCases.filter { moods.contains($0) }.map(\.displayName)
            + (otherMood.isEmpty ? [] : [otherMood])
    }

    /// One line for a list row: the moods, or the start of the note when no mood was chosen.
    var summary: String {
        if !moodLabels.isEmpty { return moodLabels.joined(separator: " · ") }
        return notes.isEmpty ? "Logged" : notes
    }
}

// MARK: - Reusable Calendar Bottom Tab Bar

public struct CalendarTabBar: View {
    public var selectedIndex: Int
    public var onSelectTab: ((Int) -> Void)?
    
    public init(selectedIndex: Int = 4, onSelectTab: ((Int) -> Void)? = nil) {
        self.selectedIndex = selectedIndex
        self.onSelectTab = onSelectTab
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 0) {
                // Tab 0: Home
                tabButton(title: "Home", systemImage: "house", index: 0)
                
                // Tab 1: Library
                tabButton(title: "Library", systemImage: "books.vertical", index: 1)
                
                // Tab 2: Scan (Center elevated)
                Button(action: { onSelectTab?(2) }) {
                    VStack(spacing: 4) {
                        ZStack {
                            Circle()
                                .fill(Color(hex: "#7C83BC"))
                                .frame(width: 56, height: 56)
                                .shadow(color: Color.black.opacity(0.12), radius: 4, x: 0, y: 2)
                            
                            Image(systemName: "viewfinder")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(Color.white)
                        }
                        .accessibilityHidden(true)

                        Text("Scan")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(hex: "#6F4E37"))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 88)
                    .padding(.bottom, 4)
                }
                .buttonStyle(.plain)
                
                // Tab 3: Explore
                tabButton(title: "Explore", systemImage: "magnifyingglass", index: 3)
                
                // Tab 4: Profile (Active)
                tabButton(title: "Profile", systemImage: "person", index: 4)
            }
            .frame(height: 72)
            
            // Safe Area spacer
            Color.clear
                .frame(height: 24)
        }
        .frame(height: 96)
        .frame(maxWidth: .infinity)
        .background(Color(hex: "#F7F3ED"))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundStyle(Color(hex: "#D8CFF0").opacity(0.8)),
            alignment: .top
        )
    }
    
    private func tabButton(title: String, systemImage: String, index: Int) -> some View {
        let isSelected = selectedIndex == index
        return Button(action: { onSelectTab?(index) }) {
            VStack(spacing: 4) {
                Image(systemName: isSelected ? "\(systemImage).fill" : systemImage)
                    .font(.system(size: 20))
                    .foregroundStyle(isSelected ? Color(hex: "#50578F") : Color(hex: "#6F4E37"))
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? Color(hex: "#50578F") : Color(hex: "#6F4E37"))

                if isSelected {
                    Capsule()
                        .fill(Color(hex: "#50578F"))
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
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Skin Calendar View

struct SkinCalendarView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: JournalStore
    
    var backTitle: String
    var showsTabBar: Bool
    var onBack: (() -> Void)?
    var onOpenJournal: (() -> Void)?
    var onSelectTab: ((Int) -> Void)?
    
    @State private var month: JournalMonthGrid
    @State private var selectedDay: JournalDay?
    @State private var presentedDay: JournalDay? = nil
    
    // Theme Colors
    private let brandBrown = Color(hex: "#6F4E37")
    private let inkSecondary = Color(hex: "#625478")
    private let inkPrimary = Color(hex: "#1A1628")
    private let surfaceBase = Color(hex: "#F7F3ED")
    private let selectedCircleColor = Color(hex: "#757CAE")
    private let softHighlightCircle = Color(hex: "#DFD8F5")
    private let lavenderIcon = Color(hex: "#E0DBF5")
    private let cardBorder = Color(hex: "#EAE5F4")
    
    init(
        store: JournalStore = .shared,
        backTitle: String = "Journal",
        showsTabBar: Bool = false,
        onBack: (() -> Void)? = nil,
        onOpenJournal: (() -> Void)? = nil,
        onSelectTab: ((Int) -> Void)? = nil
    ) {
        self._store = ObservedObject(wrappedValue: store)
        self.backTitle = backTitle
        self.showsTabBar = showsTabBar
        self.onBack = onBack
        self.onOpenJournal = onOpenJournal
        self.onSelectTab = onSelectTab
        let today = JournalDay(Date())
        self._month = State(initialValue: JournalMonthGrid(containing: today))
        self._selectedDay = State(initialValue: today)
    }
    
    private var today: JournalDay { JournalDay(Date()) }
    
    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    headerSection
                    
                    if let problem = store.loadError {
                        Text(problem)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(inkSecondary)
                    }
                    
                    calendarCard
                    
                    recentLogsSection
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, showsTabBar ? 16 : 36)
            }
            
            if showsTabBar {
                CalendarTabBar(selectedIndex: 4, onSelectTab: onSelectTab)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(surfaceBase)
        .sheet(item: $presentedDay) { day in
            SkinLogView(
                store: store,
                day: day,
                backTitle: "Calendar",
                showsTabBar: showsTabBar,
                onDismiss: {
                    presentedDay = nil
                },
                onSelectTab: onSelectTab
            )
        }
    }
    
    // MARK: - 1. Header Section
    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: {
                if let onBack = onBack {
                    onBack()
                } else if let onOpenJournal = onOpenJournal {
                    onOpenJournal()
                } else {
                    dismiss()
                }
            }) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(backTitle)
                        .font(.system(size: 16, weight: .regular))
                }
                .foregroundStyle(inkSecondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 6) {
                Text("Skin Calendar")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(brandBrown)
                    .accessibilityAddTraits(.isHeader)
                
                Text("Track reactions, glow days, and routine consistency.")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(inkSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    // MARK: - 2. Calendar Card
    private var canGoForward: Bool { month.key < today.monthKey }
    /// Matches the earliest year `JournalDay` accepts, so the arrow never shifts past a month
    /// that `JournalMonthGrid` can't represent.
    private var canGoBack: Bool { month.key > "1900-01" }

    private var calendarCard: some View {
        VStack(spacing: 20) {
            // Month title with previous / next month arrows
            HStack(spacing: 8) {
                Text(month.title)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(inkPrimary)
                Spacer()
                monthArrow(systemImage: "chevron.left", label: "Previous month", enabled: canGoBack) {
                    month = month.shifted(by: -1)
                }
                monthArrow(systemImage: "chevron.right", label: "Next month", enabled: canGoForward) {
                    month = month.shifted(by: 1)
                }
            }
            .padding(.horizontal, 6)
            
            // Weekday Headers: S M T W T F S
            HStack(spacing: 0) {
                ForEach(Array(["S", "M", "T", "W", "T", "F", "S"].enumerated()), id: \.offset) { _, day in
                    Text(day)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(inkPrimary)
                        .frame(maxWidth: .infinity)
                }
            }
            
            // Days Grid, built from the real month
            VStack(spacing: 12) {
                ForEach(Array(month.weeks.enumerated()), id: \.offset) { _, week in
                    HStack(spacing: 0) {
                        ForEach(Array(week.enumerated()), id: \.offset) { _, cell in
                            dayCell(cell)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 24)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(cardBorder, lineWidth: 1.2)
        )
    }
    
    private func monthArrow(systemImage: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(enabled ? inkSecondary : Color(hex: "#BDB8C7"))
                .frame(width: 36, height: 36)
                .background(enabled ? softHighlightCircle.opacity(0.6) : Color.clear)
                .clipShape(Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
    
    private func dayCell(_ cell: JournalMonthGrid.Cell) -> some View {
        let day = cell.day
        let isFuture = day.map { $0 > today } ?? false
        let isAvailable = day != nil && !isFuture
        let isSelected = day != nil && day == selectedDay
        let isToday = day != nil && day == today
        let hasEntry = day.map { store.entry(on: $0) != nil } ?? false
        
        return Button(action: {
            guard let day, isAvailable else { return }
            selectedDay = day
            presentedDay = day
        }) {
            VStack(spacing: 3) {
                ZStack {
                    if isSelected {
                        Circle()
                            .fill(selectedCircleColor)
                            .frame(width: 40, height: 40)
                    } else if isToday {
                        Circle()
                            .fill(softHighlightCircle)
                            .frame(width: 40, height: 40)
                    }
                    
                    Text("\(cell.number)")
                        .font(.system(size: 16, weight: isSelected ? .bold : (isToday ? .semibold : .regular)))
                        .foregroundStyle(
                            !isAvailable ? Color(hex: "#BDB8C7") :
                                (isSelected ? Color.white : inkPrimary)
                        )
                }
                .frame(width: 40, height: 40)

                if hasEntry {
                    Circle()
                        .fill(brandBrown)
                        .frame(width: 4, height: 4)
                        .accessibilityHidden(true)
                } else {
                    Color.clear
                        .frame(width: 4, height: 4)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isAvailable)
        .accessibilityLabel(day.map { $0.displayText } ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
    
    // MARK: - 3. Recent Logs Section
    private var recentLogsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Recent logs")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(brandBrown)
                .accessibilityAddTraits(.isHeader)
            
            if store.entries.isEmpty {
                Text("No logs yet. Tap a day on the calendar to add your first one.")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(inkSecondary)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(cardBorder, lineWidth: 1)
                    )
            } else {
                VStack(spacing: 12) {
                    ForEach(store.entries.prefix(3)) { entry in
                        logRowCard(
                            title: entry.day.displayText,
                            subtitle: entry.summary,
                            badgeText: entry.moodLabels.first ?? "Note",
                            onTap: { presentedDay = entry.day }
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    private func logRowCard(
        title: String,
        subtitle: String,
        badgeText: String,
        onTap: @escaping () -> Void
    ) -> some View {
        Button(action: onTap) {
            HStack(spacing: 16) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(lavenderIcon)
                    .frame(width: 48, height: 48)
                
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(brandBrown)
                    
                    Text(subtitle)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(inkSecondary)
                        .lineLimit(1)
                }
                
                Spacer()
                
                Text(badgeText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(inkSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(softHighlightCircle)
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(cardBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Skin Log View (one day's log: add, edit, delete)

struct SkinLogView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var store: JournalStore
    @ObservedObject var routines: RoutineStore
    
    let day: JournalDay
    var backTitle: String
    var showsTabBar: Bool
    var onDismiss: (() -> Void)?
    var onSelectTab: ((Int) -> Void)?
    
    @State private var selectedMoods: Set<SkinMood>
    @State private var otherSelected: Bool
    @State private var otherText: String
    @State private var noteText: String
    @State private var selectedProducts: [JournalProduct]
    @State private var errorMessage: String?
    @State private var showSavedAlert: Bool = false
    @State private var showDeleteConfirm: Bool = false
    
    // Theme Colors
    private let brandBrown = Color(hex: "#6F4E37")
    private let inkSecondary = Color(hex: "#625478")
    private let inkAccent = Color(hex: "#50578F")
    private let surfaceBase = Color(hex: "#F7F3ED")
    private let sageGreen = Color(hex: "#9EBA8F")
    private let sageGreenText = Color(hex: "#2E4826")
    private let borderPurple = Color(hex: "#7C83BC")
    private let unselectedBorder = Color(hex: "#DFD8F5")
    private let errorRed = Color(hex: "#A33B3B")
    
    init(
        store: JournalStore = .shared,
        routines: RoutineStore = .shared,
        day: JournalDay,
        backTitle: String = "Calendar",
        showsTabBar: Bool = false,
        onDismiss: (() -> Void)? = nil,
        onSelectTab: ((Int) -> Void)? = nil
    ) {
        self._store = ObservedObject(wrappedValue: store)
        self._routines = ObservedObject(wrappedValue: routines)
        self.day = day
        self.backTitle = backTitle
        self.showsTabBar = showsTabBar
        self.onDismiss = onDismiss
        self.onSelectTab = onSelectTab
        let existing = store.entry(on: day)
        self._selectedMoods = State(initialValue: existing?.moods ?? [])
        self._otherSelected = State(initialValue: !(existing?.otherMood.isEmpty ?? true))
        self._otherText = State(initialValue: existing?.otherMood ?? "")
        self._noteText = State(initialValue: existing?.notes ?? "")
        self._selectedProducts = State(initialValue: existing?.products ?? [])
    }
    
    private var hasSavedEntry: Bool { store.entry(on: day) != nil }
    
    /// The products in the person's current routines, plus any already on this entry.
    private var availableProducts: [JournalProduct] {
        var seen = Set<RoutineProductReference>()
        var result: [JournalProduct] = []
        for routine in routines.currentRoutines {
            for step in routine.steps {
                if let product = step.product, seen.insert(product.reference).inserted {
                    result.append(JournalProduct(reference: product.reference, name: product.name))
                }
            }
        }
        for product in selectedProducts where seen.insert(product.reference).inserted {
            result.append(product)
        }
        return result
    }
    
    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 26) {
                    headerSection
                    
                    skinMoodSection
                    
                    productsSection
                    
                    journalNoteSection
                    
                    actionButtonsSection
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, showsTabBar ? 16 : 36)
            }
            
            if showsTabBar {
                CalendarTabBar(selectedIndex: 4, onSelectTab: onSelectTab)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(surfaceBase)
        .alert("Log Saved", isPresented: $showSavedAlert) {
            Button("OK") { close() }
        } message: {
            Text("Your skin log for \(day.displayText) has been saved.")
        }
        .confirmationDialog("Delete this entry?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Delete entry", role: .destructive) { deleteEntry() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your \(day.displayText) log will be removed from this phone. It leaves your account copy the next time you save.")
        }
    }
    
    private func close() {
        if let onDismiss = onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
    
    // MARK: - Header Section
    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: close) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(backTitle)
                        .font(.system(size: 16, weight: .regular))
                }
                .foregroundStyle(inkSecondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 6) {
                Text("\(day.displayText) Log")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(brandBrown)
                    .accessibilityAddTraits(.isHeader)
                
                Text(day == JournalDay(Date()) ? "Track how your skin felt today." : "Track how your skin felt on this day.")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(inkSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    // MARK: - 1. Skin Mood Section
    private var skinMoodSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Skin mood")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(brandBrown)
            
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    moodPill(.calm)
                    moodPill(.dry)
                    moodPill(.redness)
                }
                HStack(spacing: 12) {
                    moodPill(.breakout)
                    moodPill(.irritated)
                    moodPill(.glowy)
                }
                HStack(spacing: 12) {
                    otherPill
                }
            }
            
            if otherSelected {
                TextField("Describe how your skin felt", text: $otherText)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(inkAccent)
                    .padding(14)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(borderPurple, lineWidth: 1.2)
                    )
            }
        }
    }
    
    private func moodPill(_ mood: SkinMood) -> some View {
        let isSelected = selectedMoods.contains(mood)
        return pill(mood.displayName, isSelected: isSelected) {
            if isSelected {
                selectedMoods.remove(mood)
            } else {
                selectedMoods.insert(mood)
            }
        }
    }
    
    private var otherPill: some View {
        pill("Other", isSelected: otherSelected) {
            otherSelected.toggle()
        }
    }
    
    private func pill(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: {
            withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.15), reduceMotion: reduceMotion)) { action() }
        }) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isSelected ? Color.white : brandBrown)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(isSelected ? brandBrown : Color.white)
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(isSelected ? Color.clear : unselectedBorder, lineWidth: 1.2)
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
    
    // MARK: - 2. Products Section
    private var productsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Products used")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(brandBrown)
            
            if availableProducts.isEmpty {
                Text("Add products to a current routine and they will show up here to check off.")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(inkSecondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10, alignment: .leading)],
                          alignment: .leading, spacing: 10) {
                    ForEach(availableProducts, id: \.reference) { product in
                        productChip(product)
                    }
                }
            }
        }
    }
    
    private func productChip(_ product: JournalProduct) -> some View {
        let isSelected = selectedProducts.contains { $0.reference == product.reference }
        return Button(action: {
            withAnimation(reduceMotionAnimation(.easeInOut(duration: 0.15), reduceMotion: reduceMotion)) {
                if isSelected {
                    selectedProducts.removeAll { $0.reference == product.reference }
                } else if selectedProducts.count < JournalEntry.maximumProducts {
                    selectedProducts.append(product)
                }
            }
        }) {
            HStack(spacing: 6) {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .accessibilityHidden(true)
                }
                Text(product.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .foregroundStyle(isSelected ? sageGreenText : inkSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(isSelected ? sageGreen : Color.white)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(isSelected ? Color.clear : unselectedBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
    
    // MARK: - 3. Journal Note Section
    private var journalNoteSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Journal note")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(brandBrown)
                Spacer()
                Text("\(noteText.count)/\(JournalEntry.maximumNotesLength)")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(noteText.count > JournalEntry.maximumNotesLength ? errorRed : inkSecondary)
            }
            
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white)
                
                TextEditor(text: $noteText)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(inkAccent)
                    .scrollContentBackground(.hidden)
                    .padding(14)
            }
            .frame(height: 140)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(borderPurple, lineWidth: 1.5)
            )
        }
    }
    
    // MARK: - 4. Action Buttons Section
    private var actionButtonsSection: some View {
        VStack(spacing: 14) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(errorRed)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            
            Button(action: saveLogAction) {
                Text("Save skin log")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(brandBrown)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            
            if hasSavedEntry {
                Button(action: { showDeleteConfirm = true }) {
                    Text("Delete entry")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(errorRed)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 10)
    }
    
    private func saveLogAction() {
        let entry = JournalEntry(
            day: day,
            moods: selectedMoods,
            otherMood: otherSelected ? otherText : "",
            products: selectedProducts,
            notes: noteText
        )
        do {
            try store.save(entry)
            errorMessage = nil
            showSavedAlert = true
        } catch {
            errorMessage = Self.message(for: error)
        }
    }
    
    private func deleteEntry() {
        do {
            try store.delete(day: day)
            close()
        } catch {
            errorMessage = "Could not delete this entry. Please try again."
        }
    }
    
    /// What the person is told when a save is refused.
    static func message(for error: Error) -> String {
        if let problem = error as? JournalStore.StoreError {
            switch problem {
            case .invalidEntry(let problems):
                return problems.joined(separator: " ")
            case .limitReached:
                return "Your journal is full (\(JournalStore.maximumEntries) days). Delete an older entry to add a new day."
            case .futureDay:
                return "You can't log a day that hasn't happened yet."
            case .unreadableExistingStore:
                return "Your saved journal couldn't be read, so nothing can be saved right now."
            default:
                break
            }
        }
        return "Could not save this entry. Please try again."
    }
}

// MARK: - Skin Journal View (read-only list; tap an entry to open its log)

struct SkinJournalView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: JournalStore
    
    var backTitle: String
    var showsTabBar: Bool
    var onBack: (() -> Void)?
    var onOpenCalendar: (() -> Void)?
    var onSelectTab: ((Int) -> Void)?
    
    @State private var presentedDay: JournalDay? = nil
    @State private var showCalendarView: Bool = false
    
    // Theme Colors
    private let brandBrown = Color(hex: "#6F4E37")
    private let inkSecondary = Color(hex: "#625478")
    private let inkAccent = Color(hex: "#50578F")
    private let surfaceBase = Color(hex: "#F7F3ED")
    private let entryIconColor = Color(hex: "#7C83BC")
    private let cardBorder = Color(hex: "#EFEAF6")
    private let unselectedBorder = Color(hex: "#DFD8F5")
    
    init(
        store: JournalStore = .shared,
        backTitle: String = "Home",
        showsTabBar: Bool = false,
        onBack: (() -> Void)? = nil,
        onOpenCalendar: (() -> Void)? = nil,
        onSelectTab: ((Int) -> Void)? = nil
    ) {
        self._store = ObservedObject(wrappedValue: store)
        self.backTitle = backTitle
        self.showsTabBar = showsTabBar
        self.onBack = onBack
        self.onOpenCalendar = onOpenCalendar
        self.onSelectTab = onSelectTab
    }
    
    private var today: JournalDay { JournalDay(Date()) }
    
    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 26) {
                    headerSection
                    
                    if let problem = store.loadError {
                        Text(problem)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(inkSecondary)
                    }
                    
                    todayHighlightCard
                    
                    recentEntriesSection
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, showsTabBar ? 16 : 36)
            }
            
            if showsTabBar {
                CalendarTabBar(selectedIndex: 4, onSelectTab: onSelectTab)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(surfaceBase)
        .sheet(item: $presentedDay) { day in
            SkinLogView(
                store: store,
                day: day,
                backTitle: "Journal",
                showsTabBar: showsTabBar,
                onDismiss: {
                    presentedDay = nil
                },
                onSelectTab: onSelectTab
            )
        }
        .sheet(isPresented: $showCalendarView) {
            SkinCalendarView(
                store: store,
                backTitle: "Journal",
                showsTabBar: showsTabBar,
                onBack: {
                    showCalendarView = false
                },
                onSelectTab: onSelectTab
            )
        }
    }
    
    // MARK: - Header Section
    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(action: {
                    if let onBack = onBack {
                        onBack()
                    } else {
                        dismiss()
                    }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .semibold))
                            .accessibilityHidden(true)
                        Text(backTitle)
                            .font(.system(size: 16, weight: .regular))
                    }
                    .foregroundStyle(inkSecondary)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                // Calendar Shortcut Button
                Button(action: {
                    if let onOpenCalendar = onOpenCalendar {
                        onOpenCalendar()
                    } else {
                        showCalendarView = true
                    }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar")
                            .font(.system(size: 15, weight: .semibold))
                            .accessibilityHidden(true)
                        Text("Calendar")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .foregroundStyle(inkAccent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.white)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule().stroke(unselectedBorder, lineWidth: 1)
                    )
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            
            VStack(alignment: .leading, spacing: 6) {
                Text("Skin Journal")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(brandBrown)
                    .accessibilityAddTraits(.isHeader)
                
                Text("Your recent skin notes and condition history.")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(inkSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    // MARK: - Today Highlight Card (Pink/Peach Gradient)
    private var todayHighlightCard: some View {
        let entry = store.entry(on: today)
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Today")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(brandBrown)
                
                Spacer()
                
                if let entry, !entry.moodLabels.isEmpty {
                    Text(entry.moodLabels.joined(separator: " / "))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(brandBrown)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.35))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule().stroke(Color.white.opacity(0.7), lineWidth: 1)
                        )
                }
            }
            
            Text(entry == nil
                 ? "No entry yet. How does your skin feel today?"
                 : (entry?.notes.isEmpty == false ? entry?.notes ?? "" : "No note added."))
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(brandBrown)
                .lineSpacing(4)
            
            HStack {
                if let entry, !entry.products.isEmpty {
                    Text(entry.products.count == 1 ? "1 product used" : "\(entry.products.count) products used")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(brandBrown)
                }
                
                Spacer()
                
                Button(action: { presentedDay = today }) {
                    Text(entry == nil ? "Log today" : "Edit")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(brandBrown)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.55))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [
                    Color(hex: "#F9B8BE"),
                    Color(hex: "#FAD8DC")
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: Color.black.opacity(0.04), radius: 6, x: 0, y: 3)
    }
    
    // MARK: - "Recent entries" Section
    private var recentEntriesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Recent entries")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(brandBrown)
            
            if store.entries.isEmpty {
                Text("Your journal is empty. Log how your skin feels today, or pick a day on the calendar.")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(inkSecondary)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(cardBorder, lineWidth: 1)
                    )
            } else {
                VStack(spacing: 12) {
                    ForEach(store.entries) { entry in
                        entryRow(entry)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    private func entryRow(_ entry: JournalEntry) -> some View {
        Button(action: {
            presentedDay = entry.day
        }) {
            HStack(spacing: 16) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(entryIconColor)
                    .frame(width: 48, height: 48)
                
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.day.displayText)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(brandBrown)
                    
                    Text(entry.summary)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(inkSecondary)
                        .lineLimit(1)
                }
                
                Spacer()
                
                Circle()
                    .fill(entryIconColor)
                    .frame(width: 14, height: 14)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(cardBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Previews

@MainActor
private func previewStore() -> JournalStore {
    JournalStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("journal-preview.json"))
}

#Preview("Skin Calendar") {
    SkinCalendarView(store: previewStore(), showsTabBar: true)
}

#Preview("Skin Log - today") {
    SkinLogView(store: previewStore(), day: JournalDay(Date()), backTitle: "Calendar", showsTabBar: true)
}

#Preview("Skin Journal") {
    SkinJournalView(store: previewStore())
}
