import FoundationModels
import Synchronization

/// Notes whether a request ran a tool. Before OS 27, a failed request does not reliably leave that in the transcript.
final class FoundationModelToolRunTracker: Sendable {
    private let ranTool = Mutex(false)

    var hasRunTool: Bool { ranTool.withLock { $0 } }

    func setHasRunTool(_ value: Bool) {
        ranTool.withLock { $0 = value }
    }

    func trackingBeforeOS27(_ tools: [any Tool]) -> [any Tool] {
        #if compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) { return tools }
        #endif
        return tools.map(tracking)
    }

    func tracking(_ tool: any Tool) -> any Tool {
        func wrap(_ tool: some Tool) -> any Tool { TrackedTool(base: tool, tracker: self) }
        return wrap(tool)
    }
}

private struct TrackedTool<Base: Tool>: Tool {
    let base: Base
    let tracker: FoundationModelToolRunTracker

    var name: String { base.name }
    var description: String { base.description }
    var parameters: GenerationSchema { base.parameters }
    var includesSchemaInInstructions: Bool { base.includesSchemaInInstructions }

    func call(arguments: Base.Arguments) async throws -> Base.Output {
        tracker.setHasRunTool(true)
        return try await base.call(arguments: arguments)
    }
}
