import Foundation

/// Codable text-generation recordings paired with the runtime where they were captured.
public struct FoundationModelTextGenerationCassette: Codable, Equatable, Sendable {
    public static let currentFormatVersion = 2
    /// Written only when a record names a provider, so readers that would ignore the name refuse the file.
    static let providerFormatVersion = 3
    static let supportedFormatVersions = 1...providerFormatVersion

    public let formatVersion: Int
    public let fingerprint: FoundationModelRuntimeFingerprint
    public let records: [FoundationModelTextGenerationRecord]

    /// Uses the format the records need: 3 when any of them names a provider, otherwise 2.
    public init(
        fingerprint: FoundationModelRuntimeFingerprint,
        records: [FoundationModelTextGenerationRecord]
    ) {
        self.init(
            formatVersion: records.contains { $0.providerIdentifier != nil }
                ? Self.providerFormatVersion
                : Self.currentFormatVersion,
            fingerprint: fingerprint,
            records: records
        )
    }

    public init(
        formatVersion: Int = currentFormatVersion,
        fingerprint: FoundationModelRuntimeFingerprint,
        records: [FoundationModelTextGenerationRecord]
    ) {
        self.formatVersion = formatVersion
        self.fingerprint = fingerprint
        self.records = records.sorted { $0.sequence < $1.sequence }
    }
}
