import Foundation
import FoundationModels
import Synchronization

extension ToolMutationOperationError {
  /// Hands an unlikely or unreadable date back to the model. A thrown error would end the response, and the model
  /// could not correct the date.
  var answer: GeneratedContent {
    GeneratedContent(properties: ["status": "failed", "message": failureDescription])
  }
}

/// The past dates that one tool has questioned.
final class QuestionedDates: Sendable {
  private let dates = Mutex<Set<Date>>([])

  /// Forgets a date that is sent a second time, so that a later request is questioned again.
  func isNew(_ date: Date) -> Bool {
    dates.withLock { $0.remove(date) == nil && $0.insert(date).inserted }
  }
}

/// Days that the model passes on in words, so that code and not the model works out the date.
extension ToolDateFormat {
  /// Parses what `date(from:requiresTime:)` does, and a day in words such as `tomorrow 15:00`,
  /// `Friday 15:00`, `last Friday 15:00`, `day 2 15:00`, `January 15 15:00` or `January 15, 2027 15:00`.
  ///
  /// A weekday, day of the month or date without a year is the first one that is not over at `now`.
  /// With `next` it is the first one after today, with `last` the latest one before today.
  /// `Tuesday in two weeks`, `two weeks from now` and `next week Tuesday` count weeks from Monday.
  /// Throws when that is more than ten months away: the day has more likely just passed.
  /// With `questioned`, `yesterday` or a full date before today also throws, until it is sent a second time.
  func date(
    from text: String, relativeTo now: Date, requiresTime: Bool = false, questioned: QuestionedDates? = nil
  ) throws -> Date? {
    if let date = date(from: text, requiresTime: requiresTime) { return try question(date, text, now: now, questioned) }

    let pattern = /(.+?)(?:,? (?:at )?(\d{1,2}:\d{2}(?::\d{2})?))?/
    guard
      let match = in24Hours(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        .wholeMatch(of: pattern),
      let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now)
    else {
      return nil
    }

    func moment(_ day: String) -> Date? {
      date(from: day + (match.2.map { " \($0)" } ?? ""), requiresTime: requiresTime)
    }
    func moment(_ offset: Int) -> Date? {
      calendar.date(byAdding: .day, value: offset, to: noon).flatMap { moment(dayString(from: $0)) }
    }
    var words = match.1.split { " ,.".contains($0) }.filter { !["de", "the"].contains($0) }
      .map { String($0.wholeMatch(of: /(\d{1,2})(?:st|nd|rd|th)/)?.1 ?? $0) }
    guard !words.isEmpty else { return nil }
    switch words {
    case ["yesterday"]: return try question(moment(-1), text, now: now, questioned)
    case ["today"]: return moment(0)
    case ["tomorrow"]: return moment(1)
    case ["day", "after", "tomorrow"]: return moment(2)
    default: break
    }

    if let offset = weekOffset(words, from: noon) { return moment(offset) }
    // A weekday beside a date has to agree with it.
    if words.count > 1, let weekday = dayComponents([words[0]])?.weekday {
      let rest = words.dropFirst().joined(separator: " ") + (match.2.map { " \($0)" } ?? "")
      let date = try date(from: rest, relativeTo: now, requiresTime: requiresTime, questioned: questioned)
      return date.flatMap { calendar.component(.weekday, from: $0) == weekday ? $0 : nil }
    }
    if words.count == 3, let year = words.last, year.count == 4,
      let wanted = dayComponents(words.dropLast()), let month = wanted.month, let day = wanted.day {
      return try question(moment("\(year)-\(month)-\(day)"), text, now: now, questioned)
    }
    let direction = ["this", "next", "last"].contains(words[0]) ? words.removeFirst() : "this"
    guard let wanted = dayComponents(words) else { return nil }
    // Eight years reach the next February 29 in any case.
    let offsets = (1...2_922).lazy.map { direction == "last" ? -$0 : $0 }
    func isWanted(_ offset: Int) -> Bool {
      calendar.date(byAdding: .day, value: offset, to: noon).map {
        calendar.date($0, matchesComponents: wanted)
      } ?? false
    }
    if direction == "this", isWanted(0), let date = moment(0), match.2 == nil || date >= now {
      return date
    }
    guard let offset = offsets.first(where: isWanted) else { return nil }
    guard offset <= 300 else {
      throw refusal(
        "'\(text)' is not in the next ten months. Give the year, or use one of the coming days.", now: now)
    }
    return moment(offset)
  }

