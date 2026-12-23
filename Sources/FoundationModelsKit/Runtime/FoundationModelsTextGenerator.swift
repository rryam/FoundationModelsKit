import Foundation
import FoundationModels

public struct FoundationModelsTextGenerator: FoundationModelTextGenerating {
    public let imageAttachmentPolicy: FoundationModelImageAttachmentPolicy
    private let source: FoundationModelSessionSource?

    /// The provider's identifier, or nil when this generator uses Apple's system model.
    public var providerIdentifier: String? { source?.identifier }

    public init() {
        self.init(imageAttachmentPolicy: .default)
    }

    public init(imageAttachmentPolicy: FoundationModelImageAttachmentPolicy) {
        self.imageAttachmentPolicy = imageAttachmentPolicy
        source = nil
    }

    #if compiler(>=6.4)
    /// Generates with the provider's model instead of Apple's system model.
    ///
    /// Requests that set `modelUseCase`, `guardrails` or `adapterURL` throw, because those settings
    /// belong to the system model.
    @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
    public init(
        provider: FoundationModelProvider,
        imageAttachmentPolicy: FoundationModelImageAttachmentPolicy = .default
    ) {
        self.imageAttachmentPolicy = imageAttachmentPolicy
        source = provider.source
    }
    #endif

    public func generateText(
        for request: FoundationModelTextGenerationRequest
    ) async throws -> FoundationModelTextGenerationResult {
        let prompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            throw FoundationModelsKitError.invalidRequest("Missing prompt")
        }

        if let source, !request.imageAttachments.isEmpty, !source.supportsImages {
            throw FoundationModelsKitError.unavailableCapability(
                "\(source.identifier) does not support images"
            )
        }
        let responsePrompt = try makePrompt(
            text: prompt,
            attachments: request.imageAttachments
        )
        let generation = try FoundationModelGenerationSession(
            source: source,
            systemPrompt: request.systemPrompt,
            modelUseCase: request.modelUseCase,
            guardrails: request.guardrails,
            adapterURL: request.adapterURL
        )
        let session = generation.session

        let responseContent: String
        if let generationOptions = request.generationOptions {
            responseContent = try await session.respond(
                to: responsePrompt,
                options: generationOptions.foundationModelsValue
            ).content
        } else {
            responseContent = try await session.respond(to: responsePrompt).content
        }

        return FoundationModelTextGenerationResult(
            content: responseContent,
            // Transcript tokenization rejects image segments, so report the observed usage.
            metadata: await generation.metadata(preferringObservedUsage: !request.imageAttachments.isEmpty)
        )
    }

    private func makePrompt(
        text: String,
        attachments: [FoundationModelImageAttachment]
    ) throws -> Prompt {
        guard !attachments.isEmpty else {
            return Prompt(text)
        }

        #if compiler(>=6.4)
        guard #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) else {
            throw FoundationModelsKitError.unavailableCapability(
                "Image prompting requires iOS 27 or macOS 27"
            )
        }
        try FoundationModelImageAttachmentInspector(
            policy: imageAttachmentPolicy
        ).validateForExecution(attachments)

        return Prompt {
            text
            for attachment in attachments {
                if let imageURL = attachment.imageURL {
                    Attachment(
                        imageURL: imageURL,
                        orientation: attachment.orientation?.foundationModelsValue
                    )
                    .label(attachment.label)
                }
            }
        }
        #else
        throw FoundationModelsKitError.unavailableCapability(
            "Image prompting requires the Xcode 27 SDK"
        )
        #endif
    }
}

#if compiler(>=6.4)
import ImageIO

extension FoundationModelImageAttachment.Orientation {
    @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
    fileprivate var foundationModelsValue: CGImagePropertyOrientation {
        switch self {
        case .up: .up
        case .upMirrored: .upMirrored
        case .down: .down
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .right: .right
        case .rightMirrored: .rightMirrored
        case .left: .left
        }
    }
}
#endif
