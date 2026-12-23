import Foundation

/// Finds the calendar or reminder list a mutation names, and fails rather than write to another one.
enum NamedListMatch {
  struct Candidate: Equatable, Sendable {
    let id: String
    let title: String
    let isWritable: Bool
  }

  /// Returns the matching candidate's ID, or `nil` when no name was given and the default applies.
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
