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

    engine.conversationSummaryOverride = { _ in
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
    #expect(instructionTexts(in: engine.session) == ["Answer briefly."])
  }

  @Test("Clearing from inside a state change keeps the old chat out of the new session", arguments: [
    (isTrimming: true, change: 1, promptCount: 0),
    (isTrimming: true, change: 2, promptCount: 0),
    (isTrimming: true, change: 3, promptCount: 0),
    (isTrimming: true, change: 4, promptCount: 1),
    (isTrimming: false, change: 1, promptCount: 1),
    (isTrimming: false, change: 2, promptCount: 1),
    (isTrimming: false, change: 3, promptCount: 2)
  ])
  func clearInsideStateChange(isTrimming: Bool, change: Int, promptCount: Int) async throws {
    let engine = makeEngine(enableSlidingWindow: isTrimming)
    engine.session = LanguageModelSession(
      model: .default,
      transcript: Transcript(entries: makeTurns(isTrimming ? 200 : 2))
    )
    var prompts: [String] = []
    var summaryCount = 0
    var changes = 0
    var clearedSession: LanguageModelSession?
    engine.conversationSummaryOverride = { _ in
      summaryCount += 1
      return FoundationModelConversationSummary(summary: "SECRET summary", keyTopics: [], userPreferences: [])
    }
    engine.responseOverride = { prompt, _ in
      prompts.append(prompt)
      if !isTrimming, prompts.count == 1 {
        throw LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "Test"))
      }
      return "SECRET reply"
    }
    engine.onStateChange = {
      changes += 1
      guard changes == change else { return }
      engine.clear()
      clearedSession = engine.session
    }

    await #expect(throws: CancellationError.self) { try await engine.sendMessage("SECRET question") }

    #expect(prompts.count == promptCount)
    #expect(summaryCount == (isTrimming || change == 1 ? 0 : 1))
    #expect(engine.session === clearedSession)
    #expect(!Array(engine.session.transcript).description.contains("SECRET"))
    #expect(instructionTexts(in: engine.session) == ["Answer briefly."])
    #expect(engine.currentTokenCount == 0)
    #expect(!engine.isApplyingWindow)
    #expect(!engine.isSummarizing)
  }

  @Test("Recovery splits a conversation larger than the context and carries the summary forward")
  func recoverySplitsLongConversation() async throws {
    let engine = makeEngine()
    engine.session = LanguageModelSession(model: .default, transcript: Transcript(entries: makeTurns(600)))
    var summaryPrompts: [String] = []
    var responseCount = 0
    engine.conversationSummaryOverride = { prompt in
      summaryPrompts.append(prompt)
      return FoundationModelConversationSummary(
        summary: "part \(summaryPrompts.count)", keyTopics: [], userPreferences: []
      )
    }
    engine.responseOverride = { _, _ in
      responseCount += 1
      if responseCount == 1 {
        throw LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "Test"))
      }
      return "ok"
    }

    #expect(try await engine.sendMessage("Continue") == "ok")

    #expect(summaryPrompts.count > 1)
    #expect(summaryPrompts.first?.contains("SECRET 0:") == true)
    #expect(summaryPrompts.last?.contains("SECRET 599:") == true)
    for (index, prompt) in summaryPrompts.enumerated().dropFirst() {
      #expect(prompt.contains("part \(index)"))
    }
    #expect(engine.currentSessionInstructions.contains("part \(summaryPrompts.count)"))
  }

  @Test("A model that reports no context size does not split text into tiny parts")
  func recoveryWithoutContextSizeKeepsUsefulParts() async throws {
    let engine = makeEngine()
    engine.session = LanguageModelSession(model: .default, transcript: Transcript(entries: makeTurns(200)))
    engine.summaryContextSizeOverride = 0
    var requestCount = 0
    engine.conversationSummaryOverride = { _ in
      requestCount += 1
      return FoundationModelConversationSummary(summary: "part", keyTopics: [], userPreferences: [])
    }
    var responseCount = 0
    engine.responseOverride = { _, _ in
      responseCount += 1
      if responseCount == 1 {
        throw LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "Test"))
      }
      return "ok"
    }

    #expect(try await engine.sendMessage("Continue") == "ok")
    #expect((2...8).contains(requestCount))
  }

  @Test("Recovery gives up after a few summary requests that overflow")
  func recoveryLimitsSummaryAttempts() async {
    let engine = makeEngine()
    engine.session = LanguageModelSession(model: .default, transcript: Transcript(entries: makeTurns(200)))
    var requestCount = 0
    engine.conversationSummaryOverride = { _ in
      requestCount += 1
      throw LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "Test"))
    }
    engine.responseOverride = { _, _ in
      throw LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "Test"))
    }

    await #expect(throws: (any Error).self) { try await engine.sendMessage("Continue") }
    #expect(requestCount <= 8)
  }

  @Test("A summary request that overflows is split and tried again")
  func recoverySplitsOverflowingSummary() async throws {
    let engine = makeEngine()
    engine.session = LanguageModelSession(model: .default, transcript: Transcript(entries: makeTurns(60)))
    var summarized = ""
    var responseCount = 0
    engine.conversationSummaryOverride = { prompt in
      guard prompt.count < 3_000 else {
        throw LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "Test"))
      }
      summarized += prompt
      return FoundationModelConversationSummary(summary: "part", keyTopics: [], userPreferences: [])
    }
    engine.responseOverride = { _, _ in
      responseCount += 1
      if responseCount == 1 {
        throw LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "Test"))
      }
      return "ok"
    }

    #expect(try await engine.sendMessage("Continue") == "ok")

    #expect(summarized.contains("SECRET 0:"))
    #expect(summarized.contains("SECRET 59:"))
  }

  @Test("A second recovery passes the earlier summary to the summarizer")
  func secondRecoveryKeepsEarlierSummary() async throws {
    let engine = makeEngine()
    engine.applyRecoveredConversationSummary(
      FoundationModelConversationSummary(
        summary: "The dog is named Pepper.", keyTopics: ["pets"], userPreferences: ["Short answers"]
      )
    )
    var summaryPrompt = ""
    var responseCount = 0
    engine.conversationSummaryOverride = { prompt in
      summaryPrompt = prompt
      return FoundationModelConversationSummary(summary: "Merged", keyTopics: [], userPreferences: [])
    }
    engine.responseOverride = { _, _ in
      responseCount += 1
      if responseCount == 1 {
        throw LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "Test"))
      }
      return "ok"
    }

    _ = try await engine.sendMessage("Continue")

    #expect(summaryPrompt.contains("The dog is named Pepper."))
    #expect(summaryPrompt.contains("pets"))
    #expect(summaryPrompt.contains("Short answers"))
  }

  @Test("Trimming never keeps a reply without its prompt")
  func trimmingKeepsWholeTurns() async {
    let entries = makeTurns(30)
    let transcript = Transcript(entries: entries)

    for budget in stride(from: 200, through: 1_000, by: 100) {
      let estimated = transcript.foundationModelsKitEstimatedEntriesWithinTokenBudget(budget)
      let counted = await transcript.entriesWithinTokenBudget(budget, using: .default)
      for window in [estimated, counted] {
        #expect(window == Array(entries.suffix(window.count)))
        if let first = window.first {
          guard case .prompt = first else {
            Issue.record("Window for budget \(budget) starts with a reply")
            continue
          }
        }
      }
    }
  }

  @Test("A window that removes nothing keeps the live session")
  func windowWithoutRemovalsKeepsSession() async throws {
    let engine = makeEngine(enableSlidingWindow: true, windowThreshold: 0)
    engine.session = LanguageModelSession(model: .default, transcript: Transcript(entries: makeTurns(4)))
    engine.responseOverride = { _, _ in "ok" }
    let session = engine.session

    _ = try await engine.sendMessage("Continue")

    #expect(engine.session === session)
    #expect(engine.sessionCount == 1)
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

  private func instructionTexts(in session: LanguageModelSession) -> [String] {
    session.transcript.compactMap { entry in
      guard case .instructions(let instructions) = entry else { return nil }
      return instructions.segments.compactMap { segment in
        guard case .text(let text) = segment else { return nil }
        return text.content
      }.joined()
    }
  }

  private func makeEngine(
    enableSlidingWindow: Bool = false,
    windowThreshold: Double = 0.70
  ) -> FoundationModelConversationEngine {
    FoundationModelConversationEngine(
      configuration: FoundationModelConversationConfiguration(
        baseInstructions: "Answer briefly.",
        summaryInstructions: "Summarize.",
        summaryPromptPreamble: "Summary:",
        conversationUserLabel: "User:",
        conversationAssistantLabel: "Assistant:",
        continuationNote: "Continue.",
        enableSlidingWindow: enableSlidingWindow,
        windowThreshold: windowThreshold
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
