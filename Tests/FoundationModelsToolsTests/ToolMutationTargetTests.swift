import Foundation
import FoundationModelsToolsTestSupport
import Testing

@testable import FoundationModelsTools

@Suite("Tool Mutation Target Tests")
struct ToolMutationTargetTests {
  private let start = FoundationModelsToolsFixtures.date
  private let week: TimeInterval = 7 * 86_400

  @Test("An unknown list name fails and names the lists that exist")
  func unknownListFails() {
    let error = #expect(throws: ToolMutationOperationError.self) {
      try match("Groceries", [list("1", "Home"), list("2", "Work"), list("3", "Holidays", isWritable: false)])
    }
    #expect(error?.commitState == .notAttempted)
    #expect(error?.failureDescription.contains("'Home', 'Work'.") == true)
  }

  @Test("No list name means the default list")
  func missingNameUsesDefault() throws {
    #expect(try match(nil, [list("1", "Home")]) == nil)
    #expect(try match("  ", [list("1", "Home")]) == nil)
  }

  @Test(
    "A name that means the default list is no name",
    arguments: [
      "default", "Default Calendar", "none", "Standard", "Standardkalender",
      "calendario predeterminado", "Calendario por defecto", "Calendrier par défaut", "デフォルト", "デフォルトのカレンダー"
    ])
  func defaultNamesUseDefault(name: String) throws {
    #expect(try match(name, [list("1", "Home"), list("2", "Work")]) == nil)
    #expect(try match(name, [list("1", "Home"), list("2", name)]) == "2")
  }

  @Test("A name that means the default is written to it, and the confirmation says which one that is")
  func defaultNameIsWritten() async throws {
    let confirmer = ScriptedToolMutationConfirmer([.approve, .approve])
    let service = NamedLists()
    let event = try await CalendarMutationTool(service: service, confirmation: confirmer).execute(
      arguments: .init(
        action: "create", title: "Dentist", startDate: "2999-01-09 15:00:00", calendarName: "default"))
    let reminder = try await RemindersMutationTool(service: service, confirmation: confirmer).execute(
      arguments: .init(action: "create", title: "Milk", listName: "default"))

    #expect(event.value.calendarTitle == "Home")
    #expect(reminder.value.listName == "Home")
    let details = await confirmer.requests().map(\.details)
    #expect(details.first?.last == ToolMutationDetail(label: "Calendar", value: "Home"))
    #expect(details.last?.last == ToolMutationDetail(label: "List", value: "Home"))
  }

  @Test("An unknown name or refused access fails before confirmation", arguments: [true, false])
  func impossibleCreatesAreNotConfirmed(hasAccess: Bool) async throws {
    let confirmer = ScriptedToolMutationConfirmer([.approve, .approve])
    let service = NamedLists(hasAccess: hasAccess)
    let name = hasAccess ? "Groceries" : nil

    let eventError = await #expect(throws: ToolMutationExecutionError.self) {
      try await CalendarMutationTool(service: service, confirmation: confirmer).execute(
        arguments: .init(
          action: "create", title: "Dentist", startDate: "2999-01-09 15:00:00", calendarName: name))
    }
    let reminderError = await #expect(throws: ToolMutationExecutionError.self) {
      try await RemindersMutationTool(service: service, confirmation: confirmer).execute(
        arguments: .init(action: "create", title: "Milk", listName: name))
    }

    for error in [eventError, reminderError] {
      #expect(error?.receipt.commitState == .notAttempted)
      #expect(error?.receipt.message.contains(hasAccess ? "'Home', 'Work'" : "denied") == true)
    }
    #expect(await confirmer.requests().isEmpty)
  }

  @Test("An update that would end before it starts fails before confirmation")
  func impossibleUpdateIsNotConfirmed() async throws {
    let event = FoundationModelsToolsFixtures.calendarEvent
    let confirmer = ScriptedToolMutationConfirmer(.approve)
    let tool = CalendarMutationTool(
      service: InMemoryCalendarService(events: [event]), confirmation: confirmer)

    let error = await #expect(throws: ToolMutationExecutionError.self) {
      try await tool.execute(
        arguments: .init(
          action: "update", endDate: ToolDateFormat().string(from: event.startDate - 60),
          eventId: event.id))
    }

    #expect(error?.receipt.commitState == .notAttempted)
    #expect(await confirmer.requests().isEmpty)
  }

  @Test("An update that names another calendar or list fails before confirmation", arguments: [nil, "New"])
  func movesAreNotConfirmed(title: String?) async throws {
    let confirmer = ScriptedToolMutationConfirmer([.approve, .approve])
    let (calendar, reminders) = updateTools(confirmer)

    let eventError = await #expect(throws: ToolMutationExecutionError.self) {
      try await calendar.execute(
        arguments: .init(action: "update", title: title, calendarName: "Home", eventId: "calendar-event-1"))
    }
    let reminderError = await #expect(throws: ToolMutationExecutionError.self) {
      try await reminders.execute(
        arguments: .init(action: "update", title: title, listName: "Home", reminderId: "reminder-1"))
    }

    for error in [eventError, reminderError] {
      #expect(error?.receipt.commitState == .notAttempted)
      #expect(error?.receipt.message.contains("cannot move") == true)
    }
    #expect(await confirmer.requests().isEmpty)
  }

  @Test(
    "An update that repeats the current calendar or list, or names the default, is written",
    arguments: ["Work", " work ", "", "default"])
  func currentNameIsNoMove(name: String) async throws {
    let confirmer = ScriptedToolMutationConfirmer([.approve, .approve])
    let (calendar, reminders) = updateTools(confirmer)

    let event = try await calendar.execute(
      arguments: .init(action: "update", title: "New", calendarName: name, eventId: "calendar-event-1"))
    let reminder = try await reminders.execute(
      arguments: .init(action: "update", title: "New", listName: name, reminderId: "reminder-1"))

    #expect(event.value.title == "New")
    #expect(reminder.value.title == "New")
    await #expect(throws: CalendarToolError.noChanges) {
      try await calendar.execute(
        arguments: .init(action: "update", calendarName: name, eventId: "calendar-event-1"))
    }
    await #expect(throws: RemindersToolError.noChanges) {
      try await reminders.execute(
        arguments: .init(action: "update", listName: name, reminderId: "reminder-1"))
    }
    #expect(await confirmer.requests().count == 2)
  }

  @Test(
    "A default name on an update is a move only when the item is elsewhere",
    arguments: ["Work", "Home"], ["default", "null"])
  func defaultNameIsMove(current: String, name: String) async {
    let confirmer = ScriptedToolMutationConfirmer([.approve, .approve])
    let service = NamedLists(current: current)
    let isMove = current == "Work" && name == "default"

    let eventFailure = await failure {
      _ = try await CalendarMutationTool(service: service, confirmation: confirmer).execute(
        arguments: .init(action: "update", title: "New", calendarName: name, eventId: "event"))
    }
    let reminderFailure = await failure {
      _ = try await RemindersMutationTool(service: service, confirmation: confirmer).execute(
        arguments: .init(action: "update", title: "New", listName: name, reminderId: "reminder"))
    }

    for failure in [eventFailure, reminderFailure] {
      #expect((failure?.receipt.message.contains("cannot move") == true) == isMove)
      #expect((failure == nil) == !isMove)
    }
    #expect(await confirmer.requests().count == (isMove ? 0 : 2))
  }

  @Test("An exact name wins over a different capitalization")
  func matchesNames() throws {
    let lists = [list("1", "WORK"), list("2", "Work")]
    #expect(try match("Work", lists) == "2")
    #expect(try match("home", [list("1", "Home")]) == "1")
  }

  @Test("Lists that share a name resolve to the default one or fail")
  func ambiguousNames() throws {
    let lists = [list("1", "Calendar"), list("2", "Calendar")]
    #expect(try match("Calendar", lists, defaultID: "2") == "2")
    #expect(try match("Calendar", [list("1", "Calendar", isWritable: false), list("2", "Calendar")]) == "2")
    #expect(throws: ToolMutationOperationError.self) { try match("Calendar", lists) }
    #expect(throws: ToolMutationOperationError.self) {
      try match("Birthdays", [list("1", "Birthdays", isWritable: false)])
    }
  }

  @Test("Occurrence identifiers round-trip and match only their own date")
  func occurrenceReferenceRoundTrips() {
    let reference = CalendarEventReference(eventIdentifier: "A:B/RID=1", occurrenceDate: start)
    let parsed = CalendarEventReference(reference.text)

    #expect(parsed == reference)
    #expect(parsed.matches(eventIdentifier: "A:B/RID=1", occurrenceDate: start))
    #expect(!parsed.matches(eventIdentifier: "A:B/RID=1", occurrenceDate: start + week))
    #expect(CalendarEventReference("A:B").text == "A:B")
  }

  @Test("Updating a repeating event changes the occurrence that was read and confirmed")
  func updatesTheChosenOccurrence() async throws {
    let service = InMemoryCalendarService(events: standups)
    let confirmer = ScriptedToolMutationConfirmer(.approve)
    let content = try await CalendarReadTool(service: service, now: { [start, week] in start + week - 60 })
      .call(arguments: .init(action: "query", daysAhead: 1))
    let eventID = try #require(content.value([String].self, forProperty: "eventIds").first)

    _ = try await CalendarMutationTool(service: service, confirmation: confirmer)
      .execute(arguments: .init(action: "update", title: "Retro", eventId: eventID))

    let events = await service.events().sorted { $0.startDate < $1.startDate }
    #expect(events.map(\.title) == ["Standup", "Retro"])
    let request = try #require(await confirmer.requests().first)
    #expect(request.summary.hasPrefix("Change the existing event 'Standup' on "))
    #expect(
      request.details.contains(
        ToolMutationDetail(label: "Current Start", value: ToolDateFormat().confirmationString(from: start + week))))
  }

  @Test(
    "Moving only the start of an event keeps its length and confirms both times",
    arguments: [-4 * 3_600.0, 5 * 3_600.0]
  )
  func movingStartKeepsLength(offset: TimeInterval) async throws {
    let event = FoundationModelsToolsFixtures.calendarEvent
    let service = InMemoryCalendarService(events: [event])
    let confirmer = ScriptedToolMutationConfirmer(.approve)
    let format = ToolDateFormat()

    let execution = try await CalendarMutationTool(service: service, confirmation: confirmer)
      .execute(
        arguments: .init(
          action: "update", startDate: format.string(from: event.startDate + offset), eventId: event.id))

    #expect(execution.value.startDate == event.startDate + offset)
    #expect(execution.value.endDate == event.endDate + offset)
    let details = try #require(await confirmer.requests().first?.details)
    for (label, date) in [("Start", event.startDate), ("End", event.endDate)] {
      let (old, new) = (format.confirmationString(from: date), format.confirmationString(from: date + offset))
      #expect(details.contains(.init(label: label, value: "\(old) → \(new)")))
    }
  }

  @Test(
    "An end equal to the new start keeps the length of a timed event that has one",
    arguments: [900.0, 0.0])
  func emptyLengthIsNoEnd(length: TimeInterval) async throws {
    let event = CalendarEventRecord(
      id: "event", title: "Dentist", startDate: start, endDate: start + length, calendarTitle: "Work")
    let confirmer = ScriptedToolMutationConfirmer(.approve)
    let newStart = ToolDateFormat().string(from: start + week)

    let execution = try await CalendarMutationTool(
      service: InMemoryCalendarService(events: [event]), confirmation: confirmer
    ).execute(
      arguments: .init(action: "update", startDate: newStart, endDate: newStart, eventId: "event"))

    let end = start + week + length
    #expect(execution.value.endDate == end)
    let details = try #require(await confirmer.requests().first?.details)
    let shown = ToolDateFormat().confirmationString(from: end)
    #expect(details.contains { $0.label == "End" && $0.value.hasSuffix(" → \(shown)") })
  }

  @Test("A day in words is written and confirmed with its weekday, and blank arguments are not given")
  func dayInWordsIsConfirmed() async throws {
    let now = try #require(ToolDateFormat().date(from: "2026-12-24 10:00"))
    let confirmer = ScriptedToolMutationConfirmer([.approve, .approve])
    var calendar = CalendarMutationTool(service: InMemoryCalendarService(), confirmation: confirmer)
    calendar.now = { now }
    let reminders = RemindersMutationTool(
      service: InMemoryRemindersService(), confirmation: confirmer, now: { now })

    let event = try await calendar.execute(
      arguments: .init(action: "create", title: "Dentist", startDate: "Monday 15:00", endDate: "", location: " "))
    let reminder = try await reminders.execute(
      arguments: .init(action: "create", title: "Milk", dueDate: "tomorrow 18:00"))

    #expect(event.value.startDate == ToolDateFormat().date(from: "2026-12-28 15:00"))
    #expect(event.value.endDate == ToolDateFormat().date(from: "2026-12-28 16:00"))
    #expect(event.value.location == nil)
    #expect(reminder.value.dueDate == ToolDateFormat().date(from: "2026-12-25 18:00"))
    let details = await confirmer.requests().map(\.details)
    #expect(details.first?.contains(.init(label: "Start", value: "Monday, 2026-12-28 15:00:00")) == true)
    #expect(details.last?.contains(.init(label: "Due", value: "Friday, 2026-12-25 18:00:00")) == true)
  }

  @Test(
    "An update with only a time stays on the day of the event",
    arguments: [
      ("", "17:00", 0.0, 2.0), ("", "00:00", 0, 9),
      ("", "90 minutes", 0, 1.5), ("16:00", "none", 1, 2), ("16:00", "", 1, 2), ("16:00", "18:30", 1, 3.5)
    ])
  func timeAlone(newStart: String, newEnd: String, startHours: Double, endHours: Double) async throws {
    let start = try #require(ToolDateFormat().date(from: "2999-01-09 15:00"))
    let event = CalendarEventRecord(
      id: "event", title: "Dentist", startDate: start, endDate: start + 3_600, calendarTitle: "Work")
    let execution = try await CalendarMutationTool(
      service: InMemoryCalendarService(events: [event]), confirmation: ScriptedToolMutationConfirmer(.approve)
    ).execute(arguments: .init(action: "update", startDate: newStart, endDate: newEnd, eventId: "event"))

    #expect(execution.value.startDate == start + startHours * 3_600)
    #expect(execution.value.endDate == start + endHours * 3_600)
  }

  @Test("An update that turns an event into another one is handed back; a rename and a move are written")
  func overwriteIsHandedBack() async throws {
    let event = FoundationModelsToolsFixtures.calendarEvent
    let service = InMemoryCalendarService(events: [event])
    let confirmer = ScriptedToolMutationConfirmer([.approve, .approve])
    let tool = CalendarMutationTool(service: service, confirmation: confirmer)

    for arguments in [
      CalendarMutationTool.Arguments(
        action: "update", title: "Painting", startDate: "2999-01-09 15:00", eventId: event.id),
      .init(action: "update", title: "Painting", notes: "Blocked", eventId: event.id)
    ] {
      let answer = try await tool.call(arguments: arguments)
      #expect(try answer.value(String.self, forProperty: "status") == "failed")
      #expect(try answer.value(String.self, forProperty: "message").contains("'create'"))
    }
    #expect(await confirmer.requests().isEmpty)
    #expect(await service.events() == [event])

    for arguments in [
      CalendarMutationTool.Arguments(action: "update", title: "Painting", eventId: event.id),
      .init(action: "update", title: "Painting", startDate: "2999-01-09 15:00", eventId: event.id)
    ] {
      let answer = try await tool.call(arguments: arguments)
      #expect(try answer.value(String.self, forProperty: "status") == "success")
    }
  }

  @Test(
    "The answer says when a new event got no end",
    arguments: [
      ("90 minutes", 90, false), ("17:00", 120, false), ("none", 60, true), ("15:00", 60, true), ("all day", 60, true)
    ])
  func endOfNewEvent(end: String, minutes: Double, isDefault: Bool) async throws {
    let service = InMemoryCalendarService()
    let answer = try await CalendarMutationTool(
      service: service, confirmation: ScriptedToolMutationConfirmer(.approve)
    ).call(arguments: .init(action: "create", title: "Yoga", startDate: "2999-01-09 15:00", endDate: end))

    let event = try #require(await service.events().first)
    #expect(event.endDate == event.startDate + minutes * 60)
    #expect(try answer.value(String.self, forProperty: "message").contains("no end was given") == isDefault)
  }

  @Test("An all-day event is confirmed and saved as one")
  func allDayEvent() async throws {
    for start in ["2999-01-09", "2999-01-09 00:00", "January 9, 2999 12 AM"] {
      let confirmer = ScriptedToolMutationConfirmer(.approve)
      let event = try await CalendarMutationTool(service: InMemoryCalendarService(), confirmation: confirmer)
        .execute(arguments: .init(action: "create", title: "Fair", startDate: start, endDate: "all day")).value

      #expect(event.isAllDay)
      #expect(event.startDate == ToolDateFormat().date(from: "2999-01-09"))
      #expect(event.endDate == ToolDateFormat().date(from: "2999-01-09 23:59:59"))
      #expect(await confirmer.requests().first?.details.contains(.init(label: "All-day", value: "Yes")) == true)
    }
  }

  @Test("An update shows the stored event first, and what each change replaces")
  func updateShowsWhatItReplaces() async throws {
    let format = ToolDateFormat()
    let start = try #require(format.date(from: "2999-01-08 15:00"))
    let event = CalendarEventRecord(
      id: "dentist", title: "Dentist", startDate: start, endDate: start + 3_600, calendarTitle: "Work",
      notes: "Bring the insurance card")
    let confirmer = ScriptedToolMutationConfirmer(.deny())
    _ = try? await CalendarMutationTool(
      service: InMemoryCalendarService(events: [event]), confirmation: confirmer
    ).execute(
      arguments: .init(
        action: "update", title: "Dentist", location: "Room 2", notes: "Team sync scheduled", eventId: "dentist"))

    let request = try #require(await confirmer.requests().first)
    #expect(request.summary == "Change the existing event 'Dentist' on \(format.confirmationString(from: start))")
    #expect(
      request.details.map { "\($0.label): \($0.value)" } == [
        "Event: Dentist", "Current Start: \(format.confirmationString(from: start))",
        "Current End: \(format.confirmationString(from: start + 3_600))", "Calendar: Work",
        "Title: Dentist (unchanged)", "Location: none → Room 2",
        "Notes: Bring the insurance card → Team sync scheduled"
      ])
  }

  @Test(
    "An all-day event moves to another day, but gets no time",
    arguments: [
      ("2999-01-12", "all day", "2999-01-12"), ("2999-01-12", "", "2999-01-12"),
      ("2999-01-12 00:00", "2999-01-12 00:00", "2999-01-12"), ("2999-01-12", "2999-01-12", "2999-01-12"),
      ("2999-01-12", "2999-01-14", "2999-01-14"), ("", "2999-01-10", "2999-01-10"),
      ("2999-01-12 15:00", "", ""), ("2999-01-12 15:00", "all day", ""), ("", "17:00", "")
    ])
  func allDayEventMoves(start: String, end: String, lastDay: String) async throws {
    let format = ToolDateFormat()
    let fair = CalendarEventRecord(
      id: "fair", title: "Fair", startDate: try #require(format.date(from: "2999-01-09")),
      endDate: try #require(format.date(from: "2999-01-09 23:59:59")), calendarTitle: "Work", isAllDay: true)
    let service = InMemoryCalendarService(events: [fair])
    let answer = try await CalendarMutationTool(
      service: service, confirmation: ScriptedToolMutationConfirmer(.approve)
    ).call(arguments: .init(action: "update", startDate: start, endDate: end, eventId: "fair"))

    #expect(try answer.value(String.self, forProperty: "status") == (lastDay.isEmpty ? "failed" : "success"))
    if lastDay.isEmpty {
      #expect(try !answer.value(String.self, forProperty: "message").contains("HH:mm"))
    }
    let saved = try #require(await service.events().first)
    #expect(saved.startDate == (lastDay.isEmpty || start.isEmpty ? fair.startDate : format.date(from: "2999-01-12")))
    #expect(saved.endDate == (lastDay.isEmpty ? fair.endDate : format.date(from: "\(lastDay) 23:59:59")))
  }

  @Test("A draft that was encoded before all-day events existed still decodes")
  func olderDraftDecodes() throws {
    let older = Data(#"{"title": "Fair", "startDate": 0, "endDate": 3600, "notes": "Bring tickets"}"#.utf8)
    let draft = try JSONDecoder().decode(CalendarEventDraft.self, from: older)
    #expect(draft.notes == "Bring tickets")
    #expect(!draft.isAllDay)

    let allDay = CalendarEventDraft(title: "Fair", startDate: start, endDate: start, isAllDay: true)
    #expect(try JSONDecoder().decode(CalendarEventDraft.self, from: JSONEncoder().encode(allDay)) == allDay)
  }

  @Test("A new event whose end equals its start lasts one hour")
  func emptyNewEventLastsAnHour() async throws {
    let start = "2999-01-09 15:00:00"
    let execution = try await CalendarMutationTool(
      service: InMemoryCalendarService(), confirmation: ScriptedToolMutationConfirmer(.approve)
    ).execute(arguments: .init(action: "create", title: "Dentist", startDate: start, endDate: start))

    #expect(execution.value.endDate == ToolDateFormat().date(from: "2999-01-09 16:00:00"))
  }

  @Test("A moved timed event keeps its length when daylight saving starts")
  func timedEventKeepsItsLength() {
    let format = ToolDateFormat(timeZone: TimeZone(identifier: "America/New_York")!)
    let moved = CalendarEventChanges(startDate: format.date(from: "2026-03-08 01:30:00")).keepingLength(
      from: format.date(from: "2026-03-01 15:00:00")!, to: format.date(from: "2026-03-01 16:00:00")!,
      isAllDay: false, calendar: format.calendar)

    #expect(moved.endDate == format.date(from: "2026-03-08 03:30:00"))
  }

  @Test("A service asked directly to move only the start keeps the length too")
  func serviceKeepsLength() async throws {
    let event = FoundationModelsToolsFixtures.calendarEvent
    let service = InMemoryCalendarService(events: [event])

    let moved = try await service.updateCalendarEvent(
      id: event.id, changes: CalendarEventChanges(startDate: event.startDate + week))

    #expect(moved?.endDate == event.endDate + week)
  }

  @Test("A moved all-day event stays on its days when daylight saving starts")
  func allDayEventKeepsItsDays() {
    let format = ToolDateFormat(timeZone: TimeZone(identifier: "America/New_York")!)
    let moved = CalendarEventChanges(startDate: format.date(from: "2026-03-08")).keepingLength(
      from: format.date(from: "2026-03-01")!, to: format.date(from: "2026-03-01 23:59:59")!,
      isAllDay: true, calendar: format.calendar)

    #expect(moved.endDate == format.date(from: "2026-03-08 23:59:59"))
  }

  @Test("A moved all-day event stays on its day when that day loses its last hour")
  func allDayEventOnDayWithoutLastHour() {
    let format = ToolDateFormat(timeZone: TimeZone(identifier: "America/Nuuk")!)
    let changes = CalendarEventChanges(startDate: format.date(from: "2026-03-28"))
    let start = format.date(from: "2026-03-01")!

    let inclusive = changes.keepingLength(
      from: start, to: format.date(from: "2026-03-01 23:59:59")!, isAllDay: true, calendar: format.calendar)
    let exclusive = changes.keepingLength(
      from: start, to: format.date(from: "2026-03-02")!, isAllDay: true, calendar: format.calendar)

    #expect(inclusive.endDate == format.date(from: "2026-03-29")! - 1)
    #expect(exclusive.endDate == format.date(from: "2026-03-29"))
  }

  @Test("Changes that give an end, or no start, are left alone")
  func explicitEndIsKept() {
    let changes = [CalendarEventChanges(startDate: start, endDate: start + 60), CalendarEventChanges(title: "New")]
    for change in changes {
      #expect(change.keepingLength(from: start, to: start + 900, isAllDay: false) == change)
    }
  }

  @Test("Mutations of unknown items fail before confirmation")
  func unknownItemsAreNotConfirmed() async throws {
    let confirmer = ScriptedToolMutationConfirmer([.approve, .approve])
    let calendar = CalendarMutationTool(
      service: InMemoryCalendarService(events: standups), confirmation: confirmer)
    let reminders = RemindersMutationTool(
      service: InMemoryRemindersService(), confirmation: confirmer)

    let eventError = await #expect(throws: ToolMutationExecutionError.self) {
      try await calendar.execute(
        arguments: .init(action: "update", title: "Retro", eventId: "standup"))
    }
    let reminderError = await #expect(throws: ToolMutationExecutionError.self) {
      try await reminders.execute(arguments: .init(action: "delete", reminderId: "missing"))
    }

    #expect(eventError?.receipt.commitState == .notAttempted)
    #expect(reminderError?.receipt.commitState == .notAttempted)
    #expect(await confirmer.requests().isEmpty)
  }

  @Test("Reminder confirmations describe the reminder", arguments: ["delete", "complete"])
  func reminderConfirmationShowsReminder(action: String) async throws {
    let reminder = FoundationModelsToolsFixtures.reminder
    let confirmer = ScriptedToolMutationConfirmer(.deny())
    let tool = RemindersMutationTool(
      service: InMemoryRemindersService(reminders: [reminder]), confirmation: confirmer)

    _ = try? await tool.execute(arguments: .init(action: action, reminderId: reminder.id))

    let request = try #require(await confirmer.requests().first)
    #expect(request.summary.contains("'Ship the release'"))
    #expect(request.resourceID == reminder.id)
    #expect(request.details.contains(ToolMutationDetail(label: "List", value: "Work")))
  }

  @Test(
    "Completing a reminder without its identifier is handed back and saves nothing",
    arguments: ["tomorrow 15:00", nil])
  func completeWithoutIdentifier(dueDate: String?) async throws {
    let confirmer = ScriptedToolMutationConfirmer(.approve)
    let tool = RemindersMutationTool(service: InMemoryRemindersService(), confirmation: confirmer)

    let answer = try await tool.call(
      arguments: .init(action: "complete", title: "Milk", dueDate: dueDate))

    #expect(try answer.value(String.self, forProperty: "status") == "failed")
    #expect(try answer.value(String.self, forProperty: "message").contains("'create'"))
    #expect(await confirmer.requests().isEmpty)
  }

  @Test("A service that cannot read still gets a confirmation with the identifier")
  func mutationOnlyServiceShowsIdentifier() async throws {
    let confirmer = ScriptedToolMutationConfirmer(.deny())
    let tool = RemindersMutationTool(service: MutationOnlyReminders(), confirmation: confirmer)

    _ = try? await tool.execute(arguments: .init(action: "delete", reminderId: "reminder-1"))

    #expect(await confirmer.requests().first?.summary == "Delete reminder 'reminder-1'")
  }

  private func failure(
    _ body: () async throws -> Void
  ) async -> ToolMutationExecutionError? {
    do {
      try await body()
      return nil
    } catch {
      return error as? ToolMutationExecutionError
    }
  }

  private func updateTools(
    _ confirmer: ScriptedToolMutationConfirmer
  ) -> (CalendarMutationTool, RemindersMutationTool) {
    let event = FoundationModelsToolsFixtures.calendarEvent
    let reminder = FoundationModelsToolsFixtures.reminder
    return (
      CalendarMutationTool(
        service: InMemoryCalendarService(events: [event]), confirmation: confirmer),
      RemindersMutationTool(
        service: InMemoryRemindersService(reminders: [reminder]), confirmation: confirmer)
    )
  }

  private var standups: [CalendarEventRecord] {
    [start, start + week].map {
      CalendarEventRecord(
        id: "standup", title: "Standup", startDate: $0, endDate: $0 + 900, calendarTitle: "Work",
        occurrenceDate: $0)
    }
  }

  private func list(_ id: String, _ title: String, isWritable: Bool = true) -> NamedListMatch.Candidate {
    .init(id: id, title: title, isWritable: isWritable)
  }

  private func match(
    _ name: String?,
    _ lists: [NamedListMatch.Candidate],
    defaultID: String? = nil
  ) throws -> String? {
    try NamedListMatch.id(
      named: name,
      in: lists,
      defaultID: defaultID,
      kind: "calendar"
    )
  }
}

