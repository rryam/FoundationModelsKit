import Foundation
import FoundationModels

/// The parts of a provider that generators need, without the OS 27 types they come from.
struct FoundationModelSessionSource: Sendable {
    let identifier: String
    let supportsImages: Bool
    let supportsGuidedGeneration: Bool
    let makeSession: @Sendable (Instructions?) -> LanguageModelSession
}

/// One session for a single request, on a system model or on a provider's model.
struct FoundationModelGenerationSession {
    let session: LanguageModelSession
    private let systemModel: SystemLanguageModel?
    private let modelIdentifier: String

    init(
        source: FoundationModelSessionSource?,
        systemPrompt: String?,
        modelUseCase: FoundationModelUseCase,
        guardrails: FoundationModelGuardrails?,
        adapterURL: URL?
    ) throws {
        let trimmedPrompt = systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let instructions = trimmedPrompt.isEmpty ? nil : Instructions(trimmedPrompt)

        if let source {
            guard modelUseCase == .general, guardrails == nil, adapterURL == nil else {
                throw FoundationModelsKitError.invalidRequest(
                    "modelUseCase, guardrails and adapterURL apply only to Apple's system model, not to a provider."
                )
            }
            session = source.makeSession(instructions)
            systemModel = nil
            modelIdentifier = source.identifier
            return
        }

        let model = try FoundationModelsModelFactory.makeModel(
            useCase: modelUseCase,
            guardrails: guardrails ?? .default,
            adapterURL: adapterURL
        )
        if let instructions {
            session = LanguageModelSession(model: model, instructions: instructions)
        } else {
            session = LanguageModelSession(model: model)
        }
        systemModel = model
        modelIdentifier = adapterURL?.lastPathComponent ?? modelUseCase.rawValue
    }

    func metadata(preferringObservedUsage: Bool = false) async -> FoundationModelExecutionMetadata {
        FoundationModelExecutionMetadata(
            provider: "Foundation Models",
            modelIdentifier: modelIdentifier,
            tokenCount: await tokenCount(preferringObservedUsage: preferringObservedUsage)
        )
    }

    private func tokenCount(preferringObservedUsage: Bool) async -> Int? {
        #if compiler(>=6.4)
        if preferringObservedUsage || systemModel == nil,
           #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
            let count = session.usage.input.totalTokenCount + session.usage.output.totalTokenCount
            return count == 0 && systemModel == nil ? nil : count
        }
        #endif
        guard let systemModel else { return nil }
        return await session.transcript.tokenCount(using: systemModel)
    }
}
