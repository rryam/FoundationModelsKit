import Foundation
import FoundationModels

public struct FoundationModelsStructuredGenerator: FoundationModelStructuredGenerating {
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

    public func generate<Output: Generable & Sendable>(
        _ type: Output.Type,
        for request: FoundationModelStructuredGenerationRequest<Output>
    ) async throws -> FoundationModelStructuredGenerationResult<Output> {
        let prompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            throw FoundationModelsKitError.invalidRequest("Missing prompt")
        }

        if let source, !source.supportsGuidedGeneration {
            throw FoundationModelsKitError.unavailableCapability(
                "\(source.identifier) does not support guided generation"
            )
        }

        let generation = try FoundationModelGenerationSession(
            source: source,
            systemPrompt: request.systemPrompt,
            modelUseCase: request.modelUseCase,
            guardrails: request.guardrails,
            adapterURL: request.adapterURL
        )
        let session = generation.session

        let response: LanguageModelSession.Response<Output>
        if let generationOptions = request.generationOptions {
            response = try await session.respond(
                to: Prompt(prompt),
                generating: type,
                includeSchemaInPrompt: request.includeSchemaInPrompt,
                options: generationOptions.foundationModelsValue
            )
        } else {
            response = try await session.respond(
                to: Prompt(prompt),
                generating: type,
                includeSchemaInPrompt: request.includeSchemaInPrompt
            )
        }

        return FoundationModelStructuredGenerationResult(
            output: response.content,
            metadata: await generation.metadata()
        )
    }
}
