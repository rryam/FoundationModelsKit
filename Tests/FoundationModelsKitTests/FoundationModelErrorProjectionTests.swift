import Foundation
import FoundationModels
import Testing
@testable import FoundationModelsKit

@Suite("Foundation Model Error Projection Tests")
struct FoundationModelErrorProjectionTests {
    @Test(
        "A session with tools that runs out of context reports a context overflow",
        .enabled(if: SystemLanguageModel.default.isAvailable)
    )
    func toolSessionOverflow() async {
        let session = LanguageModelSession(tools: [HarbourCodeTool()])
        let prompt = String(repeating: "boat ", count: SystemLanguageModel.default.contextSize)

        do {
            _ = try await session.respond(to: prompt)
            Issue.record("The prompt fit into the context")
        } catch {
            #expect(
                FoundationModelErrorProjection.isContextOverflow(error),
                "\(String(reflecting: type(of: error))) \((error as NSError).domain) \((error as NSError).code)"
            )
        }
    }

    @Test("Only the token limit of the private generation errors is a context overflow")
    func privateGenerationErrors() {
        let overflowCodes = [4_010_000, 4_030_000, 4_050_000, 4_060_000, 5_000_000].filter { code in
            FoundationModelErrorProjection.isContextOverflow(
                NSError(domain: "com.apple.GenerativeFunctionsFoundation.GenerativeError", code: code)
            )
        }

        #expect(overflowCodes == [4_050_000])
        #expect(!FoundationModelErrorProjection.isContextOverflow(NSError(domain: "Other", code: 4_050_000)))
    }
}

#if compiler(>=6.4)
@available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
@Test(
    "A tool that ran before the context overflow does not run again",
    .enabled(if: SystemLanguageModel.default.isAvailable),
    arguments: [true, false]
)
@MainActor
func overflowDoesNotRepeatTools(streaming: Bool) async throws {
    let tool = CreateEventTool()
    let engine = FoundationModelConversationEngine(
        configuration: FoundationModelConversationConfiguration(
            baseInstructions: "Use createEvent to create calendar events.",
            summaryInstructions: "Summarize.",
            summaryPromptPreamble: "Summary:",
            conversationUserLabel: "User:",
            conversationAssistantLabel: "Assistant:",
            continuationNote: "Continue.",
            tools: [tool]
        )
    )
    engine.conversationSummaryOverride = { _ in
        FoundationModelConversationSummary(summary: "Nothing yet.", keyTopics: [], userPreferences: [])
    }
    let prompt = "Call createEvent to create the event Dentist."
    let options = FoundationModelGenerationOptions(sampling: .greedy, maximumResponseTokens: 128)

    let answer = streaming
        ? try await engine.sendStreamingMessage(prompt, generationOptions: options)
        : try await engine.sendMessage(prompt, generationOptions: options)

    #expect(!answer.isEmpty)
    #expect(engine.sessionCount == 2)
    #expect(await tool.log.titles.count == 1)
    let kinds = engine.session.transcript.map { entry in
        switch entry {
        case .instructions: "instructions"
        case .prompt: "prompt"
        case .toolCalls: "calls"
        case .toolOutput: "output"
        case .response: "response"
        default: "other"
        }
    }
    #expect(kinds == ["instructions", "prompt", "calls", "output", "response"])

    _ = try await engine.sendMessage("Call createEvent to create the event Haircut.", generationOptions: options)
    #expect(await tool.log.titles.count == 2)
}

@available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
@Test("A new message ends the recovery of the one before it, also while tool results are measured")
@MainActor
func newMessageEndsToolTurnRecovery() async throws {
    let engine = FoundationModelConversationEngine(
        configuration: FoundationModelConversationConfiguration(
            baseInstructions: "Help.",
            summaryInstructions: "Summarize.",
            summaryPromptPreamble: "Summary:",
            conversationUserLabel: "User:",
            conversationAssistantLabel: "Assistant:",
            continuationNote: "Continue."
        )
    )
    engine.conversationSummaryOverride = { _ in
        FoundationModelConversationSummary(summary: "Nothing yet.", keyTopics: [], userPreferences: [])
    }
    engine.responseOverride = { prompt, _ in
        guard prompt == "First" else {
            try await Task.sleep(for: .milliseconds(200))
            return prompt
        }
        engine.session.transcript = Transcript(entries: Array(engine.session.transcript) + [
            .prompt(.init(segments: [.text(.init(content: prompt))])),
            .toolCalls(.init(id: "calls", [])),
            .toolOutput(.init(id: "output", toolName: "createEvent", segments: [.text(.init(content: "Created."))]))
        ])
        throw LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "Test"))
    }
    var second: Task<String, any Error>?
    engine.onStateChange = {
        // The summary is in place, and the first message measures its tool results next.
        guard engine.sessionCount == 2, second == nil else { return }
        second = Task { try await engine.sendMessage("Second") }
    }

    await #expect(throws: CancellationError.self) { try await engine.sendMessage("First") }

    #expect(try await second?.value == "Second")
    #expect(!engine.session.transcript.contains { if case .toolOutput = $0 { true } else { false } })
}

@Test("A tracked tool that ran before the context overflow ends the message with the error")
@MainActor
func overflowAfterTrackedToolEndsMessage() async throws {
    let engine = FoundationModelConversationEngine(
        configuration: FoundationModelConversationConfiguration(
            baseInstructions: "Help.",
            summaryInstructions: "Summarize.",
            summaryPromptPreamble: "Summary:",
            conversationUserLabel: "User:",
            conversationAssistantLabel: "Assistant:",
            continuationNote: "Continue."
        )
    )
    let tool = HarbourCodeTool()
    let trackedTool = engine.toolRuns.tracking(tool)
    var requests = 0
    engine.conversationSummaryOverride = { _ in
        FoundationModelConversationSummary(summary: "Nothing yet.", keyTopics: [], userPreferences: [])
    }
    engine.responseOverride = { _, _ in
        requests += 1
        _ = try await call(trackedTool)
        throw LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "Test"))
    }

    await #expect(throws: LanguageModelSession.GenerationError.self) { try await engine.sendMessage("Hi") }
    #expect(requests == 1)
    #expect(engine.sessionCount == 2)
    #expect(trackedTool.name == tool.name)
}

private func call<T: Tool>(_ tool: T) async throws -> T.Output {
    try await tool.call(arguments: T.Arguments(GeneratedContent(properties: ["place": "Porto"])))
}

private actor EventLog {
    private(set) var titles: [String] = []

    func add(_ title: String) {
        titles.append(title)
    }
}

private struct CreateEventTool: Tool {
    let name = "createEvent"
    let description = "Creates a calendar event."
    let log = EventLog()

    @Generable
    struct Arguments {
        var title: String
    }

    func call(arguments: Arguments) async throws -> String {
        await log.add(arguments.title)
        let isFirst = await log.titles.count == 1
        return "Created. " + String(repeating: "boat ", count: isFirst ? SystemLanguageModel.default.contextSize : 0)
    }
}
#endif

private struct HarbourCodeTool: Tool {
    let name = "harbourCode"
    let description = "Returns the harbour code."

    @Generable
    struct Arguments {
        var place: String
    }

    func call(arguments: Arguments) async throws -> String {
        "4417"
    }
}
