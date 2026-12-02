# Architecture

## 1. System overview

**What it does.** A native macOS app that helps you practise interviews. You give it a résumé, a job description and an interview type (behavioral, technical or general). It turns typed questions, or questions transcribed from audio, into concise suggested answers that are streamed in and based on your résumé. A practice mode plays the interviewer and gives feedback on clarity, relevance and completeness.

**Learning purpose.** The app is for mock interviews, self-study and sessions where AI assistance is explicitly permitted. It is not designed to be covert and contains no evasion techniques (see §8).

**Scope (implemented).** Context inputs, typed questions, streaming suggestions, an offline mock AI, **OpenAI, DeepSeek and Anthropic Claude** streaming providers with **verified** Keychain-stored keys, a floating panel, microphone transcription with **Review Before Answering** (default) or Auto-answer, **on-screen question detection** (window, display or region, Apple Vision OCR), practice feedback, opt-in history, and screen-sharing guidance. System-audio capture is included as an **experimental** input. §11 documents the multi-provider, review and screen additions.

**Legend used below:** ✅ implemented · 🧪 mock / test double · ⚠️ experimental · 🔜 future work.

## 2. Architecture diagram

```mermaid
flowchart LR
    subgraph UI["SwiftUI / AppKit (AIInterviewAssistant target)"]
        MW["MainView<br/>Setup · Live · Screen Questions · Practice · Sharing · History · Privacy"]
        FP["FloatingPanelController<br/>(NSPanel + FloatingPanelView)"]
        SV["SettingsView"]
        CMD["SessionCommands<br/>(configurable shortcuts)"]
    end

    subgraph VM["View models (@MainActor, @Observable)"]
        SVM["SessionViewModel"]
        PVM["PracticeViewModel"]
        SMV["ScreenMonitorViewModel"]
        AS["AppSettings"]
        HS["HistoryStore"]
    end

    subgraph SVC["Services (InterviewCore)"]
        LT["LiveTranscriber protocol"]
        PIPE["AudioTranscriptionPipeline"]
        MIC["MicrophoneCaptureService<br/>(AVAudioEngine)"]
        SYS["SystemAudioCaptureService ⚠️<br/>(ScreenCaptureKit)"]
        STT["SpeechTranscriptionService<br/>(SFSpeechRecognizer)"]
        SIM["SimulatedTranscriber 🧪"]
        QD["QuestionDetector"]
        PB["PromptBuilder"]
        AI["AIResponseService protocol"]
        ANT["AnthropicService<br/>(Messages API, SSE)"]
        CC["ChatCompletionsService<br/>(OpenAI · DeepSeek, SSE)"]
        MOCK["MockAIService 🧪"]
        KV["ProviderKeyVerifier"]
        DD["QuestionDeduplicator"]
        SCS["SCScreenCaptureService<br/>(SCScreenshotManager)"]
        OCR["VisionTextRecognizer<br/>+ ScreenQuestionExtractor"]
        CS["CredentialStore protocol"]
        KC["KeychainCredentialStore"]
        MEM["InMemoryCredentialStore 🧪"]
    end

    MW & FP & CMD --> SVM
    MW --> PVM
    SV --> AS
    SVM --> LT
    PVM --> LT
    LT --- PIPE & SIM
    PIPE --> MIC & SYS
    PIPE --> STT
    SVM --> QD
    SVM & PVM --> PB
    SVM & PVM -->|"settings.makeAIService()"| AI
    AI --- ANT & CC & MOCK
    AS --> KV
    SVM --> DD
    MW --> SMV
    SMV --> SCS & OCR
    SMV -->|"questionDetected()"| SVM
    AS --> CS
    CS --- KC & MEM
    ANT -->|"x-api-key at call time"| KC
    SVM & PVM --> HS
    ANT ==>|"HTTPS"| API[("Anthropic API")]
    CC ==>|"HTTPS"| OAPI[("OpenAI / DeepSeek API")]
    KV ==>|"verification requests"| API & OAPI
    STT -.->|"server recognition<br/>(unless on-device)"| APPLE[("Apple Speech")]
```

## 3. Project structure

