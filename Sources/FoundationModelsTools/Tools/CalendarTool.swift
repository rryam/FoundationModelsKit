import Foundation
import FoundationModels
import FoundationModelsKit

/// Read-only Calendar access. This tool cannot create or update events.
public struct CalendarReadTool: Tool {
  public let name = "readCalendar"
  public let description = "Query calendar events or read one event by identifier"

  @Generable
  public struct Arguments: RuntimeCompatibleGenerable {
    @Guide(description: "The read action to perform: 'query' or 'read'")
    public var action: String

    @Guide(description: "Number of upcoming days to query")
    public var daysAhead: Int?

    @Guide(description: "Event identifier for the read action")
    public var eventId: String?

    public init(
      action: String = "",
      daysAhead: Int? = nil,
      eventId: String? = nil
    ) {
      self.action = action
      self.daysAhead = daysAhead
      self.eventId = eventId
    }
  }

  private let service: any CalendarReading
  private let now: @Sendable () -> Date

  public init(
    service: any CalendarReading,
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.service = service
    self.now = now
  }

  public func call(arguments: Arguments) async throws -> GeneratedContent {
    let authorized: Bool
    do {
      authorized = try await service.requestCalendarReadAccess()
    } catch {
      throw CalendarToolError.accessDenied
    }
    guard authorized else {
      throw CalendarToolError.accessDenied
    }

    switch arguments.action.lowercased() {
    case "query":
      return try await query(daysAhead: arguments.daysAhead ?? 7)
    case "read":
      return try await read(eventID: arguments.eventId)
    default:
      throw CalendarToolError.invalidReadAction
    }
  }

  private func query(daysAhead: Int) async throws -> GeneratedContent {
    let startDate = now()
    guard let endDate = Calendar.current.date(byAdding: .day, value: daysAhead, to: startDate)
    else {
      throw CalendarToolError.invalidEndDate
    }

    let events = try await service.calendarEvents(from: startDate, to: endDate)
    let description = Self.formatEventQueryResults(events)

    return GeneratedContent(properties: [
      "status": "success",
      "count": events.count,
      "daysQueried": daysAhead,
      "eventIds": events.map(\.occurrenceID),
      "events": description.isEmpty
        ? "No events found in the next \(daysAhead) days"
        : description.trimmingCharacters(in: .whitespacesAndNewlines),
      "message": "Found \(events.count) event(s) in the next \(daysAhead) days"
    ])
  }

  private func read(eventID: String?) async throws -> GeneratedContent {
    guard let eventID, !eventID.isEmpty else {
      throw CalendarToolError.missingEventID
    }
    guard let event = try await service.calendarEvent(id: eventID) else {
      throw CalendarToolError.eventNotFound
    }

    let dayFormatter = ToolDateFormat().formatter("EEEE, MMMM d, yyyy 'at' HH:mm")

    return GeneratedContent(properties: [
      "status": "success",
      "eventId": event.occurrenceID,
      "title": event.title,
      "startDate": ToolDateFormat().string(from: event.startDate),
      "endDate": ToolDateFormat().string(from: event.endDate),
      "location": event.location ?? "",
      "notes": event.notes ?? "",
      "calendar": event.calendarTitle,
      "isAllDay": event.isAllDay,
      "url": event.url?.absoluteString ?? "",
      "hasAlarms": event.hasAlarms,
      "formattedDate":
        "\(dayFormatter.string(from: event.startDate)) - \(dayFormatter.string(from: event.endDate))"
    ])
  }

  static func formatEventQueryResults(_ events: [CalendarEventRecord]) -> String {
    let dateFormat = ToolDateFormat()
    return events.enumerated().map { index, event in
      var lines = [
        "\(index + 1). \(event.title)",
        "   Event ID: \(event.occurrenceID)",
        "   When: \(dateFormat.string(from: event.startDate)) - "
          + dateFormat.string(from: event.endDate),
        "   Calendar: \(event.calendarTitle)"
          + (event.location.map { " at \($0)" } ?? "")
      ]
      if let notes = event.notes, !notes.isEmpty {
        lines.append("   Notes: \(notes.prefix(50))...")
      }
      return lines.joined(separator: "\n")
    }.joined(separator: "\n\n")
  }
}

