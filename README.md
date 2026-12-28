# FoundationModelsKit

Utilities for shipping apps and tools with Apple's Foundation Models framework.

FoundationModelsKit helps apps, CLIs, benchmarks, and developer tools use Foundation Models with runtime checks, Codable request and result types, schema conversion, token accounting, context recovery, and concrete tools.

It is designed to complement Apple's Foundation Models framework and Apple's Foundation Models Utilities. Use Apple's utilities for OpenAI-compatible `LanguageModel` adapters and extensions to FoundationModels itself. Use FoundationModelsKit when you need app, CLI, or benchmark support around on-device and Private Cloud Compute execution.

## Products

The package exposes four products:

- `FoundationModelsKit`: runtime inspection, capability use cases, model configuration, schemas, token accounting, transcript utilities, error projection, and conversation state.
- `FoundationModelsTools`: `Tool` implementations for Apple platform capabilities and web services. This product re-exports `FoundationModelsKit`.
- `FoundationModelsToolsTestSupport`: in-memory Calendar and Reminders services, scripted confirmation, and deterministic fixtures for downstream tests.
- `FoundationModelEvaluation`: runtime fingerprints, repeatable evaluation traces, and Feedback Assistant attachments. It depends on `FoundationModelsKit`.

## What Is Included

### Runtime Readiness

Inspect whether Foundation Models can actually run in the current process.

- On-device availability
- Private Cloud Compute availability
- PCC entitlement status
- PCC quota state
- Supported language metadata
- Codable status models for logs, CLIs, and benchmarks

```swift
import FoundationModelsKit

let inspector = FoundationModelsRuntimeInspector()
let onDevice = inspector.status(for: .onDevice)
let pcc = inspector.status(for: .privateCloudCompute)

if pcc.isRunnableInCurrentProcess {
    print("Nothing blocks a PCC request.")
} else {
    print("PCC unavailable: \(pcc.reason?.rawValue ?? "unknown")")
}
```

The entitlement can be read only on macOS. iOS has no public API for it, so `pcc.authorization` is `.unknown` there and the inspector doesn't report PCC as blocked. An app without the entitlement finds out when its request fails.

### Environment Diagnostics

`FoundationModelEnvironmentDiagnostics` combines runtime availability with observable OS, build, simulator, locale, device, and boot-volume facts. It returns typed issues and recovery actions for known blockers such as a disabled Apple Intelligence setting, an ineligible device, missing PCC entitlement, external macOS boot volume, or mismatched SDK and Simulator versions.

```swift
let report = FoundationModelEnvironmentDiagnostics().report(for: .onDevice)

if report.canAttemptRequest {
    // The request result is still authoritative.
    runGeneration()
} else {
    present(report.issues)
}
```

The report states its blind spots. Public APIs don't expose tool-specific model asset readiness, the simulator host OS version, or reliable VM detection, so diagnostics never infer those states from general model availability.

### Generation Use Cases

Wrap Foundation Models calls in request and result types that are easy to test, serialize, and record.

```swift
import FoundationModelsKit

let request = FoundationModelTextGenerationRequest(
    prompt: "Explain actor isolation in one paragraph.",
    systemPrompt: "Answer for a Swift developer.",
    generationOptions: FoundationModelGenerationOptions(
        temperature: 0.3,
        maximumResponseTokens: 300
    ),
    context: FoundationModelInvocationContext(source: .cli)
)

let result = try await FoundationModelTextGenerationUseCase().execute(request)
print(result.content)
```

On iOS 27 and macOS 27, text-generation requests can include labeled image files through Apple's [multimodal prompting APIs](https://developer.apple.com/documentation/foundationmodels/analyzing-images-with-multimodal-prompting). Labels are stable identifiers the model can use to distinguish attachments. The native `Attachment` bridge is compiler- and availability-gated, so text-only requests remain compatible with OS 26.

```swift
let image = FoundationModelImageAttachment(
    label: "receipt",
    imageURL: receiptURL,
    orientation: .right
)
let request = FoundationModelTextGenerationRequest(
    prompt: "List the merchant, date, and total shown in this image.",
    imageAttachments: [image],
    context: FoundationModelInvocationContext(source: .app)
)

let result = try await FoundationModelTextGenerationUseCase().execute(request)
```