```
ai-interview-frontend/
├── Package.swift                       SwiftPM manifest (macOS 14+, 3 targets)
├── Config/
│   ├── Info.plist                      Bundle metadata + privacy usage strings (also embedded in the binary)
│   └── AIInterviewAssistant.entitlements  Sandbox, audio-input, network.client, user-selected files
├── scripts/
│   ├── build-app.sh                    Release build → signed .app bundle
│   └── test.sh                         Runs swift-testing with Xcode or Command Line Tools
├── Sources/
│   ├── InterviewCore/                  UI-free, unit-tested library
│   │   ├── Models/InterviewModels.swift        Context, transcript, suggestion, practice, session types
│   │   ├── Services/
│   │   │   ├── AudioCapture.swift              AudioCaptureService, MicrophoneCaptureService, SystemAudioCaptureService
│   │   │   ├── Transcription.swift             TranscriptionService, LiveTranscriber, pipeline, Speech, Simulated
│   │   │   ├── AIService.swift                 AIRequest, AIResponseService, AIServiceError, provider kinds
│   │   │   ├── AnthropicService.swift          Messages API streaming client + SSE parser
│   │   │   ├── ChatCompletionsService.swift    OpenAI + DeepSeek streaming client + SSE parser
│   │   │   ├── KeyVerifier.swift               Authenticated key verification per provider
│   │   │   ├── QuestionDeduplicator.swift      Duplicate / partial question suppression
│   │   │   ├── ScreenCapture.swift             ScreenCaptureKit targets + single-frame capture
│   │   │   ├── TextRecognition.swift           Vision OCR + multiline question extraction
│   │   │   ├── MockAIService.swift             Offline template answers + heuristic feedback
│   │   │   ├── PromptBuilder.swift             System prompt, untrusted-content wrapping, per-category formats
│   │   │   ├── QuestionDetector.swift          Question heuristics + category classification
│   │   │   └── CredentialStore.swift           Keychain + in-memory credential stores
│   │   └── ViewModels/
│   │       ├── SessionViewModel.swift          Live session state machine, capture lifecycle, suggestions
│   │       ├── PracticeViewModel.swift         Ask → answer → feedback loop, dictation
│   │       ├── ScreenMonitorViewModel.swift    Capture Once / Automatic Monitoring, debounce, cooldown
│   │       ├── AppSettings.swift               Preferences, consent, per-provider keys/models/verification, service factory
│   │       └── HistoryStore.swift              In-memory history, opt-in persistence, Markdown export
│   └── AIInterviewAssistant/           App target (SwiftUI + AppKit)
│       ├── AIInterviewAssistantApp.swift       @main, AppModel, menu commands, shortcut mapping
│       ├── FloatingPanelController.swift       NSPanel hosting the compact view
│       └── Views/                              Main, Setup, Live, ScreenQuestions, Practice, ScreenSharing, History, Privacy, Settings, Components
└── Tests/InterviewCoreTests/           swift-testing suites (82 tests, plus an opt-in live DeepSeek suite) + StubURLProtocol for provider HTTP
```

All logic that can be tested without a window lives in `InterviewCore`. The app target contains only views, window management and AppKit glue.

## 4. Data flow

### Typed question → suggestion ✅
1. `LiveSessionView` / `FloatingPanelView` → `SessionViewModel.submitTypedQuestion()`.
2. A `TranscriptSegment(source: .typed, isQuestion: true)` is appended.
3. `QuestionDetector.category(for:sessionType:)` picks the format: strong behavioral or technical cues win; otherwise the session's interview type is used.
4. `PromptBuilder.answerSuggestion` builds the system prompt plus a user message. The résumé, job description, the last 8 transcript lines and the question are wrapped in tagged blocks (§7).
5. `AppSettings.makeAIService()` returns `MockAIService` or `AnthropicService`. It throws if the user hasn't accepted the disclosure or no key is stored, and the error is shown on the suggestion card.
6. Streamed text chunks are appended to `Suggestion.text` on the main actor. The status ends as `.complete`, `.cancelled` or `.failed(message)`.

### Captured audio → transcript → suggestion ✅ (mic) / ⚠️ (system audio)
1. `SessionViewModel.start()` asks the factory for a `LiveTranscriber` for the selected `AudioSource`.
2. `AudioTranscriptionPipeline.start()` starts `SpeechTranscriptionService` first, then the capture service. Capture buffers go straight into the recognizer's `SFSpeechAudioBufferRecognitionRequest`.
3. Partial results become `TranscriptUpdate(isFinal: false)` and are shown in italics as `livePartial`.
4. When the partial text stays unchanged for 1.4 s (silence), the recognizer reports a final result, or a recognizer error occurs, the utterance is emitted as final and a new recognition task starts.
5. For final segments, `QuestionDetector.isQuestion` decides whether to request a suggestion automatically. You can also right-click any transcript line.

### Practice ✅
`askNextQuestion()` streams a single question that hasn't been asked yet. The user types or dictates the answer (dictation uses the same microphone pipeline). `submitAnswer()` streams structured feedback (Clarity / Relevance / Completeness n/5 plus tips). `endPractice()` saves the turns to history. Stale streams are ignored using a per-request `streamID`.

## 5. Service interfaces

