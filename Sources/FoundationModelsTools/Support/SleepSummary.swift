import Foundation
import HealthKit

struct SleepSample: Sendable {
  let value: Int
  let interval: DateInterval
}

/// Time asleep per night, where a night runs from 18:00 to 18:00 and belongs to the day it ends on.
struct SleepSummary: Equatable, Sendable {
  struct Night: Equatable, Sendable {
    let day: Date
    let duration: TimeInterval
  }

  /// Nights with recorded sleep, latest first.
  let nights: [Night]

  var averageDuration: TimeInterval {
    guard !nights.isEmpty else { return 0 }
    return nights.reduce(0) { $0 + $1.duration } / Double(nights.count)
  }

  /// Counts only asleep stages, and time covered by several samples once.
  init(samples: [SleepSample], firstDay: Date, lastDay: Date, calendar: Calendar) {
    let asleepValues = Set(HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue))
    let asleep = samples.filter { asleepValues.contains($0.value) }.map(\.interval)

    var durations: [Date: TimeInterval] = [:]
    for interval in Self.merged(asleep) {
      guard let day = Self.night(containing: interval.start, calendar: calendar),
        day >= firstDay, day <= lastDay
      else {
        continue
      }
      durations[day, default: 0] += interval.duration
    }
    nights = durations.map { Night(day: $0.key, duration: $0.value) }.sorted { $0.day > $1.day }
  }

  /// The moment the night that ends on `day` begins.
  static func nightStart(endingOn day: Date, calendar: Calendar) -> Date {
    calendar.date(byAdding: .day, value: -1, to: day)
      .flatMap { calendar.date(bySettingHour: 18, minute: 0, second: 0, of: $0) } ?? day
  }

  private static func night(containing date: Date, calendar: Calendar) -> Date? {
    let day = calendar.startOfDay(for: date)
    guard calendar.component(.hour, from: date) >= 18 else { return day }
    return calendar.date(byAdding: .day, value: 1, to: day).map(calendar.startOfDay(for:))
  }

  private static func merged(_ intervals: [DateInterval]) -> [DateInterval] {
    var merged: [DateInterval] = []
    for interval in intervals.sorted(by: { $0.start < $1.start }) {
      if let last = merged.last, interval.start <= last.end {
        merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
      } else {
        merged.append(interval)
      }
    }
    return merged
  }
}