Before execution, `FoundationModelsTextGenerator` requires unique nonempty labels, local nonempty image files recognized by Image I/O, at most eight attachments, and at most 20 MiB per attachment. Those package safety budgets are configurable with `FoundationModelImageAttachmentPolicy`; they are not claims about the model's own limits. Image prompting requires the Xcode 27 SDK and an iOS 27 or macOS 27 runtime.

Available use cases include:

- `FoundationModelTextGenerationUseCase`
- `FoundationModelStreamingTextGenerationUseCase`
- `FoundationModelStructuredGenerationUseCase`
- `FoundationModelDynamicSchemaGenerationUseCase`
- `FoundationModelAvailabilityUseCase`
- `FoundationModelRuntimeInspectionUseCase`
- `FoundationModelQuotaUsageInspectionUseCase`
- `FoundationModelSupportedLanguagesUseCase`

### Coordinated Runtime Fallback

`FoundationModelExecutionCoordinator` serializes calls across app-supplied sessions and opens a durable circuit after rate limits, quota exhaustion, network failures, or unavailable PCC service. A request error controls routing; availability and quota checks remain advisory.

Each fallback route must come from the app. Before crossing runtimes, its `prepareForFallback` closure receives a `FoundationModelRouteTransition`, which is where the app should compact or rebuild a PCC transcript for the smaller on-device context. The coordinator won't retry guardrail violations, refusals, decoding failures, or a request marked `mayHaveSideEffects`.

Successful and failed executions carry a `FoundationModelRoutingTrace` containing attempted runtimes, the selected runtime, projected failures, cooldowns, circuit state, and the retry decision. `FoundationModelDefaultsCircuitStore` persists circuit state; tests can inject `FoundationModelInMemoryCircuitStateStore`.

### Model Configuration and Adapters

FoundationModelsKit supports Apple's on-device Foundation Models runtime and Private Cloud Compute runtime where available. It also supports Apple Foundation Models adapter files through `SystemLanguageModel.Adapter`.

```swift
import FoundationModelsKit

let adapterURL = URL(fileURLWithPath: "/path/to/model.fmadapter")
let request = FoundationModelTextGenerationRequest(
    prompt: "Summarize this document.",
    adapterURL: adapterURL,
    context: FoundationModelInvocationContext(source: .app)
)

let result = try await FoundationModelTextGenerationUseCase().execute(request)
```

OpenAI-compatible hosted models are intentionally not duplicated here. Use Apple's Foundation Models Utilities for that adapter, then use FoundationModelsKit for runtime status, schema conversion, token accounting, and run metadata.

### Schema Utilities

Decode and validate a supported JSON Schema subset, then convert it into a Foundation Models `GenerationSchema`.

```swift
import FoundationModelsKit

let schema = try JSONDecoder().decode(
    FoundationModelsJSONSchema.self,
    from: Data("""
    {
      "title": "BookRecommendation",
      "type": "object",
      "properties": {
        "title": { "type": "string" },
        "reason": { "type": "string" }
      },
      "required": ["title", "reason"],
      "additionalProperties": false
    }
    """.utf8)
)

try schema.validate()
let generationSchema = try schema.generationSchema(rootName: "BookRecommendation")
```

The schema utilities are built for CLIs, benchmarks, and user-authored schema files. They report exact JSON pointer-style paths for unsupported keywords and invalid declarations.

### Token Accounting and Context Budgets

Use transcript token utilities to estimate context size, inspect model token usage, and trim transcript entries before context overflow becomes a user-visible failure.

```swift
import FoundationModels
import FoundationModelsKit

let transcript = Transcript(entries: [
    .prompt(Transcript.Prompt(segments: [
        .text(Transcript.TextSegment(content: "Explain Foundation Models."))
    ]))
])

let estimate = transcript.safeEstimatedTokenCount
let trimmed = transcript.entriesWithinTokenBudget(4_096)
```

`safeEstimatedTokenCount` stays above Apple's count for ordinary text, tools, schemas and images. Long runs of Tamil digits, Base64, rare Chinese characters or UUIDs can still exceed it.

