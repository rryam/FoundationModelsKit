#if compiler(>=6.4)
import Foundation
import FoundationModels
import FoundationModelsTools
import FoundationModelsToolsTestSupport
import Testing
@testable import FoundationModelsKit

@available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
@Test(
    "A structured tool result that is too long is shortened after a context overflow",
    .enabled(if: SystemLanguageModel.default.isAvailable)
)
@MainActor
func longStructuredResultIsShortened() async throws {
    let events = (0..<150).map { index in
        let start = Date.now.addingTimeInterval(3_600 + Double(index) * 1_800)
        return CalendarEventRecord(
            id: "event-\(index)",
            title: "Appointment \(index)",
            startDate: start,
            endDate: start.addingTimeInterval(1_800),
            calendarTitle: "Work"
        )
    }
    let engine = FoundationModelConversationEngine(
        configuration: FoundationModelConversationConfiguration(
            baseInstructions: "Use readCalendar for questions about the calendar.",
            summaryInstructions: "Summarize.",
            summaryPromptPreamble: "Summary:",
            conversationUserLabel: "User:",
            conversationAssistantLabel: "Assistant:",
            continuationNote: "Continue.",
            tools: [CalendarReadTool(service: InMemoryCalendarService(events: events))]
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
    #expect(outputs.allSatisfy { $0.contains("Appointment 0") && $0.hasSuffix("missing.]") })
}
#endif