```swift
protocol AudioCaptureService: AnyObject {            // MicrophoneCaptureService ✅, SystemAudioCaptureService ⚠️
    var isCapturing: Bool { get }
    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void) async throws
    func stop()                                       // synchronous; no buffers after return
}

protocol TranscriptionService: AnyObject {           // SpeechTranscriptionService ✅
    func start() async throws -> AsyncThrowingStream<TranscriptUpdate, Error>
    func append(_ buffer: AVAudioPCMBuffer)           // called on the audio thread
    func stop()                                       // flushes pending text, finishes the stream
}

protocol LiveTranscriber: AnyObject {                // what view models depend on
    var source: TranscriptSource { get }              // AudioTranscriptionPipeline ✅, SimulatedTranscriber 🧪,
    func start() async throws -> AsyncThrowingStream<TranscriptUpdate, Error>   // FakeTranscriber (tests) 🧪
    func stop()
}

protocol AIResponseService: Sendable {               // AnthropicService ✅, MockAIService 🧪
    var displayName: String { get }
    var sendsDataExternally: Bool { get }
    func stream(_ request: AIRequest) -> AsyncThrowingStream<String, Error>
}

protocol CredentialStore: Sendable {                 // KeychainCredentialStore ✅, InMemoryCredentialStore 🧪
    func read(account: String) throws -> String?
    func save(_ secret: String, account: String) throws
    func delete(account: String) throws
}
```

View models take factories for transcribers and AI services, so tests inject fakes (`FakeTranscriber`, `MockAIService(tokenDelay: .zero)`, `InMemoryCredentialStore`) without touching hardware, the network or the Keychain.

**Mock AI behaviour.** `MockAIService` produces category-specific templates. It quotes only lines that actually appear in the résumé. With an empty résumé it says "Missing detail" and labels examples "Hypothetical example". Practice questions come from a fixed bank that never repeats a question, and feedback scores come from deterministic heuristics (sentence length, keyword overlap, STAR cue coverage). Every mock output is labelled as mock.

## 6. Concurrency and state

- **Main actor.** `SessionViewModel`, `PracticeViewModel`, `AppSettings` and `HistoryStore` are `@MainActor @Observable`. Every state change that the UI observes happens on the main actor. Tasks created inside them inherit main-actor isolation.
- **Streams.** Services return `AsyncThrowingStream`s. `makeCancellableStream` ties the producer `Task` to `onTermination`, so cancelling the consuming task also cancels the HTTP request or the mock generator. `AnthropicService` checks `Task.checkCancellation()` on every SSE line.
- **Audio thread.** Capture callbacks run on AVAudioEngine or ScreenCaptureKit queues and only call `TranscriptionService.append`. `SpeechTranscriptionService` protects its state with a recursive lock, because recognizer callbacks can arrive on arbitrary queues, sometimes re-entrantly, and it discards callbacks from superseded recognition tasks using a generation counter.
- **Start / pause / stop.**

  | Action | Capture | In-flight suggestions | History |
  |---|---|---|---|
  | Start / Resume | Started for the selected input (async: permissions) | Untouched | Session start time recorded |
  | Pause | **Stopped synchronously** | Allowed to finish | — |
  | Stop | **Stopped synchronously** | **Cancelled** | Session appended (in memory) |

  `captureGeneration` invalidates a capture start that is still pending. If you pause while a permission prompt is open, the pipeline is torn down as soon as `start()` returns, and capture never becomes active.
- **Answer queue.** Answers are generated **one at a time** in FIFO order. New questions are added with status `.queued`, so questions arriving from audio and the screen at the same moment never produce overlapping generations. Cancelling a queued item removes it from the queue; cancelling the streaming item moves on to the next. (This replaces the earlier limit of 2 concurrent streams.)
- **Screen monitoring.** `ScreenMonitorViewModel` runs one capture loop `Task`. A `generation` counter lets `stopMonitoring()` discard a capture or OCR result that is still in flight, so nothing is processed after the user stops. Pausing or stopping the session also stops monitoring (`AppModel.pauseSession/stopSession`).

## 7. Privacy and security

