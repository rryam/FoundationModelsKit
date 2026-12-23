//
//  Transcript+TokenCounting.swift
//  FoundationModelsTools
//
//  Token counting and context window management utilities for Foundation Models transcripts.
//  Uses the package's calibrated per-character estimator.
//

import Foundation
import FoundationModels

// MARK: - Constants

/// Plain English text averages about 4.75 characters per token.
private let charactersPerToken = 4.75

/// Conservative estimation: Apple's original guidance of 4.5 characters per token
/// Use this for critical token budgets to avoid context overflow
private let conservativeCharactersPerToken = 4.5

private extension Unicode.Scalar {
  /// Average token cost, fitted to `SystemLanguageModel.tokenCount(for:)` on samples in 15 languages,
  /// JSON, code and identifiers.
  var estimatedTokens: Double {
    switch value {
    case _ where properties.numericType == .decimal: 1 // Digits of any script
    case 0x20, 0x41...0x5A, 0x61...0x7A: 1 / charactersPerToken // Space and ASCII letters
    case ..<0x80: 0.7 // ASCII punctuation and line breaks
    case ..<0x250, 0x1E00..<0x1F00: 0.9 // Accented Latin letters
    case 0x400..<0x530, 0x900..<0xE00: 0.3 // Cyrillic and Indic scripts
    case 0x3040..<0x3100: 0.4 // Kana
    case 0x3400..<0xA000: 0.85 // Han
    case 0xAC00..<0xD7A4: 0.72 // Hangul
    case ..<0x2000: 0.45 // Greek, Hebrew, Arabic, Thai and other alphabets
    default: 1 // Symbols, emoji and full-width punctuation
    }
  }
}

private func estimatedTokenSum(for text: String) -> Double {
  text.unicodeScalars.reduce(0) { $0 + $1.estimatedTokens }
}

/// Safety buffer multiplier for conservative token estimates (25%)
private let safetyBufferMultiplier = 0.25

/// System overhead in tokens for context window calculations
private let systemOverheadTokens = 100

// Fixed costs, measured on macOS 27.3 as differences in `SystemLanguageModel.tokenCount(for:)`
// within one transcript, and checked against 20 transcripts. Two older values are not measured.

/// Added once by an instructions entry
private let instructionsOverheadTokens = 47

/// Added by every prompt, response and tool calls entry
private let entryOverheadTokens = 5

/// Added by every call in a tool calls entry
private let toolCallOverheadTokens = 8

/// Tool definition framing overhead in tokens (not measured)
private let toolDefinitionOverheadTokens = 8

/// Tool output overhead in tokens
private let toolOutputOverheadTokens = 14

/// Reasoning overhead in tokens (not measured)
private let reasoningOverheadTokens = 3

/// Apple counts a schema at about three quarters of the estimate for its JSON, fitted on seven schemas.
private let schemaTokenRatio = 0.75

/// Added by every enum value in a schema. Apple counts these values above `schemaTokenRatio`.
private let schemaEnumValueOverheadTokens = 3.0

/// The most Apple counted for one image in 104 sizes from 32x64 to 4000x3000. The least was 19.
private let imageTokens = 195

// MARK: - Token Counting Extensions

// MARK: - Private Helpers

private extension Sequence where Element == Transcript.Segment {
  /// Sums the estimated token count across all segments
  var totalEstimatedTokenCount: Int {
    reduce(0) { $0 + $1.estimatedTokenCount }
  }
}

private extension Transcript.Entry {
  /// Returns true if this entry is an instructions entry
  var isInstruction: Bool {
    guard case .instructions = self else { return false }
    return true
  }

