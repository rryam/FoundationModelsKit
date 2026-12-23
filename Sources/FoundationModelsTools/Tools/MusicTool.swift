//
//  MusicTool.swift
//  FoundationLab
//
//  Created by Rudrank Riyam on 6/29/25.
//

import Foundation
import FoundationModels
import FoundationModelsKit
import MusicKit

/// A tool for controlling Apple Music playback using MusicKit.
///
/// Use `MusicTool` for search, playback control, and now playing information
/// for Apple Music content.
///
/// The following actions are supported:
/// - `search`: Search the Apple Music catalog for songs, albums, artists, or playlists
/// - `play`: Play a song, album, artist's top songs, or playlist by ID or search query
/// - `pause`: Pause current playback
/// - `stop`: Stop current playback
/// - `skip`/`next`: Skip to the next track
/// - `previous`: Go to the previous track
/// - `nowPlaying`: Get information about the currently playing track
///
/// ```swift
/// let session = LanguageModelSession(tools: [MusicTool()])
/// let response = try await session.respond(to: "Play Bohemian Rhapsody")
/// ```
///
/// - Important: Requires MusicKit capability, `NSAppleMusicUsageDescription` in Info.plist,
///   user permission at runtime, and an active Apple Music subscription for full playback.
public struct MusicTool: Tool {

  /// The name of the tool, used for identification.
  public let name = "controlMusic"
  /// A brief description of the tool's functionality.
  public let description = "Control Apple Music playback and search for songs, albums, artists, and playlists"

  /// Arguments for music operations.
  @Generable
  public struct Arguments: RuntimeCompatibleGenerable {
    /// The action to perform: "play", "pause", "stop", "skip", "previous", "search", "nowPlaying"
    @Guide(
      description:
        "The action to perform: 'play', 'pause', 'stop', 'skip', 'previous', 'search', 'nowPlaying'"
    )
    public var action: String

    /// Search query for finding music (for search and play actions)
    @Guide(description: "Search query for finding music (for search and play actions)")
    public var query: String?

    /// Type of item to search for or play: "songs", "albums", "artists", "playlists" (default: "songs")
    @Guide(
      description:
        "Type of item to search for or play: 'songs', 'albums', 'artists', 'playlists' (default: 'songs')"
    )
    public var searchType: String?

    /// Limit for search results (default: 10, max: 25)
    @Guide(description: "Limit for search results (default: 10, max: 25)")
    public var limit: Int?

    /// Specific song/album/artist/playlist ID to play
    @Guide(description: "Specific song/album/artist/playlist ID to play")
    public var mediaId: String?

    public init(
      action: String = "",
      query: String? = nil,
      searchType: String? = nil,
      limit: Int? = nil,
      mediaId: String? = nil
    ) {
      self.action = action
      self.query = query
      self.searchType = searchType
      self.limit = limit
      self.mediaId = mediaId
    }
  }

  public init() {}

  public func call(arguments: Arguments) async throws -> some PromptRepresentable {
    // Check if MusicKit is authorized
    let authStatus = MusicAuthorization.currentStatus

    if authStatus != .authorized {
      if authStatus == .notDetermined {
        let status = await MusicAuthorization.request()
        if status != .authorized {
          return createErrorOutput(error: MusicError.authorizationDenied)
        }
      } else {
        return createErrorOutput(error: MusicError.authorizationDenied)
      }
    }

    switch arguments.action.lowercased() {
    case "search":
      return await searchMusic(
        query: arguments.query, type: arguments.searchType, limit: arguments.limit)
    case "play":
      return await playMusic(
        itemId: arguments.mediaId, query: arguments.query, type: arguments.searchType)
    case "pause", "stop":
      return pauseMusic()
    case "skip", "next":
      return await skipToNext()
    case "previous":
      return await skipToPrevious()
    case "nowplaying":
      return getCurrentSong()
    default:
      return createErrorOutput(error: MusicError.invalidAction)
    }
  }

