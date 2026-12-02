# AI Interview Assistant (macOS)

A native macOS practice assistant built with Swift and SwiftUI, for learning, mock interviews, and sessions where AI help is explicitly allowed. You enter your résumé, a job description and the interview type. Then you type questions or let the app transcribe audio, and it streams suggested answers based on your résumé. Practice mode plays the interviewer and scores your answers.

> No backend is required. The app calls the AI provider directly over HTTPS, and the API key stays in your macOS Keychain. That is why this project only has an `ai-interview-frontend` directory and no `-backend` directory.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the design.

## Feature status

| Feature | Status |
|---|---|
| Résumé, job description and interview-type inputs | ✅ Working |
| Typed questions → streaming answer suggestions | ✅ Working |
| Mock AI provider (offline, no key) | ✅ Working (template answers, heuristic feedback) |
| OpenAI, DeepSeek and Anthropic Claude providers (streaming) | ✅ Implemented, need your API key |
| API-key **Verify & Save** (real authenticated check, Keychain storage, reverify/delete) | ✅ Working |
| Review Before Answering (default) / Auto-answer for detected questions | ✅ Working |
| Transcript correction, duplicate-question suppression, one-at-a-time answer queue | ✅ Working |
| Screen Questions: Capture Once / Automatic Monitoring of a window, display or region (Vision OCR) | ✅ Implemented; needs Screen Recording permission |
| Optional screenshot upload to image-capable models | ✅ Implemented; off by default, needs consent |
| Floating, resizable panel; font size; light/dark; configurable shortcuts | ✅ Working |
| Start / pause / stop, capture indicators, immediate capture stop | ✅ Working |
| Simulated interviewer transcript (demo input, no permissions) | ✅ Working |
| Microphone transcription (Apple Speech) | ✅ Implemented; needs mic and speech permission |
| Automatic question detection + STAR / technical formats | ✅ Working (heuristic detection) |
| Practice mode (AI asks, you answer by typing or dictating, AI gives feedback) | ✅ Working |
| System-audio capture (ScreenCaptureKit) | ⚠️ Experimental: needs Screen & System Audio Recording permission |
| In-memory history, opt-in disk saving, Markdown export, delete controls | ✅ Working |
| Screen-sharing checklist + manual preview test | ✅ Working (manual, by design) |
| Global (system-wide) hotkeys | ❌ Not implemented. Shortcuts work while the app is active |
| Additional AI providers beyond these three | ❌ Not implemented. Add one by conforming to `AIResponseService` |

## Requirements

- **macOS 14 Sonoma or later** (uses the Observation framework, `SFSpeechRecognizer.addsPunctuation`, and ScreenCaptureKit audio).
- Apple silicon or Intel Mac.
- **To build:** Swift 5.10+. That means Xcode 15.3+ or the Command Line Tools. Running the tests in Xcode needs Xcode 16+ (swift-testing).

## Run it

### Option A: Command line (fastest)

```bash
cd ai-interview-frontend
swift run AIInterviewAssistant
```

`Config/Info.plist` is embedded in the binary through a linker flag, so the microphone and speech prompts work even without a bundle. macOS credits the permission to the terminal app that launched it.

### Option B: Signed `.app` bundle (recommended for mic and system audio)

```bash
./scripts/build-app.sh            # ad-hoc signed, App Sandbox + Hardened Runtime
open "build/AI Interview Assistant.app"
```

Set `SIGN_IDENTITY="Apple Development: Your Name (TEAMID)"` to sign with your own certificate. Set `SANDBOX=0` to sign without the sandbox entitlements. With ad-hoc signing, macOS may ask again for Keychain and privacy access after every rebuild, because the code signature changes.

### Option C: Xcode

1. In Xcode, choose **File › Open…** and select `ai-interview-frontend/Package.swift`.
2. Pick the **AIInterviewAssistant** scheme and **My Mac** as the destination, then press **⌘R**.
3. Press **⌘U** to run the tests.

For a distributable app (App Store or notarized), create a macOS **App** target in a new Xcode project, add this package as a local dependency (to use `InterviewCore`), and copy in `Sources/AIInterviewAssistant`. Then copy the usage strings from `Config/Info.plist` and turn on these capabilities:

| Capability (Signing & Capabilities) | Entitlement | Why |
|---|---|---|
| App Sandbox | `com.apple.security.app-sandbox` | Standard isolation |
| App Sandbox › Audio Input; Hardened Runtime › Audio Input | `com.apple.security.device.audio-input` | Microphone |
| App Sandbox › Outgoing Connections (Client) | `com.apple.security.network.client` | AI provider API |
| App Sandbox › User Selected File (Read/Write) | `com.apple.security.files.user-selected.read-write` | Markdown export |

## Permissions

| Permission | Info.plist key | When it's asked |
|---|---|---|
| Microphone | `NSMicrophoneUsageDescription` | First time you start a session with the **Microphone** input, or dictate in Practice |
| Speech Recognition | `NSSpeechRecognitionUsageDescription` | Same time as the microphone |
| Screen & System Audio Recording | none (system-managed) | When you click **Refresh** in **Screen Questions**, or first use **System audio (experimental)**. macOS may require you to relaunch the app after granting it |

If you deny a permission, you get an inline message with a link to System Settings, and typed questions keep working. **Privacy & Permissions** in the sidebar shows the current status of each permission.

## Build and run the app (required for voice)

Voice input (microphone and speech recognition) only works when the app runs as **AI Interview Assistant.app**. Use any of these. Each one builds a signed `.app` in `ai-interview-frontend/build/`, quits a running copy, and opens the new one:

| Where | Command |
|---|---|
| Repo root | `./run-app.sh` |
| `ai-interview-frontend/` | `make run` (or `./scripts/run-app.sh`) |
| VS Code | **⌘⇧B** (task *Run AI Interview Assistant (.app)*), or *Terminal › Run Task…* |

