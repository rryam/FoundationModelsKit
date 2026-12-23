/// The kinds of Apple Music catalog items that can be searched for and played.
enum MusicItemKind: String, CaseIterable, Sendable {
  case songs
  case albums
  case artists
  case playlists

  /// Reads a model-supplied search type; no type means songs.
  static func searchKind(from text: String?) throws -> MusicItemKind {
    guard let text = text?.trimmedOrNil?.lowercased() else { return .songs }
    guard let kind = allCases.first(where: { [$0.rawValue, String($0.rawValue.dropLast())].contains(text) })
    else {
      throw MusicError.invalidSearchType
    }
    return kind
  }

  /// The order in which to look up a bare catalog ID, which does not say what kind of item it is.
  static func lookupOrder(for id: String, preferred: MusicItemKind?) -> [MusicItemKind] {
    if id.hasPrefix("pl.") {
      return [.playlists]
    }
    let kinds: [MusicItemKind] = [.songs, .albums, .artists]
    guard let preferred, kinds.contains(preferred) else { return kinds }
    return [preferred] + kinds.filter { $0 != preferred }
  }

  /// Apple Music rejects a search limit above 25.
  static func searchLimit(from limit: Int?) -> Int {
    min(max(limit ?? 10, 1), 25)
  }
}

extension String {
  var trimmedOrNil: String? {
    let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}
