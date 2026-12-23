import Foundation
import FoundationModelsKit

/// Records explicit text-generation requests and stable outcomes while forwarding to a real provider.
/// Image paths are replaced with content descriptors before records can be exported.
public actor FoundationModelRecordingTextGenerator: FoundationModelTextGenerating {
    public typealias ErrorProjector = @Sendable (any Error) -> FoundationModelErrorProjection?

    private let base: any FoundationModelTextGenerating
    private let providerIdentifier: String?
    private let errorProjector: ErrorProjector
    private let imageAttachmentInspector: FoundationModelImageAttachmentInspector
    private var nextSequence = 0
    private var recordedResults: [FoundationModelTextGenerationRecord] = []

    public init(
        base: any FoundationModelTextGenerating,
        errorProjector: @escaping ErrorProjector = FoundationModelErrorProjection.project
    ) {
        self.init(
            base: base,
            imageAttachmentPolicy: .default,
            errorProjector: errorProjector
        )
    }

    /// Records `base` under a provider name.
    ///
    /// A ``FoundationModelsTextGenerator`` made with a provider is named automatically. Use this for
    /// any other generator that wraps a model, so its answers never replay for a different model.
    public init(
        base: any FoundationModelTextGenerating,
        providerIdentifier: String?,
        imageAttachmentPolicy: FoundationModelImageAttachmentPolicy = .default,
        errorProjector: @escaping ErrorProjector = FoundationModelErrorProjection.project
    ) {
        self.base = base
        self.providerIdentifier = providerIdentifier
        self.imageAttachmentInspector = FoundationModelImageAttachmentInspector(
            policy: imageAttachmentPolicy
        )
        self.errorProjector = errorProjector
    }

    public init(
        base: any FoundationModelTextGenerating,
        imageAttachmentPolicy: FoundationModelImageAttachmentPolicy,
        errorProjector: @escaping ErrorProjector = FoundationModelErrorProjection.project
    ) {
        self.init(
            base: base,
            providerIdentifier: (base as? FoundationModelsTextGenerator)?.providerIdentifier,
            imageAttachmentPolicy: imageAttachmentPolicy,
            errorProjector: errorProjector
        )
    }

    public func generateText(
        for request: FoundationModelTextGenerationRequest
    ) async throws -> FoundationModelTextGenerationResult {
        let recordedRequest = try recordingRepresentation(of: request)
        let sequence = nextSequence
        nextSequence += 1

        do {
            let result = try await base.generateText(for: request)
            recordedResults.append(FoundationModelTextGenerationRecord(
                sequence: sequence,
                request: recordedRequest,
                outcome: .success(result),
                providerIdentifier: providerIdentifier
            ))
            return result
        } catch is CancellationError {
            recordedResults.append(FoundationModelTextGenerationRecord(
                sequence: sequence,
                request: recordedRequest,
                outcome: .cancelled,
                providerIdentifier: providerIdentifier
            ))
            throw CancellationError()
        } catch {
            recordedResults.append(FoundationModelTextGenerationRecord(
                sequence: sequence,
                request: recordedRequest,
                outcome: .failure(
                    errorProjector(error) ?? FoundationModelErrorProjection(category: .unknown)
                ),
                providerIdentifier: providerIdentifier
            ))
            throw error
        }
    }

    /// Returns recordings in request-start order, even if concurrent requests finish out of order.
    public func records() -> [FoundationModelTextGenerationRecord] {
        recordedResults.sorted { $0.sequence < $1.sequence }
    }

    /// Packages current recordings with public runtime metadata for export or replay.
    public func cassette(
        fingerprint: FoundationModelRuntimeFingerprint = .current
    ) -> FoundationModelTextGenerationCassette {
        FoundationModelTextGenerationCassette(
            formatVersion: providerIdentifier == nil
                ? FoundationModelTextGenerationCassette.currentFormatVersion
                : FoundationModelTextGenerationCassette.providerFormatVersion,
            fingerprint: fingerprint,
            records: recordedResults
        )
    }

    private func recordingRepresentation(
        of request: FoundationModelTextGenerationRequest
    ) throws -> FoundationModelTextGenerationRequest {
        guard !request.imageAttachments.isEmpty else {
            return request
        }

        let descriptors = try imageAttachmentInspector.descriptors(
            for: request.imageAttachments
        )
        return request.replacingImageAttachments(
            with: descriptors.map(FoundationModelImageAttachment.metadataOnly)
        )
    }
}
