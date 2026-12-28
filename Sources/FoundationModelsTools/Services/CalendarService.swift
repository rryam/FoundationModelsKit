@preconcurrency import EventKit
import Foundation

public struct CalendarEventRecord: Codable, Hashable, Sendable {
  public let id: String
  public let title: String
  public let startDate: Date
  public let endDate: Date
  public let location: String?
  public let calendarTitle: String
  public let notes: String?
  public let isAllDay: Bool
  public let url: URL?
  public let hasAlarms: Bool
  /// For an event that repeats, the date this occurrence was originally scheduled for.
  public let occurrenceDate: Date?

  /// The identifier that `calendarEvent(id:)` and `updateCalendarEvent(id:changes:)` need to find
  /// this occurrence. It equals `id` for an event that does not repeat.
  public var occurrenceID: String {
    CalendarEventReference(eventIdentifier: id, occurrenceDate: occurrenceDate).text
  }

  public init(
    id: String,
    title: String,
    startDate: Date,
    endDate: Date,
    location: String? = nil,
    calendarTitle: String,
    notes: String? = nil,
    isAllDay: Bool = false,
    url: URL? = nil,
    hasAlarms: Bool = false
  ) {
    self.init(
      id: id,
      title: title,
      startDate: startDate,
      endDate: endDate,
      location: location,
      calendarTitle: calendarTitle,
      notes: notes,
      isAllDay: isAllDay,
      url: url,
      hasAlarms: hasAlarms,
      occurrenceDate: nil
    )
  }

  public init(
    id: String,
    title: String,
    startDate: Date,
    endDate: Date,
    location: String? = nil,
    calendarTitle: String,
    notes: String? = nil,
    isAllDay: Bool = false,
    url: URL? = nil,
    hasAlarms: Bool = false,
    occurrenceDate: Date?
  ) {
    self.id = id
    self.title = title
    self.startDate = startDate
    self.endDate = endDate
    self.location = location
    self.calendarTitle = calendarTitle
    self.notes = notes
    self.isAllDay = isAllDay
    self.url = url
    self.hasAlarms = hasAlarms
    self.occurrenceDate = occurrenceDate
  }
}

public struct CalendarEventDraft: Codable, Hashable, Sendable {
  public let title: String
  public let startDate: Date
  public let endDate: Date
  public let location: String?
  public let notes: String?
  public let calendarName: String?
  public let isAllDay: Bool

  public init(
    title: String,
    startDate: Date,
    endDate: Date,
    location: String? = nil,
    notes: String? = nil,
    calendarName: String? = nil,
    isAllDay: Bool = false
  ) {
    self.title = title
    self.startDate = startDate
    self.endDate = endDate
    self.location = location
    self.notes = notes
    self.calendarName = calendarName
    self.isAllDay = isAllDay
  }
}

extension CalendarEventDraft {
  /// Drafts that were encoded before `isAllDay` existed are timed events.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      title: try container.decode(String.self, forKey: .title),
      startDate: try container.decode(Date.self, forKey: .startDate),
      endDate: try container.decode(Date.self, forKey: .endDate),
      location: try container.decodeIfPresent(String.self, forKey: .location),
      notes: try container.decodeIfPresent(String.self, forKey: .notes),
      calendarName: try container.decodeIfPresent(String.self, forKey: .calendarName),
      isAllDay: try container.decodeIfPresent(Bool.self, forKey: .isAllDay) ?? false
    )
  }
}

public struct CalendarEventChanges: Codable, Hashable, Sendable {
  public let title: String?
  public let startDate: Date?
  public let endDate: Date?
  public let location: String?
  public let notes: String?

  public init(
    title: String? = nil,
    startDate: Date? = nil,
    endDate: Date? = nil,
    location: String? = nil,
    notes: String? = nil
  ) {
    self.title = title
    self.startDate = startDate
    self.endDate = endDate
    self.location = location
    self.notes = notes
  }
}

