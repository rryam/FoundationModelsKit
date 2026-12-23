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
      sample(.asleepCore, "2026-12-23 21:00:00", "2026-12-23 22:00:00")
    ])

    #expect(summary.nights.map(\.day) == [date("2026-12-23 00:00:00"), date("2026-12-22 00:00:00")])
    #expect(summary.averageDuration == 7 * 3_600)
  }

  @Test("Only time in bed gives no nights")
  func inBedAloneIsNotSleep() {
    #expect(summarize([sample(.inBed, "2026-12-22 22:00:00", "2026-12-23 07:00:00")]).nights.isEmpty)
  }

  private func summarize(_ samples: [SleepSample]) -> SleepSummary {
    SleepSummary(
      samples: samples,
      firstDay: date("2026-12-22 00:00:00"),
      lastDay: date("2026-12-23 00:00:00"),
      calendar: format.calendar
    )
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