/// Resolves names the way the EventKit services do. "Home" is the default list.
private struct NamedLists: CalendarReading, CalendarMutating, RemindersReading, RemindersMutating {
  var hasAccess = true
  /// Where the existing event and reminder are.
  var current = "Home"

  private func title(_ name: String?, kind: String) throws -> String {
    let titles = ["Home", "Work"]
    return try NamedListMatch.id(
      named: name, in: titles.map { .init(id: $0, title: $0, isWritable: true) }, defaultID: "Home",
      kind: kind) ?? "Home"
  }

  func requestCalendarMutationAccess() async throws -> Bool { hasAccess }
  func calendarTitle(forName name: String?) async throws -> String? { try title(name, kind: "calendar") }
  func createCalendarEvent(_ draft: CalendarEventDraft) async throws -> CalendarEventRecord {
    CalendarEventRecord(
      id: "event", title: draft.title, startDate: draft.startDate, endDate: draft.endDate,
      calendarTitle: try title(draft.calendarName, kind: "calendar"))
  }
  func updateCalendarEvent(id: String, changes: CalendarEventChanges) async throws
    -> CalendarEventRecord? { try await calendarEvent(id: id) }
  func requestCalendarReadAccess() async throws -> Bool { hasAccess }
  func calendarEvents(from startDate: Date, to endDate: Date) async throws -> [CalendarEventRecord] { [] }
  func calendarEvent(id: String) async throws -> CalendarEventRecord? {
    let start = FoundationModelsToolsFixtures.date
    return CalendarEventRecord(
      id: id, title: "Dentist", startDate: start, endDate: start + 900, calendarTitle: current)
  }

