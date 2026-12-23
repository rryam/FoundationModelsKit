import Foundation

/// The whole days a health query covers, with both the first and the last day included.
struct HealthDateRange: Equatable, Sendable {
  let firstDay: Date
  /// The requested last day, or today when that is earlier.
  let lastDay: Date
  /// The exclusive end of the query: the end of `lastDay`, or now when that is still ahead.
  let end: Date
  let dayCount: Int
  let endsToday: Bool

  /// A sentence for results whose last day is not over, or nothing.
  var partialDayNote: String {
    endsToday ? " Today is only part of a day so far." : ""
  }

  /// Resolves model-supplied days, defaulting to the seven days that end on `endDate` or today.
  init(
    startDate: String?,
    endDate: String?,
    now: Date,
    format: ToolDateFormat = ToolDateFormat()
  ) throws {
    let calendar = format.calendar
    let today = calendar.startOfDay(for: now)
    let requestedLastDay = try Self.day(endDate, format: format) ?? today
    firstDay = try Self.day(startDate, format: format)
      ?? Self.day(requestedLastDay, offsetBy: -6, calendar: calendar)
    guard firstDay <= today else {
      throw HealthError.futureDateRange
    }
    guard firstDay <= requestedLastDay else {
      throw HealthError.invalidDateRange
    }

    lastDay = min(requestedLastDay, today)
    endsToday = lastDay == today
    let endOfLastDay = Self.day(lastDay, offsetBy: 1, calendar: calendar)
    end = min(endOfLastDay, now)
    dayCount = Int((lastDay.timeIntervalSince(firstDay) / 86_400).rounded()) + 1
  }

  private static func day(_ text: String?, format: ToolDateFormat) throws -> Date? {
    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
      return nil
    }
    guard let date = format.date(from: text) else {
      throw HealthError.invalidDate
    }
    return format.calendar.startOfDay(for: date)
  }

  private static func day(_ day: Date, offsetBy value: Int, calendar: Calendar) -> Date {
    calendar.date(byAdding: .day, value: value, to: day).map(calendar.startOfDay(for:)) ?? day
  }
}