  private func searchMusic(query: String?, type: String?, limit: Int?) async -> GeneratedContent {
    guard let query = query?.trimmedOrNil else {
      return createErrorOutput(error: MusicError.missingQuery)
    }

    do {
      let kind = try MusicItemKind.searchKind(from: type)
      let items = try await catalogItems(
        matching: query, kind: kind, limit: MusicItemKind.searchLimit(from: limit))
      let results = items.enumerated().map { index, item in
        "\(index + 1). \(item.summary)\n   ID: \(item.id)"
      }.joined(separator: "\n\n")

      return GeneratedContent(properties: [
        "status": "success",
        "query": query,
        "searchType": kind.rawValue,
        "resultCount": items.count,
        "results": items.isEmpty ? "No \(kind.rawValue) found for '\(query)'" : results,
        "message": "Found \(items.count) \(kind.rawValue) matching '\(query)'"
      ])
    } catch {
      return createErrorOutput(error: error)
    }
  }

  private func catalogItems(
    matching query: String, kind: MusicItemKind, limit: Int
  ) async throws -> [MusicCatalogItem] {
    let types: [any MusicCatalogSearchable.Type] = switch kind {
    case .songs: [Song.self]
    case .albums: [Album.self]
    case .artists: [Artist.self]
    case .playlists: [Playlist.self]
    }
    var request = MusicCatalogSearchRequest(term: query, types: types)
    request.limit = limit
    let response = try await request.response()

    return switch kind {
    case .songs: response.songs.map(MusicCatalogItem.song)
    case .albums: response.albums.map(MusicCatalogItem.album)
    case .artists: response.artists.map(MusicCatalogItem.artist)
    case .playlists: response.playlists.map(MusicCatalogItem.playlist)
    }
  }

  private func catalogItem(id: String, preferred: MusicItemKind?) async throws -> MusicCatalogItem {
    let itemID = MusicItemID(id)
    var firstError: (any Error)?

    for kind in MusicItemKind.lookupOrder(for: id, preferred: preferred) {
      do {
        let item: MusicCatalogItem? = switch kind {
        case .songs:
          try await MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: itemID)
            .response().items.first.map(MusicCatalogItem.song)
        case .albums:
          try await MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: itemID)
            .response().items.first.map(MusicCatalogItem.album)
        case .artists:
          try await MusicCatalogResourceRequest<Artist>(matching: \.id, equalTo: itemID)
            .response().items.first.map(MusicCatalogItem.artist)
        case .playlists:
          try await MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: itemID)
            .response().items.first.map(MusicCatalogItem.playlist)
        }
        if let item { return item }
      } catch {
        try Task.checkCancellation()
        firstError = firstError ?? error
      }
    }
    throw firstError ?? MusicError.itemNotFound
  }

  private func playMusic(itemId: String?, query: String?, type: String?) async -> GeneratedContent {
    do {
      let player = ApplicationMusicPlayer.shared
      let item: MusicCatalogItem

      if let id = itemId?.trimmedOrNil {
        item = try await catalogItem(id: id, preferred: try? MusicItemKind.searchKind(from: type))
      } else if let query = query?.trimmedOrNil {
        let kind = try MusicItemKind.searchKind(from: type)
        guard let match = try await catalogItems(matching: query, kind: kind, limit: 1).first else {
          return createErrorOutput(error: MusicError.noResults)
        }
        item = match
      } else {
        // Resume playback
        try await player.play()
        return GeneratedContent(properties: [
          "status": "success",
          "action": "resume",
          "message": "Playback resumed"
        ])
      }

      player.queue = try await queue(for: item)
      try await player.play()

      return GeneratedContent(properties: [
        "status": "success",
        "action": "play",
        "nowPlaying": item.name,
        "message": "Now playing: \(item.name)"
      ])
    } catch {
      return createErrorOutput(error: error)
    }
  }

  private func queue(for item: MusicCatalogItem) async throws -> ApplicationMusicPlayer.Queue {
    switch item {
    case .song(let song): return [song]
    case .album(let album): return [album]
    case .playlist(let playlist): return [playlist]
    case .artist(let artist):
      guard let songs = try await artist.with([.topSongs]).topSongs, !songs.isEmpty else {
        throw MusicError.noResults
      }
      return ApplicationMusicPlayer.Queue(for: songs)
    }
  }

  private func pauseMusic() -> GeneratedContent {
    let player = ApplicationMusicPlayer.shared
    player.pause()

    return GeneratedContent(properties: [
      "status": "success",
      "action": "pause",
      "message": "Playback paused"
    ])
  }

  private func skipToNext() async -> GeneratedContent {
    let player = ApplicationMusicPlayer.shared

    do {
      try await player.skipToNextEntry()
      return GeneratedContent(properties: [
        "status": "success",
        "action": "next",
        "message": "Skipped to next song"
      ])
    } catch {
      return createErrorOutput(error: error)
    }
  }

  private func skipToPrevious() async -> GeneratedContent {
    let player = ApplicationMusicPlayer.shared

    do {
      try await player.skipToPreviousEntry()
      return GeneratedContent(properties: [
        "status": "success",
        "action": "previous",
        "message": "Skipped to previous song"
      ])
    } catch {
      return createErrorOutput(error: error)
    }
  }

  private func getCurrentSong() -> GeneratedContent {
    let player = ApplicationMusicPlayer.shared

    guard let nowPlaying = player.queue.currentEntry else {
      return GeneratedContent(properties: [
        "status": "success",
        "message": "No song currently playing"
      ])
    }

    // Check if the entry has an item (non-transient)
    if case .song(let song) = nowPlaying.item {
      if let album = song.albumTitle {
        return GeneratedContent(properties: [
          "status": "success",
          "id": song.id.rawValue,
          "playbackState": String(describing: player.state.playbackStatus),
          "title": song.title,
          "artist": song.artistName,
          "album": album,
          "message": "Currently playing: \(song.title) by \(song.artistName)"
        ])
      } else {
        return GeneratedContent(properties: [
          "status": "success",
          "id": song.id.rawValue,
          "playbackState": String(describing: player.state.playbackStatus),
          "title": song.title,
          "artist": song.artistName,
          "message": "Currently playing: \(song.title) by \(song.artistName)"
        ])
      }
    } else if let item = nowPlaying.item {
      return GeneratedContent(properties: [
        "status": "success",
        "id": item.id.rawValue,
        "playbackState": String(describing: player.state.playbackStatus),
        "message": "Currently playing: \(item.id)"
      ])
    } else if let transientItem = nowPlaying.transientItem {
      // Handle transient items
      return GeneratedContent(properties: [
        "status": "success",
        "message": "Loading: \(transientItem.id)",
        "isTransient": true
      ])
    } else {
      return GeneratedContent(properties: [
        "status": "success",
        "message": "Unknown playback state"
      ])
    }
  }

  private func createErrorOutput(error: Error) -> GeneratedContent {
    return GeneratedContent(properties: [
      "status": "error",
      "error": error.localizedDescription,
      "message": "Failed to perform music operation"
    ])
  }
}