/// Calendar mutations guarded by an app-owned confirmation provider.
public struct CalendarMutationTool: Tool {
  public let name = "mutateCalendar"
  public let description = "Create or update a calendar event after host-app confirmation"

  @Generable
  public struct Arguments: RuntimeCompatibleGenerable {
    @Guide(description: "'create' for a new event; 'update' only for one that already exists")
    public var action: String

    @Guide(description: "Event title for creating or updating")
    public var title: String?

    @Guide(
      description: """
        Start as 'YYYY-MM-DD HH:mm' if the person gave a full date, otherwise the day in English \
        and the time: 'today 15:00', 'tomorrow 15:00', 'day after tomorrow 15:00', 'Friday 15:00' \
        or 'day 2 15:00'. Do not work out the date
        """)
    public var startDate: String?

    @Guide(
      description: """
        End as 'HH:mm', or the length such as '45 minutes' or 'all day', needed when the person names one. \
        In the same form as startDate if it is on another day. 'none' if the person named neither
        """)
    public var endDate: String?

    @Guide(description: "Event location")
    public var location: String?

    @Guide(description: "Event notes")
    public var notes: String?

    @Guide(description: "Calendar name, only if the person named one; leave it out for the default calendar")
    public var calendarName: String?

    @Guide(description: "Event identifier for the update action")
    public var eventId: String?

    public init(
      action: String = "",
      title: String? = nil,
      startDate: String? = nil,
      endDate: String? = nil,
      location: String? = nil,
      notes: String? = nil,
      calendarName: String? = nil,
      eventId: String? = nil
    ) {
      self.action = action
      self.title = title
      self.startDate = startDate
      self.endDate = endDate
      self.location = location
      self.notes = notes
      self.calendarName = calendarName
      self.eventId = eventId
    }
  }

  private enum PreparedMutation: Sendable {
    case create(CalendarEventDraft)
    case update(id: String, changes: CalendarEventChanges)
  }

  private let service: any CalendarMutating
  private let executor: ToolMutationExecutor
  /// Today, for days that the model passes on in words.
  var now: @Sendable () -> Date = Date.init
  private let questionedDates = QuestionedDates()

  public init(
    service: any CalendarMutating,
    confirmation: any ToolMutationConfirming
  ) {
    self.service = service
    self.executor = ToolMutationExecutor(confirmer: confirmation)
  }

  init(service: any CalendarMutating, executor: ToolMutationExecutor) {
    self.service = service
    self.executor = executor
  }

  public func execute(
    arguments: Arguments
  ) async throws -> ToolMutationExecution<CalendarEventRecord> {
    let (prepared, request) = try await confirmable(
      try await prepare(arguments), calendarName: arguments.calendarName)
    let service = service

    return try await executor.execute(
      request,
      plain: plainRequest(prepared) ?? request,
      resourceID: { $0.occurrenceID },
      operation: {
        try await Self.authorize(service)

        do {
          switch prepared {
          case .create(let draft):
            return try await service.createCalendarEvent(draft)
          case .update(let id, let changes):
            guard let event = try await service.updateCalendarEvent(id: id, changes: changes) else {
              throw ToolMutationOperationError(
                failureDescription: CalendarToolError.eventNotFound.localizedDescription,
                commitState: .notAttempted
              )
            }
            return event
          }
        } catch let error as ToolMutationOperationError {
          throw error
        } catch {
          throw ToolMutationOperationError(
            failureDescription: error.localizedDescription,
            commitState: .unknown
          )
        }
      }
    )
  }