For conversations with images, use the async versions, such as `entriesWithinTokenBudget(_:using:)`. The synchronous estimate counts every image at the highest price, so it keeps fewer turns than fit.

FoundationModelsKit also normalizes model-reported usage through `ModelTokenUsage`, including cached input tokens and reasoning output tokens where the framework exposes them.

### Conversation Engine

`FoundationModelConversationEngine` is a small runtime for app and CLI chat surfaces. It handles:

- Prompt validation
- Streaming and one-shot responses
- Cancellation
- Runtime switching
- Reasoning options for PCC
- Adapter-safe defaults
- Sliding-window context trimming
- Summary-based context-overflow recovery
- Token usage snapshots

```swift
import FoundationModelsKit

let engine = FoundationModelConversationEngine(
    configuration: FoundationModelConversationConfiguration(
        baseInstructions: "You are a concise Swift assistant.",
        summaryInstructions: "Summarize the conversation for continuation.",
        summaryPromptPreamble: "Create a compact continuation summary.",
        conversationUserLabel: "User:",
        conversationAssistantLabel: "Assistant:",
        continuationNote: "Continue naturally from the summary.",
        enableSlidingWindow: true
    )
)

let answer = try await engine.sendMessage("What does Sendable protect?")
print(answer)
```

When a conversation no longer fits the context, the engine summarizes it and then answers from
the summary. On a busy Mac this took about 40 seconds for a conversation of 8,000 tokens and 80 to
90 seconds for 16,000. `isSummarizing` is the only sign of it, so show that state and offer a way to
stop with `cancelActiveResponse()`. The summary also loses detail: in tests with a context of 8,192
tokens, a fact from the middle of the conversation survived 1 time in 6, and at four times the context
nearly every fact was lost. The model may then invent an answer. Keep facts that must survive in your
own storage. After the summary, the engine sends the message again. If tools already ran for it, OS 27
answers from their results without running a tool again, and OS 26 throws the overflow error instead.

With Xcode 27 on iOS 27 or macOS 27, pass `toolCallingMode: .disallowed` to answer from
the current conversation without invoking any configured tools for that request.

```swift
let options = try FoundationModelGenerationOptions(toolCallingMode: .disallowed)
let answer = try await engine.sendMessage("Summarize what we already know.", generationOptions: options)
```

Constructing or decoding explicit tool-disallowed options throws on unsupported
toolchains or runtimes. Omitting the option keeps the model's default tool behavior.

### Error Projection

Foundation Models errors change across SDK generations. `FoundationModelErrorProjection` maps framework errors into stable categories for logs, CLIs, UI, and benchmark reports.

```swift
do {
    _ = try await FoundationModelTextGenerationUseCase().execute(request)
} catch {
    if let projection = FoundationModelErrorProjection.project(error) {
        print(projection.category.rawValue)
    }
}
```

### Generated Tool Execution Policy

`FoundationModelToolExecutionPolicy` owns one turn's tool budget. It validates generated JSON before app code runs, detects repeated `(tool, arguments)` calls, and caps calls, repairs, elapsed time, and actual output tokens.

The validator supports required properties, string or numeric enums, integer and number ranges, arrays, `anyOf`, and discriminated unions. Policy decisions return typed `loopDetected`, `invalidArguments`, `budgetExceeded`, `authorizationDenied`, or `confirmationRequired` results. A side-effecting call must choose app-owned confirmation or a nonempty idempotency key.

```swift
let policy = FoundationModelToolExecutionPolicy(
    budget: FoundationModelToolExecutionBudget(
        maxCalls: 6,
        maxRepairs: 2,
        maxDuration: .seconds(10),
        maxOutputTokens: 256
    )
)

let arguments = try FoundationModelToolValue(generatedContent: generatedArguments)
let result = try await policy.execute(
    tool: "lookup",
    arguments: arguments,
    schema: toolSchema,
    outputTokenEstimator: estimateOutputTokens
) {
    try await lookup(arguments)
}
```

#### App Authorization and User Confirmation

Platform permission, app authorization, and user confirmation are separate decisions. A system framework may permit access while the current actor, account, resource, or capability scope remains unauthorized. Confirmation approves one proposed side effect; it never grants that underlying authorization.

