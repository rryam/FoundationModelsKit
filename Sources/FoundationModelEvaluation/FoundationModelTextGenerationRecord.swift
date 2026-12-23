import Foundation
import FoundationModelsKit

/// One request and outcome captured by ``FoundationModelRecordingTextGenerator``.
public struct FoundationModelTextGenerationRecord: Codable, Equatable, Sendable {
    public let sequence: Int
    public let request: FoundationModelTextGenerationRequest
    public let outcome: FoundationModelRecordedGenerationOutcome
    /// The provider that answered, or nil for Apple's system model and for older recordings.
    public let providerIdentifier: String?

    public init(
        sequence: Int,
        request: FoundationModelTextGenerationRequest,
        outcome: FoundationModelRecordedGenerationOutcome
    ) {
        self.init(sequence: sequence, request: request, outcome: outcome, providerIdentifier: nil)
    }

    public init(
        sequence: Int,
        request: FoundationModelTextGenerationRequest,
        outcome: FoundationModelRecordedGenerationOutcome,
        providerIdentifier: String?
    ) {
        self.sequence = max(0, sequence)
        self.request = request
        self.outcome = outcome
        self.providerIdentifier = providerIdentifier
    }
}