  private static func authorize(_ service: any CalendarMutating) async throws {
    let authorized: Bool
    do {
      authorized = try await service.requestCalendarMutationAccess()
    } catch {
      throw ToolMutationOperationError(
        failureDescription: error.localizedDescription,
        commitState: .notAttempted
      )
    }

    guard authorized else {
      throw ToolMutationOperationError(
        failureDescription: CalendarToolError.accessDenied.localizedDescription,
        commitState: .notAttempted
      )
    }
  }

  public func call(arguments: Arguments) async throws -> GeneratedContent {
    let execution: ToolMutationExecution<CalendarEventRecord>
    do {
      execution = try await execute(arguments: arguments)
    } catch let error as ToolMutationOperationError {
      return error.answer
    } catch let error as CalendarToolError {
      switch error {
      case .invalidStartDate, .invalidEndDate:
        return ToolDateFormat().refusal(error.localizedDescription, now: now()).answer
      default: throw error
      }
    }
    let event = execution.value
    let action = execution.receipt.request.action
    return GeneratedContent(properties: [
      "status": "success",
      "message": action == "create" ? created(event, end: end(arguments)) : "Event updated successfully",
      "receiptId": execution.receipt.request.id.uuidString,
      "receiptStatus": execution.receipt.status.rawValue,
      "commitState": execution.receipt.commitState.rawValue,
      "eventId": event.occurrenceID,
      "title": event.title,
      "startDate": ToolDateFormat().string(from: event.startDate),
      "endDate": ToolDateFormat().string(from: event.endDate),
      "location": event.location ?? "",
      "calendar": event.calendarTitle
    ])
  }

  /// The end that the model named. It also says `all day` for an event at a time that got no end.
  private func end(_ arguments: Arguments) -> String? {
    guard let end = arguments.endDate.nonBlank, !["none", "null"].contains(end.lowercased()) else { return nil }
    let format = ToolDateFormat()
    return format.isAllDay(end) && format.hasTime(arguments.startDate) ? nil : end
  }

  /// Says which length was saved, so that the model does not claim another one.
  private func created(_ event: CalendarEventRecord, end: String?) -> String {
    let format = ToolDateFormat()
    if format.isAllDay(end), !event.isAllDay {
      return "Event created, but this calendar service did not save it as an all-day event"
    }
    if event.isAllDay { return "All-day event created successfully" }
    let named = end.flatMap { try? format.endDate(from: $0, start: event.startDate, relativeTo: now()) }
    return named == nil || named == event.startDate
      ? "Event created successfully. It lasts one hour, because no end was given"
      : "Event created successfully"
  }