Pass a `FoundationModelToolExecutionAuthorizing` implementation when a tool needs an app-owned policy check. The implementation can capture current account and resource state without exposing those domain concepts to the model or the package.

```swift
struct ResourceAuthorizer: FoundationModelToolExecutionAuthorizing {
    let accessStore: AccessStore

    func authorize(
        _ request: FoundationModelToolAuthorizationRequest,
        arguments: FoundationModelToolValue
    ) async -> FoundationModelToolAuthorizationDecision {
        guard await accessStore.canExecute(tool: request.toolName, arguments: arguments) else {
            return .denied(.init(code: "resource_access_denied"))
        }
        return .allowed
    }
}

let result = try await policy.execute(
    tool: "update-record",
    arguments: arguments,
    schema: toolSchema,
    effect: .sideEffect(.confirmation),
    authorizer: ResourceAuthorizer(accessStore: accessStore),
    confirmer: confirmationProvider,
    outputTokenEstimator: estimateOutputTokens
) {
    try await updateRecord(arguments)
}
```

For a confirmed side effect, the policy checks authorization before presenting confirmation and re-evaluates it immediately before execution. This catches access revoked while confirmation UI is visible. Read-only and idempotent calls are checked immediately before execution. Denials carry an app-defined, non-sensitive code and never run tool code.

A denied call is final for that policy: it still counts toward the call budget and loop detection, so re-submitting the same tool and arguments returns `loopDetected`. A denied idempotent call releases its key, so a corrected call can reuse it. The policy awaits the authorizer without applying `maxDuration`; bound its latency in the implementation and deny on timeout.

The authorizer supervises model-directed execution but does not replace authorization enforcement inside the app service that performs the operation. The service remains authoritative for current access and resource invariants.

Omitting the authorizer preserves existing behavior and means the host app has determined that no additional app-owned authorization gate is required for that call.

### Typed Tool Result Routing

`FoundationModelToolResultRouter` collects the final decision for each tool call and maps successful outputs into an app-defined enum. This avoids forcing several tool result types through one generated response type.

```swift
enum HealthOutcome: Sendable {
    case sleep(SleepSummary)
    case exercise(ExerciseSummary)
}

let router = FoundationModelToolResultRouter<HealthOutcome>()
try await router.recordSuccess(
    tool: "sleep",
    arguments: generatedArguments,
    outcome: .sleep(summary)
)

switch await router.routingResult() {
case .none:
    break
case .one(let outcome):
    present(outcome)
case .many(let outcomes):
    presentAll(outcomes)
}
```

The router keeps actor insertion order and doesn't pick one result when several tools succeed. It stores only an argument fingerprint by default; apps must opt in before raw generated arguments are retained. A fingerprint hides the original value from ordinary logs, but it isn't anonymization for low-entropy arguments.

### Evaluation Evidence

Add `FoundationModelEvaluation` when an app or benchmark needs evidence that survives OS and device changes. `FoundationModelRuntimeFingerprint.capture()` records OS version and build, device identifier, locale, runtime, context size, and the public model variant when the SDK exposes it.

`FoundationModelEvaluationRunner` records ordered tool events, repair count, latency, token usage, schema validity, refusal or error category, and final success without collecting prompt or response text. `FoundationModelFeedbackBundleBuilder` can pair that trace with `LanguageModelSession.logFeedbackAttachment`; Apple's attachment may contain session content, so consent and redaction stay with the app.

For deterministic tests, wrap any `FoundationModelTextGenerating` implementation in `FoundationModelRecordingTextGenerator`, export its `FoundationModelTextGenerationCassette`, then load that cassette with `FoundationModelReplayTextGenerator`. Replays match every semantic request field except the correlation ID and consume repeated recordings in their original request order.

```swift
let recorder = FoundationModelRecordingTextGenerator(base: liveGenerator)
_ = try await recorder.generateText(for: request)
let cassette = await recorder.cassette()

let replay = try FoundationModelReplayTextGenerator(cassette: cassette)
let deterministicResult = try await replay.generateText(for: request)
```

