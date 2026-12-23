import Foundation
import FoundationModels

public struct FoundationModelsStreamingTextGenerator: StreamingFoundationModelTextGenerating {
    private let source: FoundationModelSessionSource?

    public init() {
        source = nil
    }

    #if compiler(>=6.4)
    /// Generates with the provider's model instead of Apple's system model.
    ///
    /// Requests that set `modelUseCase`, `guardrails` or `adapterURL` throw, because those settings
    /// belong to the system model.
    @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
    public init(provider: FoundationModelProvider) {
        source = provider.source
    }
    #endif

    public func streamText(
        for request: FoundationModelStreamingTextGenerationRequest,
        onPartialResponse: @escaping @Sendable (String) async -> Void
    ) async throws -> FoundationModelTextGenerationResult {
        let prompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            throw FoundationModelsKitError.invalidRequest("Missing prompt")
        }

        let generation = try FoundationModelGenerationSession(
            source: source,
            systemPrompt: request.systemPrompt,
            modelUseCase: request.modelUseCase,
            guardrails: request.guardrails,
            adapterURL: request.adapterURL
        )
        let session = generation.session

        var finalContent = ""
        if let generationOptions = request.generationOptions {
            for try await partialResponse in session.streamResponse(
                to: Prompt(prompt),
                options: generationOptions.foundationModelsValue
            ) {
                finalContent = partialResponse.content
                await onPartialResponse(partialResponse.content)
            }
        } else {
            for try await partialResponse in session.streamResponse(to: Prompt(prompt)) {
                finalContent = partialResponse.content
                await onPartialResponse(partialResponse.content)
            }
        }

        return FoundationModelTextGenerationResult(
            content: finalContent,
            metadata: await generation.metadata()
        )
    }
}
