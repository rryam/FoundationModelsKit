import Foundation

public struct FoundationModelGenerationOptions: Sendable, Hashable, Codable {
    public enum SamplingMode: Sendable, Hashable, Codable {
        case greedy
        case randomTop(Int, seed: UInt64? = nil)
        case randomProbabilityThreshold(Double, seed: UInt64? = nil)
    }

    public enum ToolCallingMode: String, Sendable, Hashable, Codable {
        case disallowed
    }

    public let sampling: SamplingMode?
    public let temperature: Double?
    public let maximumResponseTokens: Int?
    public private(set) var toolCallingMode: ToolCallingMode?

    public init(
        sampling: SamplingMode? = nil,
        temperature: Double? = nil,
        maximumResponseTokens: Int? = nil
    ) {
        self.sampling = sampling
        self.temperature = temperature
        self.maximumResponseTokens = maximumResponseTokens
    }

    public init(
        sampling: SamplingMode? = nil,
        temperature: Double? = nil,
        maximumResponseTokens: Int? = nil,
        toolCallingMode: ToolCallingMode
    ) throws {
        self.init(sampling: sampling, temperature: temperature, maximumResponseTokens: maximumResponseTokens)
        try setToolCallingMode(toolCallingMode)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            sampling: try container.decodeIfPresent(SamplingMode.self, forKey: .sampling),
            temperature: try container.decodeIfPresent(Double.self, forKey: .temperature),
            maximumResponseTokens: try container.decodeIfPresent(Int.self, forKey: .maximumResponseTokens)
        )
        if let mode = try container.decodeIfPresent(ToolCallingMode.self, forKey: .toolCallingMode) {
            try setToolCallingMode(mode)
        }
    }

    func disallowingTools() throws -> Self {
        var options = self
        try options.setToolCallingMode(.disallowed)
        return options
    }

    private mutating func setToolCallingMode(_ mode: ToolCallingMode) throws {
        #if compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
            toolCallingMode = mode
            return
        }
        #endif
        throw FoundationModelsKitError.unavailableCapability(
            "Disabling tool calls requires Xcode 27 and an OS 27 runtime"
        )
    }
}