  private func prepare(_ arguments: Arguments) async throws -> PreparedMutation {
    let now = now()
    let arguments = Arguments(
      action: arguments.action, title: arguments.title.nonBlank, startDate: arguments.startDate.nonBlank,
      endDate: end(arguments),
      location: arguments.location.nonBlank,
      notes: arguments.notes.nonBlank, calendarName: arguments.calendarName.nonBlank, eventId: arguments.eventId)
    let format = ToolDateFormat()
    let isAllDay = format.isAllDay(arguments.endDate)
    switch arguments.action.lowercased() {
    case "create":
      guard let title = arguments.title?.trimmingCharacters(in: .whitespacesAndNewlines),
        !title.isEmpty
      else {
        throw CalendarToolError.missingTitle
      }
      guard let startDateText = arguments.startDate,
        let startDate = try format.date(
          from: startDateText, relativeTo: now, requiresTime: !isAllDay, questioned: questionedDates)
      else {
        throw CalendarToolError.invalidStartDate
      }

      if isAllDay {
        let day = format.calendar.startOfDay(for: startDate)
        guard let nextDay = format.calendar.date(byAdding: .day, value: 1, to: day) else {
          throw CalendarToolError.invalidEndDate
        }
        return .create(
          CalendarEventDraft(
            title: title, startDate: day, endDate: nextDay - 1, location: arguments.location,
            notes: arguments.notes, calendarName: arguments.calendarName, isAllDay: true))
      }

      let end = try parseOptional(arguments.endDate, error: .invalidEndDate) {
        try format.endDate(from: $0, start: startDate, relativeTo: now)
      }
      // The model repeats the start when the person gave no end.
      let endDate = end.flatMap { $0 == startDate ? nil : $0 } ?? startDate.addingTimeInterval(3_600)
      guard endDate >= startDate else {
        throw CalendarToolError.endBeforeStart
      }

      return .create(
        CalendarEventDraft(
          title: title,
          startDate: startDate,
          endDate: endDate,
          location: arguments.location,
          notes: arguments.notes,
          calendarName: arguments.calendarName
        )
      )
    case "update":
      guard let eventID = arguments.eventId, !eventID.isEmpty else {
        throw CalendarToolError.missingEventID
      }
      guard
        arguments.title != nil || arguments.startDate != nil || arguments.endDate != nil
          || arguments.location != nil || arguments.notes != nil || arguments.calendarName != nil
      else {
        throw CalendarToolError.noChanges
      }
      // A time without a day is on the day of the event, and a length alone counts from its start.
      let dates = [arguments.startDate, arguments.endDate].compactMap { $0 }
      let event =
        dates.isEmpty
        ? nil : try await currentEvent(id: eventID, changes: CalendarEventChanges(), calendarName: nil)
      if let event, event.isAllDay {
        let days = try days(arguments, of: event, now: now)
        return .update(
          id: eventID,
          changes: CalendarEventChanges(
            title: arguments.title, startDate: days.start, endDate: days.end, location: arguments.location,
            notes: arguments.notes))
      }
      if let event, isAllDay {
        throw ToolMutationOperationError(
          failureDescription:
            "Nothing was saved yet. '\(event.title)' has a time, and this tool cannot make it an all-day event.",
          commitState: .notAttempted)
      }
      if event == nil, isAllDay || dates.first.map(format.needsDay) == true {
        throw ToolMutationOperationError(
          failureDescription:
            "Nothing was saved yet. The event cannot be read, so send its day with the start and the end.",
          commitState: .notAttempted)
      }
      let current = event?.startDate
      let startDate = try parseOptional(arguments.startDate, error: .invalidStartDate) { text in
        try current.flatMap { format.date(fromTime: text, onDayOf: $0) }
          ?? format.date(from: text, relativeTo: now, requiresTime: true)
      }
      let endDate = try parseOptional(arguments.endDate, error: .invalidEndDate) {
        try format.endDate(from: $0, start: startDate ?? current, relativeTo: now)
      }
      if let startDate, let endDate, endDate < startDate {
        throw CalendarToolError.endBeforeStart
      }
      return .update(
        id: eventID,
        changes: CalendarEventChanges(
          title: arguments.title,
          startDate: startDate,
          endDate: endDate,
          location: arguments.location,
          notes: arguments.notes
        )
      )
    default:
      throw CalendarToolError.invalidMutationAction
    }
  }

  /// The new first and last day of an all-day event. It keeps its number of days when the end is
  /// `all day` or repeats the start.
  private func days(
    _ arguments: Arguments, of event: CalendarEventRecord, now: Date
  ) throws -> (start: Date?, end: Date?) {
    let format = ToolDateFormat()
    func day(_ text: String?) throws -> Date? {
      guard let text, !format.isAllDay(text) else { return nil }
      guard !format.hasTime(text), !format.needsDay(text), let date = try format.date(from: text, relativeTo: now)
      else {
        throw format.refusal(
          "'\(event.title)' lasts all day, and this tool cannot give it a time. "
            + "Send only days, such as 'Friday' or 'YYYY-MM-DD'.", now: now)
      }
      return format.calendar.startOfDay(for: date)
    }
    let start = try day(arguments.startDate)
    let last = try day(arguments.endDate)
    let end = last.flatMap { $0 == start ? nil : format.calendar.date(byAdding: .day, value: 1, to: $0) }
    if let start, let end, end <= start { throw CalendarToolError.endBeforeStart }
    return (start, end.map { $0 - 1 })
  }

