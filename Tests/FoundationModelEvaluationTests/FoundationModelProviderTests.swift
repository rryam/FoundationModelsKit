#if compiler(>=6.4)
import Foundation
import FoundationModelEvaluation
import FoundationModels
import FoundationModelsKit
import Testing

@Suite("Foundation Model providers")
struct FoundationModelProviderTests {
    private let secret = "sk-test-placeholder-key"

    @Test("Text and streaming generators answer with the provider's model")
    @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
    func generatesText() async throws {
        let provider = FoundationModelProvider(EchoLanguageModel(apiKey: secret), identifier: "echo")
        let request = FoundationModelTextGenerationRequest(
            prompt: "Hello", systemPrompt: "Be brief.", context: .init(source: .cli)
        )

        let result = try await FoundationModelsTextGenerator(provider: provider).generateText(for: request)
        let streamed = try await FoundationModelsStreamingTextGenerator(provider: provider).streamText(
            for: .init(prompt: "Hello", context: .init(source: .cli))
        ) { _ in }

        #expect(result.content == "Be brief.|Hello")
        #expect(result.metadata.modelIdentifier == "echo")
        #expect(result.metadata.tokenCount == 7)
        #expect(streamed.content == "Hello")
        #expect(streamed.metadata.modelIdentifier == "echo")
    }

    @Test("Settings of the system model are rejected")
    @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
    func rejectsSystemModelSettings() async {
        let provider = FoundationModelProvider(EchoLanguageModel(apiKey: secret), identifier: "echo")
        let context = FoundationModelInvocationContext(source: .cli)
        let adapterURL = URL(filePath: "/tmp/test.fmadapter")
        let requests = [
            FoundationModelTextGenerationRequest(prompt: "Hello", modelUseCase: .contentTagging, context: context),
            FoundationModelTextGenerationRequest(prompt: "Hello", guardrails: .default, context: context),
            FoundationModelTextGenerationRequest(prompt: "Hello", adapterURL: adapterURL, context: context)
        ]

        for request in requests {
            await #expect(throws: FoundationModelsKitError.self) {
                try await FoundationModelsTextGenerator(provider: provider).generateText(for: request)
            }
            await #expect(throws: FoundationModelsKitError.self) {
                try await FoundationModelsStreamingTextGenerator(provider: provider).streamText(
                    for: .init(
                        prompt: request.prompt,
                        modelUseCase: request.modelUseCase,
                        guardrails: request.guardrails,
                        adapterURL: request.adapterURL,
                        context: context
                    )
                ) { _ in }
            }
        }
    }

    @Test("Structured generators decode the provider's answer")
    @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
    func generatesStructuredOutput() async throws {
        let model = EchoLanguageModel(apiKey: secret, capabilities: LanguageModelCapabilities([.guidedGeneration]))
        let provider = FoundationModelProvider(model, identifier: "echo")
        let prompt = #"{"title":"Harbour"}"#

        let typed = try await FoundationModelsStructuredGenerator(provider: provider).generate(
            Book.self, for: .init(prompt: prompt, includeSchemaInPrompt: false, context: .init(source: .cli))
        )
        let dynamic = try await FoundationModelsDynamicSchemaGenerator(provider: provider).generate(
            for: .init(
                prompt: prompt,
                schema: Book.generationSchema,
                includeSchemaInPrompt: false,
                context: .init(source: .cli)
            )
        )

        #expect(typed.output.title == "Harbour")
        #expect(typed.metadata.modelIdentifier == "echo")
        #expect(try dynamic.output.value(String.self, forProperty: "title") == "Harbour")
        #expect(dynamic.metadata.tokenCount == 7)
    }

    @Test("Structured generators reject system model settings and unsupported models")
    @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
    func rejectsStructuredRequests() async {
        let context = FoundationModelInvocationContext(source: .cli)
        let plain = FoundationModelProvider(EchoLanguageModel(apiKey: secret), identifier: "plain")
        let guided = FoundationModelProvider(
            EchoLanguageModel(apiKey: secret, capabilities: LanguageModelCapabilities([.guidedGeneration])),
            identifier: "guided"
        )
        let unsupported = FoundationModelsKitError.unavailableCapability("plain does not support guided generation")

        await #expect(throws: unsupported) {
            try await FoundationModelsStructuredGenerator(provider: plain)
                .generate(Book.self, for: .init(prompt: "Hello", context: context))
        }
        await #expect(throws: unsupported) {
            try await FoundationModelsDynamicSchemaGenerator(provider: plain)
                .generate(for: .init(prompt: "Hello", schema: Book.generationSchema, context: context))
        }
        await #expect(throws: FoundationModelsKitError.self) {
            try await FoundationModelsStructuredGenerator(provider: guided)
                .generate(Book.self, for: .init(prompt: "{}", guardrails: .default, context: context))
        }
        await #expect(throws: FoundationModelsKitError.self) {
            try await FoundationModelsDynamicSchemaGenerator(provider: guided).generate(
                for: .init(
                    prompt: "{}", schema: Book.generationSchema, modelUseCase: .contentTagging, context: context
                )
            )
        }
    }

    @Test("Images are rejected when the model does not support them")
    @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
    func rejectsUnsupportedImages() async {
        let provider = FoundationModelProvider(EchoLanguageModel(apiKey: secret), identifier: "echo")
        let request = FoundationModelTextGenerationRequest(
            prompt: "Hello",
            imageAttachments: [.init(label: "photo", imageURL: URL(filePath: "/tmp/photo.png"))],
            context: .init(source: .cli)
        )

        await #expect(throws: FoundationModelsKitError.unavailableCapability("echo does not support images")) {
            try await FoundationModelsTextGenerator(provider: provider).generateText(for: request)
        }
    }

    @Test("Recordings replay only for the provider that made them")
    @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
    func recordingsAreKeyedByProvider() async throws {
        let request = FoundationModelTextGenerationRequest(prompt: "Hello", context: .init(source: .cli))
        let provider = FoundationModelProvider(EchoLanguageModel(apiKey: secret), identifier: "echo")
        let recorder = FoundationModelRecordingTextGenerator(base: FoundationModelsTextGenerator(provider: provider))
        _ = try await recorder.generateText(for: request)

        let data = try JSONEncoder().encode(await recorder.cassette())
        let cassette = try JSONDecoder().decode(FoundationModelTextGenerationCassette.self, from: data)

        #expect(cassette.records.first?.providerIdentifier == "echo")
        let replay = try FoundationModelReplayTextGenerator(cassette: cassette, providerIdentifier: "echo")
        #expect(try await replay.generateText(for: request).content == "Hello")
        for other in ["other", nil] {
            let replay = try FoundationModelReplayTextGenerator(cassette: cassette, providerIdentifier: other)
            await #expect(throws: FoundationModelReplayError.self) { try await replay.generateText(for: request) }
        }
    }

    @Test("A key held by the model stays out of descriptions, results and recordings")
    @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
    func keyNeverLeaks() async throws {
        let request = FoundationModelTextGenerationRequest(prompt: "Hello", context: .init(source: .cli))
        let provider = FoundationModelProvider(EchoLanguageModel(apiKey: secret), identifier: "echo")
        let generator = FoundationModelsTextGenerator(provider: provider)
        let recorder = FoundationModelRecordingTextGenerator(base: generator)
        let result = try await recorder.generateText(for: request)
        let failing = FoundationModelProvider(EchoLanguageModel(apiKey: secret, fails: true), identifier: "failing")
        let failingRecorder = FoundationModelRecordingTextGenerator(
            base: FoundationModelsTextGenerator(provider: failing)
        )
        await #expect(throws: (any Error).self) { try await failingRecorder.generateText(for: request) }

        var output = ""
        dump(provider, to: &output)
        dump(generator, to: &output)
        dump(recorder, to: &output)
        dump(result, to: &output)
        output += "\(provider) \(generator) \(result)"
        for cassette in [await recorder.cassette(), await failingRecorder.cassette()] {
            output += try #require(String(bytes: JSONEncoder().encode(cassette), encoding: .utf8))
        }

        #expect(output.contains("echo"))
        #expect(output.contains("failing"))
        #expect(!output.contains(secret))
    }
}

