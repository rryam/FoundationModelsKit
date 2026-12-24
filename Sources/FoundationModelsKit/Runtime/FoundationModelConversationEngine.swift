import Foundation
import FoundationModels

@MainActor
public final class FoundationModelConversationEngine {
    public var onStateChange: (@MainActor () -> Void)?
    public internal(set) var session: LanguageModelSession
    public private(set) var sessionCount: Int = 1
    public private(set) var currentTokenCount: Int = 0
    public private(set) var currentTokenUsage: ModelTokenUsage?
    public private(set) var maxContextSize: Int
    public private(set) var isSummarizing: Bool = false
    public private(set) var isApplyingWindow: Bool = false
    public var modelRuntime: FoundationModelRuntime {
        configuration.modelRuntime
    }
    public var reasoningLevel: FoundationModelReasoningLevel {
        configuration.reasoningLevel
    }
    public var guardrails: FoundationModelGuardrails {
        configuration.guardrails
    }
    var currentSessionInstructions: String {
        sessionInstructions
    }
    var effectiveTargetWindowSize: Int {
        max(1, min(configuration.targetWindowSize, maxContextSize))
    }
    private var configuration: FoundationModelConversationConfiguration
    private var model: SystemLanguageModel
    private var sessionInstructions: String
    private var recoveredSummary: FoundationModelConversationSummary?
    private let adapterURL: URL?
    private var cancelActiveTask: (() -> Void)?
    private var activeTaskID: UUID?
    private var runningRequest: (session: LanguageModelSession, transcriptBefore: Transcript)?
    /// The prompt, tool calls and tool results of the last request, if it failed after a tool had returned.
    private var failedToolTurn = FinishedToolTurn()
    let toolRuns = FoundationModelToolRunTracker()
    /// Changes when the conversation is reset or a message is stopped, which ends messages still being sent.
    private var sessionResetID = UUID()
    private var conversationID = UUID()
    /// The recovery that `isSummarizing` stands for. A newer message can take it over.
    private var summarizingOwner: UUID?
    #if DEBUG
    var conversationSummaryOverride: ((String) async throws -> FoundationModelConversationSummary)?
    var summaryContextSizeOverride: Int?
    var continuedSessionOverride: ((Transcript) -> LanguageModelSession)?
    var responseOverride: ((String, FoundationModelGenerationOptions?) async throws -> String)?
    #endif

    public convenience init(configuration: FoundationModelConversationConfiguration) {
        self.init(
            configuration: configuration,
            model: SystemLanguageModel(
                useCase: configuration.modelUseCase.foundationModelsValue,
                guardrails: configuration.guardrails.foundationModelsValue
            ),
            adapterURL: nil
        )
    }

    public convenience init(
        configuration: FoundationModelConversationConfiguration,
        adapterURL: URL
    ) throws {
        guard configuration.modelRuntime == .onDevice else {
            throw FoundationModelsKitError.invalidRequest(
                "Foundation Models adapters only support the on-device runtime."
            )
        }
        guard configuration.reasoningLevel == .none else {
            throw FoundationModelsKitError.invalidRequest(
                "Foundation Models adapters do not support Private Cloud Compute reasoning levels."
            )
        }
        self.init(
            configuration: configuration,
            model: try FoundationModelsModelFactory.makeModel(
                guardrails: configuration.guardrails,
                adapterURL: adapterURL
            ),
            adapterURL: adapterURL
        )
    }

    init(
        configuration: FoundationModelConversationConfiguration,
        model: SystemLanguageModel,
        adapterURL: URL?
    ) {
        var configuration = configuration
        configuration.modelRuntime = FoundationModelSessionFactory.resolvedRuntime(configuration.modelRuntime)
        configuration.tools = toolRuns.trackingBeforeOS27(configuration.tools)
        self.configuration = configuration
        self.model = model
        self.sessionInstructions = configuration.baseInstructions
        self.adapterURL = adapterURL
        self.maxContextSize = configuration.defaultMaxContextSize
        self.session = FoundationModelSessionFactory.makeSession(
            runtime: configuration.modelRuntime,
            model: model,
            tools: configuration.tools,
            instructions: sessionInstructions
        )
    }

