//
//  RoutineReminderTests.swift
//  AesthelityTests
//
//  Which routine reminders get scheduled, and when (#45).
//

import Foundation
import Testing
@testable import Aesthelity

struct RoutineReminderPlannerTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Wednesday, 2 December 2026, 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_212_800)

    private func plan(_ routines: [RoutineRecord], preferences: NotificationPreferences = NotificationPreferences()) -> [PlannedReminder] {
        RoutineReminderPlanner.plan(routines: routines, preferences: preferences, now: now, calendar: calendar)
    }

    private func routine(
        _ name: String = "Glow",
        period: RoutinePeriod = .am,
        status: RoutineStatus = .active,
        frequency: RoutineFrequency = .everyDay,
        time: String = "8:00 AM",
        days: Set<RoutineWeekday> = [],
        reminders: Bool = true,
        lead: NotificationLeadTime = .atTime,
        quietHours: Bool = true
    ) -> RoutineRecord {
        RoutineRecord(name: name, period: period, status: status, frequency: frequency, reminderTime: time,
                      activeDays: days, pushRemindersEnabled: reminders, leadTime: lead, quietHoursEnabled: quietHours)
    }

    // MARK: Which routines remind

    @Test func everyRoutineRemindsWhetherOrNotItIsOnHome() {
        let reminders = plan([
            routine("Glow"),
            routine("Backup", status: .paused),
            routine("Night", period: .pm, time: "9:00 PM")
        ])
        #expect(reminders.map(\.title) == ["Glow", "Backup", "Night"])
        #expect(reminders[0].components == DateComponents(hour: 8, minute: 0))
        #expect(reminders[0].repeats)
        #expect(reminders[0].body == "Time for your morning routine.")
    }

    @Test func aRoutineWithItsOwnReminderOffDoesNotRemind() {
        #expect(plan([routine(reminders: false)]).isEmpty)
    }

    @Test func turningOffTheSettingsSwitchSilencesThatTimeOfDayOnly() {
        var preferences = NotificationPreferences()
        preferences.amRoutineReminder = false
        let reminders = plan([routine("Glow"), routine("Night", period: .pm, time: "9:00 PM")], preferences: preferences)
        #expect(reminders.map(\.title) == ["Night"])
    }

    // MARK: When they fire

    @Test func leadTimeMovesTheReminderEarlier() throws {
        let reminder = try #require(plan([routine(time: "8:00 AM", lead: .min15)]).first)
        #expect(reminder.components == DateComponents(hour: 7, minute: 45))
        #expect(reminder.body == "Your morning routine starts in 15 minutes.")
    }

    @Test func quietHoursMoveEarlyRemindersToSevenAndLateOnesToNineFortyFive() throws {
        let early = try #require(plan([routine(time: "7:00 AM", lead: .hour1)]).first)
        #expect(early.components == DateComponents(hour: 7, minute: 0))

        let late = try #require(plan([routine(period: .pm, time: "10:30 PM")]).first)
        #expect(late.components == DateComponents(hour: 21, minute: 45))
    }

    @Test func quietHoursFollowTheTimesChosenInSettings() throws {
        var preferences = NotificationPreferences()
        preferences.quietHoursStart = 21 * 60
        preferences.quietHoursEnd = 8 * 60
        let late = try #require(plan([routine(period: .pm, time: "9:30 PM")], preferences: preferences).first)
        #expect(late.components == DateComponents(hour: 20, minute: 45))
        let early = try #require(plan([routine(time: "7:30 AM")], preferences: preferences).first)
        #expect(early.components == DateComponents(hour: 8, minute: 0))
    }

    /// Quiet hours 1:00 PM (780) to 3:00 PM (900), in minutes after midnight.
    @Test(arguments: [
        (810, 765),  // 1:30 PM is nearer the start: 15 minutes before it, 12:45 PM
        (870, 900),  // 2:30 PM is nearer the end: when it ends, 3:00 PM
        (660, 660),  // 11:00 AM is outside: unchanged
        (900, 900)   // 3:00 PM, the end itself, is outside
    ] as [(Int, Int)])
    func daytimeQuietHoursMoveToTheNearerEdge(_ minutes: Int, _ expected: Int) {
        #expect(RoutineReminderPlanner.outsideQuietHours(minutes, start: 780, end: 900) == expected)
    }

    @Test func quietHoursWithTheSameStartAndEndAreOff() {
        #expect(RoutineReminderPlanner.outsideQuietHours(23 * 60, start: 22 * 60, end: 22 * 60) == 23 * 60)
    }

    @Test func quietHoursSavedBeforeTheyCouldBeChangedLoadAsTheDefaults() throws {
        let older = #"{"amRoutineReminder":false,"pmRoutineReminder":true,"scanAlertsEnabled":true}"#
        let decoded = try JSONDecoder().decode(NotificationPreferences.self, from: Data(older.utf8))
        #expect(decoded.amRoutineReminder == false)
        #expect(decoded.quietHoursStart == 22 * 60)
        #expect(decoded.quietHoursEnd == 7 * 60)
        #expect(decoded.quietHoursLabel.contains("10:00"))
    }

    @Test func withoutQuietHoursTheReminderKeepsItsTime() throws {
        let reminder = try #require(plan([routine(time: "7:00 AM", lead: .hour1, quietHours: false)]).first)
        #expect(reminder.components == DateComponents(hour: 6, minute: 0))
    }

    @Test func aLeadTimeBeforeMidnightMovesWeeklyRemindersToTheDayBefore() {
        let reminders = plan([routine(frequency: .onceAWeek, time: "12:30 AM", days: [.tue],
                                      lead: .hour1, quietHours: false)])
        // Tuesday 12:30 AM minus an hour is Monday 11:30 PM (weekday 2).
        #expect(reminders.map(\.components) == [DateComponents(hour: 23, minute: 30, weekday: 2)])
    }

    // MARK: How often

    @Test func weeklyRoutinesRemindOnEachChosenDay() {
        let reminders = plan([routine(frequency: .twoTimesAWeek, days: [.fri, .tue])])
        #expect(reminders.map(\.components) == [
            DateComponents(hour: 8, minute: 0, weekday: 3),
            DateComponents(hour: 8, minute: 0, weekday: 6)
        ])
        #expect(reminders.allSatisfy { $0.repeats })
    }

    @Test func weeklyRoutinesWithNoChosenDaysDoNotRemind() {
        #expect(plan([routine(frequency: .onceAWeek, days: [])]).isEmpty)
    }

    @Test func monthlyRoutinesRemindOnTheChosenDayAndTime() throws {
        var monthly = routine(frequency: .onceAMonth, time: "6:30 PM", days: [.sat, .mon])
        monthly.monthDay = 15
        let reminder = try #require(plan([monthly]).first)
        #expect(reminder.components == DateComponents(day: 15, hour: 18, minute: 30))
        #expect(reminder.repeats)
    }

    @Test func aMonthlyLeadTimeBeforeMidnightMovesToTheDayBeforeExceptOnTheFirst() throws {
        var monthly = routine(frequency: .onceAMonth, time: "12:30 AM", lead: .hour1, quietHours: false)
        monthly.monthDay = 10
        #expect(try #require(plan([monthly]).first).components == DateComponents(day: 9, hour: 23, minute: 30))
        monthly.monthDay = 1
        #expect(try #require(plan([monthly]).first).components == DateComponents(day: 1, hour: 0, minute: 0))
    }

    @Test func monthDaysStayWithinTheFirstToTheTwentyEighth() throws {
        #expect(RoutineRecord(name: "Mask", monthDay: 31).monthDay == 28)
        #expect(RoutineRecord(name: "Mask", monthDay: 0).monthDay == 1)
        // Routines saved before the day could be chosen use the 1st.
        let older = try JSONDecoder().decode(RoutineRecord.self, from: Data(#"{"name":"Mask","frequency":"Once a month"}"#.utf8))
        #expect(older.monthDay == 1)
        #expect(older.scheduleSummary == "Monthly on the 1st · 7:00 AM")
    }

    @Test func everyOtherDaySchedulesTheNextTwoWeeksTwoDaysApart() throws {
        let reminders = plan([routine(frequency: .everyOtherDay, time: "6:00 PM", quietHours: false)])
        #expect(reminders.count == 7)
        #expect(reminders.allSatisfy { !$0.repeats })
        let dates = try reminders.map { try #require(calendar.date(from: $0.components)) }
        #expect(dates.allSatisfy { $0 > now })
        for (earlier, later) in zip(dates, dates.dropFirst()) {
            #expect(later.timeIntervalSince(earlier) == 2 * 24 * 60 * 60)
        }
        #expect(Set(reminders.map(\.id)).count == reminders.count)
    }

    // MARK: Saved times

    @Test(arguments: [("7:00 AM", 420), ("12:30 AM", 30), ("12:00 PM", 720), ("9:45 PM", 1305)])
    func savedTimesAreRead(_ text: String, _ minutes: Int) {
        #expect(RoutineReminderPlanner.minutesOfDay(text) == minutes)
    }

    @Test func anUnreadableTimeSchedulesNothing() {
        #expect(plan([routine(time: "soon")]).isEmpty)
    }
}
