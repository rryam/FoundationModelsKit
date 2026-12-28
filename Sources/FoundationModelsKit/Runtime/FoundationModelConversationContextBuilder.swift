import Foundation
import FoundationModels

public enum FoundationModelConversationContextBuilder {
    public static func conversationText(
        from transcript: Transcript,
        userLabel: String,
        assistantLabel: String
    ) -> String {
        transcript.compactMap { entry in
            switch entry {
            case .prompt:
                guard let text = entry.textContentJoined() else { return nil }
                return "\(userLabel) \(text)"
            case .response:
                guard let text = entry.textContentJoined() else { return nil }
                return "\(assistantLabel) \(text)"
            case .toolCalls(let toolCalls):
                return "Tool Call: \(toolCalls.id)"
            case .toolOutput(let toolOutput):
                guard let text = toolOutput.segments.textAndJSON() else { return nil }
                return "Tool Output (\(toolOutput.toolName)): \(text)"
            default:
                return nil
            }
        }
        .joined(separator: "\n\n")
    }

    public static func contextInstructions(
        baseInstructions: String,
        summary: FoundationModelConversationSummary,
        continuationNote: String? = nil
    ) -> String {
        var contextInstructions = """
        \(baseInstructions)

        You are continuing a conversation with a user. Here's a summary of your previous conversation:

        \(summaryText(summary))
        """

        if let continuationNote, !continuationNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            contextInstructions += "\n\n\(continuationNote)"
        }

        return contextInstructions
    }

    static func summaryText(_ summary: FoundationModelConversationSummary) -> String {
        """
        CONVERSATION SUMMARY:
        \(summary.summary)

        KEY TOPICS DISCUSSED:
        \(summary.keyTopics.foundationModelBulletList())

        USER PREFERENCES/REQUESTS:
        \(summary.userPreferences.foundationModelBulletList())
        """
    }
}

private extension Array where Element == String {
    func foundationModelBulletList(prefix: String = "• ") -> String {
        guard !isEmpty else { return "\(prefix)None recorded yet" }
        return map { "\(prefix)\($0)" }.joined(separator: "\n")
    }
}