extension CalendarEventChanges {
  /// Moves the end along when only the start changes, so that the event keeps its length.
  /// With `replacingEmptyLength`, an end equal to the start counts as not given for a timed event
  /// that has a length.
  package func keepingLength(
    from currentStart: Date,
    to currentEnd: Date,
    isAllDay: Bool,
    replacingEmptyLength: Bool = false,
    calendar: Calendar = .current
  ) -> CalendarEventChanges {
    let isEmpty = replacingEmptyLength && endDate == startDate && !isAllDay && currentEnd > currentStart
    guard let startDate, endDate == nil || isEmpty else { return self }

    var newEnd = startDate.addingTimeInterval(currentEnd.timeIntervalSince(currentStart))
    if isAllDay {
      // All-day events span calendar days, which daylight saving makes longer or shorter.
      let lastDay = calendar.startOfDay(for: currentEnd)
      let days = Int(
        (lastDay.timeIntervalSince(calendar.startOfDay(for: currentStart)) / 86_400).rounded())
      let endsAtMidnight = currentEnd == lastDay && days > 0
      newEnd = calendar.date(
        byAdding: .day, value: endsAtMidnight ? days : days + 1, to: calendar.startOfDay(for: startDate)
      ).map { calendar.startOfDay(for: $0) - (endsAtMidnight ? 0 : 1) } ?? newEnd
    }
    return CalendarEventChanges(
      title: title, startDate: startDate, endDate: newEnd, location: location, notes: notes)
  }
}

public protocol CalendarReading: Sendable {
  func requestCalendarReadAccess() async throws -> Bool
  func calendarEvents(from startDate: Date, to endDate: Date) async throws -> [CalendarEventRecord]
  func calendarEvent(id: String) async throws -> CalendarEventRecord?
}

public protocol CalendarMutating: Sendable {
  func requestCalendarMutationAccess() async throws -> Bool
  func createCalendarEvent(_ draft: CalendarEventDraft) async throws -> CalendarEventRecord
  func updateCalendarEvent(id: String, changes: CalendarEventChanges) async throws
    -> CalendarEventRecord?
  /// The title of the calendar that a new event with this calendar name would go to, or `nil` when
  /// the service cannot tell. Throws when there is none, so that nobody is asked to approve it.
  func calendarTitle(forName name: String?) async throws -> String?
}

extension CalendarMutating {
  public func calendarTitle(forName name: String?) async throws -> String? { nil }
}

