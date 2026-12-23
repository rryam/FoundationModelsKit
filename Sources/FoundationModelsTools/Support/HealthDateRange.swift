import Foundation

/// The whole days a health query covers, with both the first and the last day included.
struct HealthDateRange: Equatable, Sendable {
  let firstDay: Date
  let lastDay: Date
  /// The exclusive end of the query: the end of `lastDay`, or now when that is still ahead.
  let end: Date
  let dayCount: Int

  /// Resolves model-supplied days, defaulting to the seven days that end on `endDate` or today.
  init(
    startDate: String?,
    endDate: String?,
    now: Date,
    format: ToolDateFormat = ToolDateFormat()
  ) throws {
    let calendar = format.calendar
    lastDay = try Self.day(endDate, format: format) ?? calendar.startOfDay(for: now)
    firstDay = try Self.day(startDate, format: format)
      ?? Self.day(lastDay, offsetBy: -6, calendar: calendar)
    guard firstDay <= lastDay else {
      throw HealthError.invalidDateRange
    }

    let endOfLastDay = Self.day(lastDay, offsetBy: 1, calendar: calendar)
    end = min(endOfLastDay, max(now, firstDay))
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