@Test("A cassette without provider names keeps its format and replays")
func cassetteWithoutProviderKeepsFormat() async throws {
    let request = FoundationModelTextGenerationRequest(prompt: "Hello", context: .init(source: .cli))
    let result = FoundationModelTextGenerationResult(content: "Recorded")
    let makeRecord = FoundationModelTextGenerationRecord.init(sequence:request:outcome:)
    let cassette = FoundationModelTextGenerationCassette(
        fingerprint: .current,
        records: [makeRecord(0, request, .success(result))]
    )
    let data = try JSONEncoder().encode(cassette)

    #expect(cassette.formatVersion == 2)
    #expect(String(bytes: data, encoding: .utf8)?.contains("providerIdentifier") == false)
    let decoded = try JSONDecoder().decode(FoundationModelTextGenerationCassette.self, from: data)
    let replay = try FoundationModelReplayTextGenerator(cassette: decoded)
    #expect(try await replay.generateText(for: request) == result)
}

@Test("Joining cassettes keeps the format that provider names need")
func joinedCassettesUseProviderFormat() {
    let request = FoundationModelTextGenerationRequest(prompt: "Hello", context: .init(source: .cli))
    let result = FoundationModelTextGenerationResult(content: "Recorded")
    let unnamed = FoundationModelTextGenerationRecord(sequence: 0, request: request, outcome: .success(result))
    let named = FoundationModelTextGenerationRecord(
        sequence: 1, request: request, outcome: .success(result), providerIdentifier: "echo"
    )

    let joined = FoundationModelTextGenerationCassette(fingerprint: .current, records: [unnamed] + [named])

    #expect(joined.formatVersion == 3)
}

@Generable
private struct Book {
    var title: String
}

@available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
private struct EchoLanguageModel: LanguageModel {
    let apiKey: String
    var fails = false
    var capabilities = LanguageModelCapabilities([])

    var executorConfiguration: Executor.Configuration { .init(apiKey: apiKey, fails: fails) }

    struct Executor: LanguageModelExecutor {
        struct Configuration: Hashable, Sendable {
            let apiKey: String
            let fails: Bool
        }

        struct Failure: Error {
            let apiKey: String
        }

        let configuration: Configuration

        nonisolated(nonsending) func respond(
            to request: LanguageModelExecutorGenerationRequest,
            model: EchoLanguageModel,
            streamingInto channel: LanguageModelExecutorGenerationChannel
        ) async throws {
            if configuration.fails { throw Failure(apiKey: configuration.apiKey) }
            let texts = request.transcript.flatMap { entry -> [Transcript.Segment] in
                switch entry {
                case .instructions(let instructions): instructions.segments
                case .prompt(let prompt): prompt.segments
                default: []
                }
            }.compactMap { segment in
                if case .text(let text) = segment { text.content } else { nil }
            }
            await channel.send(.response(action: .appendText(texts.joined(separator: "|"), tokenCount: 3)))
            await channel.send(.response(action: .updateUsage(
                input: .init(totalTokenCount: 4, cachedTokenCount: 0),
                output: .init(totalTokenCount: 3, reasoningTokenCount: 0)
            )))
        }
    }
}
#endif