  /// Parses what `date(from:relativeTo:requiresTime:)` does, and a time on the day of `start`.
  /// Midnight, and a time more than twelve hours before the start, are on the next day.
  /// A length such as `90 minutes` counts from `start`, and `17h` is a time if it can be one.
  func endDate(from text: String, start: Date?, relativeTo now: Date) throws -> Date? {
    if let start, text.lowercased().contains(/\d ?h(?![a-z])/) {
      return endDate(fromHours: text, start: start)
    }
    if let start, let length = length(from: text) { return start.addingTimeInterval(length) }
    guard let start, let end = date(fromTime: text, onDayOf: start) else {
      return try date(from: text, relativeTo: now, requiresTime: true)
    }
    let isNextDay = start.timeIntervalSince(end) > 43_200 || end == calendar.startOfDay(for: start)
    guard end < start, isNextDay else { return end }
    return calendar.date(byAdding: .day, value: 1, to: start).flatMap {
      date(fromTime: text, onDayOf: $0)
    }
  }

  /// Parses `17h`, `17 h` and `17h30` as the time on the day of `start` if that is later, otherwise as a
  /// length of up to twelve hours. Up to `5h30` it is always a length.
  private func endDate(fromHours text: String, start: Date) -> Date? {
    let text = text.trimmingCharacters(in: .whitespaces).lowercased()
    let match = text.wholeMatch(of: /(\d{1,2}) ?h ?([0-5]\d)?/)
    if let match, let hour = Int(match.1), hour > 5,
      let end = date(fromTime: "\(hour):\(match.2 ?? "00")", onDayOf: start), end > start {
      return end
    }
    let length = length(from: match?.2 == nil ? text : text + "m")
    return length.flatMap { $0 > 43_200 ? nil : start.addingTimeInterval($0) }
  }

  /// Parses `HH:mm[:ss]`.
  func date(fromTime text: String, onDayOf day: Date) -> Date? {
    let time = in24Hours(text.lowercased()).trimmingCharacters(in: .whitespaces)
    guard time.contains(/^\d{1,2}:/) else { return nil }
    return date(from: "\(dayString(from: day)) \(time)")
  }

  /// Whether the text is a time or a length without a day.
  func needsDay(_ text: String) -> Bool {
    length(from: text) != nil || in24Hours(text.lowercased()).contains(/^\s*\d{1,2}:/)
  }

  /// Whether the text has a time other than midnight.
  func hasTime(_ text: String?) -> Bool {
    text.map { in24Hours($0.lowercased()) }.map { $0.contains(/\d:\d{2}/) && !$0.contains(/\b0?0:00/) } ?? false
  }

  func isAllDay(_ text: String?) -> Bool {
    text?.lowercased().wholeMatch(of: /\s*(?:all|whole|full)[ -]day\s*/) != nil
  }

  /// `90 minutes`, `2 hours`, `1.5 h` or `1 hour 30 minutes`
  private func length(from text: String) -> TimeInterval? {
    let pattern = /(?:for )?(?:(\d+(?:\.\d+)?|an?|one) ?h(?:(?:ou)?rs?)?)?(?: ?(?:and )?(\d+) ?m(?:in(?:ute)?s?)?)?/
    guard let match = text.trimmingCharacters(in: .whitespaces).lowercased().wholeMatch(of: pattern) else { return nil }
    let hours = match.1.map { Double($0) ?? 1 } ?? 0
    let minutes = match.2.flatMap { Double($0) } ?? 0
    let length = hours * 3_600 + minutes * 60
    return length > 0 ? length : nil
  }

