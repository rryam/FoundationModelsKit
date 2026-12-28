import Foundation
import Synchronization

/// The mutations that were saved, or may have been, so that a repeated request can say so to the person.
final class ToolMutationHistory: Sendable {
  private struct State {
    var receipts: [Mutation: ToolMutationReceipt] = [:]
    /// The items that a mutation made and that are still like that. An approved repeat adds one.
    var items: [Mutation: Set<String>] = [:]
    var pending: [Mutation: Int] = [:]
  }

  private let state = Mutex(State())

  /// Notes that `request` is being handled, and returns it with a remark if it repeats another one.
  /// `plain` is the request that tells repeats apart, and that `end` gets as well.
  func begin(_ request: ToolMutationRequest, plain: ToolMutationRequest) -> ToolMutationRequest {
    let mutation = Mutation(plain)
    return state.withLock { state in
      defer { state.pending[mutation, default: 0] += 1 }
      if let last = state.receipts[mutation] { return request.adding(Self.remark(on: last)) }
      if state.pending[mutation, default: 0] > 0 {
        return request.adding(
          ToolMutationDetail(label: "Repeated", value: "The same request is already being handled"))
      }
      return request
    }
  }

  func end(_ request: ToolMutationRequest, receipt: ToolMutationReceipt?) {
    let mutation = Mutation(request)
    state.withLock { state in
      state.pending[mutation, default: 1] -= 1
      if state.pending[mutation] == 0 { state.pending[mutation] = nil }
      switch receipt?.commitState {
      case .committed:
        if let id = receipt?.resourceID ?? request.resourceID {
          for (earlier, ids) in state.items
          where ids.contains(id) && (request.isDestructive || earlier.overlaps(mutation)) {
            state.items[earlier]?.remove(id)
            if ids.count == 1 { state.receipts[earlier] = nil }
          }
          state.items[mutation, default: []].insert(id)
        }
        state.receipts[mutation] = receipt
      case .unknown where state.receipts[mutation] == nil:
        state.receipts[mutation] = receipt
      case .unknown, .notAttempted, .notCommitted, nil:
        break
      }
    }
  }

  private static func remark(on receipt: ToolMutationReceipt) -> ToolMutationDetail {
    let date = receipt.timestamp
    let time = date.formatted(date: .omitted, time: .shortened)
    let day = Calendar.current.isDateInToday(date) ? "today" : "on \(date.formatted(.iso8601.year().month().day()))"
    guard receipt.commitState == .committed else {
      return ToolMutationDetail(
        label: "May already be done", value: "Tried \(day) at \(time), without a clear result")
    }
    let verb =
      switch receipt.request.action {
      case "create": "Created"
      case "update": "Updated"
      case "complete": "Completed"
      case "delete": "Deleted"
      default: "Done"
      }
    return ToolMutationDetail(label: "Already done", value: "\(verb) \(day) at \(time)")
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
      : ["Event", "Current Start", "Calendar", "Reminder", "Current Due", "List", "All-day"]
    details = request.details.filter { !ignored.contains($0.label) }.map {
      let words = $0.value.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).split(
        whereSeparator: \.isWhitespace)
      return ToolMutationDetail(label: $0.label, value: words.joined(separator: " "))
    }
  }

  func overlaps(_ other: Self) -> Bool {
    !Set(details.map(\.label)).isDisjoint(with: other.details.map(\.label))
  }
}

private extension ToolMutationRequest {
  func adding(_ detail: ToolMutationDetail) -> Self {
    Self(
      id: id, toolName: toolName, action: action, summary: summary, details: [detail] + details,
      resourceID: resourceID, isDestructive: isDestructive)
  }
}