Cassette format 2 contains complete prompts, instructions, adapter URLs, and responses while remaining able to replay format 1 text-only fixtures. Creating or exporting one is an explicit app decision. Image attachments are the exception: `FoundationModelRecordingTextGenerator` validates each file and records only its label, orientation, Image I/O type, byte count, and SHA-256 digest. It never copies image pixels or local file URLs into a cassette. Replay matches the digest, so identical content can move to a different path, but replay still reads each file-backed attachment in the incoming request; to replay without the file, pass `FoundationModelImageAttachment.metadataOnly(_:)` with the recorded descriptor. The recorder fingerprints each file before forwarding the request and the model reads it later, so files must not change while a request is in flight. Labels are sent to the model and stored verbatim, so don't derive them from file names or user data. A content digest can still identify predictable or previously known material; treat it as pseudonymous metadata rather than anonymization.

Directly encoding `FoundationModelTextGenerationRequest`, or a record or cassette built from one, preserves executable image file URLs. Use the recording wrapper when exporting fixtures, and apply the same review and storage policy to prompt and response text. `FoundationModelEvaluationSnapshot` removes run IDs, dates, and latency so checked-in golden comparisons report drift only in stable evaluation fields.

### Tools

`FoundationModelsTools` provides tools for real app capabilities. Calendar and Reminders reads are separate from mutations. Mutation tools cannot be initialized without an app-owned confirmation provider, and model-authored arguments never contain an approval flag.

```swift
import FoundationModels
import FoundationModelsTools

let confirmation = ToolMutationConfirmationHandler { request in
    // Present request.summary and request.details in app-owned UI.
    let approved = await confirmationUI.confirm(request)
    return approved
        ? .approved()
        : .denied(reason: "The user cancelled the change.")
}

// Share one long-lived EventKit store between each domain's read and mutation tools.
let calendar = EventKitCalendarService()
let reminders = EventKitRemindersService()

let session = LanguageModelSession(
    tools: [
        WeatherTool(),
        CalendarReadTool(service: calendar),
        RemindersReadTool(service: reminders),
        CalendarMutationTool(service: calendar, confirmation: confirmation),
        RemindersMutationTool(service: reminders, confirmation: confirmation)
    ]
)

let response = try await session.respond(
    to: "Check the weather and help me plan tomorrow morning."
)
```

Available tools:

- `WeatherTool`: current weather through OpenMeteo
- `WebTool`: Exa-backed web search
- `WebMetadataTool`: page title, description, and image metadata
- `ContactsTool`: search, read, and create contacts; it does not read contact notes, which need an Apple-granted entitlement
- `CalendarReadTool`: query and read events
- `CalendarMutationTool`: create and update events after app-owned confirmation
- `RemindersReadTool`: query reminders
- `RemindersMutationTool`: create, update, complete, and delete reminders after app-owned confirmation
- `LocationTool`: current location, geocoding, reverse geocoding, place search, and distance
- `HealthTool`: authorized HealthKit reads
- `MusicTool`: Apple Music search and playback controls

The tools preserve platform permission boundaries. They do not fabricate unavailable Health, Contacts, Calendar, Location, Music, or Reminders data.

### Mutation Safety

Calendar and Reminders use four public boundaries:

1. Read services (`CalendarReading` and `RemindersReading`) expose no write methods.
2. Mutation services (`CalendarMutating` and `RemindersMutating`) are injected into mutation-only tools.
3. `ToolMutationConfirming` belongs to the host app and reviews the exact `ToolMutationRequest` immediately before execution.
4. Every executed mutation returns a typed `ToolMutationReceipt`, including the committed resource identifier. Failures throw `ToolMutationExecutionError` with the same receipt.

A request that repeats a completed mutation, for example because a stopped message is sent again, carries an "Already done" detail with the time. It still needs a decision, so show `request.details` to the person. Tools that share a `ToolMutationConfirmationHandler` share this memory, also when they are created again; with your own `ToolMutationConfirming` type it lasts as long as the tool. It is not saved between launches.

EventKit gives every occurrence of a repeating event the same identifier. The tools therefore return `CalendarEventRecord.occurrenceID` as the event ID, and updating a repeating event with its bare `id` is refused. An occurrence is found by its ID up to two years from its original date.