  /// Writes `3 pm` as `15:00`.
  private func in24Hours(_ text: String) -> String {
    text.replacing(/\b(\d{1,2})(:\d{2})? ?([ap])\.?m\b\.?/) { match in
      guard let hour = Int(match.1), (1...12).contains(hour) else { return String(match.0) }
      return "\(hour % 12 + (match.3 == "p" ? 12 : 0))\(match.2 ?? ":00")"
    }
  }

  /// Throws for a date before today, until it is sent a second time.
  func question(_ date: Date?, _ text: String, now: Date, _ questioned: QuestionedDates?) throws -> Date? {
    guard let questioned, let date, date < calendar.startOfDay(for: now), questioned.isNew(date) else {
      return date
    }
    throw refusal(
      """
      '\(text)' is before today. If the person means that date, call this tool again with exactly the same \
      arguments and it will be saved. If not, use one of the coming days.
      """, now: now)
  }

  func refusal(_ message: String, now: Date) -> ToolMutationOperationError {
    let days = (0..<14).compactMap { calendar.date(byAdding: .day, value: $0, to: now) }
      .map(formatter("EEEE yyyy-MM-dd").string)
    return ToolMutationOperationError(
      failureDescription: "\(message) Nothing was saved yet. Today is \(days.joined(separator: ", ")).",
      commitState: .notAttempted)
  }

  /// The days to `tuesday in two weeks`, `two weeks from now` or `next week tuesday`.
  private func weekOffset(_ words: [String], from now: Date) -> Int? {
    let pattern = /(?:(\w+) )?(?:in (\w+) weeks?|(\w+) weeks? from now|(next) week)(?: (\w+))?/
    guard let match = words.joined(separator: " ").wholeMatch(of: pattern) else { return nil }
    let count = match.4 ?? match.2 ?? match.3 ?? ""
    let names: [Substring] = ["next", "two", "three", "four", "five", "six"]
    guard let weeks = names.firstIndex(of: count).map({ $0 + 1 }) ?? Int(count) ?? (count == "one" ? 1 : nil),
      (1...52).contains(weeks)
    else {
      return nil
    }
    guard let name = match.1 ?? match.5 else { return match.4 == nil ? weeks * 7 : nil }
    guard match.1 == nil || match.5 == nil, let day = dayComponents([String(name)])?.weekday else { return nil }
    func daysAfterMonday(_ weekday: Int) -> Int { (weekday + 5) % 7 }
    return weeks * 7 + daysAfterMonday(day) - daysAfterMonday(calendar.component(.weekday, from: now))
  }

  /// `friday`, `day 2`, `january 15` or `15 january`, also with the names in the person's language
  private func dayComponents(_ words: [String]) -> DateComponents? {
    let english = formatter(""), local = formatter("")
    local.locale = locale
    func index(of word: String, _ symbols: KeyPath<DateFormatter, [String]?>) -> Int? {
      [english, local].lazy.compactMap {
        $0[keyPath: symbols]?.firstIndex { $0.lowercased() == word }
      }.first
    }
    if words.count == 1 {
      if let day = Int(words[0]) { return DateComponents(day: day) }
      return index(of: words[0], \.weekdaySymbols).map { DateComponents(weekday: $0 + 1) }
    }
    guard words.count == 2, let day = words.lazy.compactMap({ Int($0) }).first,
      let word = words.first(where: { Int($0) == nil })
    else {
      return nil
    }
    if word == "day" { return DateComponents(day: day) }
    return index(of: word, \.monthSymbols).map { DateComponents(month: $0 + 1, day: day) }
  }
}
