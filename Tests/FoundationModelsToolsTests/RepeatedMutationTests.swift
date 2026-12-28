import Foundation
import FoundationModelsToolsTestSupport
import Testing

@testable import FoundationModelsTools

@Suite("Repeated Mutations")
struct RepeatedMutationTests {
  @Test("A repeated event says that it was already created, a different one doesn't")
  func repeatedEvent() async throws {
    let approvals = Approvals()
    let handler = approvals.handler
    let service = InMemoryCalendarService()
    func create(_ title: String, _ start: String, notes: String? = nil) async throws {
      // A new tool each time, as in an app that rebuilds its tools during the conversation.
      _ = try await CalendarMutationTool(service: service, confirmation: handler).execute(
        arguments: .init(action: "create", title: title, startDate: start, notes: notes))
    }

    try await create("Dentist", "2999-01-02 15:00:00")
    try await create(" dentist ", "2999-01-02 15:00", notes: "Bring the card")
    try await create("Dentist", "2999-01-03 15:00:00")
    try await create("Haircut", "2999-01-02 15:00:00")

    let remarks = await approvals.remarks
    #expect(remarks.map { $0 != nil } == [false, true, false, false])
    #expect(remarks[1]?.hasPrefix("Already done: Created today at ") == true)
    #expect(await service.events().count == 4)
  }

  @Test("An event that was denied or could not be saved gets no remark")
  func unsavedEvent() async throws {
    let approvals = Approvals(answers: [.denied(), .approved(), .approved()])
    let service = InMemoryCalendarService()
    let tool = CalendarMutationTool(service: service, confirmation: approvals.handler)
    let arguments = CalendarMutationTool.Arguments(
      action: "create", title: "Dentist", startDate: "2999-01-02 15:00:00")

    await #expect(throws: ToolMutationExecutionError.self) { try await tool.execute(arguments: arguments) }
    await service.setNextMutationFailure(
      ToolMutationOperationError(failureDescription: "Full", commitState: .notCommitted))
    await #expect(throws: ToolMutationExecutionError.self) { try await tool.execute(arguments: arguments) }
    _ = try await tool.execute(arguments: arguments)

    #expect(await approvals.remarks == [nil, nil, nil])
  }

  @Test("A repeated change is noticed, although the item looks different by then")
  func repeatedUpdate() async throws {
    let event = FoundationModelsToolsFixtures.calendarEvent
    let approvals = Approvals()
    let tool = CalendarMutationTool(
      service: InMemoryCalendarService(events: [event]), confirmation: approvals.handler)

    for title in ["Final review", "Final review", "Other", "Final review"] {
      _ = try await tool.execute(arguments: .init(action: "update", title: title, eventId: event.id))
    }

    #expect(await approvals.remarks.map { $0 != nil } == [false, true, false, false])
  }

  @Test(
    "Titles that look like a change are told apart",
    arguments: [("Berlin → Paris", "Rome → Paris"), ("Paris", "Rome → Paris"), ("Paris", "Paris (unchanged)")])
  func similarTitles(first: String, second: String) async throws {
    let event = FoundationModelsToolsFixtures.calendarEvent
    let approvals = Approvals()
    let tool = CalendarMutationTool(
      service: InMemoryCalendarService(events: [event]), confirmation: approvals.handler)

    for title in [first, second] {
      _ = try await tool.execute(arguments: .init(action: "update", title: title, eventId: event.id))
      _ = try await tool.execute(arguments: .init(action: "create", title: title, startDate: "2999-01-02 15:00"))
    }

    #expect(await approvals.remarks == [nil, nil, nil, nil])
  }