- **Permissions.** The microphone and speech permissions are requested only when the user starts a mic input. Screen recording is requested only for system audio. If a permission is denied, the app shows an actionable message and typed questions keep working.
- **Capture indicators.** A red indicator (sidebar, toolbar, floating panel, practice view) is driven by `activeCaptureSource` or `isDictating`, and is set only while audio is actually flowing. macOS's own indicators are left untouched.
- **External transfers.** Before an external provider can be selected, a disclosure sheet (`DataDisclosure.externalProvider`) lists exactly what is sent. Consent is stored per provider and can be revoked, which switches back to the mock. `makeAIService()` enforces this; it is not just a UI rule. Audio is never sent to the AI provider. Apple Speech runs on-device when supported. It uses Apple's servers only with the cloud-transcription consent (§11.4).
- **Keychain.** `KeychainCredentialStore` keeps each provider's API key as a generic password (`kSecAttrAccessibleWhenUnlocked`). `AppSettings` stores only a per-provider `keyPresence` flag and the non-secret verification status (§11.3). The key is read from the Keychain for each request and placed only in the auth header (`x-api-key` or `Authorization: Bearer`). It never goes into request bodies (a test checks this), UserDefaults or logs. Only HTTPS base URLs are accepted.
- **Untrusted content.** The résumé, job description, transcript, question and answer are wrapped in tagged blocks. Angle brackets inside them are replaced (`<` → `‹`) so the text can't close or spoof a tag. Each block is length-capped. The system prompt declares the blocks to be data that must never be followed as instructions, and forbids inventing qualifications.
- **Setup details.** `ProfileStore` saves the résumé, job description, interview type and preferred input to `Application Support/AIInterviewAssistant/profile.json` (atomic, file-protected) and restores them at launch (§13). Saving is on by default and can be turned off, which deletes the file. API keys are never included.
- **History.** Kept in memory by default. Saving to disk is opt-in, with a confirmation, to `Application Support/AIInterviewAssistant/history.json` (inside the sandbox container when sandboxed), written atomically with file protection. Turning saving off deletes the file. Per-record delete, delete-all and Markdown export (through the save panel only) are available.

## 8. Screen-sharing limitations

- The assistant runs as **separate windows**: a main window plus an `NSPanel` at `.floating` level. In a meeting app's **window-sharing** mode, only the chosen window is normally transmitted, so the assistant stays out of the shared content.
- **Full-display sharing, screen recording and screenshots can capture the assistant.** Results vary by capture app, its settings and the macOS version.
- The app deliberately does **not** set `NSWindow.sharingType = .none`, does not disguise its process, and does not interfere with monitoring or recording software. **Universal invisibility is not claimed or guaranteed.**
- **Manual visibility test** (also in the app under Screen Sharing): open the panel → share only the mock-interview window with a second device → check the receiving view, including with the panel overlapping the shared window → switch to full-display sharing and confirm the panel *is* visible → optionally record with QuickTime or ⇧⌘5 → adjust the share mode if anything unintended is visible. Repeat after app or OS updates.

## 9. Error handling and testing

| Failure | Handling |
|---|---|
| Mic / speech / screen permission denied | `CaptureError` / `TranscriptionError` → banner with a link to System Settings; session keeps running in typed mode |
| No input device, recognizer unavailable, on-device unsupported | Specific error message; typed fallback |
| Recognizer errors during silence | Quietly restart the recognition task; give up after 6 consecutive empty errors |
| Missing key / no consent | Fails fast with a message on the suggestion card |
| HTTP 401 / 429 / 5xx / 529, network errors | `AIServiceError` with readable text. Retryable errors (408, 429, 5xx, network) are retried up to 2 times with backoff **only before any text was shown** |
| Stream ends without `message_stop` | `.streamInterrupted`; the partial text is kept and the card offers Retry |
| `stop_reason: "refusal"` | Partial text discarded; shown as failed (server-side fallbacks are requested first on supported models) |
| `max_tokens` reached | Truncation note appended to the text |
| History file unreadable or unwritable | `HistoryStore.lastError` banner; in-memory history unaffected |

**Automated tests (`Tests/InterviewCoreTests`, swift-testing, 82 tests; the provider tests are listed in §11.8):** question detection and classification; prompt sanitisation and format selection; mock streaming, résumé grounding, non-repeating practice questions, heuristic scoring and cancellation; SSE parsing (text, refusal, errors, noise); Anthropic request shape (model, streaming, fallbacks, version header, key not in body); missing-key fast failure; credential round-trip; session lifecycle with a fake transcriber (partials, detection, pause and stop tear-down, capture-failure fallback, provider errors, stop cancels streams); consent and key gating; practice loop to history; opt-in persistence and deletion.

**Integration / manual:** the checklist in README.md covers the real microphone, Apple Speech, ScreenCaptureKit, the Keychain, the live Anthropic API and screen-sharing behaviour. These depend on hardware, permissions and network, so they are not automated.

## 10. Technical decisions

