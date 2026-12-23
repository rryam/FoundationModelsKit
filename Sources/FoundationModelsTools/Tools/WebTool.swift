//
//  WebTool.swift
//  FoundationModelsTools
//
//  Created by Rudrank Riyam on 6/15/25.
//

import Foundation
import FoundationModels
import FoundationModelsKit

/// A tool for web search using the Exa API.
///
/// Use `WebTool` for neural and keyword search capabilities for finding
/// relevant web content. It uses Exa's powerful search API.
///
/// Search types include `neural` (semantic search), `keyword` (traditional search),
/// and `auto` (automatically selects the best type).
///
/// ```swift
/// // Configure the API key using the system Keychain.
/// try ExaAPIKeyStore.shared.saveAPIKey("exa_...")
/// let session = LanguageModelSession(tools: [WebTool()])
/// let response = try await session.respond(to: "Search for the latest ML advancements")
/// ```
///
/// - Important: Requires an Exa API key stored with `ExaAPIKeyStore`.
///   Do not store API keys in client-side code for production apps.
///   Use a server-side proxy to make Exa API requests securely.
public struct WebTool: Tool {

  /// The name of the tool, used for identification.
  public let name = "searchWeb"
  /// A brief description of the tool's functionality.
  public let description = "Search the web for relevant content and information using Exa"

  /// Arguments for web search operations.
  @Generable
  public struct Arguments: RuntimeCompatibleGenerable {
    /// The search query to execute
    @Guide(description: "The search query to execute")
    public var query: String

    /// Number of results to return (default: 5, max: 10)
    @Guide(description: "Number of results to return (default: 5, max: 10)")
    public var numResults: Int?

    /// Type of search, such as "auto", "fast", "deep", or "deep-reasoning"
    @Guide(description: "Type of search, such as 'auto', 'fast', 'deep', or 'deep-reasoning'")
    public var type: String?

    /// Whether to include page contents (default: true)
    @Guide(description: "Whether to include page contents (default: true)")
    public var includeContents: Bool?

    /// Category filter (e.g., "news", "research", "company", "social")
    @Guide(description: "Category filter (e.g., 'news', 'research', 'company', 'social')")
    public var category: String?

    public init(
      query: String = "",
      numResults: Int? = nil,
      type: String? = nil,
      includeContents: Bool? = nil,
      category: String? = nil
    ) {
      self.query = query
      self.numResults = numResults
      self.type = type
      self.includeContents = includeContents
      self.category = category
    }
  }

  /// The search data returned by the tool.
  public struct SearchData: Encodable {
    /// The search query that was performed.
    public let query: String
    /// Abstract text from the search results.
    public let abstract: String
    /// Source of the abstract information.
    public let abstractSource: String
    /// URL for more information.
    public let abstractURL: String
    /// Related topics found.
    public let relatedTopics: [String]
    /// Search results summary.
    public let summary: String
  }

  private let exaService: ExaWebService
  private let apiKeyStore: ExaAPIKeyStore

  public init() {
    self.exaService = ExaWebService()
    self.apiKeyStore = .shared
  }

  public init(apiKeyStore: ExaAPIKeyStore) {
    self.exaService = ExaWebService()
    self.apiKeyStore = apiKeyStore
  }

  public func call(arguments: Arguments) async throws -> some PromptRepresentable {
    let searchQuery = arguments.query.trimmingCharacters(in: .whitespacesAndNewlines)

    guard !searchQuery.isEmpty else {
      return createErrorOutput(for: searchQuery, error: WebError.emptyQuery)
    }

    let exaAPIKey = apiKeyStore.apiKey()
    guard !exaAPIKey.isEmpty else {
      return createErrorOutput(for: searchQuery, error: WebError.missingAPIKey)
    }

    do {
      let searchData = try await performWebSearch(
        query: searchQuery,
        numResults: arguments.numResults,
        type: arguments.type,
        includeContents: arguments.includeContents,
        category: arguments.category,
        apiKey: exaAPIKey
      )
      return createSuccessOutput(from: searchData)
    } catch {
      return createErrorOutput(for: searchQuery, error: error)
    }
  }