  /// Estimates the schemas of tool definitions and the response format.
  ///
  /// The schemas are only readable from OS 27, so this takes them from the encoded entry.
  var estimatedSchemaTokenCount: Int {
    guard let data = try? JSONEncoder().encode(Transcript(entries: [self])),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let transcript = root["transcript"] as? [String: Any],
          let entry = (transcript["entries"] as? [[String: Any]])?.first else {
      return 0
    }

    let tools = entry["tools"] as? [[String: Any]] ?? []
    var schemas = tools.compactMap { ($0["function"] as? [String: Any])?["parameters"] }
    if let format = entry["responseFormat"] as? [String: Any],
       let schema = (format["jsonSchema"] as? [String: Any])?["schema"] {
      schemas.append(schema)
    }

    return schemas.reduce(0) { total, schema in
      guard JSONSerialization.isValidJSONObject(schema),
            let data = try? JSONSerialization.data(withJSONObject: schema, options: .withoutEscapingSlashes),
            let json = String(data: data, encoding: .utf8) else {
        return total
      }
      let enumTokens = schemaEnumValues(in: schema).reduce(0) { total, value in
        total + estimatedTokenSum(for: "\"\(value)\",") * (1 - schemaTokenRatio) + schemaEnumValueOverheadTokens
      }
      let tokens = estimatedTokenSum(for: json) * schemaTokenRatio + enumTokens
      return total + Int(tokens.rounded(.up))
    }
  }
}

private func schemaEnumValues(in schema: Any) -> [String] {
  if let array = schema as? [Any] {
    return array.flatMap(schemaEnumValues)
  }
  guard let object = schema as? [String: Any] else { return [] }
  return object.flatMap { key, value in
    if key == "enum", let values = value as? [Any] {
      return values.map { "\($0)" }
    }
    return schemaEnumValues(in: value)
  }
}

extension Transcript.Entry {
  /// Estimates the token count for this transcript entry.
  ///
  /// This property calculates tokens based on the entry type:
  /// - Instructions, prompts, and responses: Sum of all segment tokens
  /// - Tool definitions and response formats: Name, description, and schema
  /// - Tool calls: Tool name + arguments
  /// - Tool output: Tool name + sum of segments
  ///
  /// Each entry, tool, and call also adds the fixed cost that Apple's tokenizer gives it.
  ///
  /// Uses the package's empirically calibrated estimate.
  public var estimatedTokenCount: Int {
    switch self {
    case .instructions(var instructions):
      let definitionTokens = instructions.toolDefinitions.reduce(0) { total, definition in
        total + estimateTokensConservative(from: definition.name) +
        estimateTokensConservative(from: definition.description) +
        toolDefinitionOverheadTokens
      }
      let segmentTokens = instructions.segments.totalEstimatedTokenCount
      instructions.segments = []
      let schemaTokens = instructions.toolDefinitions.isEmpty
        ? 0
        : Transcript.Entry.instructions(instructions).estimatedSchemaTokenCount
      return segmentTokens + definitionTokens + schemaTokens + instructionsOverheadTokens

    case .prompt(var prompt):
      let segmentTokens = prompt.segments.totalEstimatedTokenCount
      prompt.segments = []
      let schemaTokens = prompt.responseFormat == nil
        ? 0
        : Transcript.Entry.prompt(prompt).estimatedSchemaTokenCount
      return segmentTokens + schemaTokens + entryOverheadTokens

    case .response(let response):
      return response.segments.totalEstimatedTokenCount + entryOverheadTokens

    case .toolCalls(let toolCalls):
      return toolCalls.reduce(entryOverheadTokens) { total, call in
        total + estimateTokens(from: call.toolName) +
        estimateTokens(from: call.arguments) + toolCallOverheadTokens
      }

    case .toolOutput(let output):
      return estimateTokens(from: output.toolName) + output.segments.totalEstimatedTokenCount +
        toolOutputOverheadTokens

    #if compiler(>=6.4)
    case .reasoning(let reasoning):
      return reasoning.segments.totalEstimatedTokenCount + reasoningOverheadTokens
    #endif

    #if canImport(FoundationModels, _version: 2.1.14)
    case .data:
      // Apple's tokenizer adds nothing for a data entry, whatever its size.
      return 0
    #endif

    @unknown default:
      // Return 0 for unknown entry types to avoid crashes
      return 0
    }
  }
}

