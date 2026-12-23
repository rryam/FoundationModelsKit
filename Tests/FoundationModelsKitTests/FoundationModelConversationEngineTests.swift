import Foundation
import FoundationModels
import Testing
@testable import FoundationModelsKit

@Suite("Foundation Model Conversation Engine Tests")
@MainActor
struct FoundationModelConversationEngineTests {
  @Test("Clearing at any point of a send keeps the old chat out of the new session", arguments: ClearPoint.allCases)
  func clearKeepsOldChatOut(point: ClearPoint) async throws {
    let engine = makeEngine(enableSlidingWindow: point == .duringTrimming)
    engine.session = LanguageModelSession(
      model: .default,
      transcript: Transcript(entries: makeTurns(point == .duringTrimming ? 200 : 2))
    )
    var clearedSession: LanguageModelSession?
    var prompts: [String] = []
    var partials: [String] = []
    let clear = { @MainActor in
      engine.clear()
      clearedSession = engine.session
    }

    engine.conversationSummaryOverride = {
      if point == .duringSummary { clear() }
      return FoundationModelConversationSummary(summary: "SECRET summary", keyTopics: [], userPreferences: [])
    }
    engine.responseOverride = { prompt, _ in
      prompts.append(prompt)
      if point == .duringFirstResponse || (point == .duringRetry && prompts.count == 2) { clear() }
      if point != .duringTrimming, prompts.count == 1 {
        throw LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "Test"))
      }
      if point == .afterRetryResponse { Task { @MainActor in clear() } }
      return "SECRET reply"
    }
    if point == .duringTrimming {
      engine.onStateChange = {
        guard engine.isApplyingWindow, clearedSession == nil else { return }
        clearedSession = engine.session
        Task { @MainActor in clear() }
      }
    }

    let result = await Task { @MainActor in
      try await engine.sendStreamingMessage("SECRET question") { partials.append($0) }
    }.result
    if point == .afterRecovery { clear() }

    if point == .afterRecovery {
      #expect(try result.get() == "SECRET reply")
    } else {
      #expect(throws: CancellationError.self) { try result.get() }
      #expect(partials.isEmpty || point == .afterRetryResponse)
    }
    #expect(prompts.count == point.expectedPromptCount)
    #expect(engine.session === clearedSession)
    #expect(engine.currentTokenCount == 0)
    #expect(engine.sessionCount == 1)
    #expect(!engine.isApplyingWindow)
    #expect(!engine.isSummarizing)

    engine.responseOverride = { _, _ in "New reply" }
    #expect(try await engine.sendMessage("New question") == "New reply")
    #expect(!Array(engine.session.transcript).description.contains("SECRET"))
    let instructions = Array(engine.session.transcript).compactMap { entry -> String? in
      guard case .instructions = entry else { return nil }
      return entry.textContentJoined()
    }
    #expect(instructions == ["Answer briefly."])
  }

  enum ClearPoint: CaseIterable, Sendable {
    case duringTrimming, duringFirstResponse, duringSummary, duringRetry, afterRetryResponse, afterRecovery

    var expectedPromptCount: Int {
      switch self {
      case .duringTrimming: 0
      case .duringFirstResponse, .duringSummary: 1
      case .duringRetry, .afterRetryResponse, .afterRecovery: 2
      }
    }
  }

  private func makeEngine(enableSlidingWindow: Bool) -> FoundationModelConversationEngine {
    FoundationModelConversationEngine(
      configuration: FoundationModelConversationConfiguration(
        baseInstructions: "Answer briefly.",
        summaryInstructions: "Summarize.",
        summaryPromptPreamble: "Summary:",
        conversationUserLabel: "User:",
        conversationAssistantLabel: "Assistant:",
        continuationNote: "Continue.",
        enableSlidingWindow: enableSlidingWindow
      )
    )
  }

  private func makeTurns(_ count: Int) -> [Transcript.Entry] {
    (0..<count).flatMap { index in
      [
        Transcript.Entry.prompt(.init(segments: [
          .text(.init(content: "SECRET \(index): The harbour town kept its records in a stone office near the pier."))
        ])),
        .response(.init(assetIDs: [], segments: [
          .text(.init(content: "Noted \(index). The clerk copied every name into a second book."))
        ]))
      ]
    }
  }
}
