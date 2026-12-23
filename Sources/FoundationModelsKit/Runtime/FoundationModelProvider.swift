#if compiler(>=6.4)
import FoundationModels

/// Any `LanguageModel`, together with the name that identifies it in results and recordings.
///
/// The model stays inside the session it creates. Only `identifier` is written to metadata and
/// recordings, so never put a key, token or private URL in it.
@available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
public struct FoundationModelProvider: Sendable {
    let source: FoundationModelSessionSource

    public var identifier: String { source.identifier }

    public init(_ model: some LanguageModel, identifier: String) {
        source = FoundationModelSessionSource(
            identifier: identifier,
            supportsImages: model.capabilities.contains(.vision),
            supportsGuidedGeneration: model.capabilities.contains(.guidedGeneration),
            makeSession: { LanguageModelSession(model: model, instructions: $0) }
        )
    }
}
#endif
