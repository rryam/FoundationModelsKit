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

    try await create("Dentist", "2030-01-02 15:00:00")
    try await create(" dentist ", "2030-01-02 15:00", notes: "Bring the card")
    try await create("Dentist", "2030-01-03 15:00:00")
    try await create("Haircut", "2030-01-02 15:00:00")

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
      action: "create", title: "Dentist", startDate: "2030-01-02 15:00:00")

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

  @Test("A reminder that was deleted can be created again without a remark")
  func recreatedReminder() async throws {
    let approvals = Approvals()
    let tool = RemindersMutationTool(service: InMemoryRemindersService(), confirmation: approvals.handler)
    let create = RemindersMutationTool.Arguments(action: "create", title: "Buy milk", priority: "low")

    _ = try await tool.execute(arguments: create)
    let id = try await tool.execute(arguments: create).value.id
    _ = try await tool.execute(arguments: .init(action: "delete", reminderId: id))
    _ = try await tool.execute(arguments: create)

    #expect(await approvals.remarks.map { $0 != nil } == [false, true, false, false])
  }

  @Test("Of two equal parallel requests, one says that it is repeated")
  func parallelEvents() async throws {
    let approvals = Approvals(waitsForSecond: true)
    let tool = CalendarMutationTool(service: InMemoryCalendarService(), confirmation: approvals.handler)
    @Sendable func create() async throws {
      _ = try await tool.execute(
        arguments: .init(action: "create", title: "Dentist", startDate: "2030-01-02 15:00:00"))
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
    let remark = request.details.first { ["Already done", "Repeated"].contains($0.label) }
    remarks.append(remark.map { "\($0.label): \($0.value)" })
    while waitsForSecond, remarks.count < 2 { await Task.yield() }
    return answers.isEmpty ? .approved() : answers.removeFirst()
  }
}
