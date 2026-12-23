import Foundation
import FoundationModels
import Testing

@testable import FoundationModelsTools

@Suite("Tool Output Tests")
struct ToolOutputTests {
  @Test("A failed weather lookup carries no readings")
  func weatherErrorHasNoReadings() throws {
    let output = WeatherTool().createErrorOutput(for: "Atlantis", error: WeatherError.locationNotFound)

    #expect(try properties(of: output) == ["city", "error"])
  }

  @Test("Page text is capped and the result's address is returned")
  func webOutputIsCapped() throws {
    let tool = WebTool()
    let response = try searchResponse(text: String(repeating: "a", count: 50_000))
    let output = tool.createSuccessOutput(from: tool.makeSearchData(from: response, query: "swift"))

    let abstract = try output.value(String.self, forProperty: "abstract")
    #expect(abstract == String(repeating: "a", count: WebTool.abstractLimit) + "...")
    #expect(try output.value(String.self, forProperty: "abstractURL") == "https://example.com/page")
    #expect(output.jsonString.count < 2_000)
  }

  @Test("Short page text is returned as it is")
  func shortWebTextIsUnchanged() throws {
    let data = WebTool().makeSearchData(from: try searchResponse(text: "Short page."), query: "swift")

    #expect(data.abstract == "Short page.")
    #expect(!data.summary.contains("..."))
  }

  @Test("An API error page is capped")
  func webErrorIsCapped() throws {
    let error = ExaWebServiceError.apiError(
      statusCode: 500, responseData: Data(String(repeating: "x", count: 50_000).utf8))
    let output = WebTool().createErrorOutput(for: "swift", error: WebError.exaServiceError(error))

    #expect(output.jsonString.count < 1_000)
  }

  @Test("Music search types map to one kind of item")
  func musicSearchKinds() throws {
    #expect(try MusicItemKind.searchKind(from: nil) == .songs)
    #expect(try MusicItemKind.searchKind(from: " ") == .songs)
    #expect(try MusicItemKind.searchKind(from: "Albums") == .albums)
    #expect(try MusicItemKind.searchKind(from: "artist") == .artists)
    #expect(try MusicItemKind.searchKind(from: "playlists") == .playlists)
    #expect(throws: MusicError.invalidSearchType) { try MusicItemKind.searchKind(from: "podcasts") }
  }

  @Test("Album and artist IDs are looked up as well as song IDs")
  func musicLookupOrder() {
    #expect(MusicItemKind.lookupOrder(for: "1", preferred: nil) == [.songs, .albums, .artists])
    #expect(MusicItemKind.lookupOrder(for: "1", preferred: .artists) == [.artists, .songs, .albums])
    #expect(MusicItemKind.lookupOrder(for: "pl.1", preferred: .songs) == [.playlists])
  }

  @Test("Music search limits stay within what Apple Music accepts")
  func musicSearchLimits() {
    #expect([nil, 0, 7, 100].map(MusicItemKind.searchLimit(from:)) == [10, 1, 7, 25])
  }

  private func properties(of content: GeneratedContent) throws -> [String] {
    guard case .structure(let properties, _) = content.kind else { return [] }
    return properties.keys.sorted()
  }

  private func searchResponse(text: String) throws -> ExaSearchResponse {
    let result = ["title": "Page", "url": "https://example.com/page", "id": "1", "text": text]
    let body: [String: Any] = ["requestId": "1", "resolvedSearchType": "auto", "results": [result]]
    return try JSONDecoder().decode(
      ExaSearchResponse.self, from: JSONSerialization.data(withJSONObject: body))
  }
}
