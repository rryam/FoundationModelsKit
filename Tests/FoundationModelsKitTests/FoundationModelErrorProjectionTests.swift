import Foundation
import FoundationModels
import Testing
@testable import FoundationModelsKit

@Suite("Foundation Model Error Projection Tests")
struct FoundationModelErrorProjectionTests {
    @Test(
        "A session with tools that runs out of context reports a context overflow",
        .enabled(if: SystemLanguageModel.default.isAvailable)
    )
    func toolSessionOverflow() async {
        let session = LanguageModelSession(tools: [HarbourCodeTool()])
        let prompt = String(repeating: "boat ", count: SystemLanguageModel.default.contextSize)

        do {
            _ = try await session.respond(to: prompt)
            Issue.record("The prompt fit into the context")
        } catch {
            #expect(
                FoundationModelErrorProjection.isContextOverflow(error),
                "\(String(reflecting: type(of: error))) \((error as NSError).domain) \((error as NSError).code)"
            )
        }
    }

    @Test("Only the token limit of the private generation errors is a context overflow")
    func privateGenerationErrors() {
        let overflowCodes = [4_010_000, 4_030_000, 4_050_000, 4_060_000, 5_000_000].filter { code in
            FoundationModelErrorProjection.isContextOverflow(
                NSError(domain: "com.apple.GenerativeFunctionsFoundation.GenerativeError", code: code)
            )
        }

        #expect(overflowCodes == [4_050_000])
        #expect(!FoundationModelErrorProjection.isContextOverflow(NSError(domain: "Other", code: 4_050_000)))
    }
}

private struct HarbourCodeTool: Tool {
    let name = "harbourCode"
    let description = "Returns the harbour code."

    @Generable
    struct Arguments {
        var place: String
    }

    func call(arguments: Arguments) async throws -> String {
        "4417"
    }
}