A calendar or reminder list name that does not exist fails instead of falling back to the default, and the error text lists the names of the writable ones. An update cannot move an event or reminder: naming a calendar or list other than its current one fails before confirmation. The model sees these texts only if your app passes the error back to it; otherwise the error ends the response.

The model cannot count days reliably, so the calendar and reminder tools ask it for the day in words, such as `Friday 15:00`, `tomorrow 15:00` or `day 2 15:00`, and for an end as a time, a length such as `90 minutes`, or `all day`. They work out the dates themselves: a weekday or a date without a year is the next one. A new date before today, or one without a year that is more than ten months away, is handed back to the model once with the coming days; a past date that is sent again is accepted. A date that cannot be read is handed back too, and nothing is saved. The confirmation shows each date with its weekday and year, and for a calendar update what each change replaces, as `old → new`. `CalendarReadTool` only looks ahead, so it cannot answer "last Friday".

Receipts distinguish `.notAttempted`, `.notCommitted`, `.committed`, and `.unknown`. An EventKit error after a save begins is intentionally `.unknown`; callers must not claim that a retry is safe when the system cannot prove whether the first write committed.

The old `CalendarTool` and `RemindersTool` remain source-compatible for migration, but are deprecated. Their zero-argument initializers are read-capable and fail closed with a `.confirmationRequired` receipt for every mutation. Pass a confirmation provider explicitly, or migrate to the split tools.

For tests, add the `FoundationModelsToolsTestSupport` product and inject `InMemoryCalendarService`, `InMemoryRemindersService`, and `ScriptedToolMutationConfirmer`. No Calendar or Reminders permission is needed for these fixtures.

## Requirements

- macOS 26.0+
- iOS 26.0+
- Swift 6.2+
- Xcode 26.0+

Private Cloud Compute APIs and some reasoning controls require newer SDK/runtime availability and are guarded in code.

## Installation

Add the package dependency:

```swift
dependencies: [
    .package(
        url: "https://github.com/rryam/FoundationModelsKit.git",
        from: "4.2.1"
    )
]
```

Use only the products needed by each target:

```swift
.target(
    name: "YourTarget",
    dependencies: [
        .product(
            name: "FoundationModelsKit",
            package: "FoundationModelsKit"
        ),
        .product(
            name: "FoundationModelsTools",
            package: "FoundationModelsKit"
        ),
        .product(
            name: "FoundationModelEvaluation",
            package: "FoundationModelsKit"
        )
    ]
)
```

Add `FoundationModelsToolsTestSupport` only to targets that need fixtures:

```swift
.testTarget(
    name: "YourTargetTests",
    dependencies: [
        .product(
            name: "FoundationModelsToolsTestSupport",
            package: "FoundationModelsKit"
        )
    ]
)
```

## Privacy and Keys

Some tools require platform permissions and usage descriptions:

- Calendar: `NSCalendarsUsageDescription`
- Contacts: `NSContactsUsageDescription`
- Health: `NSHealthShareUsageDescription`
- Location: `NSLocationWhenInUseUsageDescription`
- Music: `NSAppleMusicUsageDescription`
- Reminders: `NSRemindersUsageDescription`

`WebTool` uses Exa and requires an API key. Do not ship API keys inside a client app bundle. Prefer a server endpoint that stores the key in an environment variable and forwards only the safe request shape from your app.

## Relationship to Apple's Utilities

FoundationModelsKit is intentionally complementary to Apple's Foundation Models Utilities.

Use Apple's utilities for:

- OpenAI-compatible `LanguageModel` adapters
- Protocol-native `DynamicProfile` helpers
- Generic model-facing skills if Apple keeps them in that package

Use FoundationModelsKit for:

- Runtime and PCC readiness checks
- Codable request and result types
- Codable execution metadata
- Error projection
- JSON Schema validation and conversion
- Token accounting
- Conversation recovery
- Request serialization, durable circuits, and explicit runtime fallback
- Runtime tool-argument validation and per-turn execution budgets
- Model evaluation traces and Feedback Assistant bundles
- Concrete Apple platform tools
- App, CLI, and benchmark workflows

## Validation

Run the package checks locally:

```bash
swift build
swift test
```

## License

See [LICENSE](LICENSE).
