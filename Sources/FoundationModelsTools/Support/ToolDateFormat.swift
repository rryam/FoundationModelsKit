import Foundation

/// The fixed Gregorian dates that tools exchange with the model, whatever the device's locale and calendar.
struct ToolDateFormat: Sendable {
  let timeZone: TimeZone
  /// The language of the day and month names that `date(from:relativeTo:)` reads besides English.
  let locale: Locale

  init(timeZone: TimeZone = .current, locale: Locale = .current) {
    self.timeZone = timeZone
    self.locale = locale
  }

  var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar
  }

  /// Parses `YYYY-MM-DD HH:mm[:ss]` and, unless `requiresTime`, `YYYY-MM-DD` as the start of that day.
  ///
  /// A time that daylight saving skips resolves to the first valid time after it.
  func date(from text: String, requiresTime: Bool = false) -> Date? {
    let pattern = /(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?/
    guard let match = text.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: pattern),
      let year = Int(match.1), let month = Int(match.2), let day = Int(match.3)
    else {
      return nil
    }

    let calendar = calendar
    guard
      let noon = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
      calendar.dateComponents([.year, .month, .day], from: noon)
        == DateComponents(year: year, month: month, day: day)
    else {
      return nil
    }
    guard let hourText = match.4, let minuteText = match.5 else {
      return requiresTime ? nil : calendar.startOfDay(for: noon)
    }
    guard let hour = Int(hourText), let minute = Int(minuteText), let second = Int(match.6 ?? "0"),
      hour < 24, minute < 60, second < 60
    else {
      return nil
    }
    let wanted = DateComponents(
      year: year, month: month, day: day, hour: hour, minute: minute, second: second)
    guard let date = calendar.date(from: wanted) else { return nil }
    if calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date) == wanted {
      return date
    }
    return timeZone.nextDaylightSavingTimeTransition(after: date.addingTimeInterval(-86_400))
  }

  /// `YYYY-MM-DD HH:mm:ss`
  func string(from date: Date) -> String {
    formatter("yyyy-MM-dd HH:mm:ss").string(from: date)
  }

  /// `Friday, YYYY-MM-DD HH:mm:ss`, so that the person who confirms can notice a wrong day.
  func confirmationString(from date: Date) -> String {
    formatter("EEEE, yyyy-MM-dd HH:mm:ss").string(from: date)
  }

  /// `YYYY-MM-DD`
  func dayString(from date: Date) -> String {
    formatter("yyyy-MM-dd").string(from: date)
  }

  func formatter(_ format: String) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = calendar
    formatter.timeZone = timeZone
    formatter.dateFormat = format
    return formatter
  }
}