private enum MusicCatalogItem {
  case song(Song)
  case album(Album)
  case artist(Artist)
  case playlist(Playlist)

  var id: MusicItemID {
    switch self {
    case .song(let song): song.id
    case .album(let album): album.id
    case .artist(let artist): artist.id
    case .playlist(let playlist): playlist.id
    }
  }

  var name: String {
    switch self {
    case .song(let song): "\(song.title) by \(song.artistName)"
    case .album(let album): "\(album.title) by \(album.artistName)"
    case .artist(let artist): artist.name
    case .playlist(let playlist): playlist.name
    }
  }

  var summary: String {
    switch self {
    case .song(let song):
      name + (song.albumTitle.map { "\n   Album: \($0)" } ?? "")
    case .album(let album):
      name + (album.releaseDate.map { "\n   Released: \(ToolDateFormat().dayString(from: $0))" } ?? "")
    case .artist:
      name
    case .playlist(let playlist):
      name + (playlist.curatorName.map { "\n   Curator: \($0)" } ?? "")
    }
  }
}

enum MusicError: Error, LocalizedError {
  case invalidAction
  case invalidSearchType
  case authorizationDenied
  case missingQuery
  case itemNotFound
  case noResults

  var errorDescription: String? {
    switch self {
    case .invalidAction:
      return
        "Invalid action. Use 'search', 'play', 'pause', 'stop', 'skip', 'next', 'previous', or 'nowPlaying'."
    case .invalidSearchType:
      return "Invalid search type. Use 'songs', 'albums', 'artists', or 'playlists'."
    case .authorizationDenied:
      return "Apple Music access denied. Please grant permission in Settings."
    case .missingQuery:
      return "Search query is required."
    case .itemNotFound:
      return "The requested music item was not found."
    case .noResults:
      return "No results found for your search."
    }
  }
}