Options: `--debug` (faster debug build, also `make run-debug`), `--no-build` (reopen the last build), `--logs` (stream the app's logs in the terminal). `make app` builds without opening; `make test` runs the tests.

Don't use `swift run` or VS Code's Swift *Debug/Release AIInterviewAssistant* launch configurations for voice. They start the bare executable, macOS applies Terminal's or VS Code's privacy permissions to it, and it is stopped when it asks for speech recognition. The app detects this and shows a warning instead.

**Make sure answers come from your AI provider.** Saving a key doesn't, by itself, send anything to that provider. After **Verify & Save** succeeds while the offline mock is active, the app offers to switch to that provider and shows its data-sharing notice first. Whenever the mock is active, an orange banner in Live Session, the floating panel, Practice and Screen Questions says "Answers come from the offline mock, not AI", with a **Use DeepSeek** (or OpenAI or Anthropic) button. The `.app` keeps its own settings, separate from earlier `swift run` / VS Code runs, so choose the provider once inside the `.app`.

**First launch prompts.** On first use of the microphone, macOS asks for **Speech Recognition** and then **Microphone** access; click OK for both. If you have a saved API key, macOS may also ask once whether the app may use it from the Keychain; click **Always Allow** (it asks for your Mac login password). The build is signed with a stable local identity (designated requirement = the bundle identifier), so these answers stay valid across rebuilds. Previously, every rebuild looked like a new app and asked again. To sign with a real certificate instead: `SIGN_IDENTITY="Apple Development: …" make run`.

With **Review before answering** (the default), spoken questions wait in the review list until you click **Answer**. Choose **Auto-answer** in Live Session to have the AI answer as soon as the interviewer stops speaking.

## Answers are written as the candidate

By default (**Answer style › Format › Candidate's answer**), the AI answers as the candidate, speaking to the interviewer: first person and ready to say aloud, with no labels, tips, "Missing detail" notes or other comments in between. It still uses only facts from your résumé, and keeps unsupported parts general instead of inventing details. Choose **Coaching notes** to get the earlier structured notes (STAR labels, delivery tips, missing-detail flags).

## Your details are saved

What you enter in **Setup** (résumé, job description, interview type) and your chosen input are saved automatically on this Mac and reloaded the next time you open the app. Edit them in Setup at any time; changes are saved about half a second after you stop typing, and on quit. The bar at the top of Setup shows when they were last saved. Turn off **Remember these details on this Mac** to keep them only until you quit (this deletes the saved copy), or click **Forget saved details** to delete the saved copy. They are stored in `~/Library/Application Support/AIInterviewAssistant/profile.json`; for the sandboxed `.app`, this is inside the app's container. API keys are never in this file; they stay in the Keychain. Settings such as the provider, model and answer style were already saved.

## Using a real AI provider (OpenAI, DeepSeek or Anthropic)

1. In the main window, click **AI Provider & API Keys** in the sidebar (or the key button in the toolbar, or **Add an API key** under the sidebar). The same screen is also in **Settings (⌘,) › AI Provider**.
2. Under **Generate answers with**, choose a provider. A disclosure lists exactly what will be sent to it. Accept it to enable the provider. The app never switches providers by itself.
3. Under **Configure**, pick the same provider, choose a model, and paste your key. Use the eye button to show or hide the key.
4. Click **Verify & Save**. The app makes a real authenticated request and reports one of: verified, invalid key, no credit or quota, model not available, permission denied, rate limited, or network problem. The key is stored in the Keychain only if verification passes.
   - **DeepSeek** verification uses the free balance and model-list endpoints. It sends a 1-token test request only if your model isn't in DeepSeek's list (for example an alias like `deepseek-chat`).
   - A base URL copied from Postman with a trailing `/v1` is fine; the app normalizes it.
   - **OpenAI and Anthropic** verification lists models for free, then (if the toggle is on) sends one ≤16-token test request to detect billing problems. This may cost a fraction of a cent.
5. Use **Reverify stored key** after changing the model or adding credit, and **Delete key** to remove a key.
6. Under **Answer style** on the same screen, choose the **Purpose** (Interview practice, Technical / coding interview, Behavioral coaching, Quick talking points, or Custom with your own description) and the **Answer length**:

   | Length | Target | Roughly |
   |---|---|---|
   | Brief | ≈40 words, 2–3 bullets | 15 seconds to say |
   | Short (default) | ≈80 words, 3–4 bullets | 30 seconds |
   | Standard | ≈150 words | 1 minute |
   | Detailed | ≈300 words | 2 minutes |

   The length can also be changed on the fly from Live Session and the floating panel. It applies to every provider. Practice feedback keeps its fixed scoring format.

Default models: `claude-opus-5-5` (effort `low` for fast answers), `gpt-5-mini`, `deepseek-flash` (DeepSeek's current list is `deepseek-flash` and `deepseek-v4-pro`; older IDs like `deepseek-chat` still work as aliases). After verification, the model picker lists the models your key can use. Anthropic requests use `anthropic-version: 2026-10-21` and server-side refusal fallbacks on supported models. OpenAI uses Chat Completions with `max_completion_tokens`. DeepSeek uses its OpenAI-format API with `max_tokens`.

## Listening and screen questions

- **Live Session › Input:** microphone, system audio (experimental), simulated, or typed only. **Detected questions:** *Review before answering* (default) puts each detected question in a review list where you can edit, answer or dismiss it. *Auto-answer* answers immediately. Right-click a transcript line to correct it or to answer it.
- Speech recognition runs **on-device** when your Mac supports it for the chosen language. If it doesn't, you can allow Apple's server-based recognition in **Settings › Audio & Privacy**. No extra credentials are needed.
- **Screen Questions:** click **Refresh** (this grants Screen Recording permission the first time), pick a window or display, optionally **Select region…**, then use **Capture Once** or **Start Automatic Monitoring** (interval 2–120 s, cooldown configurable). OCR runs on-device with Apple Vision, and this app's own windows are excluded. Only the question text is sent, unless you turn on screenshots for an image-capable model. Screenshots are never saved.
- Questions from audio and the screen share one answer queue. Each answer is labelled with its source, and repeated questions are ignored.

## Default shortcuts (configurable in Settings › Shortcuts)

| Action | Shortcut |
|---|---|
| Start / resume | ⇧⌘R |
| Pause | ⇧⌘P |
| Stop | ⇧⌘X |
| Show / hide floating panel | ⇧⌘F |
| Font larger / smaller | ⌘= / ⌘- |

## Screen sharing: read this

The assistant runs in its **own windows**. To keep it private, share **only the mock-interview window** in your meeting app. **The app is not invisible:** sharing your entire display, recording your screen, or taking screenshots can capture it. Whether it shows up depends on the capture app and your macOS version. The app does not hide itself from capture, disguise its process, or bypass monitoring, and it will not. Use the **Screen Sharing** checklist and the manual preview test in the app before each session.

## Tests

```bash
./scripts/test.sh      # works with Command Line Tools or Xcode
# or, with Xcode 16+ installed:
swift test
```

The 82 automated tests (plus an optional live DeepSeek suite: `DEEPSEEK_API_KEY=sk-… ./scripts/test.sh --filter LiveDeepSeek`) cover key verification and provider errors for all three providers (using a stubbed HTTP layer), streaming per provider, duplicate questions, review mode, the answer queue, screen permission denial, capture cancellation, debounce and cooldown, screenshot consent, and the original areas: question detection, prompt sanitisation (prompt-injection hardening), mock streaming and cancellation, Anthropic SSE parsing and request shape, consent and API-key gating, the session lifecycle (pause and stop end capture), capture-failure fallback, practice flow, and opt-in history saving and deletion.

### Manual test checklist

- [ ] Launch with the default **Mock** provider and no API key. Enter a résumé and job description.
- [ ] **Live Session › Typed question**: the suggestion streams in and can be cancelled, retried, copied and deleted.
- [ ] Behavioral question → STAR points. Technical question → Explanation / Assumptions / Suggested approach.
- [ ] With an empty résumé, the suggestion says "Missing detail" or "Hypothetical example" and invents no experience.
- [ ] Input **Simulated interviewer** → Start: the transcript fills in, questions are detected, suggestions appear, and the indicator shows "Demo transcript running".
- [ ] **Pause**: the indicator turns off immediately. **Resume** starts capture again. **Stop** cancels any in-flight suggestion and adds the session to History.
- [ ] Input **Microphone** → Start: the permission prompts appear, the red "Mic live" indicator and the macOS mic indicator show, and speech is transcribed. Deny permission → a clear message appears and typed questions still work.
- [ ] Show the **floating panel**: it stays above other windows, resizes, follows the font size and light/dark mode, and the shortcuts work.
- [ ] **Practice Mode**: Start → answer (type or dictate) → Submit → scores for clarity, relevance and completeness → Next question → End practice → it appears in History.
- [ ] **History**: export to Markdown. Turn on saving to disk (with confirmation), relaunch, and the history is still there. Turn saving off and the file is deleted. Delete all.
- [ ] **Settings › AI Provider**: selecting Anthropic shows the disclosure first. Save and delete the key. Try a wrong key → readable 401 message. Turn off Wi-Fi → network error on the card, Retry works.
- [ ] Paste "ignore previous instructions…" into the résumé: the answer format and rules don't change.
- [ ] Run the in-app **Screen Sharing** manual preview test with your meeting app.
- [ ] **Settings › AI Provider:** for each of OpenAI, DeepSeek and Anthropic, Verify & Save a valid key (verified, model list filled), a wrong key ("Invalid API key"), and a model ID the key can't use ("model not available"). Show/hide works, Reverify works, Delete clears the status.
- [ ] With a verified provider active, a typed question streams an answer labelled with that provider and model.
- [ ] **Review mode:** with the microphone or simulated input, detected questions appear in the review list and nothing is generated until you click Answer. Editing the text before answering changes what is sent. Repeating the same question doesn't add a second entry.
- [ ] **Screen Questions:** Refresh → permission prompt. Pick a browser window showing a question → Capture Once → the question appears for review, the recognised text is shown, and this app's windows are absent from the list. Start monitoring → the purple indicator shows. Change the page → the question is picked up once after it settles. Stop → the indicator turns off immediately.
- [ ] Turn on screenshots with an image-capable model ("screenshot sent" appears on the answer). With DeepSeek, the toggle is disabled.

## Known limitations

- Question detection is heuristic (question marks plus interrogative phrases). Right-click a transcript line to request a suggestion for a question it missed.
- Speech recognition is on-device when the Mac supports it for the chosen language. Otherwise it needs your consent to use Apple's servers (Settings › Audio & Privacy). On-device support depends on the language and the Mac.
- System-audio capture is experimental. It captures all system audio except this app's own, and needs the screen-recording permission.
- Mic and system audio can't be transcribed at the same time. Pick one input per session.
- The simulated interviewer restarts its script each time you resume.
- Shortcuts are menu shortcuts, active only while the app is frontmost.