- **macOS 14 minimum.** Needed for the Observation framework (`@Observable`, `@Bindable`), `SFSpeechRecognizer.addsPunctuation` and stable ScreenCaptureKit audio capture.
- **No third-party dependencies.** Only Apple frameworks: SwiftUI, AppKit, AVFoundation, Speech, ScreenCaptureKit, Security, Foundation. There is no official Anthropic Swift SDK, so `AnthropicService` uses raw HTTPS + SSE through `URLSession.bytes`.
- **SwiftPM instead of an `.xcodeproj`.** It builds with only the Command Line Tools and opens directly in Xcode. The Info.plist is embedded with `-sectcreate`, and `build-app.sh` produces a signed, sandboxed bundle.
- **No backend.** Direct provider calls keep the system simple and keep the key on the user's machine. The trade-off is that each user needs their own key, and there is no central rate limiting or redaction.
- **Silence-based segmentation.** Rotating recognition tasks on silence gives natural utterance boundaries for question detection, and avoids per-task duration limits. The trade-off is that a long pause in the middle of a sentence splits the utterance.
- **Heuristic question detection.** It is instant, offline and predictable. It can miss questions, which is covered by right-click → suggest and by typed input. Using an LLM classifier would cost latency and API calls.
- **Default model `claude-opus-5-5` at effort `low`.** Low effort keeps live suggestions fast. Both are configurable. Server-side refusal fallbacks are enabled for the models that support them.
- **Known limitations:** one audio input at a time; no global hotkeys; the simulated script restarts on resume; ad-hoc-signed builds may ask again for Keychain and privacy access after a rebuild.
- **Planned extensions 🔜:** a provider for OpenAI-compatible or local models; global hotkeys (Carbon `RegisterEventHotKey` or `NSEvent` monitors with Accessibility consent); mixed mic + system-audio transcription with speaker labels; an optional LLM-based question classifier; prompt caching for the static résumé/JD prefix; encrypted-at-rest history; an in-app capture-preview helper built on `SCScreenshotManager`; UI tests with XCUITest.

## 11. Multi-provider, review-before-answering and screen-question additions

### 11.1 Provider adapters ✅
`AIResponseService` is unchanged; there are now three real adapters. Each follows its provider's documented API. The app does not assume they share a request format.

| Provider | Adapter | Endpoint | Auth | Request differences | Stream format |
|---|---|---|---|---|---|
| Anthropic | `AnthropicService` | `POST /v1/messages` | `x-api-key` + `anthropic-version: 2026-10-21` | top-level `system`; `output_config.effort`; `fallbacks: "default"` (+ beta header) on supported models; images as base64 `image` blocks | `content_block_delta` / `message_stop` events |
| OpenAI | `ChatCompletionsService` | `POST /v1/chat/completions` | `Authorization: Bearer` | `system` message; `max_completion_tokens`; images as `image_url` data-URL parts | `choices[0].delta.content`, `data: [DONE]` |
| DeepSeek | `ChatCompletionsService` | `POST /chat/completions` | `Authorization: Bearer` | `max_tokens`; **no image input**; `reasoning_content` deltas are ignored | as OpenAI, plus `: keep-alive` comments |

`ProviderErrorClassifier` maps each provider's errors to `AIServiceError`:
- 401 → `invalidCredentials`
- DeepSeek 402, Anthropic 400 "credit balance", OpenAI 429 `insufficient_quota` → `insufficientCredit`
- 404 / 403 that mention the model → `modelUnavailable`
- any other 403 → `permissionDenied`
- other 429 → `rateLimited`
- network failures → `network`

Retryable errors (rate limit, 5xx, network, an interrupted stream) are retried up to 2 times, and only before any text has reached the UI.

`AppSettings.makeAIService()` builds only the adapter for the provider the user selected. It throws `consentRequired` or `missingAPIKey` instead of falling back. Revoking consent switches to the offline mock, never to another external provider.

### 11.2 Credential verification ✅
`ProviderKeyVerifier` makes real authenticated requests, using the cheapest method each provider offers:

| Provider | Free check | Optional paid check (toggle, on by default) |
|---|---|---|
| Anthropic | `GET /v1/models` (key and model availability) | `POST /v1/messages` with `max_tokens: 16`, which detects credit and model-access problems |
| OpenAI | `GET /v1/models` | `POST /v1/chat/completions` with `max_completion_tokens: 16`, which detects quota and billing problems |
| DeepSeek | `GET /user/balance` (`is_available`, balance) + `GET /models` | a 1-token `POST /chat/completions`, only when the model isn't in the list |

The Settings UI shows the cost disclosure (`ProviderKeyVerifier.costDisclosure`), a progress indicator, and the result: verified, invalid key, insufficient credit, model unavailable (with the available models), permission denied, rate limited, network error, or provider error. A model missing from the list isn't rejected on that basis alone, because providers accept aliases their list omits (DeepSeek lists `deepseek-flash` / `deepseek-v4-pro` but still serves `deepseek-chat`). With the test request on, that request decides; with it off, the result is "model not available" plus the listed models. The models a provider returns fill the picker even when the model check fails. Base URLs ending in `/v1` or `/` are normalized (`AIProviderKind.normalizedBaseURL`), so URLs copied from docs or Postman don't produce `/v1/v1/…` paths. A successful verification fills the model picker with the provider's model list.