  private func parseOptional(
    _ value: String?,
    error: CalendarToolError,
    parse: (String) throws -> Date?
  ) throws -> Date? {
    guard let value else { return nil }
    guard let date = try parse(value) else {
      throw error
    }
    return date
  }

  /// The mutation with everything it will write, and the request that shows it to the person.
  private func confirmable(
    _ mutation: PreparedMutation,
    calendarName: String?
  ) async throws -> (PreparedMutation, ToolMutationRequest) {
    switch mutation {
    case .create(let draft):
      do {
        try await Self.authorize(service)
        let calendar = try await service.calendarTitle(forName: draft.calendarName)
        return (mutation, createRequest(draft, calendar: calendar ?? draft.calendarName))
      } catch {
        throw executor.failure(
          request: createRequest(draft, calendar: draft.calendarName),
          message: error.localizedDescription,
          commitState: .notAttempted
        )
      }
    case .update(let id, let requested):
      let event = try await currentEvent(id: id, changes: requested, calendarName: calendarName)
      guard requested != CalendarEventChanges() else { throw CalendarToolError.noChanges }
      if let event, let title = requested.title, title != event.title,
        requested.startDate.map({ $0 != event.startDate }) == true
          || requested.notes.map({ $0 != event.notes }) == true {
        throw ToolMutationOperationError(
          failureDescription: """
            Nothing was saved yet. '\(event.title)' already exists. To make a new event '\(title)', \
            call this tool again with the action 'create'. To rename '\(event.title)', send only the title.
            """, commitState: .notAttempted)
      }
      let changes = event.map {
        requested.keepingLength(
          from: $0.startDate, to: $0.endDate, isAllDay: $0.isAllDay, replacingEmptyLength: true)
      } ?? requested
      let request = updateRequest(id: id, changes: changes, event: event)
      if let event, (changes.endDate ?? event.endDate) < (changes.startDate ?? event.startDate) {
        throw executor.failure(
          request: request,
          message: CalendarToolError.endBeforeStart.localizedDescription,
          commitState: .notAttempted
        )
      }
      return (.update(id: id, changes: changes), request)
    }
  }

  private func createRequest(_ draft: CalendarEventDraft, calendar: String?) -> ToolMutationRequest {
    ToolMutationRequest(
      toolName: name,
      action: "create",
      summary: "Create calendar event '\(draft.title)' from "
        + "\(ToolDateFormat().confirmationString(from: draft.startDate)) to "
        + ToolDateFormat().confirmationString(from: draft.endDate),
      details: mutationDetails(for: draft, calendar: calendar)
    )
  }

  private func updateRequest(
    id: String,
    changes: CalendarEventChanges,
    event: CalendarEventRecord?
  ) -> ToolMutationRequest {
    let format = ToolDateFormat()
    let current = event.map {
      [
        ToolMutationDetail(label: "Event", value: $0.title),
        ToolMutationDetail(label: "Current Start", value: format.confirmationString(from: $0.startDate)),
        ToolMutationDetail(label: "Current End", value: format.confirmationString(from: $0.endDate)),
        ToolMutationDetail(label: "Calendar", value: $0.calendarTitle)
      ]
    }
    return ToolMutationRequest(
      toolName: name,
      action: "update",
      summary: event.map {
        "Change the existing event '\($0.title)' on \(format.confirmationString(from: $0.startDate))"
      } ?? "Change the existing event '\(id)', which cannot be shown",
      details: (current ?? []) + mutationDetails(for: changes, event: event),
      resourceID: id
    )
  }

  /// An update with only its new values.
  private func plainRequest(_ mutation: PreparedMutation) -> ToolMutationRequest? {
    guard case .update(let id, let changes) = mutation else { return nil }
    return updateRequest(id: id, changes: changes, event: nil)
  }