extension Transcript.Segment {
  /// Estimates the token count for this transcript segment.
  ///
  /// Calculates tokens based on segment type:
  /// - Text segments: Estimate for the text
  /// - Structured segments: Estimate for the JSON representation
  /// - Attachments: Estimate for the label and the largest measured cost of an image
  ///
  /// Uses the package's calibrated estimate.
  public var estimatedTokenCount: Int {
    switch self {
    case .text(let textSegment):
      return estimateTokens(from: textSegment.content)

    case .structure(let structuredSegment):
      return estimateTokens(from: structuredSegment.content)

    #if compiler(>=6.4)
    case .attachment(let attachmentSegment):
      return estimateTokens(from: attachmentSegment.label ?? "") + imageTokens
    #endif

    @unknown default:
      // Return 0 for unknown segment types to avoid crashes
      return 0
    }
  }
}

extension Transcript {
  /// Estimates the total token count for all entries in this transcript.
  ///
  /// Returns the sum of estimated tokens across all transcript entries.
  /// Uses the package's calibrated estimate.
  ///
  /// Example:
  /// ```swift
  /// let transcript = Transcript(...)
  /// let tokens = transcript.estimatedTokenCount
  /// print("Transcript uses approximately \(tokens) tokens")
  /// ```
  public var estimatedTokenCount: Int {
    return self.reduce(0) { $0 + $1.estimatedTokenCount }
  }

  /// Returns the estimated token count with a safety buffer.
  ///
  /// Adds a 25% buffer plus 100 tokens for system overhead to the base estimate.
  /// Use this for conservative token budgeting to avoid hitting context limits.
  ///
  /// Example:
  /// ```swift
  /// let transcript = Transcript(...)
  /// let safeTokens = transcript.safeEstimatedTokenCount
  /// if safeTokens < 4000 {
  ///     // Safe to continue conversation
  /// }
  /// ```
  public var safeEstimatedTokenCount: Int {
    let baseTokens = estimatedTokenCount
    let buffer = Int(Double(baseTokens) * safetyBufferMultiplier)
    let systemOverhead = systemOverheadTokens

    return baseTokens + buffer + systemOverhead
  }

  /// Checks if the transcript is approaching the token limit.
  ///
  /// - Parameters:
  ///   - threshold: The percentage of maxTokens at which to trigger (default: 0.70 or 70%)
  ///   - maxTokens: The maximum token limit for the model (default: 4096)
  ///
  /// - Returns: `true` if the safe estimated token count exceeds the threshold
  ///
  /// Example:
  /// ```swift
  /// let transcript = Transcript(...)
  /// if transcript.isApproachingLimit(threshold: 0.8, maxTokens: 4096) {
  ///     // Trim transcript or summarize conversation
  /// }
  /// ```
  public func isApproachingLimit(threshold: Double = 0.70, maxTokens: Int = 4096) -> Bool {
    let currentTokens = safeEstimatedTokenCount
    let limitThreshold = Int(Double(maxTokens) * threshold)
    return currentTokens > limitThreshold
  }

  /// Returns a subset of entries that fit within the specified token budget.
  ///
  /// This method implements a sliding window approach:
  /// 1. Includes the first instructions entry (if present and it fits within the budget)
  /// 2. Adds the most recent whole turns that fit within the budget
  /// 3. Preserves conversation recency while respecting token limits
  ///
  /// - Parameter budget: The maximum number of tokens allowed
  /// - Returns: An array of entries that fit within the budget
  /// - Important: The first instructions entry is always preserved. When it
  ///   alone exceeds the budget, the result contains only that entry.
  ///
  /// Example:
  /// ```swift
  /// let transcript = Transcript(...)
  /// let trimmed = transcript.entriesWithinTokenBudget(2000)
  /// let newTranscript = Transcript(entries: trimmed)
  /// ```
  public func entriesWithinTokenBudget(_ budget: Int) -> [Transcript.Entry] {
    foundationModelsKitEstimatedEntriesWithinTokenBudget(budget)
  }