    public func setMaxContextSize(_ value: Int) {
        guard value > 0 else { return }
        maxContextSize = value
        notifyStateChange()
    }
    public func setReasoningLevel(_ level: FoundationModelReasoningLevel) {
        guard adapterURL == nil else { return }
        guard configuration.reasoningLevel != level else { return }
        configuration.reasoningLevel = level
        notifyStateChange()
    }

    public func rebuild(
        baseInstructions: String? = nil,
        modelRuntime: FoundationModelRuntime? = nil,
        reasoningLevel: FoundationModelReasoningLevel? = nil,
        guardrails: FoundationModelGuardrails? = nil,
        tools: [any Tool]? = nil
    ) {
        if let baseInstructions {
            configuration.baseInstructions = baseInstructions
            sessionInstructions = baseInstructions
            recoveredSummary = nil
        }
        if let modelRuntime, adapterURL == nil {
            configuration.modelRuntime = FoundationModelSessionFactory.resolvedRuntime(modelRuntime)
        }
        if let reasoningLevel, adapterURL == nil {
            configuration.reasoningLevel = reasoningLevel
        }
        if let guardrails, adapterURL == nil {
            configuration.guardrails = guardrails
        }
        if let tools {
            configuration.tools = toolRuns.trackingBeforeOS27(tools)
        }
        if adapterURL != nil {
            configuration.modelRuntime = .onDevice
            configuration.reasoningLevel = .none
            configuration.guardrails = .default
        }

        if adapterURL == nil {
            model = SystemLanguageModel(
                useCase: configuration.modelUseCase.foundationModelsValue,
                guardrails: configuration.guardrails.foundationModelsValue
            )
        }
        resetSession()
    }

    /// Starts an empty conversation from the base instructions. Nothing from the previous
    /// conversation carries over, including a summary recovered after a context overflow, and a
    /// message still being sent throws `CancellationError`.
    public func clear() {
        sessionInstructions = configuration.baseInstructions
        recoveredSummary = nil
        resetSession()
    }
    /// Stops the message being sent, also while the conversation is being trimmed or summarized.
    /// The message throws `CancellationError`, and its answer isn't delivered later. A reply that is
    /// already complete is still returned. A stop at the very moment it completes can also throw. The
    /// reply is then either gone or already in the conversation, so check `session.transcript`.
    /// After a finished summary the conversation stays summarized and the stopped message isn't in it,
    /// so send that message again. Stopping a running request replaces `session` with a new one that
    /// holds the conversation up to the stopped message. If a tool has already returned, the message, its
    /// tool calls and their results stay in the conversation, so that finished work isn't done twice.
    public func cancelActiveResponse() {
        let wasPreparing = isSummarizing || isApplyingWindow
        stopActiveMessage()
        if leaveStoppedRequest() || wasPreparing {
            notifyStateChange()
        }
    }

    func applyRecoveredConversationSummary(_ summary: FoundationModelConversationSummary) {
        let contextInstructions = FoundationModelConversationContextBuilder.contextInstructions(
            baseInstructions: configuration.baseInstructions,
            summary: summary,
            continuationNote: configuration.continuationNote
        )
        sessionInstructions = contextInstructions
        recoveredSummary = summary

        session = FoundationModelSessionFactory.makeSession(
            runtime: configuration.modelRuntime,
            model: model,
            tools: configuration.tools,
            instructions: sessionInstructions
        )
        sessionCount += 1
        currentTokenCount = 0
        currentTokenUsage = nil
        notifyStateChange()
    }