  func requestRemindersMutationAccess() async throws -> Bool { hasAccess }
  func listTitle(forName name: String?) async throws -> String? { try title(name, kind: "reminder list") }
  func createReminder(_ draft: ReminderDraft) async throws -> ReminderRecord {
    ReminderRecord(
      id: "reminder", title: draft.title, listName: try title(draft.listName, kind: "reminder list"))
  }
  func completeReminder(id: String, at date: Date) async throws -> ReminderRecord? { nil }
  func updateReminder(id: String, changes: ReminderChanges) async throws -> ReminderRecord? {
    try await reminder(id: id)
  }
  func requestRemindersReadAccess() async throws -> Bool { hasAccess }
  func reminders(matching filter: ReminderQueryFilter, now: Date) async throws -> [ReminderRecord] { [] }
  func reminder(id: String) async throws -> ReminderRecord? {
    ReminderRecord(id: id, title: "Milk", listName: current)
  }
  func deleteReminder(id: String) async throws -> ReminderRecord? { nil }
}

private struct MutationOnlyReminders: RemindersMutating {
  func requestRemindersMutationAccess() async throws -> Bool { true }
  func createReminder(_ draft: ReminderDraft) async throws -> ReminderRecord {
    FoundationModelsToolsFixtures.reminder
  }
  func completeReminder(id: String, at date: Date) async throws -> ReminderRecord? { nil }
  func updateReminder(id: String, changes: ReminderChanges) async throws -> ReminderRecord? { nil }
  func deleteReminder(id: String) async throws -> ReminderRecord? { nil }
}