public actor EventKitCalendarService: CalendarReading, CalendarMutating {
  private let eventStore: EKEventStore

  public init(eventStore: EKEventStore = EKEventStore()) {
    self.eventStore = eventStore
  }

  public func requestCalendarReadAccess() async throws -> Bool {
    try await eventStore.requestFullAccessToEvents()
  }

  public func requestCalendarMutationAccess() async throws -> Bool {
    try await eventStore.requestFullAccessToEvents()
  }

  public func calendarEvents(from startDate: Date, to endDate: Date) -> [CalendarEventRecord] {
    let predicate = eventStore.predicateForEvents(
      withStart: startDate,
      end: endDate,
      calendars: eventStore.calendars(for: .event)
    )
    return eventStore.events(matching: predicate).map { Self.record($0) }
  }

  public func calendarEvent(id: String) -> CalendarEventRecord? {
    event(for: CalendarEventReference(id)).map { Self.record($0) }
  }

  public func createCalendarEvent(_ draft: CalendarEventDraft) throws -> CalendarEventRecord {
    guard draft.endDate >= draft.startDate else {
      throw ToolMutationOperationError(
        failureDescription: CalendarToolError.endBeforeStart.localizedDescription,
        commitState: .notAttempted
      )
    }

    let event = EKEvent(eventStore: eventStore)
    event.title = draft.title
    event.startDate = draft.startDate
    event.endDate = draft.endDate
    event.isAllDay = draft.isAllDay
    event.location = draft.location
    event.notes = draft.notes
    event.calendar = try calendar(named: draft.calendarName)

    do {
      try eventStore.save(event, span: .thisEvent)
    } catch {
      throw ToolMutationOperationError(
        failureDescription: error.localizedDescription,
        commitState: .unknown
      )
    }

    guard let identifier = event.eventIdentifier, !identifier.isEmpty else {
      throw ToolMutationOperationError(
        failureDescription: "Calendar saved the event but did not return an identifier.",
        commitState: .unknown
      )
    }

    return Self.record(event, identifier: identifier)
  }

  public func updateCalendarEvent(
    id: String,
    changes: CalendarEventChanges
  ) throws -> CalendarEventRecord? {
    let reference = CalendarEventReference(id)
    guard let event = event(for: reference) else {
      return nil
    }
    guard reference.occurrenceDate != nil || !event.belongsToSeries else {
      throw CalendarEventReference.missingOccurrence
    }

    let changes = changes.keepingLength(
      from: event.startDate, to: event.endDate, isAllDay: event.isAllDay)
    if let title = changes.title {
      event.title = title
    }
    if let startDate = changes.startDate {
      event.startDate = startDate
    }
    if let endDate = changes.endDate {
      event.endDate = endDate
    }
    if let location = changes.location {
      event.location = location
    }
    if let notes = changes.notes {
      event.notes = notes
    }

    guard event.endDate >= event.startDate else {
      throw ToolMutationOperationError(
        failureDescription: CalendarToolError.endBeforeStart.localizedDescription,
        commitState: .notAttempted
      )
    }

    do {
      try eventStore.save(event, span: .thisEvent)
    } catch {
      throw ToolMutationOperationError(
        failureDescription: error.localizedDescription,
        commitState: .unknown
      )
    }

    return Self.record(
      event,
      identifier: reference.occurrenceDate == nil ? id : event.eventIdentifier ?? reference.eventIdentifier
    )
  }

  private func event(for reference: CalendarEventReference) -> EKEvent? {
    guard let event = eventStore.event(withIdentifier: reference.eventIdentifier) else {
      return nil
    }
    guard let occurrenceDate = reference.occurrenceDate,
      !reference.matches(
        eventIdentifier: event.eventIdentifier, occurrenceDate: event.occurrenceDate)
    else {
      return event
    }

    // An occurrence keeps its original date after it is moved, so look around that date as well.
    // EventKit searches four years at most, so the wider look covers two years each way.
    for days in [31.0, 730.0] {
      let margin = days * 86_400
      let predicate = eventStore.predicateForEvents(
        withStart: occurrenceDate.addingTimeInterval(-margin),
        end: occurrenceDate.addingTimeInterval(margin),
        calendars: event.calendar.map { [$0] }
      )
      var match: EKEvent?
      eventStore.enumerateEvents(matching: predicate) { event, stop in
        if reference.matches(
          eventIdentifier: event.eventIdentifier, occurrenceDate: event.occurrenceDate) {
          match = event
          stop.pointee = true
        }
      }
      if let match { return match }
    }
    return nil
  }

  public func calendarTitle(forName name: String?) throws -> String? {
    try calendar(named: name).title
  }

  private func calendar(named name: String?) throws -> EKCalendar {
    let calendars = eventStore.calendars(for: .event)
    let defaultCalendar = eventStore.defaultCalendarForNewEvents
    let id = try NamedListMatch.id(
      named: name,
      in: calendars.map(NamedListMatch.Candidate.init),
      defaultID: defaultCalendar?.calendarIdentifier,
      kind: "calendar"
    )
    let calendar = id == nil ? defaultCalendar : calendars.first { $0.calendarIdentifier == id }
    guard let calendar else { throw NamedListMatch.missingDefault(kind: "calendar") }
    return calendar
  }

  private static func record(_ event: EKEvent, identifier: String? = nil) -> CalendarEventRecord {
    CalendarEventRecord(
      id: identifier ?? event.eventIdentifier ?? "",
      title: event.title ?? "Untitled",
      startDate: event.startDate,
      endDate: event.endDate,
      location: event.location,
      calendarTitle: event.calendar?.title ?? "Unknown Calendar",
      notes: event.notes,
      isAllDay: event.isAllDay,
      url: event.url,
      hasAlarms: !(event.alarms?.isEmpty ?? true),
      occurrenceDate: event.belongsToSeries ? event.occurrenceDate : nil
    )
  }
}

extension EKEvent {
  fileprivate var belongsToSeries: Bool {
    hasRecurrenceRules || isDetached
  }
}

extension NamedListMatch.Candidate {
  init(_ calendar: EKCalendar) {
    self.init(
      id: calendar.calendarIdentifier,
      title: calendar.title,
      isWritable: calendar.allowsContentModifications
    )
  }
}
