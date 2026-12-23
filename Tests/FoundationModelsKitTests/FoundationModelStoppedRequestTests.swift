#if compiler(>=6.4)
import Foundation
import FoundationModels
import Synchronization
import Testing
@testable import FoundationModelsKit

@Suite("Messages after a stopped request")
@MainActor
struct FoundationModelStoppedRequestTests {
  enum Stop: CaseIterable, Sendable {
    case cancelActiveResponse, taskCancellation, nextMessage
  }

  @Test("The next message works while the stopped request is still open", arguments: Stop.allCases, [true, false])
  @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
  func nextMessageAfterStop(stop: Stop, isStreaming: Bool) async throws {
    let state = LingeringState()
    defer { state.release() }
    let engine = makeEngine(state: state, transcript: finishedConversation)
    let stoppedSession = engine.session
    let entriesBefore = Array(stoppedSession.transcript)
    var observedSessions: [LanguageModelSession] = []
    engine.onStateChange = { observedSessions.append(engine.session) }

    let send = { @MainActor (prompt: String) in
      isStreaming ? try await engine.sendStreamingMessage(prompt) : try await engine.sendMessage(prompt)
    }

    let stopped = Task { @MainActor in try await send("Stop me") }
    await state.waitForRequest()
    switch stop {
    case .cancelActiveResponse: engine.cancelActiveResponse()
    case .taskCancellation: stopped.cancel()
    case .nextMessage: break
    }

    #expect(try await send("Next") == "next")
    #expect(!state.isReleased)
    #expect(state.requests.last == ["Finished", "Next"])
    #expect(engine.session !== stoppedSession)
    #expect(observedSessions.last === engine.session)
    #expect(engine.sessionCount == 2)
    #expect(Array(engine.session.transcript.prefix(3)) == entriesBefore)
    #expect(promptTexts(in: engine.session.transcript) == ["Finished", "Next"])
    state.release()
    await #expect(throws: CancellationError.self) { try await stopped.value }
    #expect(promptTexts(in: engine.session.transcript) == ["Finished", "Next"])
  }

  @Test("A request that finishes keeps its session", arguments: [true, false])
  @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
  func finishedRequestKeepsSession(isStreaming: Bool) async throws {
    let state = LingeringState(lingers: false)
    let engine = makeEngine(state: state, transcript: finishedConversation)
    let session = engine.session

    for prompt in ["One", "Two"] {
      let reply = isStreaming
        ? try await engine.sendStreamingMessage(prompt)
        : try await engine.sendMessage(prompt)
      #expect(reply == "next")
      engine.cancelActiveResponse()
    }

    #expect(engine.session === session)
    #expect(engine.sessionCount == 1)
    #expect(state.requests.last == ["Finished", "One", "Two"])
  }

  private var finishedConversation: Transcript {
    Transcript(entries: [
      .instructions(.init(segments: [.text(.init(content: "Help."))], toolDefinitions: [])),
      .prompt(.init(segments: [.text(.init(content: "Finished"))])),
      .response(.init(assetIDs: [], segments: [.text(.init(content: "Done"))]))
    ])
  }

  @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
  private func makeEngine(state: LingeringState, transcript: Transcript) -> FoundationModelConversationEngine {
    let engine = FoundationModelConversationEngine(
      configuration: FoundationModelConversationConfiguration(
        baseInstructions: "Help.",
        summaryInstructions: "Summarize.",
        summaryPromptPreamble: "Summary:",
        conversationUserLabel: "User:",
        conversationAssistantLabel: "Assistant:",
        continuationNote: "Continue.",
        enableSlidingWindow: false
      )
    )
    let makeSession = { (transcript: Transcript) in
      LanguageModelSession(model: LingeringModel(state: state), transcript: transcript)
    }
    engine.continuedSessionOverride = makeSession
    engine.session = makeSession(transcript)
    return engine
  }
}

private func promptTexts(in transcript: Transcript) -> [String] {
  transcript.compactMap { entry in
    guard case .prompt(let prompt) = entry else { return nil }
    return prompt.segments.compactMap { segment in
      guard case .text(let text) = segment else { return nil }
      return text.content
    }.joined()
  }
}

private final class LingeringState: Sendable {
  private let storage: Mutex<(requests: [[String]], isReleased: Bool)> = Mutex(([], false))
  private let started = AsyncStream<Void>.makeStream()
  private let released = AsyncStream<Void>.makeStream()
  private let lingers: Bool

  init(lingers: Bool = true) {
    self.lingers = lingers
  }

  var requests: [[String]] { storage.withLock { $0.requests } }
  var isReleased: Bool { storage.withLock { $0.isReleased } }

  /// Returns true for the request that should stay open.
  func begin(_ transcript: Transcript) -> Bool {
    let count = storage.withLock { state in
      state.requests.append(promptTexts(in: transcript))
      return state.requests.count
    }
    started.continuation.yield()
    return lingers && count == 1
  }

  func waitForRequest() async {
    for await _ in started.stream { return }
  }

  func release() {
    storage.withLock { $0.isReleased = true }
    released.continuation.finish()
  }

  func linger() async {
    let stream = released.stream
    await Task { for await _ in stream {} }.value
  }
}

/// Its first request ignores cancellation and stays open until the test releases it.
@available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
private struct LingeringModel: LanguageModel {
  typealias Executor = LingeringExecutor
  let state: LingeringState
  let capabilities = LanguageModelCapabilities([.guidedGeneration])
  var executorConfiguration: LingeringExecutor.Configuration { .init(state: state) }
}

@available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
private struct LingeringExecutor: LanguageModelExecutor {
  typealias Model = LingeringModel

  struct Configuration: Hashable, Sendable {
    let state: LingeringState

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.state === rhs.state }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(state)) }
  }

  let state: LingeringState

  init(configuration: Configuration) throws {
    state = configuration.state
  }

  nonisolated(nonsending) func respond(
    to request: LanguageModelExecutorGenerationRequest,
    model: LingeringModel,
    streamingInto channel: LanguageModelExecutorGenerationChannel
  ) async throws {
    guard state.begin(request.transcript) else {
      await channel.send(.response(action: .appendText("next", tokenCount: 1)))
      return
    }
    await state.linger()
    throw CancellationError()
  }
}
#endif