    func slidingWindowTranscript(from entries: [Transcript.Entry]) -> Transcript {
        let trimmedInstructions = sessionInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInstructions.isEmpty else {
            return Transcript(entries: entries)
        }

        let nonInstructionEntries = entries.filter { entry in
            if case .instructions = entry {
                return false
            }
            return true
        }
        let instructionEntry = Transcript.Entry.instructions(
            Transcript.Instructions(
                segments: [.text(Transcript.TextSegment(content: trimmedInstructions))],
                toolDefinitions: []
            )
        )
        return Transcript(entries: [instructionEntry] + nonInstructionEntries)
    }

    func slidingWindowEntries(from transcript: Transcript) async -> [Transcript.Entry] {
        let budgetedTranscript = slidingWindowTranscript(from: Array(transcript))
        return await budgetedTranscript.entriesWithinTokenBudget(
            effectiveTargetWindowSize,
            using: model
        )
    }

    public func prewarm(promptPrefix: Prompt? = nil) {
        if let promptPrefix {
            session.prewarm(promptPrefix: promptPrefix)
        } else {
            session.prewarm()
        }
    }
    public func prewarm(withPromptPrefix promptPrefix: String?) {
        let trimmedPrefix = promptPrefix?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let trimmedPrefix, !trimmedPrefix.isEmpty {
            session.prewarm(promptPrefix: Prompt(trimmedPrefix))
        } else {
            session.prewarm()
        }
    }

    public func sendStreamingMessage(
        _ content: String,
        generationOptions: FoundationModelGenerationOptions? = nil,
        onPartialResponse: (@MainActor @Sendable (String) -> Void)? = nil
    ) async throws -> String {
        let prompt = try validatedPrompt(from: content)
        let resetID = sessionResetID
        do {
            try await applySlidingWindowIfNeeded(resetID: resetID)

            let response = try await streamResponse(
                to: prompt,
                generationOptions: generationOptions,
                onPartialResponse: onPartialResponse
            )
            return try await finishTurn(with: response, resetID: resetID)
        } catch where FoundationModelErrorProjection.isContextOverflow(error) {
            return try await recoverFromContextOverflow(
                error,
                userMessage: prompt,
                resetID: resetID,
                generationOptions: generationOptions,
                responseMode: .streaming,
                onPartialResponse: onPartialResponse
            )
        }
    }

    public func sendMessage(
        _ content: String,
        generationOptions: FoundationModelGenerationOptions? = nil
    ) async throws -> String {
        let prompt = try validatedPrompt(from: content)
        let resetID = sessionResetID
        do {
            try await applySlidingWindowIfNeeded(resetID: resetID)

            let response = try await oneShotResponse(
                to: prompt,
                generationOptions: generationOptions
            )
            return try await finishTurn(with: response, resetID: resetID)
        } catch where FoundationModelErrorProjection.isContextOverflow(error) {
            return try await recoverFromContextOverflow(
                error,
                userMessage: prompt,
                resetID: resetID,
                generationOptions: generationOptions,
                responseMode: .oneShot,
                onPartialResponse: nil
            )
        }
    }
}

private struct FinishedToolTurn {
    var entries: [Transcript.Entry] = []
    var isShortened = false
}

private extension FoundationModelConversationEngine {
    enum ResponseMode {
        case streaming
        case oneShot
    }

