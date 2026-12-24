#if compiler(>=6.4)
import Foundation
import FoundationModels
import FoundationModelsTools
import FoundationModelsToolsTestSupport
import Testing
@testable import FoundationModelsKit

@Test("Only tool results that do not fit are shortened, and their list survives long IDs")
func structuredResultsKeepTheirList() async throws {
    let arguments = CalendarReadTool.Arguments(action: "query", daysAhead: 7)
    for (count, fits) in [(30, true), (150, false)] {
        let tool = CalendarReadTool(service: InMemoryCalendarService(events: makeEvents(count)))
        let content = try #require(try await tool.call(arguments: arguments) as? GeneratedContent)
        let output = Transcript.Entry.toolOutput(
            .init(id: "1", toolName: tool.name, segments: [.structure(.init(source: tool.name, content: content))])
        )

        let (entries, isShortened) = [output].shorteningToolOutputs(toTokens: 5_120)

        #expect(isShortened == !fits)
        #expect((entries == [output]) == fits)
        let text = try #require(entries.first?.textContentJoined() ?? content.jsonString)
        #expect(text.contains("Appointment 0") && text.contains("Appointment 20"))
        #expect(estimateTokens(from: text) <= 5_200)
    }
}

@available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
@Test(
    "A structured tool result that is too long is shortened after a context overflow",
    .enabled(if: SystemLanguageModel.default.isAvailable)
)
@MainActor
func longStructuredResultIsShortened() async throws {
    let engine = FoundationModelConversationEngine(
        configuration: FoundationModelConversationConfiguration(
            baseInstructions: "Use readCalendar for questions about the calendar.",
            summaryInstructions: "Summarize.",
            summaryPromptPreamble: "Summary:",
            conversationUserLabel: "User:",
            conversationAssistantLabel: "Assistant:",
            continuationNote: "Continue.",
            tools: [CalendarReadTool(service: InMemoryCalendarService(events: makeEvents(150)))]
        )
    )
    engine.conversationSummaryOverride = { _ in
        FoundationModelConversationSummary(summary: "Nothing yet.", keyTopics: [], userPreferences: [])
    }

    let answer = try await engine.sendMessage(
        "Use readCalendar to query my events of the next 7 days.",
        generationOptions: FoundationModelGenerationOptions(sampling: .greedy, maximumResponseTokens: 256)
    )

    #expect(!answer.isEmpty)
    #expect(engine.sessionCount == 2)
    let outputs = engine.session.transcript.compactMap { entry -> String? in
        guard case .toolOutput = entry else { return nil }
        return entry.textContentJoined()
    }
    #expect(outputs.count == 1)
    #expect(outputs.allSatisfy { $0.contains("Appointment 0") && $0.contains("[The rest is missing.]") })
}

private func makeEvents(_ count: Int) -> [CalendarEventRecord] {
    (0..<count).map { index in
        let start = Date.now.addingTimeInterval(3_600 + Double(index) * 1_800)
        return CalendarEventRecord(
            id: "\(UUID().uuidString):\(UUID().uuidString)",
            title: "Appointment \(index)",
            startDate: start,
            endDate: start.addingTimeInterval(1_800),
            calendarTitle: "Work"
        )
    }
}
#endif
