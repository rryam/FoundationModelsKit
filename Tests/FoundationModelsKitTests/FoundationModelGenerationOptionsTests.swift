import Foundation
import FoundationModels
import FoundationModelsKit
import Testing

@Test("Legacy generation options keep default tool behavior and JSON")
func generationOptionsPreserveLegacyDefaults() throws {
    let json = Data(#"{"maximumResponseTokens":64}"#.utf8)
    let options = try JSONDecoder().decode(FoundationModelGenerationOptions.self, from: json)

    #expect(options.toolCallingMode == nil)
    #expect(options.foundationModelsValue.maximumResponseTokens == 64)
    #expect(try JSONEncoder().encode(options) == json)
    #if compiler(>=6.4)
    if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
        #expect(options.foundationModelsValue.toolCallingMode == nil)
    }
    #endif
}

@Test("Requests preserve explicit tool disallow or reject it on unsupported runtimes")
func requestsPreserveExplicitToolDisallow() throws {
    let json = Data(#"{"toolCallingMode":"disallowed"}"#.utf8)
    #if compiler(>=6.4)
    if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
        let options = try JSONDecoder().decode(FoundationModelGenerationOptions.self, from: json)
        let request = FoundationModelTextGenerationRequest(
            prompt: "Summarize this conversation.",
            generationOptions: options,
            context: FoundationModelInvocationContext(source: .app)
        )
        let encoded = try JSONEncoder().encode(request)
        let decoded = try JSONDecoder().decode(FoundationModelTextGenerationRequest.self, from: encoded)

        #expect(decoded.generationOptions?.toolCallingMode == .disallowed)
        #expect(decoded.generationOptions?.foundationModelsValue.toolCallingMode == .disallowed)
        return
    }
    #endif

    let unavailable = FoundationModelsKitError.unavailableCapability(
        "Disabling tool calls requires Xcode 27 and an OS 27 runtime"
    )
    #expect(throws: unavailable) {
        try FoundationModelGenerationOptions(toolCallingMode: .disallowed)
    }
    #expect(throws: unavailable) {
        try JSONDecoder().decode(FoundationModelGenerationOptions.self, from: json)
    }
}

#if compiler(>=6.4)
@available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
@Test(
    "Conversation options disallow tools for one request",
    .enabled(if: SystemLanguageModel.default.isAvailable)
)
@MainActor
func conversationDisallowsToolsForOneRequest() async throws {
    let prompt = "Call lookupCode to look up the code for record A."
    let engine = FoundationModelConversationEngine(
        configuration: FoundationModelConversationConfiguration(
            baseInstructions: "Use lookupCode to look up each requested code. If no lookup is possible, say unavailable.",
            summaryInstructions: "Summarize.",
            summaryPromptPreamble: "Summary:",
            conversationUserLabel: "User:",
            conversationAssistantLabel: "Assistant:",
            continuationNote: "Continue.",
            tools: [LookupCodeTool()]
        )
    )
    let disallowed = try FoundationModelGenerationOptions(
        sampling: .greedy, maximumResponseTokens: 128, toolCallingMode: .disallowed
    )
    let response = try await engine.sendMessage(prompt, generationOptions: disallowed)
    #expect(!response.isEmpty)

    do {
        _ = try await engine.session.respond(
            to: prompt,
            options: GenerationOptions(
                samplingMode: .greedy, maximumResponseTokens: 128, toolCallingMode: .required
            )
        )
        Issue.record("Expected the configured tool to be invoked")
    } catch let error as LanguageModelSession.ToolCallError {
        #expect(error.underlyingError is LookupCodeTool.Invoked)
    }
}

private struct LookupCodeTool: Tool {
    struct Invoked: Error {}

    let name = "lookupCode"
    let description = "Look up the code assigned to a record."

    @Generable
    struct Arguments {
        let record: String
    }

    func call(arguments: Arguments) async throws -> String {
        throw Invoked()
    }
}
#endif
