import Foundation

/// Finds the calendar or reminder list a mutation names, and fails rather than write to another one.
enum NamedListMatch {
  struct Candidate: Equatable, Sendable {
    let id: String
    let title: String
    let isWritable: Bool
  }

  private static let emptyNames: Set<String> = ["none", "null", "nil"]

  /// What the on-device model sends when the person asked for the default one or named none.
  private static let defaultNames: Set<String> = [
    "default", "default calendar", "default list", "default reminder list", "default reminders list",
    "standard", "standardkalender", "standardliste",
    "predeterminado", "predeterminada", "calendario predeterminado", "lista predeterminada",
    "por defecto", "calendario por defecto", "lista por defecto",
    "par défaut", "calendrier par défaut", "liste par défaut",
    "デフォルト", "デフォルトのカレンダー", "デフォルトカレンダー", "デフォルトのリスト", "デフォルトリスト"
  ]

  static func missingDefault(kind: String) -> ToolMutationOperationError {
    notAttempted("There is no default \(kind).")
  }

  /// Fails when an update names another calendar or list than the item's own, which it cannot move to.
  /// The model also repeats the current name for other changes. A name that means the default is
  /// compared by the title `defaultTitle` returns, and accepted when that is `nil`.
  static func rejectMove(
    of item: String,
    from current: String,
    to name: String?,
    kind: String,
    defaultTitle: () async throws -> String?
  ) async throws {
    guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
      !emptyNames.contains(name.lowercased()), !isSame(name, current)
    else { return }
    if defaultNames.contains(name.lowercased()) {
      guard let title = try? await defaultTitle(), !isSame(title, current) else { return }
    }
    throw notAttempted(
      "An update cannot move \(item) to another \(kind). It is still in '\(current)' and nothing was changed.")
  }

  private static func isSame(_ title: String, _ other: String) -> Bool {
    title.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(
      other.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
  }

  /// Returns the matching candidate's ID, or `nil` when the default applies: no name was given, or one
  /// that means the default and that no candidate has.
  static func id(
    named name: String?,
    in candidates: [Candidate],
    defaultID: String?,
    kind: String
  ) throws -> String? {
    guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
      return nil
    }

    let exact = candidates.filter { $0.title == name }
    let matches = exact.isEmpty
      ? candidates.filter { $0.title.caseInsensitiveCompare(name) == .orderedSame }
      : exact
    let writable = matches.filter(\.isWritable)

    if matches.isEmpty {
      if defaultNames.union(emptyNames).contains(name.lowercased()) { return nil }
      let titles = candidates.filter(\.isWritable).map { "'\($0.title)'" }.joined(separator: ", ")
      throw notAttempted("No \(kind) is named '\(name)'. Available: \(titles).")
    }
    if writable.isEmpty {
      throw notAttempted("The \(kind) '\(name)' is read-only.")
    }
    if writable.count == 1 {
      return writable[0].id
    }
    guard let defaultID, writable.contains(where: { $0.id == defaultID }) else {
      throw notAttempted("More than one \(kind) is named '\(name)'.")
    }
    return defaultID
  }

  private static func notAttempted(_ description: String) -> ToolMutationOperationError {
    ToolMutationOperationError(failureDescription: description, commitState: .notAttempted)
  }
}