  @Test("An event that may have been saved gets a careful remark")
  func uncertainEvent() async throws {
    let approvals = Approvals()
    let service = InMemoryCalendarService()
    let tool = CalendarMutationTool(service: service, confirmation: approvals.handler)
    let create = CalendarMutationTool.Arguments(
      action: "create", title: "Dentist", startDate: "2999-01-02 15:00:00")

    await service.setNextMutationFailure(
      ToolMutationOperationError(failureDescription: "Lost connection", commitState: .unknown))
    await #expect(throws: ToolMutationExecutionError.self) { try await tool.execute(arguments: create) }
    _ = try await tool.execute(arguments: create)

    #expect(await approvals.remarks.last??.hasPrefix("May already be done: Tried today at ") == true)
  }

  @Test("After a move an event can be created at its old time without a remark, after a new note it can't")
  func recreatedAfterUpdate() async throws {
    let approvals = Approvals()
    let tool = CalendarMutationTool(service: InMemoryCalendarService(), confirmation: approvals.handler)
    let create = CalendarMutationTool.Arguments(
      action: "create", title: "Dentist", startDate: "2999-01-02 15:00:00")

    let id = try await tool.execute(arguments: create).value.occurrenceID
    _ = try await tool.execute(arguments: .init(action: "update", notes: "Bring the card", eventId: id))
    let secondID = try await tool.execute(arguments: create).value.occurrenceID
    for eventID in [id, secondID] {
      _ = try await tool.execute(
        arguments: .init(action: "update", startDate: "2999-01-02 16:00:00", eventId: eventID))
    }
    _ = try await tool.execute(arguments: create)

    #expect(await approvals.remarks.map { $0 != nil } == [false, false, true, false, false, false])
  }

  @Test("A reminder can be created again without a remark once all equal ones are deleted")
  func recreatedReminder() async throws {
    let approvals = Approvals()
    let tool = RemindersMutationTool(service: InMemoryRemindersService(), confirmation: approvals.handler)
    let create = RemindersMutationTool.Arguments(action: "create", title: "Buy milk", priority: "low")

    let first = try await tool.execute(arguments: create).value.id
    let second = try await tool.execute(arguments: create).value.id
    _ = try await tool.execute(arguments: .init(action: "delete", reminderId: second))
    let third = try await tool.execute(arguments: create).value.id
    _ = try await tool.execute(arguments: .init(action: "delete", reminderId: first))
    _ = try await tool.execute(arguments: .init(action: "delete", reminderId: third))
    _ = try await tool.execute(arguments: create)

    #expect(await approvals.remarks.map { $0 != nil } == [false, true, false, true, false, false, false])
  }

  @Test("Of two equal parallel requests, one says that it is repeated")
  func parallelEvents() async throws {
    let approvals = Approvals(waitsForSecond: true)
    let tool = CalendarMutationTool(service: InMemoryCalendarService(), confirmation: approvals.handler)
    @Sendable func create() async throws {
      _ = try await tool.execute(
        arguments: .init(action: "create", title: "Dentist", startDate: "2999-01-02 15:00:00"))
    }

    async let first: Void = create()
    async let second: Void = create()
    _ = try await (first, second)

    #expect(await approvals.remarks.compactMap { $0 } == ["Repeated: The same request is already being handled"])
  }
}

private actor Approvals {
  private(set) var remarks: [String?] = []
  private var answers: [ToolMutationDecision]
  private let waitsForSecond: Bool

  init(answers: [ToolMutationDecision] = [], waitsForSecond: Bool = false) {
    self.answers = answers
    self.waitsForSecond = waitsForSecond
  }

  nonisolated var handler: ToolMutationConfirmationHandler {
    ToolMutationConfirmationHandler { await self.answer($0) }
  }

  private func answer(_ request: ToolMutationRequest) async -> ToolMutationDecision {
    let remark = request.details.first { ["Already done", "May already be done", "Repeated"].contains($0.label) }
    remarks.append(remark.map { "\($0.label): \($0.value)" })
    while waitsForSecond, remarks.count < 2 { await Task.yield() }
    return answers.isEmpty ? .approved() : answers.removeFirst()
  }
}