  private func performWebSearch(
    query: String,
    numResults: Int?,
    type: String?,
    includeContents: Bool?,
    category: String?,
    apiKey: String
  ) async throws -> SearchData {
    do {
      let exaResponse = try await exaService.search(
        query: query,
        apiKey: apiKey,
        numResults: numResults,
        type: type,
        includeContents: includeContents,
        category: category
      )

      return makeSearchData(from: exaResponse, query: query)
    } catch let exaError as ExaWebServiceError {
      throw WebError.exaServiceError(exaError)
    } catch {
      throw WebError.networkError(error)
    }
  }

  func makeSearchData(from response: ExaSearchResponse, query: String) -> SearchData {
    SearchData(
      query: query,
      abstract: extractMainContent(from: response),
      abstractSource: extractSource(from: response),
      abstractURL: extractURL(from: response),
      relatedTopics: extractRelatedTopics(from: response),
      summary: createSearchSummary(from: response, query: query)
    )
  }

  /// Page text can be longer than the model's whole context.
  static let abstractLimit = 1_000
  static let excerptLimit = 300

  static func excerpt(_ text: String, limit: Int = excerptLimit) -> String {
    text.count > limit ? "\(text.prefix(limit))..." : text
  }

  // Helper methods for extracting data from Exa Search response
  private func extractMainContent(from response: ExaSearchResponse) -> String {
    guard let firstResult = response.results.first else { return "" }
    return Self.excerpt(firstResult.summary ?? firstResult.text ?? "", limit: Self.abstractLimit)
  }

  private func extractSource(from response: ExaSearchResponse) -> String {
    return Self.excerpt(response.results.first?.author ?? response.results.first?.title ?? "")
  }

  private func extractURL(from response: ExaSearchResponse) -> String {
    return response.results.first?.url ?? ""
  }

  private func extractRelatedTopics(from response: ExaSearchResponse) -> [String] {
    return response.results.prefix(3).map { $0.title }
  }

  private func createSearchSummary(from response: ExaSearchResponse, query: String) -> String {
    var summary = "Information about '\(query)':\n\n"

    if !response.results.isEmpty {
      // Combine text content from all results
      var combinedText = ""

      for result in response.results.prefix(3) {
        if let resultSummary = result.summary, !resultSummary.isEmpty {
          combinedText += "\(Self.excerpt(resultSummary))\n\n"
        } else if let text = result.text, !text.isEmpty {
          combinedText += "\(Self.excerpt(text))\n\n"
        }
      }

      summary += combinedText.isEmpty ? "No detailed text content available." : combinedText
    } else {
      summary += "No results found for this query."
    }

    return summary
  }

  func createSuccessOutput(from searchData: SearchData) -> GeneratedContent {
    return GeneratedContent(properties: [
      "query": searchData.query,
      "abstract": searchData.abstract,
      "abstractSource": searchData.abstractSource,
      "abstractURL": searchData.abstractURL,
      "relatedTopicsCount": searchData.relatedTopics.count,
      "summary": searchData.summary,
      "status": "success"
    ])
  }

  func createErrorOutput(for query: String, error: Error) -> GeneratedContent {
    return GeneratedContent(properties: [
      "query": query,
      "error": "Unable to perform web search: \(Self.excerpt(error.localizedDescription))",
      "abstract": "",
      "abstractSource": "",
      "relatedTopicsCount": 0,
      "summary": "Search failed for query: '\(query)'",
      "status": "error"
    ])
  }
}

enum WebError: Error, LocalizedError {
  case emptyQuery
  case invalidURL
  case apiError
  case noResults
  case missingAPIKey
  case exaServiceError(ExaWebServiceError)
  case networkError(Error)

  var errorDescription: String? {
    switch self {
    case .emptyQuery:
      return "Search query cannot be empty"
    case .invalidURL:
      return "Invalid search URL"
    case .apiError:
      return "Web search API request failed"
    case .noResults:
      return "No search results found"
    case .missingAPIKey:
      return "Exa API key is required. Please configure it in Settings."
    case .exaServiceError(let exaError):
      return "Exa API error: \(exaError.localizedDescription)"
    case .networkError(let error):
      return "Network error: \(error.localizedDescription)"
    }
  }
}
