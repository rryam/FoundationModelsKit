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
    #expect(request.summary == "Update calendar event 'Standup'")
    #expect(
      request.details.contains(
        ToolMutationDetail(label: "Current Start", value: ToolDateFormat().string(from: start + week))))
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

  @Test("A service that cannot read still gets a confirmation with the identifier")
  func mutationOnlyServiceShowsIdentifier() async throws {
    let confirmer = ScriptedToolMutationConfirmer(.deny())
    let tool = RemindersMutationTool(service: MutationOnlyReminders(), confirmation: confirmer)

    _ = try? await tool.execute(arguments: .init(action: "delete", reminderId: "reminder-1"))

    #expect(await confirmer.requests().first?.summary == "Delete reminder 'reminder-1'")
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

private struct MutationOnlyReminders: RemindersMutating {
  func requestRemindersMutationAccess() async throws -> Bool { true }
  func createReminder(_ draft: ReminderDraft) async throws -> ReminderRecord {
    FoundationModelsToolsFixtures.reminder
  }
  func completeReminder(id: String, at date: Date) async throws -> ReminderRecord? { nil }
  func updateReminder(id: String, changes: ReminderChanges) async throws -> ReminderRecord? { nil }
  func deleteReminder(id: String) async throws -> ReminderRecord? { nil }
}
