import Foundation
import Synchronization

/// The mutations that were approved and saved, so that a repeated request can say so to the person.
final class ToolMutationHistory: Sendable {
  private struct State {
    var completed: [Mutation: (action: String, date: Date, resourceID: String?)] = [:]
    var pending: [Mutation: Int] = [:]
  }

  private let state = Mutex(State())

  /// Notes that `request` is being handled, and returns it with a remark if it repeats another one.
  func begin(_ request: ToolMutationRequest) -> ToolMutationRequest {
    let mutation = Mutation(request)
    return state.withLock { state in
      defer { state.pending[mutation, default: 0] += 1 }
      if let last = state.completed[mutation] {
        return request.adding(
          ToolMutationDetail(label: "Already done", value: Self.description(of: last.action, at: last.date)))
      }
      if state.pending[mutation, default: 0] > 0 {
        return request.adding(
          ToolMutationDetail(label: "Repeated", value: "The same request is already being handled"))
      }
      return request
    }
  }

  /// `receipt` is `nil` if nothing was saved.
  func end(_ request: ToolMutationRequest, receipt: ToolMutationReceipt?) {
    let mutation = Mutation(request)
    state.withLock { state in
      state.pending[mutation, default: 1] -= 1
      if state.pending[mutation] == 0 { state.pending[mutation] = nil }
      guard let receipt else { return }
      if request.isDestructive {
        // What is deleted can be created again without a remark.
        state.completed = state.completed.filter { $0.value.resourceID != receipt.resourceID }
      } else if request.resourceID != nil {
        // A later change of the same item replaces the earlier one.
        state.completed = state.completed.filter { $0.key.resourceID != request.resourceID }
      }
      state.completed[mutation] = (request.action, receipt.timestamp, receipt.resourceID)
    }
  }

  private static func description(of action: String, at date: Date) -> String {
    let verb =
      switch action {
      case "create": "Created"
      case "update": "Updated"
      case "complete": "Completed"
      case "delete": "Deleted"
      default: "Done"
      }
    let time = date.formatted(date: .omitted, time: .shortened)
    let day = Calendar.current.isDateInToday(date) ? "today" : "on \(date.formatted(.iso8601.year().month().day()))"
    return "\(verb) \(day) at \(time)"
  }
}

/// What a request changes, without what the model may word differently the next time.
private struct Mutation: Hashable {
  let toolName: String
  let action: String
  let resourceID: String?
  let details: [ToolMutationDetail]

  init(_ request: ToolMutationRequest) {
    toolName = request.toolName
    action = request.action
    resourceID = request.resourceID
    // An item with an identifier also lists what it is now, which its own change alters.
    let ignored: Set =
      request.resourceID == nil
      ? ["Location", "Notes", "Priority"]
      : ["Event", "Current Start", "Calendar", "Reminder", "Current Due", "List"]
    details = request.details.filter { !ignored.contains($0.label) }.map {
      let words = $0.value.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).split(
        whereSeparator: \.isWhitespace)
      return ToolMutationDetail(label: $0.label, value: words.joined(separator: " "))
    }
  }
}

private extension ToolMutationRequest {
  func adding(_ detail: ToolMutationDetail) -> Self {
    Self(
      id: id, toolName: toolName, action: action, summary: summary, details: [detail] + details,
      resourceID: resourceID, isDestructive: isDestructive)
  }
}