    func validatedPrompt(from content: String) throws -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FoundationModelsKitError.invalidRequest("Missing prompt")
        }
        return trimmed
    }
    func stopActiveMessage() {
        sessionResetID = UUID()
        isSummarizing = false
        summarizingOwner = nil
        isApplyingWindow = false
        cancelActiveTask?()
        cancelActiveTask = nil
        activeTaskID = nil
    }

    /// Runs one model request that `cancelActiveResponse()` can cancel. A newer request replaces it.
    func runActiveTask<Success: Sendable>(
        _ operation: @escaping @MainActor () async throws -> Success
    ) async throws -> Success {
        cancelActiveTask?()
        if leaveStoppedRequest() {
            let resetID = sessionResetID
            notifyStateChange()
            try checkNotReset(since: resetID)
        }
        let task = Task<Success, Error> { @MainActor in
            do {
                try Task.checkCancellation()
                let result = try await operation()
                try Task.checkCancellation()
                return result
            } catch {
                try Task.checkCancellation()
                throw error
            }
        }

        let taskID = UUID()
        cancelActiveTask = { task.cancel() }
        activeTaskID = taskID
        defer {
            if activeTaskID == taskID {
                cancelActiveTask = nil
                activeTaskID = nil
            }
        }
        return try await task.valuePropagatingCancellation()
    }

    /// Runs a request on the current session, and leaves that session if the request is stopped.
    func runRequest(_ request: () async throws -> String) async throws -> String {
        let requestSession = session
        let transcriptBefore = requestSession.transcript
        runningRequest = (requestSession, transcriptBefore)
        failedToolTurn = FinishedToolTurn()
        toolRuns.setHasRunTool(false)
        #if compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
            requestSession.transcriptErrorHandlingPolicy = .preserveTranscript
        }
        #endif
        defer {
            #if compiler(>=6.4)
            if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
                requestSession.transcriptErrorHandlingPolicy = nil
            }
            #endif
            if runningRequest?.session === requestSession {
                if !Task.isCancelled {
                    runningRequest = nil
                } else if leaveStoppedRequest() {
                    notifyStateChange()
                }
            }
        }
        do {
            return try await request()
        } catch where !Task.isCancelled
            && FoundationModelErrorProjection.project(error)?.category != .concurrentRequests {
            failedToolTurn = finishedToolTurn(in: requestSession, after: transcriptBefore)
            let keepsTurn = FoundationModelErrorProjection.isContextOverflow(error)
            #if compiler(>=6.4)
            if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
                requestSession.transcript = transcriptBefore
                if keepsTurn { append(failedToolTurn.entries, to: requestSession) }
            }
            #endif
            throw error
        }
    }

    /// Continues on a new session, because a stopped request can keep the old one busy. The next request
    /// on it then fails or loses its turn, on some OS versions even when `isResponding` is false.
    func leaveStoppedRequest() -> Bool {
        guard let request = runningRequest else { return false }
        runningRequest = nil
        guard request.session === session else { return false }
        let toolTurn = finishedToolTurn(in: request.session, after: request.transcriptBefore)
        session = makeSession(continuing: Transcript(entries: Array(request.transcriptBefore) + toolTurn.entries))
        sessionCount += 1
        return true
    }

    func makeSession(continuing transcript: Transcript) -> LanguageModelSession {
        #if DEBUG
        if let continuedSessionOverride { return continuedSessionOverride(transcript) }
        #endif
        return FoundationModelSessionFactory.makeSession(
            runtime: configuration.modelRuntime,
            model: model,
            tools: configuration.tools,
            transcript: transcript
        )
    }

    func resetSession() {
        stopActiveMessage()
        runningRequest = nil
        conversationID = UUID()
        sessionCount = 1
        currentTokenCount = 0
        currentTokenUsage = nil
        session = FoundationModelSessionFactory.makeSession(
            runtime: configuration.modelRuntime,
            model: model,
            tools: configuration.tools,
            instructions: sessionInstructions
        )
        notifyStateChange()
    }

    func shouldApplyWindow() async -> Bool {
        guard configuration.enableSlidingWindow, configuration.tools.isEmpty, configuration.modelRuntime == .onDevice else {
            return false
        }

        return await session.transcript.isApproachingLimit(
            threshold: configuration.windowThreshold,
            maxTokens: maxContextSize,
            using: model
        )
    }

    func applySlidingWindowIfNeeded(resetID: UUID) async throws {
        let needsWindow = await shouldApplyWindow()
        try checkNotReset(since: resetID)
        guard needsWindow else { return }

        isApplyingWindow = true
        notifyStateChange()

        let currentEntries = Array(slidingWindowTranscript(from: Array(session.transcript)))
        let windowEntries = await slidingWindowEntries(from: session.transcript)
        try checkNotReset(since: resetID)

        if windowEntries.count < currentEntries.count {
            session = LanguageModelSession(
                model: model,
                transcript: slidingWindowTranscript(from: windowEntries)
            )
            sessionCount += 1
            await updateTokenCount(usageSource: .context)
            try checkNotReset(since: resetID)
        }

        isApplyingWindow = false
        notifyStateChange()
        try checkNotReset(since: resetID)
    }

    func checkNotReset(since resetID: UUID) throws {
        guard sessionResetID == resetID else { throw CancellationError() }
    }

    func updateTokenCount(usageSource: FoundationModelConversationTokenUsageSource = .accumulatedSession) async {
        let session = session
        let snapshot = await foundationModelConversationTokenSnapshot(
            session: session,
            model: model,
            runtime: configuration.modelRuntime,
            usageSource: usageSource
        )
        guard session === self.session else { return }
        currentTokenCount = snapshot.legacyTokenCount
        currentTokenUsage = snapshot.usage
        notifyStateChange()
    }

    func streamResponse(
        to prompt: String,
        generationOptions: FoundationModelGenerationOptions?,
        onPartialResponse: (@MainActor @Sendable (String) -> Void)?
    ) async throws -> String {
        try await runActiveTask { [weak self] in
            guard let self else {
                throw CancellationError()
            }
            let transcriptCountBeforeResponse = self.session.transcript.count
            let latest = try await self.runRequest {
                try await self.performStreamingResponse(
                    to: prompt,
                    generationOptions: generationOptions,
                    onPartialResponse: onPartialResponse
                )
            }
            return latest.isEmpty
                ? self.session.transcript.latestResponseText(after: transcriptCountBeforeResponse)
                : latest
        }
    }

    func performStreamingResponse(
        to prompt: String,
        generationOptions: FoundationModelGenerationOptions?,
        onPartialResponse: (@MainActor @Sendable (String) -> Void)?
    ) async throws -> String {
        #if DEBUG
        if let responseOverride {
            let response = try await responseOverride(prompt, generationOptions)
            try Task.checkCancellation()
            onPartialResponse?(response)
            return response
        }
        #endif

        if let generationOptions {
            return try await streamWithGenerationOptions(
                prompt: prompt,
                generationOptions: generationOptions,
                onPartialResponse: onPartialResponse
            )
        }

        return try await streamWithoutGenerationOptions(
            prompt: prompt,
            onPartialResponse: onPartialResponse
        )
    }

    func oneShotResponse(
        to prompt: String,
        generationOptions: FoundationModelGenerationOptions?
    ) async throws -> String {
        try await runActiveTask { [weak self] in
            guard let self else {
                throw CancellationError()
            }
            return try await self.runRequest {
                try await self.respond(to: prompt, generationOptions: generationOptions)
            }
        }
    }

    func streamWithGenerationOptions(
        prompt: String,
        generationOptions: FoundationModelGenerationOptions,
        onPartialResponse: (@MainActor @Sendable (String) -> Void)?
    ) async throws -> String {
        var latest = ""
        #if compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *),
           let contextOptions = contextOptions() {
            for try await snapshot in session.streamResponse(
                to: Prompt(prompt),
                options: generationOptions.foundationModelsValue,
                contextOptions: contextOptions
            ) {
                try Task.checkCancellation()
                latest = snapshot.content
                onPartialResponse?(snapshot.content)
            }
            return latest
        }
        #endif

        for try await snapshot in session.streamResponse(
            to: Prompt(prompt),
            options: generationOptions.foundationModelsValue
        ) {
            try Task.checkCancellation()
            latest = snapshot.content
            onPartialResponse?(snapshot.content)
        }
        return latest
    }

    func streamWithoutGenerationOptions(
        prompt: String,
        onPartialResponse: (@MainActor @Sendable (String) -> Void)?
    ) async throws -> String {
        var latest = ""
        #if compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *),
           let contextOptions = contextOptions() {
            for try await snapshot in session.streamResponse(
                to: Prompt(prompt),
                contextOptions: contextOptions
            ) {
                try Task.checkCancellation()
                latest = snapshot.content
                onPartialResponse?(snapshot.content)
            }
            return latest
        }
        #endif

        for try await snapshot in session.streamResponse(to: Prompt(prompt)) {
            try Task.checkCancellation()
            latest = snapshot.content
            onPartialResponse?(snapshot.content)
        }
        return latest
    }

    func respond(
        to prompt: String,
        generationOptions: FoundationModelGenerationOptions?
    ) async throws -> String {
        #if DEBUG
        if let responseOverride {
            return try await responseOverride(prompt, generationOptions)
        }
        #endif

        if let generationOptions {
            #if compiler(>=6.4)
            if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
                if let contextOptions = contextOptions() {
                    return try await session.respond(
                        to: Prompt(prompt),
                        options: generationOptions.foundationModelsValue,
                        contextOptions: contextOptions
                    ).content
                }

                return try await session.respond(
                    to: Prompt(prompt),
                    options: generationOptions.foundationModelsValue
                ).content
            }
            #endif

            return try await session.respond(
                to: Prompt(prompt),
                options: generationOptions.foundationModelsValue
            ).content
        }

        #if compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
            if let contextOptions = contextOptions() {
                return try await session.respond(
                    to: Prompt(prompt),
                    contextOptions: contextOptions
                ).content
            }

            return try await session.respond(
                to: Prompt(prompt)
            ).content
        }
        #endif

        return try await session.respond(to: Prompt(prompt)).content
    }

    func recoverFromContextOverflow(
        _ overflow: any Error,
        userMessage: String,
        resetID: UUID,
        generationOptions: FoundationModelGenerationOptions?,
        responseMode: ResponseMode,
        onPartialResponse: (@MainActor @Sendable (String) -> Void)?
    ) async throws -> String {
        try checkNotReset(since: resetID)
        let toolTurn = failedToolTurn
        let toolsRan = toolRuns.hasRunTool || !toolTurn.entries.isEmpty
        let unansweredTurn = unansweredToolTurn(in: session)
        let owner = UUID()
        summarizingOwner = owner
        isSummarizing = true
        notifyStateChange()

        defer {
            if sessionResetID == resetID, summarizingOwner == owner, isSummarizing {
                isSummarizing = false
                notifyStateChange()
            }
        }
        try checkNotReset(since: resetID)

        do {
            let summary = try await runActiveTask { [weak self] in
                guard let self else {
                    throw CancellationError()
                }
                return try await self.generateConversationSummary(resetID: resetID)
            }
            try checkNotReset(since: resetID)
            applyRecoveredConversationSummary(summary)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try checkNotReset(since: resetID)
            createFreshSessionAfterOverflow()
            append(unansweredTurn, to: session)
            try checkNotReset(since: resetID)

            if let overflowResetMessage = trimmedOverflowResetMessage() {
                onPartialResponse?(overflowResetMessage)
                return overflowResetMessage
            }

            throw error
        }

        try checkNotReset(since: resetID)
        append(unansweredTurn, to: session)
        var userMessage = userMessage
        var generationOptions = generationOptions
        if toolsRan {
            // The tools must not run a second time, because they can have side effects.
            guard let answerOnly = try? (generationOptions ?? .init()).disallowingTools(),
                  !toolTurn.entries.isEmpty else { throw overflow }
            generationOptions = answerOnly
            userMessage = "Answer my last message from the tool results."
            if toolTurn.isShortened {
                userMessage += " They were too long, so only the first part is shown. "
                    + "Say that your answer covers only that part, and do not give totals."
            }
        }
        let retrySession = session
        let retryPromptIndex = retrySession.transcript.count
        let response: String
        switch responseMode {
        case .streaming:
            response = try await streamResponse(
                to: userMessage,
                generationOptions: generationOptions,
                onPartialResponse: onPartialResponse
            )
        case .oneShot:
            response = try await oneShotResponse(to: userMessage, generationOptions: generationOptions)
        }

        if toolsRan { removeEntry(at: retryPromptIndex, from: retrySession) }
        try checkNotReset(since: resetID)
        let conversation = conversationID
        let answer = try await finishTurn(with: response, resetID: resetID)
        if sessionResetID == resetID, summarizingOwner == owner {
            isSummarizing = false
            notifyStateChange()
        }
        guard conversationID == conversation else { throw CancellationError() }
        return answer
    }

    /// The prompt, tool calls and tool results since `transcript`. Empty if no tool has returned.
    /// Long tool results are shortened to fit.
    func finishedToolTurn(in session: LanguageModelSession, after transcript: Transcript) -> FinishedToolTurn {
        let entries = Array(session.transcript.dropFirst(transcript.count))
        let outputCount = entries.count { if case .toolOutput = $0 { true } else { false } }
        guard outputCount > 0,
              let end = entries.lastIndex(where: { if case .toolOutput = $0 { true } else { false } }) else {
            return FinishedToolTurn()
        }
        let limit = max(summaryContextSize, 4_096) / 2 / outputCount
        var turn = FinishedToolTurn()
        turn.entries = entries[...end].map { entry in
            guard case .toolOutput(let output) = entry,
                  let text = output.segments.textAndJSON(), text.count > limit else { return entry }
            turn.isShortened = true
            let shortened = text.prefix(limit) + "… [The rest of this result is missing.]"
            let segment = Transcript.Segment.text(.init(content: String(shortened)))
            return .toolOutput(.init(id: output.id, toolName: output.toolName, segments: [segment]))
        }
        return turn
    }

    /// The last turn, if the conversation ends with tool results that have no answer yet.
    func unansweredToolTurn(in session: LanguageModelSession) -> [Transcript.Entry] {
        let entries = Array(session.transcript)
        guard case .toolOutput? = entries.last,
              let start = entries.lastIndex(where: { if case .prompt = $0 { true } else { false } }) else { return [] }
        return Array(entries[start...])
    }

    func append(_ entries: [Transcript.Entry], to session: LanguageModelSession) {
        #if compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *), !entries.isEmpty {
            session.transcript = Transcript(entries: Array(session.transcript) + entries)
        }
        #endif
    }

    func removeEntry(at index: Int, from session: LanguageModelSession) {
        #if compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
            var entries = Array(session.transcript)
            guard entries.indices.contains(index) else { return }
            entries.remove(at: index)
            session.transcript = Transcript(entries: entries)
        }
        #endif
    }

    func finishTurn(with response: String, resetID: UUID) async throws -> String {
        try checkNotReset(since: resetID)
        let conversation = conversationID
        await updateTokenCount()
        guard conversationID == conversation else { throw CancellationError() }
        return response
    }

    func generateConversationSummary(resetID: UUID) async throws -> FoundationModelConversationSummary {
        let entries = Array(session.transcript).filter { entry in
            if case .instructions = entry { return false }
            return true
        }
        var summary = recoveredSummary
        var parts = await summaryParts(of: entries.isEmpty ? [""] : entries.map(conversationText))
        try checkNotReset(since: resetID)

        var remainingSplits = parts.count + 3
        while let part = parts.first {
            do {
                summary = try await summarize(part, continuing: summary)
                parts.removeFirst()
            } catch where FoundationModelErrorProjection.isContextOverflow(error)
                && remainingSplits > 0
                && part.count > minimumSummaryPartLength {
                remainingSplits -= 1
                let middle = part.index(part.startIndex, offsetBy: part.count / 2)
                parts.replaceSubrange(0...0, with: [String(part[..<middle]), String(part[middle...])])
            }
            try checkNotReset(since: resetID)
        }

        guard let summary else { throw CancellationError() }
        return summary
    }

    func conversationText(for entry: Transcript.Entry) -> String {
        FoundationModelConversationContextBuilder.conversationText(
            from: Transcript(entries: [entry]),
            userLabel: configuration.conversationUserLabel,
            assistantLabel: configuration.conversationAssistantLabel
        )
    }

    var minimumSummaryPartLength: Int { 1_000 }

    /// The model reports a size of 0 when it isn't available on this device.
    var summaryContextSize: Int {
        #if DEBUG
        if let summaryContextSizeOverride { return summaryContextSizeOverride }
        #endif
        return model.contextSize
    }

    /// Splits conversation text into parts that usually leave room for the instructions and the summary.
    /// A part that still overflows is halved when it is summarized.
    func summaryParts(of texts: [String]) async -> [String] {
        let texts = texts.filter { !$0.isEmpty }
        let joined = texts.joined(separator: "\n\n")
        let contextSize = max(summaryContextSize, 4_096)
        let budget = contextSize - min(contextSize / 2, 2_048)
        let tokenCount = await model.tokenUsage(for: Prompt(joined), estimatedFrom: joined).totalTokenCount
        guard tokenCount > budget, joined.count > minimumSummaryPartLength else { return [joined] }

        let halves: ([String], [String])
        if texts.count > 1 {
            let middle = texts.count / 2
            halves = (Array(texts[..<middle]), Array(texts[middle...]))
        } else {
            let middle = joined.index(joined.startIndex, offsetBy: joined.count / 2)
            halves = ([String(joined[..<middle])], [String(joined[middle...])])
        }
        return await summaryParts(of: halves.0) + summaryParts(of: halves.1)
    }

    func summarize(
        _ conversationText: String,
        continuing earlierSummary: FoundationModelConversationSummary?
    ) async throws -> FoundationModelConversationSummary {
        try Task.checkCancellation()
        let earlierContext = earlierSummary.map(FoundationModelConversationContextBuilder.summaryText)
        let summaryPrompt = [configuration.summaryPromptPreamble, earlierContext, conversationText]
            .compactMap { $0 }
            .joined(separator: "\n\n")

        #if DEBUG
        if let conversationSummaryOverride {
            return try await conversationSummaryOverride(summaryPrompt)
        }
        #endif

        let summarySession = FoundationModelSessionFactory.makeSession(
            runtime: .onDevice,
            model: model,
            tools: [],
            instructions: configuration.summaryInstructions
        )
        return try await summarySession.respond(
            to: Prompt(summaryPrompt),
            generating: FoundationModelConversationSummary.self
        ).content
    }

    func createFreshSessionAfterOverflow() {
        sessionInstructions = configuration.baseInstructions
        recoveredSummary = nil
        session = FoundationModelSessionFactory.makeSession(
            runtime: configuration.modelRuntime,
            model: model,
            tools: configuration.tools,
            instructions: sessionInstructions
        )
        sessionCount += 1
        currentTokenCount = 0
        currentTokenUsage = nil
        notifyStateChange()
    }

    func trimmedOverflowResetMessage() -> String? {
        guard let message = configuration.overflowResetMessage?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !message.isEmpty else {
            return nil
        }

        return message
    }

    #if compiler(>=6.4)
    @available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *)
    func contextOptions() -> ContextOptions? {
        guard configuration.modelRuntime == .privateCloudCompute,
              configuration.reasoningLevel != .none else {
            return nil
        }

        return ContextOptions(reasoningLevel: configuration.reasoningLevel.foundationModelsValue)
    }
    #endif

    func notifyStateChange() {
        onStateChange?()
    }
}
