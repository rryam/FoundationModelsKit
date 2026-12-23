import Foundation
import HealthKit

struct SleepSample: Sendable {
  let value: Int
  let interval: DateInterval
}

/// Time asleep per day, where each sleep counts in full on the day it ends.
struct SleepSummary: Equatable, Sendable {
  struct Night: Equatable, Sendable {
    let day: Date
    let duration: TimeInterval
  }

  /// Time awake that ends one sleep and starts another; shorter breaks belong to the same sleep.
  private static let longestBreak: TimeInterval = 3 * 3_600
  /// A chain of dozes that reaches this length continues as a new sleep.
  private static let longestSleep: TimeInterval = 24 * 3_600

  /// Days on which a recorded sleep ended, latest first.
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
    for sleep in Self.sleeps(in: Self.merged(asleep)) {
      let day = calendar.startOfDay(for: sleep.end)
      if day >= firstDay, day <= lastDay {
        durations[day, default: 0] += sleep.duration
      }
    }
    nights = durations.map { Night(day: $0.key, duration: $0.value) }.sorted { $0.day > $1.day }
  }

  /// The period to read samples from, so that every sleep that ends in the range is complete and one
  /// that goes on after the last day can be told apart from one that ended on it.
  static func queryPeriod(firstDay: Date, lastDay: Date, calendar: Calendar) -> DateInterval {
    let dayBefore = calendar.date(byAdding: .day, value: -1, to: firstDay) ?? firstDay
    let dayAfter = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
    return DateInterval(
      start: calendar.startOfDay(for: dayBefore),
      end: calendar.startOfDay(for: dayAfter) + longestBreak
    )
  }

  private struct Sleep {
    let start: Date
    var end: Date
    var duration: TimeInterval
  }

  private static func sleeps(in intervals: [DateInterval]) -> [Sleep] {
    var sleeps: [Sleep] = []
    for interval in intervals {
      if var last = sleeps.last,
        interval.start.timeIntervalSince(last.end) < longestBreak,
        interval.end.timeIntervalSince(last.start) < longestSleep {
        last.end = interval.end
        last.duration += interval.duration
        sleeps[sleeps.count - 1] = last
      } else {
        sleeps.append(Sleep(start: interval.start, end: interval.end, duration: interval.duration))
      }
    }
    return sleeps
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