  /// The event an update will change, or `nil` when the injected service cannot read events.
  private func currentEvent(
    id: String,
    changes: CalendarEventChanges,
    calendarName: String?
  ) async throws -> CalendarEventRecord? {
    guard let reader = service as? any CalendarReading else { return nil }
    do {
      try await Self.authorize(service)
      guard try await reader.requestCalendarReadAccess() else { return nil }
      guard let event = try await reader.calendarEvent(id: id) else {
        throw CalendarToolError.eventNotFound
      }
      guard event.occurrenceDate == nil || CalendarEventReference(id).occurrenceDate != nil else {
        throw CalendarEventReference.missingOccurrence
      }
      try await NamedListMatch.rejectMove(
        of: "an event", from: event.calendarTitle, to: calendarName, kind: "calendar"
      ) { try await service.calendarTitle(forName: nil) }
      return event
    } catch {
      throw executor.failure(
        request: updateRequest(id: id, changes: changes, event: nil),
        message: error.localizedDescription,
        commitState: .notAttempted
      )
    }
  }

  private func mutationDetails(
    for draft: CalendarEventDraft,
    calendar: String?
  ) -> [ToolMutationDetail] {
    [
      ToolMutationDetail(label: "Title", value: draft.title),
      ToolMutationDetail(
        label: "Start",
        value: ToolDateFormat().confirmationString(from: draft.startDate)
      ),
      ToolMutationDetail(
        label: "End",
        value: ToolDateFormat().confirmationString(from: draft.endDate)
      ),
      optionalDetail(label: "All-day", value: draft.isAllDay ? "Yes" : nil),
      optionalDetail(label: "Location", value: draft.location),
      optionalDetail(label: "Notes", value: draft.notes),
      optionalDetail(label: "Calendar", value: calendar)
    ].compactMap { $0 }
  }

  /// Each change beside what the stored event has now, if it can be read.
  private func mutationDetails(
    for changes: CalendarEventChanges, event: CalendarEventRecord?
  ) -> [ToolMutationDetail] {
    func change(_ label: String, _ old: String?, _ new: String?) -> ToolMutationDetail? {
      new.map {
        event == nil
          ? ToolMutationDetail(label: label, value: $0)
          : ToolMutationDetail(
            label: label, value: old == $0 ? "\($0) (unchanged)" : "\(old.nonBlank ?? "none") → \($0)")
      }
    }
    let date = ToolDateFormat().confirmationString
    return [
      change("Title", event?.title, changes.title),
      change("Start", (event?.startDate).map(date), changes.startDate.map(date)),
      change("End", (event?.endDate).map(date), changes.endDate.map(date)),
      change("Location", event?.location, changes.location),
      change("Notes", event?.notes, changes.notes)
    ].compactMap { $0 }
  }

  private func optionalDetail(label: String, value: String?) -> ToolMutationDetail? {
    value.map { ToolMutationDetail(label: label, value: $0) }
  }
}

/// Backward-compatible combined Calendar tool. New code should register split read and mutation tools.
@available(
  *,
  deprecated,
  message:
    "Use CalendarReadTool and CalendarMutationTool so mutations require explicit confirmation."
)
public struct CalendarTool: Tool {
  public let name = "manageCalendar"
  public let description = "Read calendar events; mutations require host-app confirmation"

  @Generable
  public struct Arguments: RuntimeCompatibleGenerable {
    @Guide(description: "The action: 'create', 'query', 'read', or 'update'")
    public var action: String
    @Guide(description: "Event title") public var title: String?
    @Guide(description: "Start date in format YYYY-MM-DD HH:mm:ss") public var startDate: String?
    @Guide(description: "End date in format YYYY-MM-DD HH:mm:ss") public var endDate: String?
    @Guide(description: "Event location") public var location: String?
    @Guide(description: "Event notes") public var notes: String?
    @Guide(description: "Calendar name, only if the person named one") public var calendarName: String?
    @Guide(description: "Number of upcoming days to query") public var daysAhead: Int?
    @Guide(description: "Event identifier") public var eventId: String?

