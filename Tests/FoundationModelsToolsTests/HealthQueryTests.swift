import Foundation
import HealthKit
import Testing

@testable import FoundationModelsTools

@Suite("Health Query Tests")
struct HealthQueryTests {
  private let format = ToolDateFormat(timeZone: TimeZone(identifier: "America/New_York")!)

  @Test("A range from today to today covers today up to now")
  func todayIsNotEmpty() throws {
    let range = try HealthDateRange(
      startDate: "2026-12-23", endDate: "2026-12-23", now: date("2026-12-23 15:30:00"),
      format: format)

    #expect(range.firstDay == date("2026-12-23 00:00:00"))
    #expect(range.end == date("2026-12-23 15:30:00"))
    #expect(range.dayCount == 1)
  }

  @Test("A past range includes its whole last day")
  func pastRangeIncludesLastDay() throws {
    let range = try HealthDateRange(
      startDate: "2026-12-01", endDate: "2026-12-07", now: date("2026-12-23 15:30:00"),
      format: format)

    #expect(range.end == date("2026-12-08 00:00:00"))
    #expect(range.dayCount == 7)
  }

  @Test("Missing dates default to seven days that end on the last day")
  func defaultsToSevenDays() throws {
    let now = date("2026-12-23 15:30:00")
    let noDates = try HealthDateRange(startDate: nil, endDate: " ", now: now, format: format)
    let onlyEnd = try HealthDateRange(startDate: nil, endDate: "2026-12-10", now: now, format: format)

    #expect(noDates.firstDay == date("2026-12-17 00:00:00"))
    #expect(noDates.dayCount == 7)
    #expect(onlyEnd.firstDay == date("2026-12-04 00:00:00"))
    #expect(onlyEnd.end == date("2026-12-11 00:00:00"))
  }

