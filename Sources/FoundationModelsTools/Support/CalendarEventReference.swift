import Foundation

/// An event identifier plus, for an event that repeats, the date of one occurrence.
///
/// EventKit gives every occurrence of a series the same identifier and resolves it to the first one.
struct CalendarEventReference: Equatable, Sendable {
  private static let separator = "/occurrence="

  /// Thrown for the bare identifier of a repeating event, which would change its first occurrence.
  static let missingOccurrence = ToolMutationOperationError(
    failureDescription:
      "This event repeats. Query the calendar and use the event ID of the occurrence to change.",
    commitState: .notAttempted
  )

  let eventIdentifier: String
  let occurrenceDate: Date?

  init(eventIdentifier: String, occurrenceDate: Date?) {
    self.eventIdentifier = eventIdentifier
    self.occurrenceDate = occurrenceDate
  }

  init(_ text: String) {
    if let range = text.range(of: Self.separator, options: .backwards),
      let seconds = Int(text[range.upperBound...]) {
      eventIdentifier = String(text[..<range.lowerBound])
      occurrenceDate = Date(timeIntervalSinceReferenceDate: TimeInterval(seconds))
    } else {
      eventIdentifier = text
      occurrenceDate = nil
    }
  }

  var text: String {
    guard let occurrenceDate else { return eventIdentifier }
    return "\(eventIdentifier)\(Self.separator)\(Self.seconds(occurrenceDate))"
  }

  /// Whether an event found by identifier or by date is the occurrence this refers to.
  func matches(eventIdentifier: String?, occurrenceDate: Date?) -> Bool {
    guard eventIdentifier == self.eventIdentifier, let wanted = self.occurrenceDate else {
      return false
    }
    return occurrenceDate.map(Self.seconds) == Self.seconds(wanted)
  }

  private static func seconds(_ date: Date) -> Int {
    Int(date.timeIntervalSinceReferenceDate.rounded())
  }
}