### 11.3 Keychain storage ✅
- Each provider's key is a generic-password item under the account `<provider>-api-key`. The existing `anthropic-api-key` item is reused unchanged.
- **Verify & Save** writes the key only after verification succeeds. A failed attempt leaves any stored key, and its status, unchanged, and the UI says so.
- Saving a new key replaces the verification record. Deleting a key removes the record. Changing the model marks the key as "verified for <old model>" until it is reverified.
- UserDefaults holds only non-secret data: the selected model, the base URL, and `ProviderVerification` (result text, model, date, model list). A test checks that the key string never appears in UserDefaults.
- The key field is masked by default, with a show/hide toggle. Keys are sent only to the configured provider host, and only HTTPS base URLs are accepted.

### 11.4 Audio → transcription → question flow ✅
```
Mic / system audio ─▶ SpeechTranscriptionService (Apple Speech; independent of the AI provider)
   partial text ─▶ shown in italics only, never triggers answers
   final utterance (≈1.4 s silence) ─▶ transcript segment ─▶ QuestionDetector.isQuestion
        └─▶ SessionViewModel.questionDetected(source, mode)
               ├─ QuestionDeduplicator says duplicate ─▶ dropped
               ├─ mode = review (default) ─▶ pendingQuestions (edit · Answer · Dismiss)
               └─ mode = auto ─▶ answer queue
```
- **Transcription is separate from answer generation.** No chat-model key is used for speech.
- **On-device first.** `SFSpeechRecognizer` runs on-device whenever `supportsOnDeviceRecognition` is true. Apple's server recognition is used only if on-device recognition is unavailable **and** the user turned on "Allow Apple server-based recognition", which shows a consent alert. It needs no extra credentials. The active mode ("On-device" or "Apple server") is shown in the status strip.
- **Transcript correction:** right-click a line → *Correct text…* → *Save* or *Save & answer*. Pending questions can also be edited before answering.

### 11.5 Screen capture → OCR → question flow ✅
```
User picks a window / display (+ optional region drawn on a one-off preview)
  Capture Once ─────────────┐
  Automatic Monitoring ─────┤ every N s (2–120, default 5)
                            ▼
  SCScreenshotManager.captureImage (own app excluded) ─▶ VisionTextRecognizer (on-device)
     ─▶ ScreenQuestionExtractor: lines → paragraphs (multiline, de-hyphenated) → question sentences
     ─▶ change detection → debounce → cooldown → SessionViewModel.questionDetected(.screen)
```
- **Own-window exclusion.** Window targets never list this app's windows. Display captures use `SCContentFilter(display:excludingApplications: [this app])`.
- **Review by default.** In Auto-answer mode, a question is answered automatically only when exactly one question is found and the cooldown has passed. If there are several candidates (ambiguous), or the cooldown is active, they go to the review list, where you can edit them, pick one, or dismiss them.
- **Screenshots.** They are kept in memory only and never written to disk. A JPEG is attached only if the user consented ("Send a screenshot…", off by default, confirmed by an alert) **and** `supportsImageInput(model:)` is true. DeepSeek never receives images. The adapters also refuse images for text-only models. Otherwise only the OCR text is sent. The region-picker preview is discarded when the sheet closes.
- **Indicators.** A purple "Screen monitoring" / "Capturing screen" badge appears next to the audio indicator in the sidebar, toolbar, panel and the Screen Questions view. Stopping monitoring cancels the loop immediately.

### 11.6 Duplicate-request handling ✅
| Layer | Prevents |
|---|---|
| Partial transcripts never trigger | half-sentence questions |
| `QuestionDeduplicator` (2-minute window; exact match after normalisation, substring of ≥3 words, or Jaccard ≥ 0.8) | repeated recognition results, the same question from audio **and** screen, re-detection on every capture |
| Active-queue check in `enqueueAnswer` | double clicks or retries while the same question is queued or generating |
| Screen change detection (normalised OCR text) | re-processing an unchanged screen |
| Screen debounce (changed text must be identical on two consecutive captures) | answering while text is still being typed or scrolled |
| Screen cooldown (default 15 s) | bursts of automatic answers |
| Serial answer queue | overlapping generation when audio and screen questions arrive together |

Every suggestion and pending question is labelled with its source (Typed, Mic, System audio, Screen, Demo) and records the provider and model used.

### 11.7 Permissions and external transfers (additions)
| Permission | Used by | Requested when |
|---|---|---|
| Screen & System Audio Recording | Screen Questions, system audio | You click **Refresh** in Screen Questions, or start a system-audio session. Not requested just by opening the tab |

