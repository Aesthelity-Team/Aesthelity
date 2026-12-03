import Foundation

/// One local notification to schedule for a routine.
struct PlannedReminder: Equatable {
    let id: String
    let title: String
    let body: String
    /// Calendar fields the reminder fires on (hour and minute, plus a weekday or a date).
    let components: DateComponents
    let repeats: Bool
}

/// Works out which routine reminders to schedule. Pure logic, so it can be tested without
/// touching the system notification center (`RoutineReminderScheduler` does that part).
///
/// Rules:
/// - Only the routine shown on Home for a time of day reminds (the others are paused), and only
///   while its own reminder is on and the matching Morning/Evening switch in Settings is on.
/// - The reminder fires at the routine's time, minus its lead time (15 min or 1 hour before).
/// - Quiet hours (10 PM to 7 AM): a reminder that would land from 10 PM to midnight moves to
///   9:45 PM, and one from midnight to 7 AM moves to 7:00 AM, on the same day.
/// - Every day repeats daily. Twice a week and once a week repeat weekly on the chosen days.
///   Once a month repeats on the first chosen weekday of each month (the 1st if none is chosen).
///   Every other day can't be expressed as a repeating trigger, so the next two weeks are
///   scheduled one by one and topped up whenever the app opens.
enum RoutineReminderPlanner {
    static let idPrefix = "routine-reminder."
    static let everyOtherDayWindow = 14
    static let quietStart = 22 * 60
    static let quietEnd = 7 * 60
    static let lateQuietReplacement = 21 * 60 + 45

    static func plan(
        routines: [RoutineRecord],
        preferences: NotificationPreferences,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [PlannedReminder] {
        routines
            .filter { routine in
                routine.status == .active
                    && RoutineReminderPolicy.isOn(routine, preferences: preferences)
                    && routines.first(where: { $0.period == routine.period && $0.status == .active })?.id == routine.id
            }
            .flatMap { reminders(for: $0, now: now, calendar: calendar) }
    }

    // MARK: - One routine

    private static func reminders(for routine: RoutineRecord, now: Date, calendar: Calendar) -> [PlannedReminder] {
        guard let time = fireTime(for: routine) else { return [] }
        let title = routine.name
        let body = message(for: routine)
        func reminder(_ suffix: String, _ components: DateComponents, repeats: Bool) -> PlannedReminder {
            PlannedReminder(id: "\(idPrefix)\(routine.id.uuidString).\(suffix)", title: title, body: body,
                            components: components, repeats: repeats)
        }
        let days = chosenWeekdays(routine)

        switch routine.frequency {
        case .everyDay:
            return [reminder("daily", DateComponents(hour: time.hour, minute: time.minute), repeats: true)]

        case .twoTimesAWeek, .onceAWeek:
            return days.map { weekday in
                let shifted = shift(weekday: weekday, by: time.dayShift)
                return reminder("weekday\(shifted)",
                                DateComponents(hour: time.hour, minute: time.minute, weekday: shifted), repeats: true)
            }

        case .onceAMonth:
            var components = DateComponents(hour: time.hour, minute: time.minute)
            if let first = days.first {
                components.weekday = first
                components.weekdayOrdinal = 1
            } else {
                components.day = 1
            }
            return [reminder("monthly", components, repeats: true)]

        case .everyOtherDay:
            let today = calendar.startOfDay(for: now)
            let anchor = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
            return (0..<everyOtherDayWindow).compactMap { offset -> PlannedReminder? in
                guard let routineDay = calendar.date(byAdding: .day, value: offset, to: today),
                      let dayNumber = calendar.dateComponents([.day], from: anchor, to: routineDay).day,
                      dayNumber.isMultiple(of: 2),
                      let fireDay = calendar.date(byAdding: .day, value: time.dayShift, to: routineDay),
                      let fireDate = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: fireDay),
                      fireDate > now else { return nil }
                let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
                return reminder("day\(dayNumber)", components, repeats: false)
            }
        }
    }

    /// The hour and minute to fire, and -1 when the lead time moves it to the day before.
    static func fireTime(for routine: RoutineRecord) -> (hour: Int, minute: Int, dayShift: Int)? {
        guard let scheduled = minutesOfDay(routine.reminderTime) else { return nil }
        var minutes = scheduled - leadMinutes(routine.leadTime)
        var dayShift = 0
        if minutes < 0 {
            minutes += 24 * 60
            dayShift = -1
        }
        if routine.quietHoursEnabled {
            if minutes >= quietStart {
                minutes = lateQuietReplacement
            } else if minutes < quietEnd {
                minutes = quietEnd
            }
        }
        return (minutes / 60, minutes % 60, dayShift)
    }

    /// Parses times saved like "7:00 AM" or "9:30 PM" into minutes after midnight.
    static func minutesOfDay(_ text: String) -> Int? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "h:mm a"
        guard let date = formatter.date(from: text.trimmingCharacters(in: .whitespaces)) else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let parts = utc.dateComponents([.hour, .minute], from: date)
        guard let hour = parts.hour, let minute = parts.minute else { return nil }
        return hour * 60 + minute
    }

    private static func leadMinutes(_ lead: NotificationLeadTime) -> Int {
        switch lead {
        case .atTime: 0
        case .min15: 15
        case .hour1: 60
        }
    }

    /// Calendar weekday numbers (1 = Sunday) for the chosen days, in week order.
    private static func chosenWeekdays(_ routine: RoutineRecord) -> [Int] {
        RoutineWeekday.allCases.enumerated()
            .filter { routine.activeDays.contains($0.element) }
            .map { $0.offset + 1 }
    }

    private static func shift(weekday: Int, by days: Int) -> Int {
        ((weekday - 1 + days) % 7 + 7) % 7 + 1
    }

    private static func message(for routine: RoutineRecord) -> String {
        let period = routine.period == .am ? "morning" : "evening"
        switch routine.leadTime {
        case .atTime:
            let steps = routine.steps.count
            return steps == 0
                ? "Time for your \(period) routine."
                : "Time for your \(period) routine (\(steps) \(steps == 1 ? "step" : "steps"))."
        case .min15:
            return "Your \(period) routine starts in 15 minutes."
        case .hour1:
            return "Your \(period) routine starts in 1 hour."
        }
    }
}