  func foundationModelsKitEstimatedEntriesWithinTokenBudget(
    _ budget: Int
  ) -> [Transcript.Entry] {
    let contentBudget = foundationModelsKitContentBudget(forSafeBudget: budget)
    let firstInstruction = self.first(where: \.isInstruction)
    let instructionTokens = firstInstruction?.estimatedTokenCount ?? 0

    if let firstInstruction, instructionTokens > contentBudget {
      return [firstInstruction]
    }

    var tokenCount = instructionTokens
    var keptEntryCount = 0
    let conversation: [Transcript.Entry] = filter { !$0.isInstruction }

    // Iterate backwards through non-instructions and count what fits in the remaining budget.
    for entry in conversation.reversed() {
      let entryTokens = entry.estimatedTokenCount
      guard tokenCount + entryTokens <= contentBudget else { break }
      tokenCount += entryTokens
      keptEntryCount += 1
    }

    // Preserve instructions even when they alone exceed the requested budget.
    return (firstInstruction.map { [$0] } ?? []) + conversation.suffixOfWholeTurns(keptEntryCount)
  }
}

extension [Transcript.Entry] {
  /// Returns up to `maxLength` recent entries, dropping a partial turn left at the start by the cut.
  func suffixOfWholeTurns(_ maxLength: Int) -> [Transcript.Entry] {
    guard maxLength < count else { return self }
    return Array(suffix(maxLength).drop { entry in
      if case .prompt = entry { return false }
      return true
    })
  }
}

func foundationModelsKitContentBudget(forSafeBudget budget: Int) -> Int {
  guard budget > systemOverheadTokens else { return 0 }
  return Int(
    floor(
      Double(budget - systemOverheadTokens) / (1 + safetyBufferMultiplier)
    )
  )
}

// MARK: - Token Estimation Utilities

/// Estimates token count from a string by adding up an average cost for each kind of character.
///
/// Prefer `SystemLanguageModel.tokenCount(for:)`, which is exact, on OS 26.4 and later. The
/// async `tokenCount(using:)` helpers in this package use it when they can.
/// For conservative estimates, use `estimateTokensConservative(from:)`.
///
/// - Parameter text: The text to estimate tokens for
/// - Returns: Estimated token count (minimum 1 for non-empty strings)
///
/// - Note: On the samples it was fitted to, prose, JSON and code land between 20% under and 36% over
///   Apple's count. Text made mostly of random identifiers, such as UUIDs, can be undercounted by a third.
///
/// Example:
/// ```swift
/// let tokens = estimateTokens(from: "Hello, world!")
/// print("Token count: \(tokens)")  // Prints approximately 3
/// ```
public func estimateTokens(from text: String) -> Int {
  guard !text.isEmpty else { return 0 }

  return max(1, Int(estimatedTokenSum(for: text).rounded(.up)))
}

/// Estimates token count using Apple's conservative guidance: 4.5 characters per token of English.
///
/// This overestimates by ~5-10% but ensures you won't exceed context limits.
/// Recommended for critical token budget management.
///
/// - Parameter text: The text to estimate tokens for
/// - Returns: Conservatively estimated token count
///
/// Example:
/// ```swift
/// let tokens = estimateTokensConservative(from: systemPrompt)
/// if tokens < 3000 {
///     // Safe to proceed
/// }
/// ```
public func estimateTokensConservative(from text: String) -> Int {
  guard !text.isEmpty else { return 0 }

  let conservativeRatio = charactersPerToken / conservativeCharactersPerToken
  return max(1, Int((estimatedTokenSum(for: text) * conservativeRatio).rounded(.up)))
}

/// Estimates token count from structured content (GeneratedContent) by converting to JSON.
///
/// - Parameter content: The GeneratedContent to estimate tokens for
/// - Returns: Estimated token count of the JSON representation
///
/// Example:
/// ```swift
/// let content = GeneratedContent(...)
/// let tokens = estimateTokens(from: content)
/// ```
public func estimateTokens(from content: GeneratedContent) -> Int {
  estimateTokens(from: content.jsonString)
}
