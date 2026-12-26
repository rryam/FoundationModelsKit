import FoundationModels

extension Sequence where Element == Transcript.Entry {
    /// Shortens the tool results if together they need more than `budget` tokens.
    func shorteningToolOutputs(toTokens budget: Int) -> (entries: [Transcript.Entry], isShortened: Bool) {
        let entries = Array(self)
        let sizes = entries.map { entry -> Int in
            guard case .toolOutput(let output) = entry else { return 0 }
            return estimateTokens(from: output.segments.textAndJSON() ?? "")
        }
        guard let limit = commonLimit(for: sizes, budget: budget) else { return (entries, false) }
        let shortened = zip(entries, sizes).map { entry, size in
            guard size > limit, case .toolOutput(let output) = entry else { return entry }
            return .toolOutput(output.shortened(toTokens: limit))
        }
        return (shortened, shortened != entries)
    }
}

private extension Transcript.ToolOutput {
    /// Shortens each long field on its own, so that a long list of IDs doesn't push out the content after it.
    func shortened(toTokens budget: Int) -> Self {
        var fields: [String] = []
        for segment in segments {
            if case .structure(let structure) = segment,
               case .structure(let properties, let orderedKeys) = structure.content.kind {
                fields += orderedKeys.map { "\($0): \(properties[$0]?.jsonString ?? "null")" }
            } else if let text = [segment].textAndJSON() {
                fields.append(text)
            }
        }
        let sizes = fields.map { estimateTokens(from: $0) }
        guard let limit = commonLimit(for: sizes, budget: budget) else { return self }
        let text = zip(fields, sizes).map { field, size in
            guard size > limit else { return field }
            return field.prefix(field.count * limit / size) + "… [The rest is missing.]"
        }
        .joined(separator: "\n")
        return Self(id: id, toolName: toolName, segments: [.text(.init(content: text))])
    }
}

/// The largest size each part may have so that all parts fit together, or `nil` if they already fit.
private func commonLimit(for sizes: [Int], budget: Int) -> Int? {
    var remaining = budget
    let ascending = sizes.sorted()
    for (index, size) in ascending.enumerated() {
        let share = remaining / (ascending.count - index)
        if size > share { return share }
        remaining -= size
    }
    return nil
}