  @Test("Unusable dates fail instead of querying another period")
  func invalidDatesFail() {
    let now = date("2026-12-23 15:30:00")
    #expect(throws: HealthError.invalidDate) {
      try HealthDateRange(startDate: "last Tuesday", endDate: nil, now: now, format: format)
    }
    #expect(throws: HealthError.invalidDate) {
      try HealthDateRange(startDate: "2026-02-30", endDate: nil, now: now, format: format)
    }
    #expect(throws: HealthError.invalidDateRange) {
      try HealthDateRange(startDate: "2026-12-10", endDate: "2026-12-09", now: now, format: format)
    }
  }

  @Test("Days are counted across daylight saving changes, including a skipped midnight")
  func countsDaysAcrossDaylightSaving() throws {
    let saoPaulo = ToolDateFormat(timeZone: TimeZone(identifier: "America/Sao_Paulo")!)
    let now = date("2026-12-23 15:30:00")
    let skippedMidnight = try HealthDateRange(
      startDate: "2018-11-04", endDate: "2018-11-05", now: now, format: saoPaulo)
    let shortDay = try HealthDateRange(
      startDate: "2026-03-07", endDate: "2026-03-09", now: now, format: format)

    #expect(saoPaulo.string(from: skippedMidnight.firstDay) == "2018-11-04 01:00:00")
    #expect(skippedMidnight.dayCount == 2)
    #expect(shortDay.dayCount == 3)
  }

  @Test("Days that have not happened yet are not counted")
  func futureDaysAreNotCounted() throws {
    let now = date("2026-12-23 15:30:00")
    let month = try HealthDateRange(
      startDate: "2026-12-01", endDate: "2026-12-31", now: now, format: format)
    let past = try HealthDateRange(
      startDate: "2026-12-01", endDate: "2026-12-22", now: now, format: format)

    #expect(month.dayCount == 23)
    #expect(month.lastDay == date("2026-12-23 00:00:00"))
    #expect(month.end == now)
    #expect(month.partialDayNote.contains("part of a day"))
    #expect(past.partialDayNote.isEmpty)
    #expect(throws: HealthError.futureDateRange) {
      try HealthDateRange(startDate: "2026-12-24", endDate: nil, now: now, format: format)
    }
  }

  @Test("Workout totals cover every workout while the list stays short")
  func workoutTotalsCoverEverything() {
    let start = date("2026-12-23 10:00:00")
    let summary = WorkoutSummary(
      workouts: (0..<45).map {
        .init(
          activity: "Running", startDate: start - Double($0) * 86_400, duration: 1_800,
          calories: 100, meters: 5_000)
      })
    let list = summary.list(format: format)

    #expect(summary.totalDuration == 45 * 1_800)
    #expect(summary.totalCalories == 4_500)
    #expect(summary.message == "Found 45 workout(s), listing the latest 20")
    #expect(list.contains("20. Running") && !list.contains("21. Running"))
    #expect(list.hasPrefix("1. Running\n   Date: 2026-12-23 10:00:00"))
  }

  @Test("Time in bed and awake is not sleep")
  func countsOnlyAsleepStages() {
    let summary = summarize([
      sample(.inBed, "2026-12-22 22:00:00", "2026-12-23 07:00:00"),
      sample(.asleepCore, "2026-12-22 23:00:00", "2026-12-23 02:00:00"),
      sample(.awake, "2026-12-23 02:00:00", "2026-12-23 02:30:00"),
      sample(.asleepDeep, "2026-12-23 02:30:00", "2026-12-23 04:00:00"),
      sample(.asleepREM, "2026-12-23 04:00:00", "2026-12-23 06:00:00")
    ])

    #expect(summary.nights == [.init(day: date("2026-12-23 00:00:00"), duration: 6.5 * 3_600)])
  }

  @Test("Overlapping samples from two devices count once")
  func overlappingDevicesCountOnce() {
    let summary = summarize([
      sample(.asleepUnspecified, "2026-12-22 23:00:00", "2026-12-23 06:00:00"),
      sample(.asleepCore, "2026-12-22 23:30:00", "2026-12-23 03:00:00"),
      sample(.asleepREM, "2026-12-23 03:00:00", "2026-12-23 06:30:00")
    ])

    #expect(summary.nights.map(\.duration) == [7.5 * 3_600])
  }

  @Test("Average is per night, and nights outside the range are left out")
  func averagesNightsInRange() {
    let summary = summarize([
      sample(.asleepCore, "2026-12-20 23:00:00", "2026-12-21 07:00:00"),
      sample(.asleepCore, "2026-12-21 22:00:00", "2026-12-21 23:50:00"),
      sample(.asleepCore, "2026-12-22 00:10:00", "2026-12-22 04:20:00"),
      sample(.asleepCore, "2026-12-23 00:30:00", "2026-12-23 08:30:00"),
      sample(.asleepCore, "2026-12-23 23:00:00", "2026-12-23 23:55:00"),
      sample(.asleepREM, "2026-12-24 00:20:00", "2026-12-24 07:00:00")
    ])

    #expect(summary.nights.map(\.day) == [date("2026-12-23 00:00:00"), date("2026-12-22 00:00:00")])
    #expect(summary.averageDuration == 7 * 3_600)
  }

  @Test("A night stays whole after a flight", arguments: ["Asia/Tokyo", "Australia/Sydney"])
  func nightReadInAnotherTimeZone(zone: String) {
    let local = ToolDateFormat(timeZone: TimeZone(identifier: zone)!)
    let summary = summarize(
      [
        sample(.asleepCore, "2026-12-22 23:00:00", "2026-12-23 01:30:00"),
        sample(.asleepDeep, "2026-12-23 01:34:00", "2026-12-23 04:00:00"),
        sample(.asleepREM, "2026-12-23 04:05:00", "2026-12-23 07:00:00")
      ], in: local)

    #expect(summary.nights.map { local.dayString(from: $0.day) } == ["2026-12-23"])
    #expect(summary.nights.map(\.duration) == [471 * 60])
  }

  @Test("A sleep that starts before 18:00 counts on the day it ends")
  func earlyBedtime() {
    let summary = summarize([
      sample(.asleepCore, "2026-12-21 17:50:00", "2026-12-22 01:50:00"),
      sample(.asleepCore, "2026-12-22 18:10:00", "2026-12-23 02:10:00"),
      sample(.asleepCore, "2026-12-23 17:50:00", "2026-12-24 01:50:00")
    ])

    #expect(summary.nights == [night("2026-12-23", hours: 8), night("2026-12-22", hours: 8)])
  }

  @Test("A sleep that goes on after a break past midnight is one sleep")
  func breakAroundMidnight() {
    let summary = summarize([
      sample(.asleepCore, "2026-12-22 21:50:00", "2026-12-22 23:50:00"),
      sample(.asleepCore, "2026-12-23 00:30:00", "2026-12-23 06:30:00")
    ])

    #expect(summary.nights == [night("2026-12-23", hours: 8)])
  }

  @Test("Dozes with short breaks do not add up to one endless sleep")
  func chainOfDozes() {
    let start = date("2026-12-21 22:00:00")
    let dozes = (0..<16).map { index in
      let from = start + Double(index) * 3 * 3_600
      return SleepSample(
        value: HKCategoryValueSleepAnalysis.asleepCore.rawValue,
        interval: DateInterval(start: from, duration: 2 * 3_600))
    }
    let summary = summarize(dozes)

    #expect(summary.nights == [night("2026-12-23", hours: 16), night("2026-12-22", hours: 16)])
  }

  @Test("A nap joins the total of its day")
  func napJoinsItsDay() {
    let summary = summarize([
      sample(.asleepCore, "2026-12-22 23:00:00", "2026-12-23 06:00:00"),
      sample(.asleepUnspecified, "2026-12-23 14:00:00", "2026-12-23 15:00:00")
    ])

    #expect(summary.nights == [night("2026-12-23", hours: 8)])
  }

  @Test("A shift worker's sleep counts on the day it is slept")
  func shiftWorker() {
    let summary = summarize([
      sample(.asleepCore, "2026-12-22 09:00:00", "2026-12-22 17:00:00"),
      sample(.asleepCore, "2026-12-23 09:00:00", "2026-12-23 17:00:00")
    ])

    #expect(summary.nights == [night("2026-12-23", hours: 8), night("2026-12-22", hours: 8)])
  }

  @Test("A sleep still going on today counts as far as it is recorded")
  func ongoingSleep() {
    let summary = summarize([sample(.asleepCore, "2026-12-22 23:00:00", "2026-12-23 02:00:00")])

    #expect(summary.nights == [night("2026-12-23", hours: 3)])
  }

  @Test("Only time in bed gives no nights")
  func inBedAloneIsNotSleep() {
    #expect(summarize([sample(.inBed, "2026-12-22 22:00:00", "2026-12-23 07:00:00")]).nights.isEmpty)
  }

  /// Summarizes 22 and 23 December from the samples that the tool's own query would return.
  private func summarize(_ samples: [SleepSample], in other: ToolDateFormat? = nil) -> SleepSummary {
    let format = other ?? format
    let firstDay = format.date(from: "2026-12-22")!
    let lastDay = format.date(from: "2026-12-23")!
    let period = SleepSummary.queryPeriod(
      firstDay: firstDay, lastDay: lastDay, calendar: format.calendar)
    return SleepSummary(
      samples: samples.filter { $0.interval.start < period.end && $0.interval.end > period.start },
      firstDay: firstDay,
      lastDay: lastDay,
      calendar: format.calendar
    )
  }

  private func night(_ day: String, hours: Double) -> SleepSummary.Night {
    .init(day: format.date(from: day)!, duration: hours * 3_600)
  }

  private func sample(
    _ value: HKCategoryValueSleepAnalysis, _ start: String, _ end: String
  ) -> SleepSample {
    SleepSample(value: value.rawValue, interval: DateInterval(start: date(start), end: date(end)))
  }

  private func date(_ text: String) -> Date {
    format.date(from: text)!
  }
}