    public init(
      action: String = "",
      title: String? = nil,
      startDate: String? = nil,
      endDate: String? = nil,
      location: String? = nil,
      notes: String? = nil,
      calendarName: String? = nil,
      daysAhead: Int? = nil,
      eventId: String? = nil
    ) {
      self.action = action
      self.title = title
      self.startDate = startDate
      self.endDate = endDate
      self.location = location
      self.notes = notes
      self.calendarName = calendarName
      self.daysAhead = daysAhead
      self.eventId = eventId
    }
  }

  private let readTool: CalendarReadTool
  private let mutationTool: CalendarMutationTool?

  public init() {
    let service = EventKitCalendarService()
    self.readTool = CalendarReadTool(service: service)
    self.mutationTool = nil
  }

  public init(
    readService: any CalendarReading,
    mutationService: any CalendarMutating,
    confirmation: any ToolMutationConfirming
  ) {
    self.readTool = CalendarReadTool(service: readService)
    self.mutationTool = CalendarMutationTool(
      service: mutationService,
      confirmation: confirmation
    )
  }

  public init(confirmation: any ToolMutationConfirming) {
    let service = EventKitCalendarService()
    self.init(
      readService: service,
      mutationService: service,
      confirmation: confirmation
    )
  }

  public func call(arguments: Arguments) async throws -> some PromptRepresentable {
    switch arguments.action.lowercased() {
    case "query", "read":
      return try await readTool.call(
        arguments: CalendarReadTool.Arguments(
          action: arguments.action,
          daysAhead: arguments.daysAhead,
          eventId: arguments.eventId
        )
      )
    case "create", "update":
      guard let mutationTool else {
        throw ToolMutationExecutionError.confirmationRequired(
          for: ToolMutationRequest(
            toolName: "mutateCalendar",
            action: arguments.action.lowercased(),
            summary: "Calendar mutation requested by deprecated CalendarTool",
            resourceID: arguments.eventId
          )
        )
      }
      return try await mutationTool.call(
        arguments: CalendarMutationTool.Arguments(
          action: arguments.action,
          title: arguments.title,
          startDate: arguments.startDate,
          endDate: arguments.endDate,
          location: arguments.location,
          notes: arguments.notes,
          calendarName: arguments.calendarName,
          eventId: arguments.eventId
        )
      )
    default:
      throw CalendarToolError.invalidAction
    }
  }

  static func formatEventQueryResults(_ events: [CalendarEventRecord]) -> String {
    CalendarReadTool.formatEventQueryResults(events)
  }
}

public enum CalendarToolError: Error, LocalizedError, Sendable {
  case accessDenied
  case invalidAction
  case invalidReadAction
  case invalidMutationAction
  case missingTitle
  case invalidStartDate
  case invalidEndDate
  case endBeforeStart
  case noChanges
  case missingEventID
  case eventNotFound

  public var errorDescription: String? {
    switch self {
    case .accessDenied:
      "Access to Calendar was denied. Grant permission in Settings."
    case .invalidAction:
      "Invalid action. Use 'create', 'query', 'read', or 'update'."
    case .invalidReadAction:
      "Invalid read action. Use 'query' or 'read'."
    case .invalidMutationAction:
      "Invalid mutation action. Use 'create' or 'update'."
    case .missingTitle:
      "Title is required to create an event."
    case .invalidStartDate:
      """
      Invalid start date format. Use 'YYYY-MM-DD HH:mm', or a day in English \
      with a time, such as 'tomorrow 15:00' or 'Friday 15:00'.
      """
    case .invalidEndDate:
      """
      Invalid end date format. Use 'HH:mm', a length such as '90 minutes', 'all day', 'YYYY-MM-DD HH:mm', \
      or a day in English with a time, such as 'tomorrow 15:00' or 'Friday 15:00'.
      """
    case .endBeforeStart:
      "The event end date cannot be earlier than its start date."
    case .noChanges:
      "At least one event field is required for an update."
    case .missingEventID:
      "Event ID is required."
    case .eventNotFound:
      "Event not found with the provided ID."
    }
  }
}

typealias CalendarEventSummary = CalendarEventRecord
typealias CalendarError = CalendarToolError