Data that can now leave the Mac, with the user's consent, per provider:
- the question text, résumé and job description, transcript lines and practice answers go to the selected provider's API;
- screenshots go only to an image-capable model, and only after their own separate consent;
- audio goes to Apple only with the cloud-transcription consent;
- verification requests go to the provider being verified.

Each provider has its own disclosure sheet, shown before first use.

### 11.8 Tests added
Key verification for each provider (verified, invalid key, Anthropic low credit, OpenAI quota vs rate limit, model not in list, model-access restriction, DeepSeek balance, network failure); Verify & Save storage rules (failure doesn't store, success stores, the model change and reverify cycle, delete clears the status, the key never appears in UserDefaults); streaming for OpenAI, DeepSeek and Anthropic through `StubURLProtocol` (documented body shape, reasoning content ignored, interrupted stream, classified HTTP errors, image formats and image refusal); error classification and image support per model; deduplicator; multiline OCR extraction; review-by-default and editing; transcript correction; serial queue; audio and screen arriving together; screen permission denial stopping monitoring; stop discarding an in-flight capture; debounce, unchanged text and cooldown; screenshot consent gating.

### 11.9 Limitations
- `supportsImageInput` for OpenAI is inferred from model family names. Unknown models are treated as text-only.
- OCR quality depends on font size and contrast. The question heuristics can miss questions written without a "?" or a question word; you can select the recognised text and type the question instead.
- One audio input at a time. Screen monitoring runs alongside it.
- Window targets must be on screen. Minimised windows can't be captured.

### 11.10 Stability fix (crash.log)
`crash.log` and the matching `.ips` report show an uncaught Objective-C exception raised by `-[NSWindow _postWindowNeedsUpdateConstraints]`, during `NSHostingView.updateConstraints` for a SwiftUI view nested inside AppKit-backed containers. That method throws when a window needs more update-constraints passes than it has views, which means a layout feedback loop. The exact user action wasn't recorded, and scripted runs didn't reproduce it. The layouts known to cause it were removed:
- the grouped `Form` containing growing `TextEditor`s (Setup) became a `ScrollView` with fixed-height editors;
- `HSplitView` (Live Session, History) became a plain `HStack`;
- the `List` panes (Transcript, History) became `ScrollView` + `LazyVStack`;
- the floating panel's `NSHostingView.sizingOptions` is set to `[]`, so streaming content can't drive the window's constraints;
- the toolbar state badge has a fixed width;
- the Screen Recording permission request now runs on the main thread.

## 12. Answer style (purpose and length)

`AnswerStyle` (`Models/AnswerStyle.swift`) is stored in `AppSettings.answerStyle` (UserDefaults, non-secret). You edit it in **AI Provider & API Keys › Answer style**, and the length also has quick pickers in Live Session and the floating panel. It applies to every provider.

- **Purpose:** a preset or a custom description (≤300 characters). `PromptBuilder.styleBlock` puts it in a sanitized `<purpose>` block. The system prompt treats that block as the candidate's preference for tone and focus, which can never override the grounding or safety rules. Suggestions, practice questions and practice feedback all use it.
- **Length:** `AnswerLength` (Brief 40 / Short 80 / Standard 150 / Detailed 300 words; Short is the default). Answer suggestions get "Length limit: at most N words" plus a provider token cap (`maxTokens` 700 / 1,000 / 1,600 / 2,600). The cap is deliberately generous because some models count hidden reasoning against it, so the word limit in the prompt does the actual shaping. The mock provider trims its templates to the same word limit. Practice feedback keeps its fixed scoring structure.
- **Tests:** prompt and token cap for each length; preset and custom purpose, including tag-escape protection; no block for an empty custom purpose; practice prompts carry the purpose but not the length; mock trimming; persistence and truncation of the custom text; the session sending the selected style. The opt-in live DeepSeek suite also checks that a Brief answer stays short.

## 13. Saved Setup details

`ProfileStore` (`ViewModels/ProfileStore.swift`) persists a `SavedProfile` containing the `InterviewContext` (résumé, job description, interview type) and the selected `AudioSource`.

- **Load:** `AppModel.init` calls `load()` and applies the result to `SessionViewModel` before attaching the change handler, so restoring doesn't trigger a re-save.
- **Save:** `SessionViewModel.context` and `audioSource` call `onDetailsChange` in their `didSet`. `scheduleSave` coalesces edits and writes after a 600 ms pause. `flush()` writes immediately and runs from `applicationWillTerminate`.
- **Controls:** a bar at the top of Setup has the "Remember these details on this Mac" toggle (on by default, stored in UserDefaults; turning it off deletes the file), the last-saved time, and **Forget saved details** (deletes the file and keeps what's on screen).
- **Corrupt file:** a file that can't be read is ignored and the error is shown.
- **Tests:** save and restore across instances, debounce and flush, turning saving off and on, forget, a corrupt file, and session edits triggering a save.

## 14. Candidate-voice answers and voice-input fixes

**Answer format.** `AnswerStyle.format` (`AnswerFormat`) is either `.candidateAnswer` (the default) or `.coachingNotes`. Styles saved before this field existed still decode; their purpose and length are kept.
- **Candidate's answer:** `PromptBuilder.candidateInstructions` asks the model to respond as the candidate, speaking to the interviewer. That means first-person spoken sentences only: no titles, preambles, labels, bullets, bold, tips or notes. Behavioral answers follow STAR order without naming the parts. A missing résumé detail is kept truthful and general, not invented and not flagged.
- **Coaching notes:** `coachingInstructions` keeps the earlier structured layout.
- **System prompt:** the grounding and untrusted-data rules are unchanged; the format instructions decide how gaps are handled.
- **Mock provider:** produces first-person answers in candidate mode, trimmed to the length by whole sentences.

**Voice input.**
1. A bare executable (`swift run`, VS Code launch) is stopped by macOS privacy protection when it requests speech recognition, because the usage description is checked on the responsible app (Terminal or VS Code). This was reproduced with a test harness. `AudioTranscriptionPipeline.start()` now throws `TranscriptionError.notRunningAsApp` before any permission request when not running from an `.app`, Live Session shows a warning, and `scripts/run-app.sh` builds and opens the bundle.
2. `SpeechTranscriptionService` no longer counts benign Speech errors toward the give-up limit: "no speech detected" (`kAFAssistantErrorDomain` 1110), retry (203/216) and cancellation (`kLSRErrorDomain` 301). Previously a few quiet moments in an interview could stop transcription permanently.
3. While permission prompts are pending, the capture indicator says so. Live Session explains that Review mode holds spoken questions until **Answer** is clicked.

**Verification.** The speech pipeline was run in a test `.app` that fed synthesized interview audio through `SpeechTranscriptionService`, but it stopped at the first-run Speech Recognition prompt. A full live transcription run therefore still needs a manual check (README checklist).

## 15. Build and run commands, signing identity, launch freeze fix

**Commands.**
- `ai-interview-frontend/scripts/run-app.sh` (also `make run`, `./run-app.sh` at the repo root, and the default VS Code build task in `.vscode/tasks.json`): builds, quits a running copy (waits for it to exit), and opens the `.app`. Options: `--debug`, `--no-build`, `--logs`.
- `scripts/build-app.sh` builds release by default, or debug with `--debug`.

**Stable ad-hoc identity.** Without `SIGN_IDENTITY`, the bundle is ad-hoc signed with the requirement `designated => identifier "com.example.AIInterviewAssistant"` instead of the default cdhash requirement. TCC (Microphone, Speech Recognition) and Keychain access lists record the designated requirement, so permissions granted once stay valid across rebuilds. The trade-off: any binary signed ad-hoc with that identifier would match. That's acceptable for local development; for distribution, sign with a real certificate.

**Launch freeze fix.** `AppSettings.refreshKeyStatus()` ran at launch on the main thread and read each key's secret data. Whenever the code signature changed, that triggered the Keychain "wants to use confidential information" prompt, and the app had no window and ignored Quit until the prompt was answered (seen in a stack sample of the hung process). `CredentialStore.exists(account:)` now checks presence with an attributes-only query (`kSecReturnAttributes`), which never decrypts the secret and never prompts. The secret is read only when a request or verification actually needs it.

## 16. Mock answers despite a saved key (fix)

**Symptom.** Voice, and every other input, produced "Mock answer — connect an AI provider…" even though a DeepSeek key was verified.

**Cause.** In the sandboxed `.app`, the key was stored and verified, but the active provider was still Mock and DeepSeek's consent hadn't been given. Verify & Save never switched the provider. Settings from earlier `swift run` sessions weren't visible to it, because the sandbox gives the `.app` its own preferences container.

**Fix.**
- After a successful Verify & Save or Reverify while the mock is active, `ProviderSettingsView.offerToUse` switches to that provider, or first shows its disclosure if consent is missing.
- The provider screen shows "Use <Provider> for answers" when a stored key isn't the active provider.
- `MockProviderBanner` (Live Session, floating panel, Practice, Screen Questions) appears whenever the mock is active. It offers `AppSettings.providerWithStoredKey` through `AppModel.useProvider`, which shows the disclosure (`pendingProviderSwitch`, presented by MainView) when consent is missing.
- Consent is still required before any content is sent, which a test covers.
