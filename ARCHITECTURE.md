Add this to the prompt’s **Deliverables** section:

> Include an **ARCHITECTURE.md** file in the project root, documenting:
> - **System overview:** What the app does, its learning purpose, and the MVP scope.
> - **Architecture diagram:** A Mermaid diagram showing the SwiftUI interface, view models, session state, audio capture, transcription, AI provider, and Keychain.
> - **Project structure:** The folder layout and each module’s responsibility.
> - **Data flow:** How typed questions or captured audio become transcripts, answer suggestions, and practice feedback.
> - **Service interfaces:** Protocols for audio capture, transcription, AI streaming, and credential storage, including mock implementations.
> - **Concurrency and state:** Swift concurrency, UI updates on the main actor, stream cancellation, and start/pause/stop behavior.
> - **Privacy and security:** Permissions, capture indicators, external data transfers, Keychain storage, opt-in history, and deletion.
> - **Screen-sharing limitations:** Separate-window sharing behavior, full-display exposure risks, and a manual visibility test. Explicitly state that universal invisibility is not guaranteed.
> - **Error handling and testing:** Permission failures, network interruptions, provider errors, and unit/integration tests.
> - **Technical decisions:** Minimum macOS version, dependencies, trade-offs, known limitations, and planned extensions.
>
> Keep **ARCHITECTURE.md** consistent with the implemented code. Clearly distinguish implemented features, mock services, and future work.

